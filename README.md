# 빅브레인 주차 DB

광주 축제 **전·중·후** 교통·주차 분석과 장애인 전용 주차구역 관리 대시보드를 위한 데이터베이스입니다.

- DB: **PostgreSQL 16 + PostGIS** (지도 반경 검색용 확장)
- 개발: 내 컴퓨터의 Docker 에서 실행 (아래 "처음 실행하기")
- 운영·시연: 가비아 클라우드 서버에 **같은 SQL 그대로** 실행 → [docs/GABIA.md](docs/GABIA.md)

## 폴더 구조

```
data/raw/        공공데이터 원본 (받은 그대로)
data/clean/      정제된 CSV (스크립트가 만듦, 커밋함)
data/dummy/      더미 점유·위반 데이터 (스크립트가 만듦, 용량이 커서 커밋 안 함)
data/manual/     원본 좌표가 틀리거나 없어서 고친 좌표 (축제, 주차장)
scripts/
  clean_public_data.py   원본 + data/manual → data/clean 정제
  geocode_missing.py     좌표 없는 주차장을 주소로 검색 (카카오 API 키 필요)
  generate_dummy.py      data/clean → data/dummy 더미 생성
sql/
  01_schema.sql          테이블 만들기
  02_load_public.sql     공공데이터 넣기
  03_derive.sql          좌표, 장애인면, 축제 주변 주차장 계산
  04_load_dummy.sql      더미 넣기
  05_views.sql           대시보드용 뷰·함수
  06_api.sql             백엔드 API 용 함수 (api_로 시작, 설명은 docs/API.md)
  07_auth_notice.sql     로그인(사용자·기관·로그인 기록), 알림, 일별 KPI. 계정은 다시 적재해도 유지
  08_integration.sql     백엔드·프론트 연결용 추가 (위반 처리 기록, 위반 상세, 주차장×시간 표, 데이터 범위)
  09_frontend.sql        프론트 화면용 추가 (상태값 확인중·정상이용, 처리 기록, 장비 더미, 관리 구역 500m, 체크리스트)
  load_all.sql           위 9개를 순서대로 실행
  sample_queries.sql     예시 쿼리
docs/ERD.md      테이블 관계도와 설명
docs/EXTENSION.md 지역 확장(행정구역 코드), 사람·부서 분리
docs/AUDIT.md    활동 기록 (누가 무엇을 봤는지), 백엔드 연결 방법
docs/API.md      백엔드팀용 API 명세 (화면별 엔드포인트, 파라미터, 응답 예시)
docs/GABIA.md    가비아 서버로 옮기는 단계별 안내
docs/BACKEND.md  백엔드 팀원용: 서버 DB 접속(SSH 터널), FastAPI 예시, 같은 서버에 배포
docs/AI_EVENTS.md AI 위반 결과(04B events)를 DB 에 넣기 (scripts/load_ai_events.py, deploy/03_load_ai_events.sh)
docs/INTEGRATION.md 팀 연결 체크리스트 (DB ↔ 백엔드·프론트·AI, 누가 무엇을, 함수 대응표)
docs/FRONTEND_MAPPING.md 프론트 화면(Frontend PR #1) ↔ DB 대응표, DB 에 추가할 것·팀이 정할 것
deploy/          가비아 서버용 compose·설치·적재·백업 스크립트 (비밀번호는 deploy/.env, 커밋 안 함)
docker-compose.yml  로컬용
```

## 처음 실행하기 (로컬)

필요한 것: [Docker Desktop](https://www.docker.com/products/docker-desktop/), Python 3.10 이상

VS Code 에서 이 폴더를 열고, 터미널(`Ctrl + \``)에서 차례로 입력하세요.

```bash
# 1) 파이썬 라이브러리 설치 (처음 한 번)
pip install -r requirements.txt

# 2) 더미데이터 만들기 (약 1분, data/dummy 에 약 125MB 생성)
python scripts/generate_dummy.py

# 3) DB 켜기 (처음엔 이미지를 받느라 1~2분)
docker compose up -d

# 4) 테이블 만들고 데이터 전부 넣기 (약 10초)
docker compose exec db psql -U parking -d parking -f sql/load_all.sql

# 5) 잘 들어갔는지 예시 쿼리 실행
docker compose exec db psql -U parking -d parking -f sql/sample_queries.sql
```

`완료!` 가 나오면 성공입니다. 4번은 몇 번을 다시 실행해도 처음부터 깨끗하게 다시 만들어집니다.

DBeaver 같은 프로그램으로 접속할 때: 호스트 `localhost`, 포트 `5432`, DB `parking`, 사용자 `parking`, 비밀번호 `parking1234`

공공데이터 원본을 새로 받았으면 `data/raw` 에 넣고 `python scripts/clean_public_data.py` → 2) → 4) 순서로 다시 실행하면 됩니다.

