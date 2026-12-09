"""
좌표(위경도)가 없는 주차장을 주소로 검색해서 좌표를 채우는 스크립트 (카카오 로컬 API)

준비 (처음 한 번, 무료):
  1. https://developers.kakao.com 로그인 → 내 애플리케이션 → 애플리케이션 추가
  2. 앱 설정 > 앱 키 에서 'REST API 키' 복사
  3. 제품 설정 > 카카오맵 에서 사용 설정 ON

실행:
  Windows PowerShell :  $env:KAKAO_REST_API_KEY="복사한키";  python scripts/geocode_missing.py
  macOS / Linux      :  KAKAO_REST_API_KEY=복사한키 python scripts/geocode_missing.py

결과:
  data/manual/parking_coord_fix.csv 에 좌표가 저장됨 (이미 찾은 건 다시 찾지 않음)
  그다음 python scripts/clean_public_data.py 를 다시 실행하면 parking_lot.csv 에 반영됨
  찾지 못한 주차장은 화면에 목록으로 나오니 지도에서 직접 찾아 CSV 에 적어 넣으면 됨
"""
from __future__ import annotations

import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parent.parent
CLEAN = ROOT / "data" / "clean" / "parking_lot.csv"
FIX = ROOT / "data" / "manual" / "parking_coord_fix.csv"
API = "https://dapi.kakao.com/v2/local/search/{kind}.json?"


def kakao(kind: str, query: str, key: str) -> tuple[float, float] | None:
    url = API.format(kind=kind) + urllib.parse.urlencode({"query": query, "size": 1})
    req = urllib.request.Request(url, headers={"Authorization": f"KakaoAK {key}"})
    with urllib.request.urlopen(req, timeout=10) as r:
        docs = json.load(r)["documents"]
    if not docs:
        return None
    return float(docs[0]["y"]), float(docs[0]["x"])      # y = 위도, x = 경도


def tidy(addr) -> str | None:
    """'계림동 289-2 외 1필지', '지산동 315-9 부근' 같은 표현을 검색 가능한 주소로 정리"""
    if not isinstance(addr, str) or not addr.strip():
        return None
    a = addr.replace("전남광주통합특별시", "광주광역시")
    a = re.split(r"\s*(외\s*\d*\s*(?:필지)?|일대|부근|주변|,)", a)[0]
    a = re.sub(r"(\d)가\s*", r"\1가 ", a)                 # '충장로5가100' → '충장로5가 100'
    a = re.sub(r"(동|가)(\d)", r"\1 \2", a)                # '계림동280' → '계림동 280'
    return a.strip()


def main():
    key = os.environ.get("KAKAO_REST_API_KEY")
    if not key:
        sys.exit("KAKAO_REST_API_KEY 환경변수가 없습니다. 파일 맨 위 설명을 보세요.")

    lots = pd.read_csv(CLEAN, dtype=str)
    todo = lots[lots["coord_ok"] != "True"].fillna("")
    done = pd.read_csv(FIX, dtype=str) if FIX.exists() else pd.DataFrame(
        columns=["source", "source_id", "name", "lat", "lon", "method"])
    done_keys = set(zip(done["source"], done["source_id"], done["name"]))

    new_rows, failed = [], []
    for _, r in todo.iterrows():
        k = (r["source"], r["source_id"], r["name"])
        if k in done_keys:
            continue
        found, method = None, None
        for addr in (tidy(r["address_road"]), tidy(r["address_jibun"])):
            if addr and (found := kakao("address", addr, key)):
                method = f"kakao 주소: {addr}"
                break
        if not found:                                          # 주소로 안 되면 '구 + 주차장 이름' 으로 장소 검색
            q = f"광주 {r['district']} {r['name']}"
            if (found := kakao("keyword", q, key)):
                method = f"kakao 장소검색(확인 필요): {q}"
        if found:
            new_rows.append({"source": r["source"], "source_id": r["source_id"], "name": r["name"],
                             "lat": round(found[0], 7), "lon": round(found[1], 7), "method": method})
        else:
            failed.append(f"{r['name']} | {r['address_road'] or ''} {r['address_jibun'] or ''}")
        time.sleep(0.1)

    out = pd.concat([done, pd.DataFrame(new_rows)], ignore_index=True)
    FIX.parent.mkdir(parents=True, exist_ok=True)
    out.to_csv(FIX, index=False)
    print(f"새로 찾음 {len(new_rows)}곳, 못 찾음 {len(failed)}곳 → {FIX}")
    for f in failed:
        print("  못 찾음:", f)
    print("다음: python scripts/clean_public_data.py 를 다시 실행하세요.")


if __name__ == "__main__":
    main()
