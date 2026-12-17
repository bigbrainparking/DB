#!/usr/bin/env bash
# =====================================================================
# 가비아 서버 첫 준비 (Ubuntu 22.04 / 24.04, root 로 한 번만 실행)
#   - 시간대 Asia/Seoul
#   - 메모리 4GB 미만이면 스왑 2GB
#   - Docker 설치
#   - 서버 방화벽(ufw): SSH(22) 만 허용
#   - db 레포를 /opt/parking-db 로 내려받기
#
# 사용법 (서버에 SSH 로 접속한 뒤):
#   curl -fsSL https://raw.githubusercontent.com/bigbrainparking/db/main/deploy/01_server_setup.sh -o setup.sh
#   bash setup.sh
# =====================================================================
set -euo pipefail

REPO_URL="https://github.com/bigbrainparking/db.git"
REPO_DIR="/opt/parking-db"

if [ "$(id -u)" -ne 0 ]; then
  echo "root 로 실행해 주세요 (앞에 sudo 를 붙이거나 root 로 접속)"; exit 1
fi
if ! grep -qi ubuntu /etc/os-release; then
  echo "⚠️ Ubuntu 가 아닙니다. 이 스크립트는 Ubuntu 기준이라 docs/GABIA.md 의 '다른 OS' 부분을 봐 주세요."; exit 1
fi

echo "[1/5] 시간대를 Asia/Seoul 로"
timedatectl set-timezone Asia/Seoul || true

echo "[2/5] 패키지 업데이트 + git, curl, ufw 설치"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y git curl ufw ca-certificates

echo "[2.5/5] 메모리가 4GB 보다 작으면 스왑 2GB 만들기 (더미 생성 때 메모리 부족 방지)"
mem_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
if [ "$mem_mb" -lt 3800 ] && ! swapon --show | grep -q /swapfile; then
  fallocate -l 2G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=2048
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  echo "  스왑 2GB 추가 (메모리 ${mem_mb}MB)"
else
  echo "  필요 없음 (메모리 ${mem_mb}MB)"
fi

echo "[3/5] Docker 설치"
if ! command -v docker >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com | sh
fi
systemctl enable --now docker
docker --version
docker compose version

echo "[4/5] 서버 방화벽: SSH 만 허용"
ufw allow OpenSSH
ufw --force enable
ufw status
# 참고: Docker 로 연 포트는 ufw 를 거치지 않습니다.
# 그래서 DB 포트(5432)는 docker-compose.server.yml 에서 127.0.0.1 로만 열고,
# 외부에 열어야 할 때는 가비아 콘솔 방화벽에서 IP 를 제한합니다 (docs/GABIA.md 5단계).

echo "[5/5] 레포 내려받기 → $REPO_DIR"
if [ -d "$REPO_DIR/.git" ]; then
  git -C "$REPO_DIR" pull --ff-only
else
  git clone "$REPO_URL" "$REPO_DIR"
fi
if [ ! -f "$REPO_DIR/deploy/.env" ]; then
  cp "$REPO_DIR/deploy/.env.example" "$REPO_DIR/deploy/.env"
  chmod 600 "$REPO_DIR/deploy/.env"
fi

cat <<MSG

✅ 서버 준비 끝!
다음 단계:
  1) 비밀번호 정하기:   nano $REPO_DIR/deploy/.env
     (POSTGRES_PASSWORD, APP_PASSWORD 두 줄을 바꾸고 Ctrl+O, Enter, Ctrl+X)
  2) DB 만들고 데이터 넣기:  bash $REPO_DIR/deploy/02_load_db.sh
MSG
