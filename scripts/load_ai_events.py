"""
AI(04B 노트북) 위반 결과 CSV → DB violation 테이블에 넣는 SQL 파일 만들기

  python scripts/load_ai_events.py <events 파일> [--date 2026-12-24] [--reset]
  → data/ai/ai_events_load.sql 이 만들어짐 → psql 로 실행 (docs/AI_EVENTS.md)

받는 파일 (둘 다 됨, 칸 이름으로 자동 구분):
  1) events_raw.csv  : video, lot_id, slot_no, t, t_end, plate_number, violation_type, ...
     - 테스트 영상(화면 전체 모드) 결과도 들어 있음
     - 시각 = 영상 시작 시각 + t초, 종료 시각 = 시작 + t_end초
  2) events.csv      : lot_id, slot_no, detected_at, plate_number, violation_type, detected_by, image_path
     (+ 있으면 video, ended_at, video_path 도 씀)
  3) events_db.csv   : 06 노트북(DB 연동 내보내기)이 만든 파일. 2) 형식 + confidence(AI 신뢰도 %), device_id(CAM-0066)
     image_path·video_path 는 서버 /opt/parking-media/ 기준 경로 (ai/20261224/...)

카메라 칸 → DB 장애인면: data/manual/camera_zone_map.csv
  - video 칸이 있는 파일만 매핑을 씀 (영상 이름 + 칸 번호 → lot_id, slot_no).
    영상 이름이 표에 없으면 video='*' 줄(기본값)을 씀.
  - video 칸이 없는 events.csv 는 zones.json 에 적은 lot_id, slot_no 를 그대로 씀.

영상 시작 시각(start) 정하는 순서:
  매핑 표의 start → (events.csv 면 detected_at 그대로) → 영상 이름이 20250817_182931 꼴이면
  --date 날짜 + 그 시각(18:29:31) → 아니면 --date 18:00

여러 번 실행해도 됨: (AI, 주차장, 면, 시각, 위반종류)가 같은 기록은 새로 넣지 않고
종료 시각·이미지 경로만 고침. --reset 을 주면 기존 AI 기록을 모두 지우고 다시 넣음.
표준 라이브러리만 써서 서버(우분투 기본 python3)에서도 바로 돌아감.
"""
import argparse
import csv
import re
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
KST = timezone(timedelta(hours=9))
TYPES = {"무표지주차", "표지부당사용", "주차방해"}


def read_csv(path):
    with open(path, encoding="utf-8-sig", newline="") as f:
        rd = csv.DictReader(f)
        rd.fieldnames = [c.strip() for c in (rd.fieldnames or [])]
        return list(rd), rd.fieldnames


def blank(x):
    return x is None or str(x).strip() == "" or str(x).strip().lower() in ("nan", "none", "null")


def load_map(path):
    m = {}
    if not Path(path).exists():
        return m
    rows, _ = read_csv(path)
    for r in rows:
        key = (r["video"].strip(), int(float(r["zone_slot_no"])))
        m[key] = {"lot_id": int(r["lot_id"]), "slot_no": int(r["slot_no"]),
                  "start": None if blank(r.get("start")) else r["start"].strip()}
    return m


def parse_ts(s):
    d = datetime.fromisoformat(str(s).strip().replace("Z", "+00:00"))
    return d if d.tzinfo else d.replace(tzinfo=KST)        # 시간대가 없으면 한국 시간으로 봄


def video_start(video, date):
    m = re.search(r"(\d{8})_(\d{2})(\d{2})(\d{2})", video or "")
    h, mi, s = (int(m.group(2)), int(m.group(3)), int(m.group(4))) if m else (18, 0, 0)
    return datetime(date.year, date.month, date.day, h, mi, s, tzinfo=KST)


def conf(x):
    if blank(x):
        return None
    return max(0, min(100, int(round(float(x)))))          # DB 는 0~100 정수만 받음


def q(x):
    return "NULL" if blank(x) else "'" + str(x).strip().replace("'", "''") + "'"


