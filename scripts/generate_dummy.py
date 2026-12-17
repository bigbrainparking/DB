"""
장애인 전용 주차구역 점유·위반 더미데이터 생성

실행:  python scripts/generate_dummy.py                 (기본: 2026-09-01 ~ 2027-01-31, 1월 시연 때 "지금" 시각에도 데이터가 있도록)
       python scripts/generate_dummy.py --start 2026-04-01 --end 2026-06-30
       python scripts/generate_dummy.py --minute-dates 2026-10-10,2026-12-24,2026-12-25

기록 간격 (실서비스는 주차장마다 1분에 1행):
  - 평소: 주차장마다 1시간에 1행 (정시). 전 기간을 1분으로 만들면 약 1.4억 행(CSV 5GB 이상)이라 너무 큼
  - --minute-dates 에 적은 날(기본: 시연일 2026-10-10, 2026-12-24)은 그날 열리는 축제 2km 안 주차장만
    1분에 1행. 매 정시(xx:00) 값은 1시간 기록과 똑같고, 그 사이는 다음 정시 값까지 자연스럽게 움직임

입력:  data/clean/parking_lot.csv, data/clean/festival.csv  (clean_public_data.py 결과)
출력:  data/dummy/occupancy_log.csv, data/dummy/violation.csv

실제 점유 데이터가 없어서 '그럴듯한 패턴'을 규칙으로 만든다.
  - 평소: 출퇴근·점심·저녁 시간에 조금 붐비고, 새벽엔 한산. 주말은 낮이 더 붐빔
  - 축제 '중': 축제장에서 가까울수록(2km 이내) 점유율·장애인면 수요가 크게 오름
  - 축제 '전': 시작 1~3일 전 설치·리허설로 살짝 오름
  - 축제 '후': 끝난 다음 1~2일 철거·여운으로 살짝 높다가 평소로 돌아감
  - 긴 축제(14일 초과)는 평소 30% 세기로만 붐비고, data/manual/festival_peak_days.csv 에 적은 날
    (예: 양림 크리스마스 축제 12/24~25)만 그 줄의 scale 세기로 붐빔. 날짜·세기는 CSV 만 고치면 됨
  - 위반: 일반면이 꽉 찰수록 빈 장애인면에 몰래 대는 차량(위반)이 늘어남
seed 를 고정해서 누가 실행해도 같은 결과가 나온다.
"""
from __future__ import annotations

import argparse
import math
from datetime import date, datetime, timedelta
from pathlib import Path

import numpy as np
import pandas as pd

ROOT = Path(__file__).resolve().parent.parent
CLEAN = ROOT / "data" / "clean"
OUT = ROOT / "data" / "dummy"

RADIUS_M = 2000          # 이 거리 안의 주차장만 축제 영향을 받음
LONG_FESTIVAL_DAYS = 14  # 이보다 긴 축제(비엔날레 등)는 매일 붐비지 않으므로 영향 약하게
LONG_FESTIVAL_SCALE = 0.3
PEAK_DAYS_CSV = ROOT / "data" / "manual" / "festival_peak_days.csv"  # 긴 축제의 특별히 붐비는 날
PEAK_DAYS: dict[tuple[str, date], float] = {}
PLATE_HANGUL = list("가나다라마거너더러머버서어저고노도로모보소오조구누두루무부수우주하허호")


def haversine_m(lat1, lon1, lat2, lon2):
    r = 6371000
    p1, p2 = np.radians(lat1), np.radians(lat2)
    dphi = p2 - p1
    dl = np.radians(lon2 - lon1)
    a = np.sin(dphi / 2) ** 2 + np.cos(p1) * np.cos(p2) * np.sin(dl / 2) ** 2
    return 2 * r * np.arcsin(np.sqrt(a))


# 시간대별 평소 혼잡도 (0~23시), 평일/주말
WEEKDAY_PROFILE = np.array([.15, .12, .10, .10, .10, .12, .20, .35, .55, .60, .62, .65,
                            .72, .68, .62, .60, .62, .68, .70, .62, .50, .40, .30, .20])
WEEKEND_PROFILE = np.array([.18, .15, .12, .10, .10, .10, .12, .18, .30, .45, .58, .68,
                            .75, .78, .78, .76, .72, .70, .68, .60, .50, .40, .30, .22])
# 축제 당일 시간대별 방문 강도 (오후~저녁 피크)
FESTIVAL_HOURLY = np.array([0, 0, 0, 0, 0, 0, 0, .05, .15, .30, .50, .65,
                            .75, .85, .90, .92, .95, 1.0, 1.0, .95, .80, .55, .30, .10])


