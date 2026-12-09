"""
공공데이터 원본(data/raw) → DB 적재용 정제 CSV(data/clean) 변환 스크립트

실행:  python scripts/clean_public_data.py

하는 일
 1. 구마다 컬럼 이름이 다른 주차장 파일을 하나의 형식(parking_lot.csv)으로 통일
 2. 여러 축제 파일(구별 CSV + 전국 표준데이터 xls)에서 광주 5개 구 축제만 골라 중복 제거(festival.csv)
 3. 위경도가 없거나 광주 범위를 벗어나면 비워 두고 표시(coord_ok = false)
 4. 장애인 전용 주차면 수 규칙(팀 합의)
      - 면수가 원본에 있으면 그대로 사용 (북구 공유주차장 파일)
      - 보유여부 'N' 이면 0
      - 보유여부 'Y' 또는 빈칸이면 '보유'로 보고, 면수 = 총면수의 3% (올림, 최소 1면)
"""
from __future__ import annotations

import math
import re
from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "data" / "raw"
OUT = ROOT / "data" / "clean"
MANUAL = ROOT / "data" / "manual"   # 손으로(또는 지오코딩으로) 고친 좌표

DISTRICTS = ["동구", "서구", "남구", "북구", "광산구"]
# 광주 5개 구를 넉넉히 감싸는 위경도 범위 (이 밖이면 좌표 오류로 봄)
LAT_MIN, LAT_MAX = 35.00, 35.30
LON_MIN, LON_MAX = 126.60, 127.05
DISABLED_RATIO = 0.03


def read_csv(path: Path) -> pd.DataFrame:
    """공공데이터는 utf-8 과 cp949(euc-kr) 가 섞여 있어서 둘 다 시도한다."""
    for enc in ("utf-8-sig", "cp949"):
        try:
            return pd.read_csv(path, encoding=enc, dtype=str)
        except UnicodeDecodeError:
            continue
    raise ValueError(f"인코딩을 알 수 없음: {path}")


def to_num(s):
    return pd.to_numeric(s, errors="coerce")


def find_district(*texts) -> str | None:
    for t in texts:
        if not isinstance(t, str):
            continue
        m = re.search(r"(?:광주광역시|전남광주통합특별시)\s*(동구|서구|남구|북구|광산구)", t)
        if m:
            return m.group(1)
    return None


def check_coords(df: pd.DataFrame) -> pd.DataFrame:
    lat, lon = to_num(df["lat"]), to_num(df["lon"])
    ok = lat.between(LAT_MIN, LAT_MAX) & lon.between(LON_MIN, LON_MAX)
    df["lat"] = lat.where(ok).round(7)
    df["lon"] = lon.where(ok).round(7)
    df["coord_ok"] = ok
    return df


def estimate_disabled(total, has_zone: str | None) -> tuple[int | None, bool]:
    """(장애인 면수, 추정값 여부) 반환"""
    if has_zone == "N":
        return 0, False
    if total is None or pd.isna(total):
        return None, True
    return max(1, math.ceil(float(total) * DISABLED_RATIO)), True


def drop_same_lot(df: pd.DataFrame) -> pd.DataFrame:
    """관리번호만 다르고 이름·주소·면수가 똑같은 행(예: 동구 금남주차장 3건)은 같은 주차장으로 보고 1건만 남긴다.
    지운 행은 data/clean/dropped_duplicates.csv 에 남겨 둔다."""
    def norm(s):
        return s.fillna("").astype(str).str.replace(r"\s|광주광역시|전남광주통합특별시", "", regex=True)
    addr = norm(df["address_jibun"]).where(norm(df["address_jibun"]) != "", norm(df["address_road"]))
    key = norm(df["name"]) + "|" + addr + "|" + df["total_spaces"].astype(str)
    has_info = (addr != "") & df["total_spaces"].notna()
    dup = has_info & key.duplicated(keep="first")
    dropped = df[dup].assign(kept_source_id=[df.loc[(key == k) & ~dup, "source_id"].iloc[0] for k in key[dup]])
    OUT.mkdir(parents=True, exist_ok=True)
    dropped[["source", "source_id", "name", "address_jibun", "total_spaces", "kept_source_id"]].to_csv(
        OUT / "dropped_duplicates.csv", index=False)
    return df[~dup]


