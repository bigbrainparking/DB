# 가비아 클라우드 서버로 DB 옮기기

로컬 Docker 에서 돌리던 DB 를 가비아 서버로 옮기는 방법입니다. **처음 하는 사람 기준**으로 순서대로 따라 하면 됩니다.

> 핵심: 로컬에서 쓰던 **SQL·스크립트를 그대로** 서버에서 한 번 더 실행합니다.
> 데이터는 레포의 CSV + 더미 생성 스크립트로 똑같이 다시 만들어지기 때문에, 로컬 DB 를 복사해 갈 필요가 없습니다.
> (로컬에서 손으로 고친 데이터가 있다면 [부록 A](#부록-a-로컬-db-를-그대로-복사해-가기) 방법을 쓰세요.)

## 전체 흐름

```
① 가비아에서 서버 만들기 (Ubuntu)
② 내 PC → 서버 SSH 접속, root 비밀번호 바꾸기
③ deploy/01_server_setup.sh  : Docker 설치, 방화벽, 레포 내려받기
④ deploy/.env 에 비밀번호 적기 → deploy/02_load_db.sh : DB 켜고 데이터 전부 넣기
⑤ 백엔드 접속 설정 (같은 서버 / 다른 서버)
⑥ 백업 자동화
```

걸리는 시간: 서버 만드는 것 빼고 약 15~20분.

---

## ① 가비아에서 서버 만들기

가비아 클라우드 콘솔(Gabia Cloud console) → **컴퓨팅 > 서버 → 서버 생성**. 화면 이름은 바뀔 수 있으니 비슷한 메뉴를 찾으면 됩니다.
VPC·서브넷·보안그룹·SSH 키 페어는 서버를 만들 때 같이 고르는 것들이라, 이미 만들어 둔 게 있으면 그걸 고르면 됩니다.

| 항목 | 고를 것 | 이유 |
|---|---|---|
| OS 이미지 | **Ubuntu 22.04 또는 24.04** | 스크립트가 Ubuntu 기준 (기본값이 CentOS 라 꼭 바꾸기) |
| 사양 | DB 만: **Micro 1vCore / 2GB** (1GB 는 안 됨) · 백엔드도 같이: **Standard 4GB** | DB 크기 약 300MB. 4GB 미만이면 준비 스크립트가 스왑 2GB 를 자동으로 만듦 |
| 루트 스토리지 | 30GB 이상 (기본 50GB 그대로 OK) | Docker 이미지 + DB + 백업 |
| VPC / 서브넷 | 만들어 둔 VPC 의 **퍼블릭 서브넷** | 프라이빗 서브넷이면 밖에서 접속이 안 됨 |
| 공인 IP | **자동 연결** | 내 PC·백엔드에서 접속해야 함 |
| 인증 방식 | **SSH 키 페어**(.pem 파일을 가진 사람만 접속) 또는 비밀번호 | 키 페어를 고르면 그 키를 만들 때 받은 .pem 파일이 꼭 있어야 함 |
| 보안그룹(방화벽) | 아래 규칙 | |

**보안그룹 규칙** (규칙마다 '추가' 버튼을 눌러야 저장됩니다)

| 방향 | 프로토콜·포트 | 대상 | 비고 |
|---|---|---|---|
| 인바운드 | TCP 22 (SSH) | **내 PC 공인 IP** (네이버에 "내 아이피" 검색) | 집·학교 등 여러 곳이면 각각 추가 |
| 아웃바운드 | 전체 | 전체, **해외 허용** | ⚠️ 해외가 막혀 있으면 Docker·GitHub 다운로드가 실패함 |

DB 포트 5432 는 여기서 열지 않습니다 (필요하면 5단계에서).
백엔드도 같은 서버에서 돌릴 거라면 메모리 **4GB 이상**으로 잡으세요.

서버가 만들어지면 **공인 IP, 접속 계정(root 또는 ubuntu), 초기 비밀번호**가 메일이나 콘솔로 옵니다. 이건 레포·카톡·노션에 올리지 말고 따로 보관하세요.

## ② 서버 접속하기 (Windows)

VS Code 터미널(`Ctrl + \``) 이나 PowerShell 에서:

```powershell
# SSH 키 페어로 만든 경우 (.pem 파일 위치를 넣기)
ssh -i "C:\Users\내이름\Downloads\키이름.pem" root@서버공인IP

# 비밀번호로 만든 경우
ssh root@서버공인IP
```

- 계정이 `ubuntu` 로 안내됐으면 `root` 대신 `ubuntu` 를 쓰고, 이후 명령 앞에 `sudo` 를 붙이세요 (예: `sudo bash setup.sh`).
- 처음엔 `Are you sure you want to continue connecting?` → `yes` 입력
- 비밀번호는 입력해도 화면에 안 보이는 게 정상
- `.pem` 파일 권한 오류(`UNPROTECTED PRIVATE KEY FILE`)가 나면 PowerShell 에서:
  `icacls "키이름.pem" /inheritance:r /grant:r "$($env:USERNAME):(R)"`
- `.pem` 파일은 팀 공용 비밀이니 레포·단톡방에 올리지 마세요. 잃어버리면 콘솔에서 키 페어를 새로 만들어야 합니다.

비밀번호 방식이면 접속 후 **초기 비밀번호부터 바꿉니다**: `passwd`

> 💡 VS Code 에서 서버 파일을 바로 열고 싶으면 확장 **Remote - SSH** 를 설치하고 `F1` → `Remote-SSH: Connect to Host` → `root@서버공인IP`.

## ③ 서버 준비 (Docker 설치, 방화벽, 레포 받기)

서버에 접속한 상태에서 아래 두 줄을 그대로 붙여 넣으세요.

```bash
curl -fsSL https://raw.githubusercontent.com/bigbrainparking/db/main/deploy/01_server_setup.sh -o setup.sh
bash setup.sh
```

이 스크립트가 하는 일:
1. 시간대를 한국(Asia/Seoul)으로, 메모리 4GB 미만이면 스왑 2GB 추가
2. Docker 설치
3. 서버 방화벽(ufw)에서 SSH 만 허용
4. 레포를 `/opt/parking-db` 로 내려받고 `deploy/.env` 를 만들어 둠

마지막에 `✅ 서버 준비 끝!` 이 나오면 성공입니다.

## ④ 비밀번호 정하고 DB 만들기

### 4-1. 비밀번호 적기

```bash
cd /opt/parking-db
nano deploy/.env
```

`POSTGRES_PASSWORD`, `APP_PASSWORD` 두 줄의 값을 바꿉니다. 저장: `Ctrl+O` → `Enter` → `Ctrl+X`.

| 계정 | 누가 쓰나 | 할 수 있는 것 |
|---|---|---|
| `parking` (POSTGRES_PASSWORD) | DB 담당만 | 전부 (테이블 만들기·지우기, 데이터 다시 넣기) |
| `parking_app` (APP_PASSWORD) | 백엔드 | 조회, `api_*` 함수 실행, 점유·위반 기록 추가·수정 |

- 비밀번호는 16자 이상, 영문·숫자 섞어서. `openssl rand -base64 18` 을 치면 랜덤으로 만들어 줍니다.
- `deploy/.env` 는 `.gitignore` 에 들어 있어서 커밋되지 않습니다. 팀원에게 줄 때는 **개인 메시지로 따로** 주세요.

### 4-2. DB 켜고 데이터 넣기

```bash
bash deploy/02_load_db.sh
```

약 3~5분 걸립니다. 하는 일:
1. 더미데이터 생성 (서버에 파이썬 설치 없이 Docker 안에서 실행)
2. PostgreSQL + PostGIS 켜기 (서버 재부팅 시 자동으로 다시 켜짐)
3. `sql/load_all.sql` 실행 — 로컬과 **완전히 같은 SQL**
4. 백엔드용 계정 `parking_app` 만들고 권한 주기

마지막에 이렇게 나오면 성공입니다 (2026-12-17 main 기준 값):

```
 축제 | 주차장 | 점유기록 | 위반
------+--------+----------+------
   23 |   1762 |  2324376 | 9029
```

### 첫 관리자 계정 만들기 (한 번만)

대시보드 로그인용 관리자 계정입니다. 비밀번호는 8자 이상, 첫 로그인 때 바꾸라고 안내됩니다.

```bash
docker exec -it parking-db psql -U parking -d parking -c "SELECT api_user_create('admin', '임시비밀번호123', '관리자', 'admin')"
```

계정·기관·로그인 기록은 `02_load_db.sh` 를 다시 돌려도 **지워지지 않습니다** (더미 데이터만 새로 들어감).

### 나중에 SQL 이 바뀌었을 때 (PR 머지 후)

```bash
cd /opt/parking-db
bash deploy/02_load_db.sh               # 최신 코드 받고 처음부터 다시 적재
bash deploy/02_load_db.sh --skip-dummy  # 더미 생성 스크립트가 안 바뀌었으면 이게 더 빠름
```

> ⚠️ 다시 적재하면 테이블을 지우고 새로 만듭니다. 시연 전에 백엔드·AI 가 실제로 쌓은 기록이 생기면, 먼저 `bash deploy/backup.sh` 로 백업하세요.

## ⑤ 백엔드 접속 설정

> 백엔드를 같은 서버에 올리기로 했습니다(2026-12-17). 백엔드 팀원용 단계별 안내는 **[BACKEND.md](BACKEND.md)** 를 보세요.

백엔드(FastAPI)가 **어디서 도는지**에 따라 둘 중 하나입니다.

### 경우 1: 백엔드도 같은 가비아 서버에서 (추천)

DB 포트를 밖으로 열 필요가 없어서 가장 안전합니다. 설정 그대로 두면 됩니다 (`DB_BIND=127.0.0.1`).

```
DATABASE_URL=postgresql://parking_app:앱비밀번호@127.0.0.1:5432/parking
```

> 백엔드를 Docker 로 띄운다면 `127.0.0.1` 대신 `--network host` 를 쓰거나, 같은 compose 네트워크에서 호스트 이름 `parking-db` 를 쓰면 됩니다.

### 경우 2: 백엔드가 다른 서버·PC 에서

1. `deploy/.env` 에서 `DB_BIND=0.0.0.0` 으로 바꾸고 `bash deploy/02_load_db.sh --skip-dummy`
2. **가비아 보안그룹**에 인바운드 규칙 추가: TCP **5432**, 출발지 = **백엔드 서버 공인 IP 1개만** (`0.0.0.0/0` 금지)
3. 백엔드 설정:
   ```
   DATABASE_URL=postgresql://parking_app:앱비밀번호@가비아서버IP:5432/parking
   ```

> ⚠️ Docker 가 연 포트는 서버 안의 ufw 방화벽을 거치지 않습니다. 그래서 5432 를 외부에 열 때는 **반드시 가비아 콘솔 방화벽**에서 IP 를 막아야 합니다. 전 세계 봇이 5432 포트를 계속 두드립니다.

### FastAPI 연결 예시 (백엔드팀 참고)

```python
# pip install "psycopg[binary]"
import os, psycopg
from psycopg.rows import dict_row

DATABASE_URL = os.environ["DATABASE_URL"]   # 비밀번호는 코드에 쓰지 말고 환경변수로

def query(sql: str, params: tuple = ()):
    with psycopg.connect(DATABASE_URL, row_factory=dict_row) as conn:
        return conn.execute(sql, params).fetchall()

# 예: query("SELECT * FROM api_festival_kpi(%s, %s, %s)", (11, "2026-10-10 18:00+09", 1000))
```

함수 목록과 파라미터는 [docs/API.md](API.md) 를 보세요.

### 내 PC(DBeaver)에서 서버 DB 보기 — SSH 터널

5432 를 열지 않고도 볼 수 있습니다.

- DBeaver → 새 연결 → PostgreSQL
  - Main: 호스트 `localhost`, 포트 `5432`, DB `parking`, 사용자 `parking`, 비밀번호 = POSTGRES_PASSWORD
  - **SSH 탭**: Use SSH Tunnel 체크, 호스트 = 가비아 서버 IP, 포트 22, 사용자 root(또는 ubuntu), 인증은 서버 비밀번호 또는 Private Key 에 .pem 파일
- 터미널로 하려면: `ssh -L 15432:127.0.0.1:5432 root@서버IP` 를 켜 둔 채 DBeaver 에서 `localhost:15432` 로 접속

## ⑥ 백업

```bash
bash /opt/parking-db/deploy/backup.sh     # 지금 바로 백업 → /opt/parking-db/backups/
```

매일 새벽 4시 자동 백업 (한 번만 실행):

```bash
(crontab -l 2>/dev/null; echo "0 4 * * * bash /opt/parking-db/deploy/backup.sh >> /var/log/parking-backup.log 2>&1") | crontab -
```

최근 7개만 남기고 오래된 건 지웁니다. 되살리는 방법은 `deploy/backup.sh` 맨 위 주석에 있습니다.

## 보안 체크리스트

- [ ] (비밀번호 방식이면) 가비아 초기 비밀번호를 `passwd` 로 바꿨다 / (키 페어면) .pem 을 안전하게 보관했다
- [ ] `deploy/.env` 의 두 비밀번호를 예시에서 바꿨다 (스크립트가 예시 그대로면 멈춤)
- [ ] 서버 IP·비밀번호를 레포, 노션, 단톡방에 올리지 않았다
- [ ] 5432 포트는 닫혀 있거나, 가비아 방화벽에서 백엔드 IP 하나에만 열려 있다
- [ ] 백엔드는 `parking` 이 아니라 `parking_app` 계정을 쓴다
- [ ] (권장) 자동 백업을 등록했다

## 자주 막히는 곳

| 증상 | 해결 |
|---|---|
| `ssh: connect ... timed out` | 보안그룹 인바운드 22 에 지금 내 IP 가 들어 있는지, 서버가 퍼블릭 서브넷·공인 IP 인지, '운영중'인지 확인 |
| setup.sh 에서 `Could not resolve` / 다운로드 멈춤 | 보안그룹 아웃바운드에서 **해외 허용**이 꺼져 있음 (Docker·GitHub 가 해외) |
| `Permission denied (publickey,password)` | 비밀번호 확인. 가비아 메일의 초기 비밀번호를 다시 확인 |
| `POSTGRES_PASSWORD 를 적어 주세요` | `deploy/.env` 가 없거나 값이 비었음 → 4-1 다시 |
| `Killed` (더미 만들 때) | 메모리 부족. 서버 사양을 4GB 로 올리거나 스왑 추가: `fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile` |
| 백엔드에서 `connection refused` | 경우 2인데 `DB_BIND` 가 아직 127.0.0.1 이거나, 가비아 방화벽에 5432 규칙이 없음 |
| 백엔드에서 `permission denied for table ...` | `parking_app` 은 축제·주차장 원본을 못 고치게 막혀 있음(정상). 필요한 권한이면 `deploy/grant_app_user.sql` 에 추가 |
| DB 상태 보기 | `docker ps` (parking-db 가 `healthy` 면 정상), 로그: `docker logs --tail 50 parking-db` |

### 다른 OS (Rocky·CentOS 등)를 골랐다면

`01_server_setup.sh` 는 Ubuntu 전용입니다. Docker 만 설치하면(`curl -fsSL https://get.docker.com | sh` → `systemctl enable --now docker`) 그 다음 단계는 같습니다. 레포는 `git clone https://github.com/bigbrainparking/db.git /opt/parking-db` 로 받고 `cp deploy/.env.example deploy/.env` 부터 이어서 하세요. 방화벽은 `firewalld` 를 씁니다.

---

## 부록 A: 로컬 DB 를 그대로 복사해 가기

로컬 DB 에서 직접 고친 데이터가 있어서 **스크립트로 다시 만들면 안 될 때만** 씁니다. 보통은 필요 없습니다.

1. 내 PC (레포 폴더, VS Code 터미널):
   ```powershell
   docker compose exec db pg_dump -U parking -d parking -Fc -f /work/parking_local.dump
   scp parking_local.dump root@서버IP:/opt/parking-db/
   ```
2. 서버:
   ```bash
   cd /opt/parking-db
   docker compose -f deploy/docker-compose.server.yml --env-file deploy/.env up -d --wait
   docker exec -i parking-db pg_restore -U parking -d parking --clean --if-exists --no-owner < parking_local.dump
   set -a; . deploy/.env; set +a
   docker exec -i -e APP_PASSWORD="$APP_PASSWORD" parking-db psql -U parking -d parking -f /work/deploy/create_app_user.sql
   docker exec -i parking-db psql -U parking -d parking -f /work/deploy/grant_app_user.sql
   rm parking_local.dump
   ```
   (PC 쪽 `parking_local.dump` 도 지우세요. `.dump` 는 커밋하지 않습니다.)
