#!/usr/bin/env bash
# DB 전체 백업 → /opt/parking-db/backups/parking_날짜.dump (최근 7개만 남김)
# 수동:  bash /opt/parking-db/deploy/backup.sh
# 매일 새벽 4시 자동 (한 번만 등록):
#   (crontab -l 2>/dev/null; echo "0 4 * * * bash /opt/parking-db/deploy/backup.sh >> /var/log/parking-backup.log 2>&1") | crontab -
# 되살리기:
#   docker exec -i parking-db pg_restore -U parking -d parking --clean --if-exists < backups/parking_날짜.dump
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p backups
f="backups/parking_$(date +%Y%m%d_%H%M).dump"
docker exec parking-db pg_dump -U parking -d parking -Fc > "$f"
ls -1t backups/parking_*.dump | tail -n +8 | xargs -r rm --
echo "백업 완료: $f ($(du -h "$f" | cut -f1))"
