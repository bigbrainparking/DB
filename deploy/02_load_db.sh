#!/usr/bin/env bash
# =====================================================================
# 가비아 서버에서 DB 켜기 + 데이터 전부 넣기 (여러 번 실행해도 됨)
#   1) 더미데이터 만들기 (서버에 파이썬을 안 깔아도 되게 Docker 안에서 실행)
#   2) DB 켜기
#   3) sql/load_all.sql 실행 (로컬에서 쓰던 것과 똑같은 SQL)
#   4) 백엔드용 계정 parking_app 만들고 권한 주기
#
# 사용법:  bash /opt/parking-db/deploy/02_load_db.sh
#   --skip-dummy : 더미를 다시 만들지 않음 (data/dummy 가 이미 있을 때 빠르게)
#
# ⚠️ load_all.sql 은 테이블을 지우고 처음부터 다시 만듭니다.
#    백엔드가 실제로 쌓은 점유·위반 기록이 있다면 먼저 deploy/backup.sh 로 백업하세요.
# =====================================================================
set -euo pipefail
cd "$(dirname "$0")/.."            # 레포 최상위 폴더로 이동

SKIP_DUMMY=0
[ "${1:-}" = "--skip-dummy" ] && SKIP_DUMMY=1

if [ ! -f deploy/.env ]; then
  echo "deploy/.env 가 없습니다:  cp deploy/.env.example deploy/.env  후 비밀번호를 바꿔 주세요"; exit 1
fi
if grep -q "여기에_긴_비밀번호" deploy/.env; then
  echo "deploy/.env 의 비밀번호가 예시 그대로입니다. nano deploy/.env 로 바꿔 주세요"; exit 1
fi
set -a; . deploy/.env; set +a

DC="docker compose -f deploy/docker-compose.server.yml --env-file deploy/.env"

echo "[0/4] 최신 코드 받기"
git pull --ff-only || echo "  (git pull 실패: 그냥 지금 코드로 진행)"

if [ "$SKIP_DUMMY" -eq 0 ] || [ ! -f data/dummy/occupancy_log.csv ]; then
  echo "[1/4] 더미데이터 만들기 (1~3분)"
  docker run --rm -v "$PWD":/w -w /w python:3.12-slim \
    sh -c "pip install -q --root-user-action=ignore -r requirements.txt && python scripts/generate_dummy.py"
else
  echo "[1/4] 더미데이터 건너뜀 (--skip-dummy)"
fi

echo "[2/4] DB 켜기"
$DC up -d --wait

echo "[3/4] 테이블 만들고 데이터 넣기 (1~2분)"
$DC exec -T db psql -U parking -d parking -f sql/load_all.sql

if [ -f data/ai/ai_events_load.sql ]; then
  echo "[3+/4] AI 위반 기록 다시 넣기 (data/ai/ai_events_load.sql, 03_load_ai_events.sh 로 넣었던 것)"
  $DC exec -T db psql -U parking -d parking -f data/ai/ai_events_load.sql
fi

echo "[4/4] 백엔드용 계정 parking_app"
$DC exec -T -e APP_PASSWORD="$APP_PASSWORD" db psql -U parking -d parking -f deploy/create_app_user.sql
$DC exec -T db psql -U parking -d parking -f deploy/grant_app_user.sql

echo
echo "✅ 완료! 확인:"
$DC exec -T db psql -U parking -d parking -c \
  "SELECT (SELECT count(*) FROM festival) AS 축제, (SELECT count(*) FROM parking_lot) AS 주차장, (SELECT count(*) FROM occupancy_log) AS 점유기록, (SELECT count(*) FROM violation) AS 위반"
