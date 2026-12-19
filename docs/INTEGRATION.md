# 팀 연결 체크리스트 (DB ↔ 백엔드 · 프론트 · AI)

팀 회의 때 이 문서를 같이 보면서 ☐ 를 하나씩 채우면 됩니다.
함수 하나하나의 자세한 설명·응답 예시는 [API.md](API.md), 서버 접속은 [BACKEND.md](BACKEND.md), AI 결과 넣기는 [AI_EVENTS.md](AI_EVENTS.md) 에 있어요.

> 2026-12-19 기준 각 레포 상태
> - **Backend**: PR #2 머지 → `main` 에서 `/health/db`, ① `/api/festivals` 가 진짜 DB 를 씀. [PR #3](https://github.com/bigbrainparking/Backend/pull/3) (아직 머지 전)에 ② KPI, ③ 지도, ⑲ 데이터 기간 추가, 서버 DB 로 Swagger 확인 완료.
> - **Frontend**: [PR #1](https://github.com/bigbrainparking/Frontend/pull/1) (아직 머지 전). **Streamlit** 으로 화면 ADM-01~08 을 만들었고, DB·백엔드 대신 자체 더미 JSON 만 씀. 프론트 데이터와 DB 의 차이는 **[FRONTEND_MAPPING.md](FRONTEND_MAPPING.md)** 에 정리.
> - **AI**: 노트북 업로드 [PR #1](https://github.com/bigbrainparking/ai/pull/1) 머지.
> - **DB**: 가비아 서버에 데이터 적재 완료, `api_*` 함수 33개, AI 테스트 위반 11건(12/24 18:29~18:58, 양림동 공영주차장).

---

## 0. 한눈에: 누가 무엇을

| # | 할 일 | 누가 | 상태 |
|---|---|---|---|
| 1 | 서버 DB 접속 확인 (SSH 터널 → `/health/db` 가 `ok`) | 백엔드 + DB | ✅ (Backend PR #3 서버 DB 로 확인) |
| 2 | API 방식 확정: **DB 함수(`api_*`)를 그대로 부르기** (PR #2 가 이미 이 방식) | 백엔드 | ✅ (PR #2·#3 이 이 방식) |
| 3 | 엔드포인트 경로 확정 (아래 1-2 표의 "제안 경로" 그대로 쓸지) | 백엔드 + 프론트 | ☐ |
| 4 | 로그인: 비밀번호 확인은 DB, 토큰(JWT/세션)은 백엔드 | 백엔드 | ☐ |
| 5 | 위반 처리 버튼(계도/과태료/오탐) → `api_violation_set_status` | 백엔드 + 프론트 | ☐ |
| 6 | 시뮬레이터가 오면 1분마다 → `api_occupancy_upsert` | 백엔드 (+ 멘토님 시뮬레이터) | ☐ 시뮬레이터 대기 |
| 7 | 화면별 필요한 숫자 확인, 빠진 게 있으면 DB 에 요청 | 프론트 → DB | 🟡 12/19 결정분 DB 반영(`09_frontend.sql`, API.md ⑳~㉖). 남은 것은 [FRONTEND_MAPPING.md](FRONTEND_MAPPING.md) 10번 |
| 8 | 대민 페이지에서 로그인 없이 보여 줄 범위 | 모두 | ☐ |
| 9 | 위반 증거 사진·영상 파일 둘 곳 | AI + 백엔드 + DB | ☐ |
| 10 | 시연 시나리오(축제·날짜·시각·반경) 확정 | 모두 | ☐ |

---

## 1. 백엔드 ↔ DB

### 1-1. 접속 정보 (환경변수)

Backend PR #2 는 변수 5개를 씁니다. DB 문서에 나오는 `DATABASE_URL` 한 줄과 같은 뜻이에요.

| Backend `.env` | 개발 (내 PC, SSH 터널) | 서버에 올렸을 때 |
|---|---|---|
| `DB_HOST` | `127.0.0.1` | `127.0.0.1` (DB 와 같은 서버) |
| `DB_PORT` | `15432` (터널 포트) | `5432` |
| `DB_NAME` | `parking` | `parking` |
| `DB_USER` | `parking_app` | `parking_app` |
| `DB_PASSWORD` | DB 담당에게 개인 메시지로 받기 | 같음 |

- `.env.example` 의 `DB_USER=parking` 은 **로컬 DB 전용**이에요. 서버에서는 꼭 `parking_app` 을 쓰세요 (관리자 계정은 나눠 주지 않음).
- 확인: 터널을 켜고 `GET /health/db` → `{"status":"ok"}`, `GET /api/festivals?today=2026-12-24` → 23개 중 양림 크리스마스가 `진행중`.

### 1-2. API 대응표 (백엔드가 만들 엔드포인트)

백엔드는 **엔드포인트 하나 = SQL 한 줄** (`SELECT * FROM api_…(%s, …)`) 입니다. 계산은 DB 가 다 해요.

| # | 화면 | 제안 경로 | DB 함수 | Backend 상태 |
|---|---|---|---|---|
| ① | 축제 목록 | `GET /api/festivals` | `api_festival_list` | ✅ PR #2 (머지) |
| ② | 상단 숫자 카드 | `GET /api/admin/festivals/{id}/kpi` | `api_festival_kpi` | 🟡 PR #3 |
| ③ | 지도 (GeoJSON) | `GET /api/festivals/{id}/map` | `api_festival_map` | 🟡 PR #3 |
| ④ | 전·중·후 비교 | `GET /api/admin/festivals/{id}/phases` | `api_festival_phase_compare` | ☐ |
| ⑤ | 시간대별 차트 | `GET /api/admin/festivals/{id}/hourly` | `api_festival_hourly` | ☐ |
| ⑥ | 날짜별 추이 | `GET /api/admin/festivals/{id}/daily` | `api_festival_daily` | ☐ |
| ⑦ | 추가 필요 면수 | `GET /api/admin/festivals/{id}/shortage` | `api_festival_shortage_lots` + `festival_shortage` | ☐ |
| ⑧ | 위반 TOP N | `GET /api/admin/festivals/{id}/violations/top` | `api_festival_violation_top` | ☐ |
| ⑨ | 위반 목록·실시간 피드 | `GET /api/admin/violations` | `api_violation_list` | ☐ |
| ⑩ | 위반 등록 (AI) | `POST /api/violations` | `api_violation_create` | ☐ |
| ⑩-2 | 위반 종료 (AI) | `PATCH /api/violations/{id}/end` | `api_violation_end` | ☐ |
| ⑪ | 위반 처리 버튼 | `PATCH /api/admin/violations/{id}` | `api_violation_set_status` | ☐ |
| ⑪-2 | 위반 상세 팝업 **(새로 추가)** | `GET /api/admin/violations/{id}` | `api_violation_detail` | ☐ |
| ⑫ | 내 주변 주차장 (대민) | `GET /api/parking/nearby` | `api_parking_nearby` | ☐ |
| ⑬ | 로그인 | `POST /api/auth/login` | `api_login` | ☐ |
| ⑬-2 | 비밀번호 변경 | `POST /api/auth/password` | `api_user_change_password` | ☐ |
| ⑭ | 계정·기관 관리 | `/api/admin/users`, `/api/admin/orgs` | `api_user_*`, `api_org_*`, `api_login_log` | ☐ |
| ⑮ | 알림 배지·목록·읽음 | `/api/admin/notifications` | `api_notification_*` | ☐ |
| ⑯ | 일별 KPI 표 (보고서) | `GET /api/admin/kpi/daily` | `api_kpi_daily` | ☐ |
| ⑰ | 점유 기록 넣기 (1분마다) | `POST /api/occupancy` | `api_occupancy_upsert` | ☐ |
| ⑱ | 주차장 × 1시간 표 **(새로 추가)** | `GET /api/admin/festivals/{id}/lots/hourly` | `api_lot_hourly` | ☐ (지금 더미 `/api/v1/stats/hourly-matrix` 를 이걸로 바꾸기) |
| ⑲ | 데이터 기간·건수 **(새로 추가)** | `GET /api/data-info` | `api_data_info` | 🟡 PR #3 |

✅ = 머지됨, 🟡 = PR 올라옴(머지 전). 다음 추천: ⑨ 위반 목록 → ⑪ 위반 처리 → ⑬ 로그인.

`/api/admin/...` 는 로그인한 사람만, 나머지(①③⑫⑲)는 로그인 없이 부를 수 있게 하면 됩니다. ⑩⑰ 은 AI·시뮬레이터가 부르는 것이라 로그인 대신 **API 키 한 개**(헤더) 정도로 막는 걸 추천해요.

### 1-3. 로그인 흐름

```
[프론트] 아이디·비번 → [백엔드] POST /api/auth/login
   → SELECT * FROM api_login(아이디, 비번, 접속IP)   ← 비번 확인·5회 실패 잠금·기록은 DB 가 함
   → result = 'ok' 이면 백엔드가 토큰 발급 (user_id, role 을 토큰에 넣기)
   → must_change_password = true 면 프론트가 비밀번호 변경 화면으로
[이후 모든 🔒 API] 백엔드가 토큰에서 user_id·role 꺼내서 확인
```

| role | 할 수 있는 것 |
|---|---|
| `admin` | 전부 + 계정 관리(⑭) |
| `officer` | 조회 + 위반 처리(⑪) + 알림 읽음 |
| `viewer` | 조회만 (⑪ 을 부르면 DB 가 막음) |

서버에는 `admin` 계정(user_id 1)이 이미 있어요. 팀원 계정은 회의 때 ⑭ 로 만들거나 DB 담당이 만들어 줍니다.

### 1-4. 위반 처리 버튼 (계도 / 과태료 / 오탐)

```sql
SELECT * FROM api_violation_set_status(%s, %s, %s, %s);  -- 위반번호, 상태, 토큰의 user_id, 메모(없으면 None)
```
- **이번에 DB 에 추가한 것**: 누가(`handled_by`)·언제(`handled_at`)·메모(`handle_memo`) 처리했는지 남습니다. 잘못 눌렀으면 `미처리` 로 되돌리기.
- 처리하면 위반 목록(⑨)의 `status`, 일별 KPI(⑯)의 처리율이 바로 바뀝니다.

### 1-5. 시뮬레이터(점유 데이터) 연결

- 멘토님 시뮬레이터가 오면: 주차장마다 1분에 1번 `POST /api/occupancy` → `api_occupancy_upsert(lot_id, 시각, 일반면점유율 0~1, 장애인면 사용수, 장애인면 원한 차량수)`.
- 같은 분에 두 번 보내도 덮어써서 중복이 안 생겨요.
- 시뮬레이터의 주차장 번호가 우리 `lot_id` 와 다르면 **번호 대응표**가 필요합니다 → 시뮬레이터 받으면 DB 담당이 만들게요.
- 잘 들어오는지는 ⑲ `api_data_info()` 의 `real_occupancy_last` 로 확인.

### 1-6. DB 오류 → HTTP 코드 (백엔드에 제안)

지금 PR #2 의 `main.py` 는 DB 오류를 전부 500 으로 돌려줘요. 아래처럼 나누면 프론트가 메시지를 보여 주기 쉬워집니다 (psycopg 의 `exc.sqlstate` 로 구분).

| SQLSTATE | 언제 | HTTP |
|---|---|---|
| `23514` (check) | 잘못된 상태값·위반 종류, 점유율 0~1 밖 | 400 |
| `23503` (foreign key) | 없는 주차장·장애인면 번호 | 400 |
| `23505` (unique) | 이미 있는 로그인 아이디 | 409 |
| `42501` | 조회 전용 계정이 위반 처리 | 403 |
| `22023` | 새 비밀번호 8자 미만 | 400 |
| 결과 0행 | 없는 축제·위반 번호 | 404 |

---

## 2. 프론트 ↔ DB

### 2-1. 화면에 필요한 숫자가 DB 에 있나

> 프론트 PR #1 의 실제 화면(ADM-01~08)·더미 데이터와 DB 를 하나씩 맞춘 표는 **[FRONTEND_MAPPING.md](FRONTEND_MAPPING.md)** 에 있어요. 아래는 처음에 DB 쪽에서 제안했던 대응표입니다.

| 화면 | 보여 줄 것 | 어디서 (API.md 번호 → 칸 이름) |
|---|---|---|
| 상단 카드 | 장애인면 수·사용·빈 면·수요·**추가 필요 면수**·위반·미처리 | ② `disabled_capacity`, `disabled_occupied`, `disabled_free`, `disabled_demand`, `additional_needed`, `violations_today`, `violations_unhandled` |
| "18:37 기준" 표시 | 데이터 시각 | ② `observed_at` |
| 지도 마커 색 | 부족/혼잡/여유/정보없음 | ③ `features[].properties.status` |
| 마커 툴팁 | 이름·거리·면수·빈 면·"추정" 표시 | ③ `name`, `distance_m`, `disabled_spaces`, `disabled_free`, `disabled_estimated` |
| 위반 피드 | 시각·주차장·면 번호·차량번호·종류·상태·진행 중 여부·위반 시간 | ⑨ `detected_at`, `lot_name`, `slot_no`, `plate_number`, `violation_type`, `status`, `ongoing`, `duration_min` |
| 위반 상세 팝업 | 증거 사진·영상, 누가 처리했는지, 근처 축제 | ⑪-2 `image_path`, `video_path`, `handled_by_name`, `handled_at`, `handle_memo`, `festival_name`, `confidence`, `device_id` |
| 알림 배지 | 안 읽은 개수 | ⑮ `api_notification_unread_count()` |
| 전·중·후 비교 / 시간대별 / 날짜별 | 차트 | ④ ⑤ ⑥ |
| 히트맵 (주차장 × 시간) | 점유율 % | ⑱ `general_occupancy_pct`, `disabled_occupancy_pct` |
| 시연 시각 입력칸 | 고를 수 있는 기간 | ⑲ `occupancy_from` ~ `occupancy_to` |

화면을 그려 보다가 **여기에 없는 숫자가 필요하면 DB 담당에게 알려 주세요.** 함수에 칸을 추가할게요.

### 2-2. 새로고침 주기

| 주기 | 부를 것 |
|---|---|
| **10초마다** | ② KPI, ③ 지도, ⑨ 위반 피드(`status=미처리`), ⑮ 알림 개수 |
| 화면 열 때·축제/반경 바꿀 때만 | ① 축제 목록, ④~⑧, ⑯, ⑱, ⑲ |
| 버튼 누를 때 | ⑪ 처리, ⑪-2 상세, ⑮ 읽음 |

점유 숫자는 1분 단위로 바뀌고, 위반은 들어오는 즉시 보여야 해서 화면은 10초 주기로 정했어요.
시연할 때는 모든 요청에 같은 `at`(시연 시각)을 붙여 주세요 (예: `?at=2026-12-24T18:30:00+09:00`).

### 2-3. 보고서 화면 (일별 KPI 표) — 모양 제안

⑯ `api_kpi_daily` 한 행 = 표 한 줄. 범정부 오피스 공문서 양식을 받으면 거기에 맞춰 칸 이름만 바꾸면 돼요.

| 날짜 | 위반 | 무표지 | 표지부당 | 주차방해 | 계도 | 과태료 | 오탐 | 미처리 | 처리율 | 평균 위반시간 |
|---|---|---|---|---|---|---|---|---|---|---|
| `day` | `violations` | `no_sign` | `sign_misuse` | `obstruction` | `warned` | `fined` | `false_alarm` | `unhandled` | `handled_rate`% | `avg_duration_min`분 |

맨 아래 합계 줄은 프론트에서 더하면 됩니다 (처리율·평균은 다시 계산). 위에 축제 이름·기간·반경, 그리고 ④ 전·중·후 비교 표를 같이 넣는 걸 추천해요.

### 2-4. 대민 페이지 (로그인 없이) — 공개 범위 제안

| 보여 줘도 됨 | 숨김 (공무원 화면만) |
|---|---|
| ① 축제 목록, ③ 지도(빈 장애인면·마커 색), ⑫ 내 주변 주차장 | 차량번호, 위반 목록·상세(⑨ ⑪-2), 증거 사진·영상, 계정·알림·KPI 표 |

- ③ 지도에는 차량번호가 없어서 대민 페이지에서 그대로 써도 돼요.
- ☐ **정할 것**: ③ 지도의 주차장별 `violations_today`(오늘 위반 수)를 시민에게도 보여 줄지. 숨기려면 백엔드가 대민용 응답에서 그 칸만 빼면 됩니다.

---

## 3. AI ↔ DB

| 할 일 | 방법 | 상태 |
|---|---|---|
| 디오라마 영상 결과 넣기 | 04B `events.csv` → 서버 `deploy/03_load_ai_events.sh` ([AI_EVENTS.md](AI_EVENTS.md)) | ☐ 디오라마 할지 미정 |
| 시연 카메라 칸 = 어느 주차장 면 | `data/manual/camera_zone_map.csv`. 지금 1번 칸 = **양림동 공영주차장 장애인면 1번**(양림 크리스마스에서 166m) | ☐ 확정 |
| 실시간 연결 (나중) | AI 가 찾으면 ⑩ `POST /api/violations`, 차가 빠지면 ⑩-2 | ☐ 시연 후 |
| 증거 사진·영상 위치 | **A 로 결정 (12/19)**: 서버 `/opt/parking-media/`, AI 06 노트북의 `media_ai.zip` 을 풀기 ([AI_EVENTS.md](AI_EVENTS.md) 3-A) | 🟡 백엔드 파일 엔드포인트 남음 |

### 증거 파일(사진·영상)을 어디에 둘까 — 제안

DB 에는 파일 자체가 아니라 **경로 글자만** (`image_path`, `video_path`) 들어갑니다.

| 방법 | 장점 | 단점 |
|---|---|---|
| **A. 가비아 서버 폴더 (추천)** `/opt/parking-media/2026/12/24/xxx.jpg` → DB 에는 `2026/12/24/xxx.jpg`, 백엔드가 `/media/...` 로 보여 주기 | 화면에서 바로 뜸, 로그인한 사람만 보게 막을 수 있음 (차량번호가 찍힌 사진이라 중요) | 서버 디스크 50GB 중 일부 사용 (사진 1장 약 0.2MB, 영상은 짧게 잘라서) |
| B. 구글 드라이브 링크 | 지금 Colab 결과가 이미 드라이브에 있음 | 링크 공유 설정에 따라 아무나 볼 수 있음, 화면에 바로 띄우기 불편 |

A 로 하면: AI 가 결과를 낼 때 경로를 `날짜/파일명` 모양으로 적고, 시연 전에 파일을 서버 폴더로 복사, 백엔드는 FastAPI `StaticFiles` 대신 로그인 확인 후 파일을 돌려주는 엔드포인트 하나를 만들면 됩니다.

---

## 4. 모두 같이: 시연 시나리오 확정

시연 날 DB 데이터를 여기에 맞춰야 해서 **최종발표(1/6) 1주 전까지** 정하면 좋아요.

| 항목 | 지금 가정 | 확정 |
|---|---|---|
| 첫 장면 축제 | 양림 크리스마스 문화축제 (23번) | ☐ |
| 시각 | 2026-12-24 18:00 → 18:30 (AI 위반 11건이 18:29~18:58) | ☐ |
| 반경 | 500m (장애인면 19면, 6면 부족) | ☐ |
| 두 번째 장면 | 충장축제 (11번) 2026-10-10 18:00, 1km | ☐ 할지 |
| 카메라 칸 | 양림동 공영주차장 1번 면 | ☐ |
| 실시간 느낌 | 시각을 1분씩 올리면 숫자가 바뀜 (12/24·10/10 축제 주변만 1분 데이터) | ☐ |

바뀌면 DB 담당이 더미의 피크일(`data/manual/festival_peak_days.csv`)·1분 데이터 날짜·카메라 매핑을 맞춰 다시 넣습니다.

---

## 5. 카페 회의 순서 (추천)

1. 백엔드 노트북에서 SSH 터널 켜기 → `/health/db` 확인 ([BACKEND.md](BACKEND.md) 1단계)
2. 위 1-2 표 보면서 경로 확정, 이번 주에 만들 것 고르기 (추천: ② ③ ⑨ ⑪ ⑬)
3. 1-3 로그인 흐름, 1-6 오류 코드 합의
4. 프론트와 2-1 표 확인, 2-4 대민 공개 범위 정하기
5. 3 증거 파일 위치, 4 시연 시나리오 정하기

---

## 부록: 이번에 DB 에 추가한 것 (`sql/08_integration.sql`)

| 추가 | 왜 |
|---|---|
| `violation.handled_at`, `handled_by`, `handle_memo` 칸 | 위반 처리 버튼을 누가·언제 눌렀는지 남기기 |
| `api_violation_set_status` 에 처리자·메모 인자 | 위 칸 채우기 + 조회 전용 계정은 막기 (예전 2개 인자 호출도 그대로 됨) |
| `api_violation_detail` | 위반 상세 팝업 |
| `api_lot_hourly` | 백엔드 더미 `hourly-matrix` 를 진짜 데이터로 |
| `api_data_info` | 시연 시각 범위, 시뮬레이터 데이터 들어오는지 확인 |

서버에 반영 (데이터는 안 지워짐):

```bash
cd /opt/parking-db
git pull
D="docker compose -f deploy/docker-compose.server.yml --env-file deploy/.env"
$D exec -T db psql -U parking -d parking -f sql/08_integration.sql
```

## 부록 2: 프론트 연결용 추가 (`sql/09_frontend.sql`, 2026-12-19)

상태값 `확인중`·`정상이용`, 처리 기록, 장비 더미, 관리 구역(500m), 위반 의심 목록, 일별 요약, 지역별 합계, 체크리스트, 축제 약칭, AI 신뢰도.
함수 설명은 [API.md](API.md) ⑳~㉖, 결정 내용은 [FRONTEND_MAPPING.md](FRONTEND_MAPPING.md) 맨 위.

서버에 반영 (데이터는 안 지워짐, 처리 기록·체크리스트·계정 유지):

```bash
cd /opt/parking-db
git pull
D="docker compose -f deploy/docker-compose.server.yml --env-file deploy/.env"
$D exec -T db psql -U parking -d parking -f sql/09_frontend.sql
$D exec -T db psql -U parking -d parking -f deploy/grant_app_user.sql
```

## 부록 3: 위반 상세에 신뢰도·장비 (`sql/10_violation_detail.sql`, 2026-12-19)

⑪-2 `api_violation_detail` 결과 맨 뒤에 `confidence`, `device_id` 두 칸 추가. 함수만 다시 만들고 데이터는 안 건드림.

```bash
cd /opt/parking-db
git pull
D="docker compose -f deploy/docker-compose.server.yml --env-file deploy/.env"
$D exec -T db psql -U parking -d parking -f sql/10_violation_detail.sql
```

## 부록 4: 알림에서 차량번호 빼기 (`sql/11_notice_no_plate.sql`, 2026-12-19)

⑮ 알림 `body` 에서 차량번호를 뺌 (`AI 감지` 등). 이미 쌓인 알림도 정리. 읽음 기록은 그대로.

```bash
cd /opt/parking-db
git pull
D="docker compose -f deploy/docker-compose.server.yml --env-file deploy/.env"
$D exec -T db psql -U parking -d parking -f sql/11_notice_no_plate.sql
```

## 부록 5: 계정 수정에서 이메일·전화·기관 비우기 (`sql/12_user_update_clear.sql`, 2026-12-19)

⑭ `api_user_update`: `p_email`·`p_phone` 이 `''`, `p_org_id` 가 `0` 이면 NULL 로 지움. null 은 지금처럼 "안 바꿈".

```bash
cd /opt/parking-db
git pull
D="docker compose -f deploy/docker-compose.server.yml --env-file deploy/.env"
$D exec -T db psql -U parking -d parking -f sql/12_user_update_clear.sql
```