def festival_effect(day: date, hour: int, fest: pd.Series) -> float:
    """해당 날짜·시각에 축제 1개가 주는 혼잡 가중치 (0~1)"""
    start, end = fest["start_date"], fest["end_date"]
    long_fest = (end - start).days + 1 > LONG_FESTIVAL_DAYS
    scale = LONG_FESTIVAL_SCALE if long_fest else 1.0
    scale = PEAK_DAYS.get((fest["name"], day), scale)
    if start <= day <= end:                        # 중
        weekend_boost = 1.15 if day.weekday() >= 5 else 1.0
        return scale * weekend_boost * FESTIVAL_HOURLY[hour]
    d_before = (start - day).days
    if 1 <= d_before <= 3:                         # 전 (설치·리허설)
        return scale * 0.15 * (4 - d_before) / 3 * WEEKDAY_PROFILE[hour]
    d_after = (day - end).days
    if 1 <= d_after <= 2:                          # 후 (철거·여운)
        return scale * (0.25 if d_after == 1 else 0.1) * WEEKDAY_PROFILE[hour]
    return 0.0


def minute_rows(day, idx, anchors, total_all, lot_ids, rng):
    """하루치 1분 기록. 매 정시는 1시간 기록과 같은 값, 그 사이는 다음 정시 값으로 선형 이동 + 작은 흔들림"""
    if len(idx) == 0:
        return []
    rows = []
    total = total_all[idx]
    for hour in range(24):
        g0, d0 = (a[idx] for a in anchors[(day, hour)])
        nxt = (day + timedelta(1), 0) if hour == 23 else (day, hour + 1)
        g1, d1 = (a[idx] for a in anchors[nxt]) if nxt in anchors else (g0, d0)
        g_noise = np.zeros(len(idx))
        d_noise = np.zeros(len(idx))
        for m in range(60):
            if m:
                # AR(1) 흔들림: 직전 1분 값과 이어지게 (1분마다 숫자가 마구 튀지 않도록)
                g_noise = 0.85 * g_noise + rng.normal(0, 0.006, len(idx))
                d_noise = 0.85 * d_noise + rng.normal(0, 0.25 * np.sqrt(np.maximum(d0, 1)), len(idx))
            t = m / 60
            gen = np.clip(g0 + (g1 - g0) * t + g_noise, 0.02, 1.0) if m else g0
            dem = np.maximum(np.rint(d0 + (d1 - d0) * t + d_noise), 0).astype(int) if m else d0
            occ = np.minimum(dem, total)
            ts = f"{day} {hour:02d}:{m:02d}:00+09"
            for k, i in enumerate(idx):
                rows.append((int(lot_ids[i]), ts, round(float(gen[k]), 3),
                             int(total[k]), int(occ[k]), int(dem[k])))
    return rows


