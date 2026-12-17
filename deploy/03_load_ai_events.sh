#!/usr/bin/env bash
# =====================================================================
# AI 위반 결과(04B 노트북의 events_raw.csv 또는 events.csv)를 서버 DB 에 넣기
#
# 사용법:  bash /opt/parking-db/deploy/03_load_ai_events.sh /home/ubuntu/events_raw.csv
#   --reset   : 기존 AI 위반 기록을 지우고 다시 넣기 (매핑 표를 바꿨을 때)
#   --date D  : 영상 시각을 붙일 날짜 (기본 2026-12-24)
#
# 여러 번 실행해도 같은 기록은 한 번만 들어갑니다.
# 만든 SQL 은 data/ai/ai_events_load.sql 에 남아서, 02_load_db.sh 로 DB 를 다시 만들 때
# 자동으로 다시 넣어집니다 (다시 만들면 위반 테이블이 비워지기 때문).
# =====================================================================
set -euo pipefail
[ $# -ge 1 ] || { echo "사용법: bash deploy/03_load_ai_events.sh <events 파일 경로> [--reset] [--date 2026-12-24]"; exit 1; }
SRC="$(realpath "$1")"; shift
cd "$(dirname "$0")/.."            # 레포 최상위 폴더

[ -f "$SRC" ] || { echo "파일이 없어요: $SRC"; exit 1; }
mkdir -p data/ai
cp "$SRC" "data/ai/$(basename "$SRC")"          # 원본 보관 (커밋 안 됨)

echo "[1/2] SQL 만들기"
python3 scripts/load_ai_events.py "data/ai/$(basename "$SRC")" "$@"

echo "[2/2] DB 에 넣기"
DC="docker compose -f deploy/docker-compose.server.yml --env-file deploy/.env"
$DC exec -T db psql -U parking -d parking -f data/ai/ai_events_load.sql