def apply_parking_fix(df: pd.DataFrame) -> pd.DataFrame:
    """data/manual/parking_coord_fix.csv (scripts/geocode_missing.py 결과) 로 빠진 좌표 채우기"""
    path = MANUAL / "parking_coord_fix.csv"
    if not path.exists():
        return df
    fix = pd.read_csv(path, dtype=str).dropna(subset=["lat", "lon"])
    for _, f in fix.iterrows():
        m = (df["source"] == f["source"]) & (df["source_id"].astype(str) == f["source_id"]) & (df["name"] == f["name"])
        df.loc[m, ["lat", "lon"]] = [float(f["lat"]), float(f["lon"])]
    return check_coords(df)


def apply_festival_fix(df: pd.DataFrame) -> pd.DataFrame:
    """원본 좌표가 주최기관(구청) 주소이거나 비어 있는 축제를 실제 개최 장소 좌표로 교체"""
    path = MANUAL / "festival_coord_fix.csv"
    if not path.exists():
        return df
    fix = pd.read_csv(path)
    for _, f in fix.iterrows():
        m = df["name"] == f["name"]
        df.loc[m, ["lat", "lon"]] = [f["lat"], f["lon"]]
    return check_coords(df)


# ---------------------------------------------------------------- 주차장
PARKING_COLUMNS = [
    "source", "source_id", "name", "district", "category", "lot_type",
    "address_road", "address_jibun", "total_spaces", "disabled_spaces",
    "disabled_estimated", "ev_spaces", "fee_type", "base_minutes", "base_fee",
    "extra_minutes", "extra_fee", "weekday_open", "weekday_close",
    "phone", "manager", "lat", "lon", "coord_ok", "data_date",
]


def load_standard_parking() -> pd.DataFrame:
    """동구·서구·남구·광산구: 전국주차장정보표준데이터 형식"""
    frames = []
    for path in sorted(RAW.glob("*_주차장정보.csv")):
        d = read_csv(path)
        rows = []
        for _, r in d.iterrows():
            total = to_num(pd.Series([r["주차구획수"]]))[0]
            z = r.get("장애인전용주차구역보유여부")
            has_zone = z.strip() if isinstance(z, str) and z.strip() else None
            disabled, est = estimate_disabled(total, has_zone)
            rows.append({
                "source": "표준주차장정보",
                "source_id": r["주차장관리번호"],
                "name": r["주차장명"].strip(),
                "district": find_district(r["소재지도로명주소"], r["소재지지번주소"], r["관리기관명"], path.name),
                "category": r["주차장구분"],            # 공영 / 민영
                "lot_type": r["주차장유형"],            # 노외 / 노상
                "address_road": r["소재지도로명주소"],
                "address_jibun": r["소재지지번주소"],
                "total_spaces": total,
                "disabled_spaces": disabled,
                "disabled_estimated": est,
                "ev_spaces": None,
                "fee_type": r["요금정보"],
                "base_minutes": r["주차기본시간"],
                "base_fee": r["주차기본요금"],
                "extra_minutes": r["추가단위시간"],
                "extra_fee": r["추가단위요금"],
                "weekday_open": r["평일운영시작시각"],
                "weekday_close": r["평일운영종료시각"],
                "phone": r["전화번호"],
                "manager": r["관리기관명"],
                "lat": r["위도"], "lon": r["경도"],
                "data_date": r["데이터기준일자"],
            })
        frames.append(pd.DataFrame(rows))
    return pd.concat(frames, ignore_index=True)