def fake_plate(rng) -> str:
    return f"{rng.integers(10, 400)}{rng.choice(PLATE_HANGUL)}{rng.integers(1000, 10000)}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--start", default="2026-09-01")
    ap.add_argument("--end", default="2027-01-31")
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--minute-dates", default="2026-10-10,2026-12-24",
                    help="1분 간격으로 만들 날짜 (쉼표로 구분, 빈 값이면 전부 1시간 간격)")
    args = ap.parse_args()
    rng = np.random.default_rng(args.seed)
    # 1분 기록은 별도 난수로 만들어서, 1시간 기록·위반 데이터는 --minute-dates 와 상관없이 항상 같게 유지
    rng_min = np.random.default_rng(args.seed + 1)
    minute_days = {date.fromisoformat(d.strip()) for d in args.minute_dates.split(",") if d.strip()}

    lots = pd.read_csv(CLEAN / "parking_lot.csv")
    fests = pd.read_csv(CLEAN / "festival.csv", parse_dates=["start_date", "end_date"])
    fests["start_date"] = fests["start_date"].dt.date
    fests["end_date"] = fests["end_date"].dt.date

    # 장애인면이 있고 좌표가 있는 주차장만 대상
    lots = lots[lots["coord_ok"] & (lots["disabled_spaces"].fillna(0) > 0)].reset_index(drop=True)
    fests = fests[fests["coord_ok"]].reset_index(drop=True)

    if PEAK_DAYS_CSV.exists():
        peak = pd.read_csv(PEAK_DAYS_CSV, parse_dates=["date"])
        unknown = set(peak["name"]) - set(fests["name"])
        if unknown:
            print("⚠️ festival_peak_days.csv 에 축제 목록에 없는 이름:", ", ".join(sorted(unknown)))
        PEAK_DAYS.update({(r["name"], r["date"].date()): float(r["scale"]) for _, r in peak.iterrows()})

    # 주차장 × 축제 거리 → 거리 가중치 (가까울수록 1, 2km 에서 0)
    dist = haversine_m(lots["lat"].values[:, None], lots["lon"].values[:, None],
                       fests["lat"].values[None, :], fests["lon"].values[None, :])
    near_w = np.clip(1 - dist / RADIUS_M, 0, None) ** 1.5      # (주차장 수, 축제 수)

    start = datetime.fromisoformat(args.start).date()
    end = datetime.fromisoformat(args.end).date()
    days = [start + timedelta(d) for d in range((end - start).days + 1)]

    # 주차장마다 '평소 인기도'를 조금씩 다르게
    lot_base = rng.uniform(0.6, 1.1, len(lots))
    occ_rows, vio_rows = [], []
    # 1분 기록을 만들 날: 그날 열리는 축제 2km 안 주차장 → 정시 값(anchor)을 모아 둠
    minute_lots = {}
    for day in minute_days:
        active = [(r["start_date"] <= day <= r["end_date"]) for _, r in fests.iterrows()]
        minute_lots[day] = np.flatnonzero(near_w[:, np.array(active)].sum(axis=1) > 0) if any(active) else np.array([], int)
    anchors: dict[tuple[date, int], tuple[np.ndarray, np.ndarray]] = {}

    for day in days:
        weekend = day.weekday() >= 5
        profile = WEEKEND_PROFILE if weekend else WEEKDAY_PROFILE
        for hour in range(24):
            ts = datetime(day.year, day.month, day.day, hour).strftime("%Y-%m-%d %H:00:00+09")
            f_eff = np.array([festival_effect(day, hour, f) for _, f in fests.iterrows()])
            # 주차장별 축제 압력. 같은 곳에서 축제가 겹쳐도(충장축제+버스킹월드컵) 단순 합산되지 않게
            # 1 - (1-a)(1-b)... 로 합친다
            fest_pressure = 1 - np.prod(1 - np.clip(near_w * f_eff[None, :], 0, 0.95), axis=1)

            general = np.clip(profile[hour] * lot_base + 0.9 * fest_pressure
                              + rng.normal(0, 0.04, len(lots)), 0.02, 1.0)

            total = lots["disabled_spaces"].values.astype(int)
            # 장애인면 수요: 평소엔 면수의 15~45%, 축제 압력에 비례해 증가 (면수 초과 가능)
            lam = total * (0.45 * profile[hour] * lot_base + 0.9 * fest_pressure)
            demand = rng.poisson(lam)
            occupied = np.minimum(demand, total)
            if day in minute_days or (day - timedelta(1) in minute_days and hour == 0):
                anchors[(day, hour)] = (general.copy(), demand.copy())
            skip = set(minute_lots[day].tolist()) if day in minute_lots else set()

            # 위반: 빈 장애인면 × 일반면 포화도. 일반면 85% 넘으면 급증
            free = total - occupied
            pressure = np.clip((general - 0.6) / 0.4, 0, 1) ** 2
            n_vio = np.minimum(rng.poisson(free * 0.12 * pressure), free)

            for i in range(len(lots)):
                if i not in skip:
                    occ_rows.append((int(lots.at[i, "lot_id"]), ts, round(float(general[i]), 3),
                                     int(total[i]), int(occupied[i]), int(demand[i])))
                if n_vio[i]:
                    slots = rng.choice(np.arange(occupied[i] + 1, total[i] + 1), n_vio[i], replace=False)
                    for s in slots:
                        minute = int(rng.integers(0, 60))
                        vtype = rng.choice(["무표지주차", "표지부당사용", "주차방해"], p=[.75, .15, .10])
                        status = rng.choice(["미처리", "계도", "과태료부과", "오탐"], p=[.35, .30, .30, .05])
                        vio_rows.append((int(lots.at[i, "lot_id"]), int(s),
                                         f"{day} {hour:02d}:{minute:02d}:00+09",
                                         fake_plate(rng), vtype, "dummy", status))

    total_all = lots["disabled_spaces"].values.astype(int)
    for day in sorted(minute_days & set(days)):
        occ_rows.extend(minute_rows(day, minute_lots[day], anchors, total_all, lots["lot_id"].values, rng_min))

    OUT.mkdir(parents=True, exist_ok=True)
    occ = pd.DataFrame(occ_rows, columns=["lot_id", "observed_at", "general_occupancy",
                                          "disabled_total", "disabled_occupied", "disabled_demand"])
    vio = pd.DataFrame(vio_rows, columns=["lot_id", "slot_no", "detected_at", "plate_number",
                                          "violation_type", "detected_by", "status"])
    occ.to_csv(OUT / "occupancy_log.csv", index=False)
    vio.to_csv(OUT / "violation.csv", index=False)
    print(f"대상 주차장 {len(lots)}곳, 기간 {start}~{end} ({len(days)}일)")
    for day in sorted(minute_days & set(days)):
        print(f"  {day}: 축제 주변 {len(minute_lots[day])}곳은 1분 간격")
    print(f"occupancy_log {len(occ):,}행, violation {len(vio):,}행 → {OUT}")


if __name__ == "__main__":
    main()