def main():
    ap = argparse.ArgumentParser(description="AI 위반 결과 CSV → DB 적재 SQL")
    ap.add_argument("events", help="04B 결과 파일 (events_raw.csv 또는 events.csv)")
    ap.add_argument("--map", default=str(ROOT / "data/manual/camera_zone_map.csv"), help="카메라 칸 → DB 장애인면 표")
    ap.add_argument("--date", default="2026-12-24", help="영상 시각을 붙일 날짜 (기본: 양림 크리스마스 시연일)")
    ap.add_argument("--out", default=str(ROOT / "data/ai/ai_events_load.sql"), help="만들 SQL 파일")
    ap.add_argument("--reset", action="store_true", help="기존 AI 위반 기록을 모두 지우고 다시 넣기")
    a = ap.parse_args()

    rows, cols = read_csv(a.events)
    date = datetime.fromisoformat(a.date).date()
    zmap = load_map(a.map)
    has_video = "video" in cols
    raw = "t" in cols and "detected_at" not in cols
    if not raw and "detected_at" not in cols:
        sys.exit(f"알 수 없는 형식이에요. 칸: {cols}\n  events_raw.csv(t, t_end 칸) 또는 events.csv(detected_at 칸)를 주세요.")

    out, errors = [], []
    for n, r in enumerate(rows, start=2):                   # 엑셀 기준 줄 번호 (1줄은 제목)
        vtype = (r.get("violation_type") or "").strip()
        if vtype not in TYPES:
            errors.append(f"{n}줄: violation_type '{vtype}' 은 {sorted(TYPES)} 중 하나여야 해요")
            continue
        lot, slot = int(float(r["lot_id"])), int(float(r["slot_no"]))
        video = (r.get("video") or "").strip() if has_video else ""
        mp = None
        if has_video:
            mp = zmap.get((video, slot)) or zmap.get(("*", slot))
            if mp:
                lot, slot = mp["lot_id"], mp["slot_no"]
        start = parse_ts(mp["start"]) if mp and mp["start"] else None
        if raw:
            start = start or video_start(video, date)
            det = start + timedelta(seconds=round(float(r["t"]), 1))
            end = start + timedelta(seconds=round(float(r["t_end"]), 1)) if not blank(r.get("t_end")) else None
        else:
            det = parse_ts(r["detected_at"])
            end = None if blank(r.get("ended_at")) else parse_ts(r["ended_at"])
        det = det.replace(microsecond=0)
        end = end.replace(microsecond=0) if end else None
        if end and end < det:
            end = det
        out.append((lot, slot, det.isoformat(), end.isoformat() if end else None, r.get("plate_number"), vtype,
                    r.get("image_path"), r.get("video_path"), video, conf(r.get("confidence")), r.get("device_id")))

    if errors:
        sys.exit("파일에 문제가 있어요:\n  " + "\n  ".join(errors))

    vals = ",\n".join(
        f"({lot}, {slot}, {q(det)}::timestamptz, {q(end)}::timestamptz, {q(plate)}, {q(vt)}, {q(img)}, {q(vid)}, {q(src)}, "
        f"{'NULL' if cf is None else cf}, {q(dev)})"
        for lot, slot, det, end, plate, vt, img, vid, src, cf, dev in out)
    key = ("v.detected_by = 'ai' AND v.lot_id = i.lot_id AND v.slot_no = i.slot_no "
           "AND v.detected_at = i.detected_at AND v.violation_type = i.violation_type")
    sql = f"""-- {Path(a.events).name} → violation (scripts/load_ai_events.py 가 만든 파일, {len(out)}건)
\\set ON_ERROR_STOP on
BEGIN;
CREATE TEMP TABLE ai_in (lot_id int, slot_no int, detected_at timestamptz, ended_at timestamptz,
    plate_number text, violation_type text, image_path text, video_path text, src_video text,
    confidence smallint, device_id text) ON COMMIT DROP;
{"INSERT INTO ai_in VALUES" + chr(10) + vals + ";" if out else "-- (넣을 기록 없음)"}

-- DB 에 없는 장애인면이면 아무것도 넣지 않고 멈춤 (camera_zone_map.csv / zones.json 확인)
DO $$
DECLARE bad text;
BEGIN
    SELECT string_agg(DISTINCT format('주차장 %s번 %s번 면', i.lot_id, i.slot_no), ', ') INTO bad
    FROM ai_in i LEFT JOIN disabled_space d USING (lot_id, slot_no) WHERE d.lot_id IS NULL;
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'DB 에 없는 장애인면: %. data/manual/camera_zone_map.csv 의 lot_id·slot_no 를 고쳐 주세요', bad;
    END IF;
END $$;

{"DELETE FROM violation WHERE detected_by = 'ai';  -- --reset" if a.reset else "-- (--reset 없음: 기존 AI 기록 유지)"}

-- 이미 들어간 기록은 종료 시각·이미지·영상 경로·신뢰도·장비만 최신으로
UPDATE violation v
SET ended_at   = COALESCE(i.ended_at, v.ended_at),
    image_path = COALESCE(i.image_path, v.image_path),
    video_path = COALESCE(i.video_path, v.video_path),
    confidence = COALESCE(i.confidence, v.confidence),
    device_id  = COALESCE(i.device_id, v.device_id)
FROM ai_in i WHERE {key};

-- 새 기록만 넣기 (알림은 DB 트리거가 자동으로 만듦)
WITH ins AS (
    INSERT INTO violation (lot_id, slot_no, detected_at, plate_number, violation_type, detected_by, image_path, video_path, ended_at,
                           confidence, device_id)
    SELECT DISTINCT ON (i.lot_id, i.slot_no, i.detected_at, i.violation_type)
           i.lot_id, i.slot_no, i.detected_at, i.plate_number, i.violation_type, 'ai', i.image_path, i.video_path, i.ended_at,
           i.confidence, i.device_id   -- device_id 가 비면 DB 트리거가 그 주차장 카메라를 붙임
    FROM ai_in i
    WHERE NOT EXISTS (SELECT 1 FROM violation v WHERE {key})
    ORDER BY i.lot_id, i.slot_no, i.detected_at, i.violation_type
    RETURNING 1)
SELECT (SELECT count(*) FROM ai_in) AS 파일_건수,
       (SELECT count(*) FROM ins)   AS 새로_넣음,
       (SELECT count(*) FROM ai_in) - (SELECT count(*) FROM ins) AS 이미_있음_건너뜀;
COMMIT;

SELECT count(*) AS db_ai_위반_전체, min(detected_at) AS 처음, max(detected_at) AS 마지막
FROM violation WHERE detected_by = 'ai';
"""
    Path(a.out).parent.mkdir(parents=True, exist_ok=True)
    Path(a.out).write_text(sql, encoding="utf-8")

    print(f"{len(out)}건 → {a.out}")
    for lot, slot, det, end, plate, vt, img, vid, src, cf, dev in out[:20]:
        print(f"  {src or '-':16} 주차장 {lot} {slot}번 면  {det[:19]} ~ {(end or '')[11:19]:8}  {vt}  {plate or ''}"
              + (f"  신뢰도 {cf}%" if cf is not None else "") + (f"  {dev}" if not blank(dev) else ""))
    if len(out) > 20:
        print(f"  … 외 {len(out) - 20}건")
    if not out:
        print("  (넣을 기록이 없어요. 04B 의 events.csv 는 테스트 영상을 빼니, 지금은 events_raw.csv 를 쓰세요)")


if __name__ == "__main__":
    main()