# 북구 공유주차장 파일의 코드값
# 공공데이터포털(15147929)에 코드표가 없어 실제 값으로 판단함 (docs/북구_코드_분석.md 참고)
#   주차장구분 1: 이름에 '공영'·'행정복지센터'가 붙은 곳, 유료·실시간관제는 전부 여기 → 공영
#              2: 교회·아파트·학교 등이 무료로 개방한 곳 → 공유 (서구 공유시설과 같은 성격)
#              3: 원룸·상가·병원 등 건물에 딸린 주차장, 중앙값 6면 → 부설
#              4: '거주자우선주차구역' 1건 → 거주자우선
#   주차장유형 5: 구분 3(부설)에만 나옴 → 부설, 4: 거주자우선, 1·2: 공영·공유 → 노외
BUKGU_CATEGORY = {"1": "공영", "2": "공유", "3": "부설", "4": "거주자우선"}
BUKGU_LOT_TYPE = {"1": "노외", "2": "노외", "4": "거주자우선", "5": "부설"}


def load_bukgu_shared() -> pd.DataFrame:
    path = next(RAW.glob("*북구_공유 주차장*.csv"))
    d = read_csv(path)
    d = d[d["삭제일시"].isna()]                     # 삭제 처리된 행 제외
    rows = []
    for _, r in d.iterrows():
        cat = str(r["주차장구분"]).split(".")[0] if pd.notna(r["주차장구분"]) else None
        rows.append({
            "source": "북구공유주차장",
            "source_id": r["주차장일련번호"],
            "name": r["주차장명"].strip(),
            "district": "북구",
            "category": BUKGU_CATEGORY.get(cat, "기타"),
            "lot_type": BUKGU_LOT_TYPE.get(str(r["주차장유형"])),
            "address_road": None,
            "address_jibun": r["주차장주소"],
            "total_spaces": to_num(pd.Series([r["주차장공간"]]))[0],
            "disabled_spaces": to_num(pd.Series([r["주차장장애인공간"]]))[0],
            "disabled_estimated": False,              # 실제 면수가 있음
            "ev_spaces": r["주차장전기차공간"],
            "fee_type": "유료" if r["주차장요금제유형"] == "2" else "무료",
            "base_minutes": r["주차장기본시간"],
            "base_fee": r["주차장기본요금"],
            "extra_minutes": r["주차장추가시간"],
            "extra_fee": r["주차장추가요금"],
            "weekday_open": None, "weekday_close": None,
            "phone": r["주차장전화번호"],
            "manager": "전남광주통합특별시 북구",
            "lat": r["주차장위도"], "lon": r["주차장경도"],
            "data_date": "2026-07-21",
        })
    out = pd.DataFrame(rows)
    return out[to_num(out["total_spaces"]).fillna(0) > 0]   # 0면짜리 제외


def load_seogu_shared() -> pd.DataFrame:
    """서구 공유시설: 면수 정보가 없음 → 총면수/장애인면수 비움"""
    path = next(RAW.glob("*서구_공유시설*.csv"))
    d = read_csv(path)
    rows = [{
        "source": "서구공유시설",
        "source_id": r["연변"],
        "name": r["시설명"].strip(),
        "district": "서구",
        "category": "공유",
        "address_road": r["주소"],
        "disabled_estimated": True,
        "manager": "전남광주통합특별시 서구",
        "lat": r["위도"], "lon": r["경도"],
        "data_date": "2026-09-02",
    } for _, r in d.iterrows()]
    return pd.DataFrame(rows)


def build_parking() -> pd.DataFrame:
    df = pd.concat([load_standard_parking(), load_bukgu_shared(), load_seogu_shared()], ignore_index=True)
    df = df.reindex(columns=PARKING_COLUMNS)
    df = check_coords(df)
    df = apply_parking_fix(df)
    for c in ["total_spaces", "disabled_spaces", "ev_spaces", "base_minutes", "base_fee", "extra_minutes"]:
        df[c] = to_num(df[c]).astype("Int64")
    # '200+400' 같은 값이 있어 추가요금은 텍스트로 둔다
    # 동구 원본은 관리번호가 겹치는 서로 다른 주차장이 있어 이름까지 같이 본다
    df = df.drop_duplicates(subset=["source", "source_id", "name"])
    df = drop_same_lot(df)
    df.insert(0, "lot_id", range(1, len(df) + 1))
    return df