## 들어있는 데이터 (2026-12-09 기준)

| 구분 | 건수 | 비고 |
|---|---|---|
| 축제 | 23건 | 광주 5개 구만, 여러 파일의 중복 제거. 전부 좌표 있음 |
| 주차장 | 1,762곳 | 북구 1,270 / 동구 294 / 서구 111 / 광산구 61 / 남구 26 (중복 9곳 제외) |
| 장애인 전용면 | 1,601면 | 북구는 실제 면수, 나머지 구는 3% 추정 |
| 축제-주변 주차장 | 7,047쌍 | 축제장 반경 2km |
| 점유 기록 (더미) | 약 320만 행 | 장애인면·좌표 있는 633곳 × 2026-09-01~2027-01-31 × 매시간. 시연일(10/10, 12/24)의 축제 2km 안 주차장은 1분마다 |
| 위반 기록 (더미) | 약 9,000건 | |

### 정제할 때 적용한 규칙

- 파일마다 인코딩(utf-8 / cp949)과 컬럼 이름이 달라서 하나의 형식으로 통일했습니다.
- **중복 주차장 제거**: 관리번호만 다르고 이름·주소·면수가 완전히 같은 행은 같은 주차장으로 보고 1건만 남겼습니다 (동구 금남주차장 3건→1건 등 9곳). 뺀 목록은 `data/clean/dropped_duplicates.csv` 에 있습니다.
- **북구 코드값**: 공공데이터포털에 코드표가 없어 실제 값으로 판단했습니다. 주차장구분 1=공영, 2=공유(교회·아파트·학교 무료개방), 3=부설, 4=거주자우선. 근거는 `docs/북구_코드_분석.md`.
- **장애인면 수** (팀 합의 규칙): 원본에 면수가 있으면 그대로(북구), 보유여부가 `N` 이면 0, `Y` 이거나 **빈칸이면 보유로 보고 총면수의 3%** (올림, 최소 1면). 추정한 값은 `disabled_estimated = true` 로 표시됩니다.
- 위경도가 없거나 광주 범위 밖이면 비워 두고 `coord_ok = false` 로 표시했습니다. 이런 주차장은 지도·반경 검색에서 빠집니다.
- 북구 공유주차장 파일은 삭제 처리된 행과 면수 0인 행을 뺐습니다.
- 축제는 이름에서 "제N회", 연도, 띄어쓰기를 빼고 시작일이 같으면 같은 축제로 보고 하나만 남겼습니다.

### 더미데이터 패턴

실제 점유 데이터가 없어서 `scripts/generate_dummy.py` 가 규칙으로 만듭니다 (seed 고정, 누가 돌려도 같은 결과).

- 평소: 시간대별로 붐비는 정도가 다르고 주말 낮이 더 붐빔
- 축제 **중**: 축제장에 가까울수록 점유율과 장애인면 수요가 크게 오름 (오후~저녁 피크)
- 축제 **전**: 시작 1~3일 전 살짝 오름 / **후**: 끝난 뒤 1~2일 살짝 높음
- 2주보다 긴 축제(비엔날레, 양림 크리스마스)는 매일은 약하게만 붐비고, `data/manual/festival_peak_days.csv` 에 적은 날(크리스마스 이브·당일, 주말 등)만 크게 붐빔. 날짜를 바꾸려면 이 CSV 만 고치고 2), 4) 를 다시 실행
- 위반: 일반면이 꽉 찰수록 빈 장애인면에 대는 위반 차량이 늘어남
- 기록 간격: 실서비스 기준은 **주차장마다 1분에 1행**. 더미는 전부 1분으로 만들면 약 1.4억 행(5GB 이상)이라 평소엔 1시간에 1행으로 두고, 시연일(2026-10-10, 2026-12-24)의 축제 주변 주차장만 1분에 1행으로 만듭니다. 매 정시 값은 1시간 데이터와 같고 그 사이를 자연스럽게 이어 줍니다. 날짜를 바꾸려면 `python scripts/generate_dummy.py --minute-dates 2026-10-10,2026-12-25`
- 차량번호는 형식만 맞춘 **가짜 번호**입니다.

