# 백엔드 팀원용: 가비아 서버 DB 접속과 배포

DB 는 가비아 서버에 올라가 있고, **백엔드(FastAPI)도 같은 서버에 올리기로** 했습니다.
DB 포트(5432)는 밖으로 열려 있지 않아서, 개발할 때는 SSH 터널로 접속하고 배포하면 서버 안에서 바로 접속합니다.

```
[내 PC: FastAPI 개발] --SSH 터널(22)--> [가비아 서버: PostgreSQL 127.0.0.1:5432]
[가비아 서버: FastAPI] ------------------> [가비아 서버: PostgreSQL 127.0.0.1:5432]
[브라우저] --80/443/8000--> [가비아 서버: FastAPI]
```

## 0. DB 담당에게 받을 것 (개인 메시지로)

| 항목 | 설명 |
|---|---|
| 서버 IP | 가비아 서버 공인 IP |
| SSH 키 (`.pem`) | 서버 접속 키. 레포·단톡방에 올리지 않기 (`.gitignore` 에 `*.pem` 들어 있음) |
| `APP_PASSWORD` | 백엔드용 DB 계정 `parking_app` 비밀번호 (서버의 `/opt/parking-db/deploy/.env`) |
| 보안그룹 등록 | 내 PC 공인 IP 를 SSH(22) 허용 목록에 추가 요청 (이미 0.0.0.0/0 이면 생략) |

> DB 관리자 계정(`parking`)은 받지 않습니다. 백엔드는 `parking_app` 만 씁니다.
> `parking_app` 은 조회, `api_*` 함수 실행, 점유·위반·알림 기록만 할 수 있고, 계정 테이블은 직접 못 봅니다 (로그인은 `api_login` 함수로).

## 1. 개발할 때: 내 PC 에서 서버 DB 쓰기 (SSH 터널)

PowerShell 창 하나를 열고 아래를 실행한 채로 **켜 두세요** (아무것도 안 나오고 멈춰 있는 게 정상).

```powershell
ssh -N -L 15432:127.0.0.1:5432 -i "$HOME\.ssh\키이름.pem" ubuntu@서버IP
```

이제 내 PC 의 `localhost:15432` 가 서버 DB 입니다. FastAPI 프로젝트의 `.env` (커밋 금지):

```
DATABASE_URL=postgresql://parking_app:앱비밀번호@localhost:15432/parking
```

> 서버 DB 를 같이 쓰는 것이라, 테스트로 넣은 위반·알림은 다른 팀원 화면에도 보입니다.
> 마음껏 넣었다 지웠다 하고 싶으면 [README](../README.md) 의 "처음 실행하기"로 내 PC 에 로컬 DB 를 띄우고 `localhost:5432` 로 개발하세요 (같은 SQL 이라 결과 모양이 같습니다).

## 2. FastAPI 에서 DB 함수 부르기

```bash
pip install "psycopg[binary,pool]"
```

```python
# db.py
import os
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool

pool = ConnectionPool(os.environ["DATABASE_URL"], min_size=1, max_size=5,
                      kwargs={"row_factory": dict_row})

def rows(sql: str, params: tuple = ()):
    with pool.connection() as conn:
        return conn.execute(sql, params).fetchall()

def one(sql: str, params: tuple = ()):
    with pool.connection() as conn:
        return conn.execute(sql, params).fetchone()
```

```python
# main.py (예시 3개)
from fastapi import FastAPI, HTTPException, Request
from db import rows, one

app = FastAPI(title="BigBrain Parking API")

@app.get("/api/festivals")
def festival_list(today: str | None = None):
    if today:
        return rows("SELECT * FROM api_festival_list(%s)", (today,))
    return rows("SELECT * FROM api_festival_list()")

@app.get("/api/festivals/{festival_id}/map")
def festival_map(festival_id: int, at: str | None = None, radius: int = 1000):
    r = one("SELECT api_festival_map(%s, COALESCE(%s::timestamptz, now()), %s) AS geo", (festival_id, at, radius))
    return r["geo"]                       # GeoJSON 그대로

@app.post("/api/auth/login")
def login(body: dict, request: Request):
    r = one("SELECT * FROM api_login(%s, %s, %s)",
            (body["login_id"], body["password"], request.client.host))
    if r["result"] != "ok":
        raise HTTPException(401, "아이디 또는 비밀번호가 틀립니다")
    return r                              # 여기서 세션/JWT 발급
```

- 값은 꼭 `%s` 파라미터로 넘기기 (문자열 이어 붙이기 금지)
- 함수 목록·파라미터·응답 예시: [API.md](API.md) (①~⑯)
- 시연용 시각: 양림 크리스마스 `2026-12-24 18:00+09`, 충장축제 `2026-10-10 18:00+09` (API.md "지금 시각과 더미 기간")

## 3. 배포: 같은 가비아 서버에 올리기

서버에 접속해서 (`ssh -i 키.pem ubuntu@서버IP` → `sudo -i`) 한 번만:

```bash
git clone https://github.com/bigbrainparking/Backend.git /opt/parking-backend
cd /opt/parking-backend
grep APP_PASSWORD /opt/parking-db/deploy/.env     # 비밀번호 확인
nano .env                                          # 아래 한 줄 적기 (localhost:5432, 터널 아님)
#   DATABASE_URL=postgresql://parking_app:앱비밀번호@127.0.0.1:5432/parking
chmod 600 .env
```

Docker 로 실행 (서버에 이미 Docker 있음, 파이썬 설치 불필요):

```bash
docker run -d --name parking-backend --restart unless-stopped --network host \
  --env-file .env -v "$PWD":/app -w /app python:3.12-slim \
  sh -c "pip install -q -r requirements.txt 'psycopg[binary,pool]' && uvicorn main:app --host 0.0.0.0 --port 8000"
```

- `--network host` 라서 컨테이너 안에서도 `127.0.0.1:5432` 로 DB 에 붙습니다.
- 코드 바꾼 뒤 반영: `cd /opt/parking-backend && git pull && docker restart parking-backend`
- 로그 보기: `docker logs --tail 50 -f parking-backend`

### 밖에서 접속되게 하기

1. 가비아 콘솔 → 보안그룹 → 인바운드에 **TCP 8000** 추가 (시연 땐 0.0.0.0/0, 개발 중엔 팀원 IP 만)
2. 서버 방화벽도 열기: `ufw allow 8000/tcp`
3. 브라우저에서 `http://서버IP:8000/docs` 가 열리면 성공 (FastAPI 자동 문서)

> 프론트도 같은 서버에 올리게 되면 nginx 로 80/443 하나만 열고 `/api` 는 8000 으로 넘기는 구성을 추천합니다. 그때 같이 정리하면 됩니다.

### 메모리

서버는 2GB(+스왑 2GB)입니다. DB + FastAPI 는 충분하지만, 느려지면 `free -h` 로 확인하고 가비아 콘솔에서 사양을 4GB 로 올리면 됩니다.