# ---------------------------------------------------------------- 축제
FESTIVAL_COLUMNS = [
    "name", "venue", "start_date", "end_date", "description", "organizer",
    "host", "phone", "homepage", "address_road", "address_jibun", "lat", "lon",
    "data_date", "provider",
]
KOR2ENG = {
    "축제명": "name", "개최장소": "venue", "축제시작일자": "start_date", "축제종료일자": "end_date",
    "축제내용": "description", "주관기관명": "organizer", "주최기관명": "host", "전화번호": "phone",
    "홈페이지주소": "homepage", "소재지도로명주소": "address_road", "소재지지번주소": "address_jibun",
    "위도": "lat", "경도": "lon", "데이터기준일자": "data_date", "제공기관명": "provider",
}


def norm_name(name: str) -> str:
    """'제23회 광주 추억의 충장축제' 와 '광주 추억의 충장축제' 를 같은 축제로 보기 위한 키"""
    s = re.sub(r"제\s*\d+\s*회|20\d\d년?|\(.*?\)|[\s_·.,]", "", str(name))
    return s.replace("광주", "")


def build_festival() -> pd.DataFrame:
    frames = []
    for path in sorted(RAW.glob("*문화축제.csv")):
        d = read_csv(path).rename(columns=KOR2ENG)
        d["provider"] = path.stem
        frames.append(d)
    xls = pd.read_excel(next(RAW.glob("전국문화축제표준데이터*.xls")), header=1, dtype=str)
    frames.append(xls.rename(columns=KOR2ENG))
    df = pd.concat(frames, ignore_index=True).reindex(columns=FESTIVAL_COLUMNS)

    df["district"] = [
        find_district(a, b, p) for a, b, p in zip(df["address_road"], df["address_jibun"], df["provider"])
    ]
    # 주소에 구가 없지만 제공기관이 '광주광역시' 인 축제는 좌표로 광주 여부만 확인
    gwangju_city = df["provider"].fillna("").str.fullmatch("광주광역시")
    df = df[df["district"].notna() | gwangju_city].copy()

    df["start_date"] = pd.to_datetime(df["start_date"], errors="coerce").dt.date
    df["end_date"] = pd.to_datetime(df["end_date"], errors="coerce").dt.date
    df = df[df["start_date"].notna()]
    bad = df["end_date"].isna() | (df["end_date"] < df["start_date"])
    df.loc[bad, "end_date"] = df.loc[bad, "start_date"]

    df = check_coords(df)
    # 같은 축제가 여러 파일에 있으면: 좌표·구 정보가 있는 행을 우선 남김
    df["_key"] = df["name"].map(norm_name) + "|" + df["start_date"].astype(str)
    df["_score"] = df["coord_ok"].astype(int) * 2 + df["district"].notna().astype(int)
    df = df.sort_values("_score", ascending=False).drop_duplicates("_key").drop(columns=["_key", "_score"])
    df["name"] = df["name"].str.replace("_", " ").str.strip()
    df = apply_festival_fix(df)
    df = df.sort_values(["start_date", "name"]).reset_index(drop=True)
    df.insert(0, "festival_id", range(1, len(df) + 1))
    cols = ["festival_id"] + FESTIVAL_COLUMNS[:-1] + ["district", "coord_ok"]
    return df[cols]


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    parking = build_parking()
    festival = build_festival()
    parking.to_csv(OUT / "parking_lot.csv", index=False)
    festival.to_csv(OUT / "festival.csv", index=False)

    print("주차장", len(parking), "곳")
    print(parking.groupby(["district", "source"]).size().to_string())
    print("  중복으로 뺀 주차장:", len(pd.read_csv(OUT / "dropped_duplicates.csv")), "곳 (data/clean/dropped_duplicates.csv)")
    print("  좌표 없음/오류:", (~parking["coord_ok"]).sum(), "곳")
    print("  장애인 면수 합계:", int(parking["disabled_spaces"].sum()), "(추정 포함)")
    print("축제", len(festival), "건 / 좌표 없음:", (~festival["coord_ok"]).sum(), "건")
    print(festival[["festival_id", "name", "start_date", "end_date", "district"]].to_string(index=False))


if __name__ == "__main__":
    main()