예: 충장축제 주변은 위반이 전 34건/일 → 중 144건/일 → 후 57건/일 로 나옵니다.
같은 장소에 축제가 겹쳐도(충장축제 + 버스킹 월드컵) 영향이 단순히 두 배가 되지 않게 계산합니다.

## 좌표 보완

### 축제 (완료)
동구 축제 5건은 원본 좌표가 주최기관인 **동구청 위치**였고, 2건(그라제, 펫크닉)은 좌표가 없었습니다.
`data/manual/festival_coord_fix.csv` 에 실제 개최 장소 좌표와 근거를 적어 두었고 정제 스크립트가 자동으로 반영합니다.
좌표를 더 고치고 싶으면 이 CSV 만 수정하고 `python scripts/clean_public_data.py` 를 다시 실행하세요.

### 주차장 (99곳 완료, 4곳 남음)
원본에 위경도가 없던 103곳(동구 98, 서구 3, 북구 2) 중 99곳을 카카오 API 로 찾아
`data/manual/parking_coord_fix.csv` 에 넣었습니다.

아직 좌표가 없어 지도·반경 검색에서 빠지는 4곳:

| 주차장 | 구 | source_id | 이유 |
|---|---|---|---|
| 충오주차장 | 동구 | 175-4-000107 | 카카오에서 못 찾음 |
| 이화주차장 | 동구 | 175-4-000204 | 장소검색 결과가 광주 남쪽 경계 밖으로 보여 뺌 |
| 학운동 제3 공영주차장 | 동구 | 175-2-000058 | 장소검색 결과가 학운동과 떨어져 있어 뺌 |
| 우미 | 북구 | 991 | 이름 두 글자로 검색돼 다른 장소일 수 있어 뺌 |

실제 위치를 확인했으면 이 CSV 에 한 줄 추가하고(`method` 에 근거를 적기) 아래 2번의 마지막 세 줄만 실행하면 됩니다.

> ⚠️ `geocode_missing.py` 를 다시 돌리면 CSV 에 없는 주차장을 다시 검색하므로, 위에서 뺀 3곳이 다시 들어갑니다.
> 다시 돌린 뒤에는 이 3곳이 추가됐는지 확인하고 지워 주세요.

무등산 인문축제는 좌표를 보완한 뒤에도 반경 1km 안 주차장이 0곳입니다 (2km 안에 2곳, 가장 가까운 곳 1,114m).

처음부터 다시 찾을 때 방법:

1. https://developers.kakao.com 로그인 → 내 애플리케이션 → 애플리케이션 추가 → **REST API 키** 복사
   (제품 설정 > 카카오맵 사용 설정 ON)
2. 터미널에서 실행
   ```powershell
   # Windows PowerShell
   $env:KAKAO_REST_API_KEY="복사한키"
   python scripts/geocode_missing.py
   python scripts/clean_public_data.py
   python scripts/generate_dummy.py
   docker compose exec db psql -U parking -d parking -f sql/load_all.sql
   ```
3. 결과는 `data/manual/parking_coord_fix.csv` 에 저장됩니다. 이 파일을 커밋하면 팀원들은 키 없이도 같은 좌표를 씁니다.
   "장소검색(확인 필요)" 으로 표시된 건 주소 대신 이름으로 찾은 것이라 지도에서 한 번 확인하세요.

API 키는 비밀번호처럼 다루세요. 코드나 커밋에 넣지 말고 환경변수로만 쓰면 됩니다.

## 아직 확인이 필요한 것

1. **북구 공유주차장 코드값**: 데이터로 판단한 값이라 거의 확실하지만, 공식 코드표는 없습니다. 꼭 확인하려면 북구청 데이터정보과(062-410-6671)에 문의하면 됩니다.
2. 북구는 표준 주차장정보 파일이 없어 공유주차장 파일을 썼습니다. 아파트·상가 부설 주차장이 많아 다른 구보다 수가 훨씬 많습니다.

## 가비아 서버

단계별 안내는 **[docs/GABIA.md](docs/GABIA.md)** 에 있습니다. 요약:

```bash
# 서버(Ubuntu)에 root 로 접속한 뒤
curl -fsSL https://raw.githubusercontent.com/bigbrainparking/db/main/deploy/01_server_setup.sh -o setup.sh
bash setup.sh                                # Docker 설치, 방화벽, 레포 → /opt/parking-db
nano /opt/parking-db/deploy/.env             # 비밀번호 2개 정하기
bash /opt/parking-db/deploy/02_load_db.sh    # DB 켜고 데이터 전부 넣기
```

백엔드는 `parking_app` 계정으로 접속합니다. 서버 IP·비밀번호는 커밋하지 마세요.
