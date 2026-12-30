# 백엔드 API 명세 (초안)

DB 담당이 정리한 **"대시보드 화면에 필요한 데이터 → API → DB 함수"** 대응표입니다.
백엔드 프레임워크(Spring, FastAPI, Express …)와 상관없이 쓸 수 있도록, 계산은 전부 DB 함수(`sql/06_api.sql`)에 넣어 두었습니다.

> **백엔드가 할 일은 API 하나당 SQL 한 줄 실행 + 결과를 JSON 으로 돌려주기** 입니다.
> 엔드포인트 이름·경로는 제안이니 백엔드팀이 편하게 바꿔도 됩니다. 바꾸면 이 문서도 같이 고쳐 주세요.

## 0. 먼저 알아둘 것

### 접속
- 로컬: `localhost:5432`, DB `parking`, 사용자 `parking` (비밀번호는 README 참고)
- 가비아 서버: 사용자 `parking_app` (조회·`api_*` 함수·점유/위반 기록 쓰기만 가능). 접속 방법과 FastAPI 예시는 [GABIA.md](GABIA.md) 5단계. 접속 정보는 환경변수로 받아 주세요. 지금 백엔드 코드(Backend PR #2)는 `DB_HOST` / `DB_PORT` / `DB_NAME` / `DB_USER` / `DB_PASSWORD` 다섯 개를 씁니다 (문서 예시의 `DATABASE_URL` 한 줄과 같은 내용). 대응표는 [INTEGRATION.md](INTEGRATION.md) 1번.

### 함수 호출 방법
모든 함수는 일반 테이블처럼 `SELECT` 로 부릅니다.

```sql
SELECT * FROM api_festival_kpi($1, $2, $3);   -- 표 형태로 돌려주는 함수
SELECT api_festival_map($1, $2, $3);          -- jsonb 한 덩어리를 돌려주는 함수 (지도)
```

- 값은 꼭 **파라미터 바인딩**(`$1`, `?`, `:id` 등)으로 넘겨 주세요. 문자열을 이어 붙이면 SQL 인젝션 위험이 있습니다.
- 표 형태 결과는 행 하나 = JSON 객체 하나로 바꾸면 그대로 아래 "응답 예시" 모양이 됩니다.
- 기본값이 있는 파라미터는 생략할 수 있습니다. 중간 것만 바꾸고 싶으면 이름으로 넘기면 됩니다: `api_festival_violation_top(11, p_limit => 5)`

### "지금" 시각(`p_at`) 과 더미 기간
- 점유·위반 데이터는 **더미**이고 **2026-09-01 ~ 2027-01-31** 만 있습니다. (1월 시연 때 실제 "지금" 시각으로 열어도 화면이 비지 않도록 1월 말까지 만들어 둠)
- 그래서 시간이 들어가는 함수는 전부 `p_at`(기준 시각) 을 받습니다. 실서비스에서는 `now()`(생략하면 자동), **시연·개발 때는 더미 기간 안의 시각**을 넣어 주세요.
  - **1월 시연 시나리오 (추천)**
    1. 실제 "지금"(1월) 으로 첫 화면을 열면 진행 중인 축제가 없어서 **양림 크리스마스 문화축제(23번)의 `후` 단계**(~1/7) 또는 평시가 보입니다. 1월에 열리는 광주 축제는 공공데이터에 없습니다.
    2. 그다음 시각 선택으로 **충장축제(11번) `2026-10-10T18:00:00+09:00`** 로 바꿔 "축제 한가운데 상황"을 보여 줍니다 (장애인면 부족·위반 급증이 잘 보임).
    3. 전·중·후 비교, 추가 필요 면수 화면으로 "다음 축제 때 몇 면 더 준비하면 되는지" 를 설명합니다.
  - **양림 크리스마스 문화축제(23번)** 는 한 달짜리라 평소엔 약하게 붐비고, 첫날·주말·**12/24~25** 만 크게 붐비도록 만들었습니다 (`data/manual/festival_peak_days.csv`).
    "가장 최근 축제 돌아보기" 장면으로 `2026-12-24T18:00:00+09:00`, **반경 500m** 를 추천합니다 (장애인면 19면 중 18면 사용, 6면 부족, 위반 7건).
    반경 1km 로 넓히면 면이 95면으로 늘어 부족은 0이 됩니다.
- 프론트에 "시연 시각" 입력칸이나 `?at=` 쿼리 파라미터를 두면 편합니다.
- 시간은 DB 가 모두 **한국시간** 기준으로 계산합니다. 응답의 시각은 `+09:00` 이 붙은 ISO 8601 형식입니다.

### 갱신 주기: 데이터 1분, 화면 10초
- **점유 기록**(주차장별 일반면 점유율·장애인면 사용 수)은 주차장마다 **1분에 1행**씩 쌓는 것을 기준으로 합니다. 센서/카메라 쪽은 ⑰ `api_occupancy_upsert` 를 1분마다 호출하면 됩니다.
- **위반 기록**은 AI 가 찾는 즉시 ⑩ 으로 넣습니다.
- **프론트는 ② KPI, ③ 지도, ⑨ 위반 피드, ⑫ 주변 주차장을 10초마다 다시 불러와 주세요** (팀 결정). 점유 기록은 1분 단위라 점유 숫자는 1분마다 바뀌지만, 위반(⑩)은 들어오는 즉시 보이도록 화면은 10초 주기로 합니다. 이 함수들은 한 번에 50ms 이하라 10초 주기로 불러도 부담이 없습니다.
- ①, ④~⑧ 은 지난 기간 통계라 10초마다 부를 필요가 없습니다. 화면을 열 때·축제/반경을 바꿀 때만 부르거나 10분 정도 캐시하세요.
- "지금" 값은 주차장마다 **`at` 이전 1시간 안의 가장 최근 기록**을 씁니다. 1시간 넘게 기록이 안 들어온 주차장은 `정보없음` 으로 나옵니다.
- 통계(④~⑦)는 주차장마다 **1시간 평균**으로 먼저 묶은 뒤 계산합니다. 그래서 1분 기록과 1시간 기록이 섞여 있어도 같은 기준으로 비교됩니다.
- 더미 데이터는 용량 때문에 평소엔 **1시간에 1행(정시)** 이고, **시연일(2026-10-10, 2026-12-24)의 축제 주변 주차장만 1분에 1행**입니다. 그래서 시연 때 `18:00 → 18:01 → 18:02 …` 로 시각을 바꾸면 숫자가 1분마다 조금씩 바뀌는 모습을 보여 줄 수 있습니다 (정시 값은 예전 1시간 데이터와 같음).

### 반경(`radius`)
- 축제장에서 몇 m 안 주차장을 볼지. 기본 **1000m**, 최대 **2000m** (그 이상은 미리 계산해 두지 않아 결과가 2km 까지만 나옴).

### 개인정보
- **차량번호(`plate_number`)는 공무원용 API(위반 목록)에서만** 나옵니다. 대민 페이지 API 에는 넣지 마세요.
- 공무원용 API(`/admin/...`)는 로그인한 사용자만 부를 수 있게 막아 주세요.

---

## 1. 화면 ↔ API 한눈에 보기

### 공무원 관제 대시보드 (한 화면, 스크롤 없음 가정)

```
┌───────────────────────────────────────────────────────────────┐
│ [축제 선택 ▼]  [반경 500/1000/2000m]  [시각]       ← ① 목록      │
├───────────────────────────────────────────────────────────────┤
│ 장애인면 221 | 사용 162 | 빈 59 | 수요 250 | 부족 29 | 위반 71 ← ② KPI │
├────────────────────────────┬──────────────────────────────────┤
│                            │ 추가 필요 면수 (주차장별) ← ⑦     │
│   지도 (마커 색 = 상태)    ├──────────────────────────────────┤
│        ← ③ GeoJSON         │ 실시간 위반 피드 ← ⑨ (+⑪ 처리버튼)│
├──────────────┬─────────────┼──────────────────────────────────┤
│ 전·중·후 비교│ 시간대별 ⑤  │ 날짜별 추이 ⑥ / 위반 TOP ⑧        │
│     ④        │             │                                  │
└──────────────┴─────────────┴──────────────────────────────────┘
```

| # | 화면 요소 | 메서드 · 경로 (제안) | DB 함수 |
|---|---|---|---|
| ① | 축제 목록 / 선택 | `GET /api/festivals` | `api_festival_list` |
| ② | 상단 숫자 카드 | `GET /api/admin/festivals/{id}/kpi` | `api_festival_kpi` |
| ③ | 지도 (주차장 마커) | `GET /api/festivals/{id}/map` | `api_festival_map` |
| ④ | 전·중·후 비교 | `GET /api/admin/festivals/{id}/phases` | `api_festival_phase_compare` |
| ⑤ | 시간대별(0~23시) 차트 | `GET /api/admin/festivals/{id}/hourly` | `api_festival_hourly` |
| ⑥ | 날짜별 추이 차트 | `GET /api/admin/festivals/{id}/daily` | `api_festival_daily` |
| ⑦ | 추가 필요 면수 (주차장별) | `GET /api/admin/festivals/{id}/shortage` | `api_festival_shortage_lots` (+ 합계 `festival_shortage`) |
| ⑧ | 위반 많은 주차장 TOP N | `GET /api/admin/festivals/{id}/violations/top` | `api_festival_violation_top` |
| ⑨ | 위반 목록 / 실시간 피드 | `GET /api/admin/violations` | `api_violation_list` |
| ⑩ | 위반 등록 (AI 가 호출) | `POST /api/violations` | `api_violation_create` |
| ⑩-2 | 위반 종료 (AI 가 출차 확인 시 호출) | `PATCH /api/violations/{violationId}/end` | `api_violation_end` |
| ⑪ | 위반 처리 (계도/과태료/오탐) | `PATCH /api/admin/violations/{violationId}` | `api_violation_set_status` |
| ⑪-2 | 위반 상세 팝업 (증거 사진·영상, 처리 이력) | `GET /api/admin/violations/{violationId}` 🔒 | `api_violation_detail` |
| ⑰ | 점유 기록 넣기 (센서/AI 가 1분마다 호출) | `POST /api/occupancy` | `api_occupancy_upsert` |

### 로그인 · 알림 · 통계 (공무원 화면 공통)

| # | 화면 요소 | 메서드 · 경로 (제안) | DB 함수 |
|---|---|---|---|
| ⑬ | 로그인 | `POST /api/auth/login` | `api_login` |
| ⑬-2 | 비밀번호 변경 (첫 로그인 때 강제) | `POST /api/auth/password` 🔒 | `api_user_change_password` |
| ⑭ | 계정 관리 (관리자) | `GET/POST/PATCH /api/admin/users` 🔒 | `api_user_list` / `api_user_create` / `api_user_update` / `api_user_reset_password` |
| ⑭-2 | 기관 관리 · 로그인 기록 (관리자) | `/api/admin/orgs`, `/api/admin/login-logs` 🔒 | `api_org_list` / `api_org_create` / `api_login_log` |
| ⑮ | 종 모양 알림 배지 / 목록 / 읽음 | `GET /api/admin/notifications`, `PATCH …/read` 🔒 | `api_notification_unread_count` / `api_notification_list` / `api_notification_read` |
| ⑮-2 | 알림 직접 보내기 (장애인면 부족 등) | (백엔드 내부) | `api_notification_create` |
| ⑯ | 일별 KPI 표 (보고서·통계) | `GET /api/admin/kpi/daily` 🔒 | `api_kpi_daily` |
| ⑱ | 주차장 × 1시간 점유율 표 (히트맵) | `GET /api/admin/festivals/{id}/lots/hourly` 🔒 | `api_lot_hourly` |
| ⑲ | DB 데이터 기간·건수 (시연 시각 기본값, 상태 확인) | `GET /api/data-info` | `api_data_info` |

### 프론트 화면(ADM-01~08)용 — `sql/09_frontend.sql` (2026-12-19 추가)

프론트 PR #1 의 데이터 모양에 맞춘 함수들이에요. 화면별 대응은 [FRONTEND_MAPPING.md](FRONTEND_MAPPING.md).
**반경 기본값은 500m** (팀 결정: 관리 구역 = 축제 반경 500m 안 주차장 전체).

| # | 화면 요소 | 제안 경로 | DB 함수 |
|---|---|---|---|
| ⑳ | 관리 구역 목록 (확인 우선순위 순) | `GET /api/admin/festivals/{id}/zones` 🔒 | `api_festival_zones` |
| ㉑ | 위반 의심 목록 (하루, 프론트 Detection 모양) | `GET /api/admin/festivals/{id}/detections` 🔒 | `api_festival_detections` |
| ㉒ | 처리 기록 여러 줄 / 메모 남기기 | `GET /api/admin/violations/{id}/logs`, `POST …/logs` 🔒 | `api_violation_log` / `api_violation_add_memo` |
| ㉓ | 일별 요약 (프론트 DailySummary 모양) | `GET /api/admin/festivals/{id}/daily-summary` 🔒 | `api_festival_daily_summary` |
| ㉔ | 지역(구)별 합계 | `GET /api/admin/stats/districts` 🔒 | `api_violation_by_district` |
| ㉕ | 장비 목록·상태 / 장비 상세 | `GET /api/admin/devices`, `GET /api/admin/devices/{deviceId}` 🔒 | `api_device_list` |
| ㉖ | 사전 준비 체크리스트 / 체크 | `GET /api/admin/festivals/{id}/checklist`, `PUT …/checklist/{itemNo}` 🔒 | `api_festival_checklist` / `api_festival_checklist_set` |
| ㉗ | 사전 준비 "지난 회차 위반 의심 N건" (더미) | `GET /api/admin/festivals/{id}/past-counts` 🔒 | `api_festival_past_counts` |

### 대민 공개 페이지

| 화면 요소 | API |
|---|---|
| 첫 화면 축제 목록 | ① `GET /api/festivals` |
| 축제 누르면 지도 + 빈 장애인면 | ③ `GET /api/festivals/{id}/map` (차량번호 없음) |
| 내 위치 주변 주차장 | ⑫ `GET /api/parking/nearby` → `api_parking_nearby` |

---

## 2. 엔드포인트 상세

### ① 축제 목록 `GET /api/festivals`

| 쿼리 파라미터 | 필수 | 기본값 | 설명 |
|---|---|---|---|
| `today` | | 오늘 | 상태(예정/진행중/종료) 계산 기준 날짜. 시연 때 `2026-10-08` 등 |

```sql
SELECT * FROM api_festival_list(:today);      -- today 가 없으면 api_festival_list()
```
정렬: 진행중 → 예정(가까운 순) → 종료(최근 순). 축제 하나만 필요하면 `... WHERE festival_id = :id`.

```json
[
  {
    "festival_id": 11,
    "name": "제23회 광주 추억의 충장축제",
    "venue": "5.18민주광장 및 국립아시아문화전당+충장로+금남로+예술의 거리 등 광주 일원",
    "district": "동구",
    "start_date": "2026-10-07",
    "end_date": "2026-10-11",
    "status": "진행중",
    "d_day": -1,
    "lat": 35.1493508,
    "lon": 126.9161135,
    "lots_1km": 176,
    "disabled_spaces_1km": 221,
    "has_data": true
  }
]
```
- `has_data = false` 이면 그 축제 기간에 더미 데이터가 없어 ②~⑧ 이 비어 있습니다 (2026년 9월~2027년 1월 밖의 축제). 프론트에서 "데이터 없음" 표시용.

---

### ② 상단 숫자 카드 `GET /api/admin/festivals/{id}/kpi`

| 쿼리 파라미터 | 기본값 | 설명 |
|---|---|---|
| `at` | 지금 | 기준 시각. 주차장마다 이 시각 이전 1시간 안의 가장 최근 기록을 씀 |
| `radius` | 1000 | 반경(m) |

```sql
SELECT * FROM api_festival_kpi(:id, :at, :radius);
```
0행이면 없는 축제 → 404.

```json
{
  "festival_id": 11,
  "name": "제23회 광주 추억의 충장축제",
  "observed_at": "2026-10-10T18:00:00+09:00",
  "phase": "중",
  "lots": 176,
  "lots_with_data": 173,
  "disabled_capacity": 221,
  "disabled_occupied": 162,
  "disabled_free": 59,
  "disabled_demand": 250,
  "additional_needed": 29,
  "avg_general_occupancy": 1.000,
  "violations_today": 71,
  "violations_unhandled": 17
}
```
| 필드 | 뜻 |
|---|---|
| `observed_at` | 실제로 쓴 기록 중 가장 최근 시각 (1분 기록이면 `at` 과 같은 분, 1시간 더미면 그 시간의 정시). 화면에 "18:37 기준" 처럼 표시 |
| `phase` | 기준 날짜가 축제 `전`/`중`/`후`/`평시` 중 어디인지 |
| `disabled_capacity` | 반경 안 장애인 전용면 합계 |
| `disabled_occupied` / `disabled_free` | 정상 차량이 쓰는 면 / 빈 면 |
| `disabled_demand` | 장애인면을 쓰고 싶었던 차량 수 (면보다 많으면 부족) |
| `additional_needed` | **지금 더 필요한 장애인면** = max(수요 − 면수, 0) → 알림 카드 |
| `avg_general_occupancy` | 일반면 평균 점유율 0~1 (1.000 = 꽉 참) |
| `violations_today` / `violations_unhandled` | 오늘 0시~기준 시각 위반 건수 / 그 중 미처리 |

기준 시각 이전 1시간 안에 기록이 없으면(더미 기간 밖) 숫자 필드와 `observed_at` 이 `null` 입니다.

---

### ③ 지도 `GET /api/festivals/{id}/map`

파라미터는 ② 와 같음 (`at`, `radius`).

```sql
SELECT api_festival_map(:id, :at, :radius);   -- 결과 1칸이 곧 응답 JSON
```
- 결과가 이미 **GeoJSON** 이라 백엔드는 그대로 돌려주면 됩니다. Leaflet `L.geoJSON(data)`, 카카오맵은 `features[].geometry.coordinates` 가 `[경도, 위도]` 순서인 점만 주의.
- `festival` 이 `null` 이면 없는 축제 → 404.
- 차량번호가 없어서 대민 페이지에서도 같은 API 를 써도 됩니다.

```json
{
  "type": "FeatureCollection",
  "festival": {
    "festival_id": 11, "name": "제23회 광주 추억의 충장축제",
    "venue": "5.18민주광장 …", "start_date": "2026-10-07", "end_date": "2026-10-11",
    "lat": 35.1493508, "lon": 126.9161135
  },
  "observed_at": "2026-10-10T18:00:00+09:00",
  "radius_m": 1000,
  "features": [
    {
      "type": "Feature",
      "geometry": { "type": "Point", "coordinates": [126.917051, 35.150168] },
      "properties": {
        "lot_id": 229,
        "name": "금남주차장",
        "category": "민영",
        "lot_type": "노외",
        "fee_type": "유료",
        "address": "광주광역시 동구 중앙로196번길 9",
        "distance_m": 125,
        "total_spaces": 26,
        "disabled_spaces": 1,
        "disabled_estimated": true,
        "general_occupancy": 1.000,
        "disabled_occupied": 1,
        "disabled_free": 0,
        "disabled_demand": 1,
        "additional_needed": 0,
        "status": "혼잡",
        "violations_today": 1,
        "observed_at": "2026-10-10T18:00:00+09:00"
      }
    }
  ]
}
```

**마커 색 규칙 (`status`)** — DB 함수 `api_lot_status` 에 정의, 바꾸려면 거기만 고치면 됨

| status | 조건 | 추천 색 |
|---|---|---|
| `부족` | 장애인면 수요 > 장애인면 수 | 빨강 |
| `혼잡` | 장애인면 사용률 80% 이상 | 주황 |
| `여유` | 그 외 | 초록 |
| `정보없음` | 그 시각 기록 없음 (장애인면 0면 등) | 회색 |

- `disabled_estimated = true` 는 장애인면 수가 실제 값이 아니라 **총면수의 3% 추정값**이라는 뜻입니다. 툴팁에 "추정" 표시를 권장.
- `features` 는 축제장에서 가까운 순으로 정렬돼 있습니다.
- 맨 위 `observed_at` 은 주차장들 기록 중 가장 최근 시각, 각 주차장의 `observed_at` 은 그 주차장 기록 시각입니다 (기록 없으면 `null`).

---

### ④ 전·중·후 비교 `GET /api/admin/festivals/{id}/phases`

| 쿼리 파라미터 | 기본값 |
|---|---|
| `radius` | 1000 |

```sql
SELECT * FROM api_festival_phase_compare(:id, :radius);
```
항상 3행(전, 중, 후) 이 순서대로 옵니다.

```json
[
  { "phase": "전", "phase_start": "2026-09-30", "phase_end": "2026-10-06", "days": 7,
    "avg_general_occupancy": 0.451, "avg_disabled_occupancy": 0.226, "disabled_capacity": 221,
    "peak_disabled_demand": 135, "peak_additional_needed": 0, "violations": 209, "violations_per_day": 29.9 },
  { "phase": "중", "phase_start": "2026-10-07", "phase_end": "2026-10-11", "days": 5,
    "avg_general_occupancy": 0.636, "avg_disabled_occupancy": 0.416, "disabled_capacity": 221,
    "peak_disabled_demand": 262, "peak_additional_needed": 41, "violations": 508, "violations_per_day": 101.6 },
  { "phase": "후", "phase_start": "2026-10-12", "phase_end": "2026-10-18", "days": 7,
    "avg_general_occupancy": 0.487, "avg_disabled_occupancy": 0.251, "disabled_capacity": 221,
    "peak_disabled_demand": 172, "peak_additional_needed": 0, "violations": 301, "violations_per_day": 43.0 }
]
```
- 전 = 시작 7일 전 ~ 하루 전, 중 = 축제 기간, 후 = 끝난 다음 날 ~ 7일 후
- `peak_*` 는 1시간 평균 기준 (순간 최댓값이 아님). ④~⑦ 모두 같음
- `days = 0` 이면 그 구간에 데이터가 없음 (나머지 값 `null`)
- 전·중·후 기간 길이가 달라서 위반은 **하루 평균(`violations_per_day`)** 으로 비교하는 게 공정합니다.

---

### ⑤ 시간대별 차트 `GET /api/admin/festivals/{id}/hourly`

```sql
SELECT * FROM api_festival_hourly(:id, :radius);
```
72행 = 전·중·후 × 0~23시. x축 = `hour`, 선 3개 = `phase`.

```json
[
  { "phase": "중", "hour": 19, "avg_general_occupancy": 0.998, "avg_disabled_occupancy": 0.675,
    "avg_disabled_demand": 223.1, "disabled_capacity": 221, "avg_additional_needed": 5.1,
    "violations_per_day": 7.20 }
]
```
`avg_disabled_demand` 가 `disabled_capacity` 를 넘는 시간대 = 장애인면이 모자라는 시간대 → 차트에 기준선으로 같이 그리면 잘 보입니다.

---

### ⑥ 날짜별 추이 `GET /api/admin/festivals/{id}/daily`

```sql
SELECT * FROM api_festival_daily(:id, :radius);
```
시작 7일 전 ~ 끝난 7일 후까지 하루 1행 (데이터 없는 날도 행은 있고 값이 `null`, 위반은 0).

```json
[
  { "day": "2026-10-07", "phase": "중", "avg_general_occupancy": 0.637, "disabled_capacity": 221,
    "peak_disabled_demand": 238, "peak_hour": 18, "additional_needed": 17, "violations": 97 }
]
```

---

### ⑦ 추가 필요 면수 `GET /api/admin/festivals/{id}/shortage`

공무원에게 가장 중요한 알림: **"축제 때 어느 주차장에 장애인면을 몇 면 더 준비해야 하나"**

```sql
-- 주차장별 (목록)
SELECT * FROM api_festival_shortage_lots(:id, :radius);
-- 반경 전체 합계 (하루별, 05_views.sql 에 있던 함수)
SELECT * FROM festival_shortage(:id, :radius);
```
응답은 두 개를 묶어 주면 좋습니다.

```json
{
  "total_by_day": [
    { "day": "2026-10-07", "peak_hour": 18, "lots": 173, "capacity": 221, "peak_demand": 238, "additional_needed": 17 }
  ],
  "lots": [
    { "lot_id": 153, "name": "금남지하상가 지하주차장", "category": "공영", "distance_m": 394,
      "disabled_spaces": 4, "disabled_estimated": true,
      "peak_demand": 11, "additional_needed": 7, "short_hours": 22,
      "peak_at": "2026-10-08T16:00:00+09:00", "lat": 35.1478376, "lon": 126.9200208 }
  ]
}
```
- `lots` 는 모자란 적이 있는 주차장만, 많이 모자란 순.
- **두 숫자가 다른 이유**: 반경 합계(가장 모자란 날 41면)는 "한 주차장이 모자라도 옆 주차장에 빈 면이 있으면 상쇄"한 값이고, 주차장별 값은 각자 가장 모자랐던 순간이라 다 더하면 훨씬 큽니다. 알림 문구는 합계(“반경 1km 에 장애인면 41면 추가 필요”), 상세 목록은 주차장별을 쓰는 걸 추천합니다.

---

### ⑧ 위반 TOP N `GET /api/admin/festivals/{id}/violations/top`

| 쿼리 파라미터 | 기본값 | 설명 |
|---|---|---|
| `phase` | `중` | `전` / `중` / `후` / `all`(→ DB 에는 `NULL` 로 전달) |
| `radius` | 1000 | |
| `limit` | 10 | |

```sql
SELECT * FROM api_festival_violation_top(:id, :phase, :radius, :limit);
```
```json
[
  { "rank": 1, "lot_id": 204, "name": "호남동 공영주차장", "district": "동구", "distance_m": 447,
    "disabled_spaces": 6, "violations": 11, "unhandled": 3, "top_type": "무표지주차",
    "lat": 35.1480873, "lon": 126.9114597 }
]
```

---

### ⑨ 위반 목록 / 실시간 피드 `GET /api/admin/violations` 🔒

| 쿼리 파라미터 | 기본값 | 설명 |
|---|---|---|
| `festivalId` | (전체) | 주면 그 축제 반경 안만 |
| `from`, `to` | (제한 없음) | 기간 (ISO 시각) |
| `status` | (전체) | `미처리` / `계도` / `과태료부과` / `오탐` |
| `radius` | 1000 | `festivalId` 있을 때만 의미 |
| `limit`, `offset` | 50, 0 | 페이지 나누기 |

```sql
SELECT * FROM api_violation_list(:festivalId, :from, :to, :status, :radius, :limit, :offset);
```
최신순. 실시간 피드는 `to = 지금`, `status = 미처리` 로 10초마다 다시 불러오면 됩니다 (②·③ 과 같은 주기).

```json
[
  { "violation_id": 3163, "detected_at": "2026-10-10T18:23:00+09:00",
    "lot_id": 163, "lot_name": "자연생활주차장", "slot_no": 1, "distance_m": 330,
    "plate_number": "145허2724", "violation_type": "무표지주차", "status": "과태료부과",
    "detected_by": "dummy", "image_path": null, "lat": 35.1503431, "lon": 126.9195223,
    "video_path": null, "ended_at": "2026-10-10T18:51:00+09:00", "ongoing": false, "duration_min": 28 }
]
```
- `slot_no` = 그 주차장의 몇 번째 장애인면인지
- `ended_at` = 위반 종료(출차) 시각, `null` 이면 아직 진행 중. `ongoing` 은 기준 시각(`to`, 없으면 지금)에 아직 위반 중인지
- `duration_min` = 위반 시간(분). 진행 중이면 기준 시각까지. "지금 진행 중인 위반" 화면은 `ongoing = true` 만 보여 주면 됩니다
- 더미 위반은 발생 후 5~90분 뒤 종료로 넣어 두었습니다
- `detected_by`: `dummy`(더미) / `ai`(번호판 인식) / `officer`(단속원 직접 입력)
- 더미 차량번호는 형식만 맞춘 가짜입니다.

---

### ⑩ 위반 등록 `POST /api/violations` (AI → 백엔드 → DB)

```json
// 요청 본문
{ "lot_id": 163, "slot_no": 1, "detected_at": "2026-10-10T18:20:00+09:00",
  "plate_number": "12가3456", "violation_type": "무표지주차",
  "detected_by": "ai", "image_path": "captures/2026/10/10/xxx.jpg",
  "video_path": "videos/2026/10/10/xxx.mp4" }
```
```sql
SELECT api_violation_create(:lot_id, :slot_no, :detected_at, :plate_number, :violation_type, :detected_by, :image_path, :video_path);
-- 참고: 지금(시연 준비)은 AI 결과를 파일로 한꺼번에 넣어요 → docs/AI_EVENTS.md
```
`image_path`, `video_path` 는 없으면 생략(null) 가능.
```json
// 응답 201
{ "violation_id": 9030 }
```
DB 가 거절하는 경우 → 400 으로 돌려주세요.
- 없는 주차장/면 번호 (`lot_id`, `slot_no` 조합이 `disabled_space` 에 없음)
- `violation_type` 이 `무표지주차` / `표지부당사용` / `주차방해` 가 아님
- `detected_by` 가 `ai` / `officer` 가 아님

AI 팀과 정할 것: 카메라 ↔ (`lot_id`, `slot_no`) 매핑표, 이미지·영상 저장 위치.

#### 지아이랩(지아이파킹) 이벤트 코드와 대응
멘토님이 공유한 지아이파킹 DB(`tbl_event_data.ev_cd`)와 우리 `violation_type` 의 대응입니다. 지아이랩 데이터를 옮기거나 비교할 때 쓰세요.

| ev_cd | 지아이파킹 | 우리 `violation_type` |
|---|---|---|
| 1 | 불법주차(미등록차량) | `무표지주차` |
| 2 | 불법주차(장애인미탑승) | `표지부당사용` |
| 3 | 스티커 불법 사용 | `표지부당사용` |
| 5 | 물건적재 | `주차방해` |
| 6 | 이중주차 | `주차방해` |
| 4 | 위험상황 | (범위 밖, 멘토링에서 낙상 탐지 불필요로 정함) |

처리 결과 `ev_action`(0 계도 / 1 단속 / 2 과태료부과)은 우리 `status`(`계도` / `과태료부과`)에, 종료·출차 시각 `ev_end_date`·`ev_exit_date` 는 `ended_at` 에, 영상 경로 `ev_mov_path` 는 `video_path` 에 해당합니다.

---

### ⑩-2 위반 종료 `PATCH /api/violations/{violationId}/end` (AI → 백엔드 → DB)

```json
// 요청 본문 (생략하면 지금 시각)
{ "ended_at": "2026-10-10T18:32:00+09:00" }
```
```sql
SELECT * FROM api_violation_end(:violationId, :ended_at);   -- 시각 생략: api_violation_end(:violationId)
```
- 응답: `{ "violation_id": 9030, "detected_at": "...", "ended_at": "...", "duration_min": 12 }`
- 0행이면 없는 번호 → 404, 종료 시각이 발생 시각보다 빠르면 DB 오류 → 400

---

### ⑪ 위반 처리 `PATCH /api/admin/violations/{violationId}` 🔒

```json
{ "status": "과태료부과", "memo": "현장 단속" }
```
```sql
SELECT * FROM api_violation_set_status(:violationId, :status, :userId, :memo);
-- userId = 로그인 토큰에 든 사용자 번호(⑬ 로그인 결과의 user_id). memo 는 생략 가능
```
- `status`: `확인중`(현장 확인 시작) / `정상이용`(등록 차량·위반 아님) / `계도` / `과태료부과` / `오탐`, 잘못 누른 걸 되돌릴 땐 `미처리` (처리 시각·처리자·메모가 지워짐). `확인중`·`정상이용` 은 2026-12-19 추가
- 상태를 바꿀 때마다 처리 기록(㉒)에 한 줄씩 자동으로 남아요.
- 0행이면 없는 번호 → 404, 허용 안 되는 상태값이면 DB 오류 → 400
- `viewer`(조회 전용) 계정이거나 없는·비활성 사용자면 DB 오류(SQLSTATE `42501`) → 403. 백엔드에서 role 을 먼저 확인해도 되고, DB 가 한 번 더 막아 줍니다.
- 응답: `{ "violation_id": 3163, "status": "과태료부과", "handled_at": "2026-12-24T18:40:12+09:00", "handled_by": 1, "handled_by_name": "김단속", "handle_memo": "현장 단속" }`
- 예전처럼 `api_violation_set_status(:violationId, :status)` 두 개만 넘겨도 됩니다 (처리자 없이 기록).

---

### ⑪-2 위반 상세 `GET /api/admin/violations/{violationId}` 🔒

```sql
SELECT * FROM api_violation_detail(:violationId);   -- 0행이면 404
```
```json
{ "violation_id": 3163, "detected_at": "2026-10-10T18:23:00+09:00", "ended_at": "2026-10-10T19:39:00+09:00",
  "ongoing": false, "duration_min": 76, "violation_type": "무표지주차", "plate_number": "145허2724",
  "detected_by": "dummy", "status": "계도", "handled_at": "…", "handled_by": 1, "handled_by_name": "김단속",
  "handle_memo": "현장 계도", "image_path": null, "video_path": null,
  "lot_id": 163, "lot_name": "자연생활주차장", "slot_no": 1, "district": "동구", "category": "민영",
  "address": "광주광역시 동구 서석로 85번길 16", "disabled_spaces": 1, "lat": 35.1503431, "lon": 126.9195223,
  "festival_id": 2, "festival_name": "금남로 차 없는 거리 걷자잉", "festival_distance_m": 232,
  "confidence": 87, "device_id": "CAM-0163" }
```
- `confidence` = AI 신뢰도 % (0~100), `device_id` = 찾은 장비 (㉕ 장비 목록의 `device_id`). 단속원이 직접 등록한 위반이면 둘 다 null 일 수 있음. **2026-12-19 추가** (`sql/10_violation_detail.sql`, 결과 맨 뒤 두 칸이라 앞 칸은 그대로) → 백엔드에서 violation 테이블을 따로 붙이던 코드는 빼도 됩니다.
- `festival_*` = 위반 날짜가 전·중·후 기간에 드는 축제 중 가장 가까운 곳 (2km 안, 없으면 null)
- `image_path`, `video_path` 를 화면에 띄우는 방법(파일을 어디 둘지)은 [INTEGRATION.md](INTEGRATION.md) 의 "증거 파일" 참고

---

### ⑫ 내 주변 주차장 `GET /api/parking/nearby` (대민)

| 쿼리 파라미터 | 필수 | 기본값 |
|---|---|---|
| `lat`, `lon` | ✔ | |
| `radius` | | 500 |
| `at` | | 지금 |
| `limit` | | 30 |

```sql
SELECT * FROM api_parking_nearby(:lat, :lon, :radius, :at, :limit);
```
```json
[
  { "lot_id": 215, "name": "금남로 1가 입구 공영주차장", "category": "공영", "fee_type": "유료",
    "address": "광주광역시 동구 금남로 250-3", "distance_m": 94,
    "total_spaces": 18, "disabled_spaces": 1, "disabled_free": 1,
    "general_occupancy": 1.000, "status": "여유", "lat": 35.1474303, "lon": 126.9187632 }
]
```

---

### ⑬ 로그인 `POST /api/auth/login`

```json
{ "login_id": "admin", "password": "••••••••" }
```
```sql
SELECT * FROM api_login(:login_id, :password, :client_ip);
```
항상 1행이 오고 `result` 로 결과를 알려 줍니다.

| result | 뜻 | 백엔드 응답 |
|---|---|---|
| `ok` | 성공. `user_id, login_id, name, role, org_id, org_name, must_change_password` 채워짐 | 200 + 세션/JWT 발급 |
| `wrong_password`, `no_user` | 아이디·비밀번호 틀림 | 401 "아이디 또는 비밀번호가 틀립니다" (둘을 구분해서 보여주지 않기) |
| `locked` | 5번 연속 틀려서 10분 잠김. `locked_until` 에 풀리는 시각 | 423 또는 401 |
| `inactive` | 관리자가 비활성화한 계정 | 403 |

- 비밀번호는 DB 안에서 bcrypt 로 확인하고, 원문·해시는 백엔드로 나가지 않습니다. 백엔드는 비밀번호를 로그에 남기지만 않으면 됩니다.
- `must_change_password = true` 면 (관리자가 만들어 준 임시 비밀번호) 비밀번호 변경 화면으로 보내 주세요.
- `role`: `admin`(계정 관리 가능) / `officer`(공무원: 위반 처리 가능) / `viewer`(조회만). 🔒 API 마다 필요한 role 을 백엔드가 확인합니다.
- 로그인 성공·실패는 모두 `login_log` 에 자동으로 남습니다.

### ⑬-2 비밀번호 변경 `POST /api/auth/password` 🔒
```sql
SELECT api_user_change_password(:user_id, :old_password, :new_password);  -- true 성공 / false 지금 비밀번호 틀림
```
새 비밀번호가 8자 미만이면 DB 오류 → 400.

### ⑭ 계정 관리 (admin 만)
```sql
SELECT * FROM api_user_list();                                    -- 목록 (비밀번호 해시는 안 나감)
SELECT api_user_create(:login_id, :temp_password, :name, :role, :org_id, :email, :phone);  -- 새 user_id
SELECT api_user_update(:user_id, p_role => 'viewer');             -- 바꿀 항목만 이름으로 넘기기, p_is_active => false 로 비활성화
SELECT api_user_update(:user_id, p_email => '', p_phone => '', p_org_id => 0);  -- 비우기: 이메일·전화 '' , 기관 0 → NULL (null 은 '안 바꿈')
SELECT api_user_reset_password(:user_id, :temp_password);         -- 임시 비밀번호 + 잠금 해제
SELECT * FROM api_org_list();  SELECT api_org_create(:name, :district);
SELECT * FROM api_login_log(:user_id, 100);                       -- user_id NULL 이면 전체
```
- `login_id` 는 영문·숫자·`_.-` 3~30자. 이미 있는 아이디면 DB 오류(unique) → 409.

### ⑮ 알림 🔒
```sql
SELECT api_notification_unread_count();                  -- 종 배지 숫자. 10~30초마다 불러도 가벼움
SELECT * FROM api_notification_list(:unread_only, 50, 0); -- 최신순
SELECT api_notification_read(:notification_id, :user_id); -- 하나 읽음. 첫 인자 NULL 이면 전부 읽음. 바뀐 개수 반환
```
```json
[ { "notification_id": 1, "type": "violation", "title": "[무표지주차] 자연생활주차장 1번 면",
    "body": "AI 감지", "created_at": "2026-12-24T18:03:00+09:00",
    "is_read": false, "read_at": null, "read_by_name": null,
    "violation_id": 9030, "festival_id": null, "lot_id": 163, "lat": 35.15, "lon": 126.91 } ]
```
- `body` 에는 **차량번호를 넣지 않습니다** (여럿이 같이 보는 화면이라. 번호는 ⑪-2 상세에서만). `AI 감지` / `단속원 감지`, 적재물이면 `적재물(물건) 방치 · AI 감지`. 2026-12-19 변경(`sql/11_notice_no_plate.sql`) → 백엔드에서 번호를 지우던 코드는 빼도 됩니다.
- **위반 알림은 자동**입니다. ⑩ 으로 AI·단속원이 위반을 등록하면 DB 가 알림을 만듭니다 (더미 위반은 알림 없음).
- 관제 화면을 여럿이 같이 보는 구조라 "읽음"은 알림당 한 번이고, 누가 읽었는지(`read_by_name`)를 남깁니다.
- ⑮-2 장애인면 부족 같은 알림은 백엔드가 판단해서 `SELECT api_notification_create('shortage', :title, :body, :festival_id, :lot_id);`
- `type`: `violation` / `shortage` / `system`

### ⑯ 일별 KPI `GET /api/admin/kpi/daily` 🔒

| 쿼리 파라미터 | 기본값 | 설명 |
|---|---|---|
| `festivalId` | (전체) | 주면 그 축제 반경 안 주차장만 |
| `from`, `to` | 최근 7일 | 한국 날짜 (`2026-10-09`) |
| `radius` | 1000 | |

```sql
SELECT * FROM api_kpi_daily(:festivalId, :from, :to, :radius);
```
```json
[ { "day": "2026-10-10", "violations": 102, "no_sign": 77, "sign_misuse": 15, "obstruction": 10,
    "unhandled": 29, "warned": 26, "fined": 42, "false_alarm": 5,
    "handled_rate": 71.6, "avg_duration_min": 50.3 } ]
```
- 위반이 없는 날도 0 으로 한 줄씩 나옵니다 (표·차트에 날짜 빠짐 없음).
- `handled_rate` = (계도+과태료+오탐) ÷ 전체 × 100, `avg_duration_min` = 끝난 위반의 평균 위반 시간(분)
- 범정부 오피스 보고서의 "기간 중 위반·처리 현황" 표에 그대로 쓸 수 있습니다.

---

### ⑰ 점유 기록 넣기 `POST /api/occupancy` (센서/카메라 집계 → 백엔드 → DB, 1분마다)

주차장마다 1분에 한 번, 그 순간의 점유 상태를 보냅니다.

```json
// 요청 본문
{ "lot_id": 229, "observed_at": "2026-10-10T18:37:00+09:00",
  "general_occupancy": 0.92, "disabled_occupied": 1, "disabled_demand": 2 }
```
```sql
SELECT * FROM api_occupancy_upsert(:lot_id, :observed_at, :general_occupancy, :disabled_occupied, :disabled_demand);
```
```json
// 응답 201
{ "lot_id": 229, "observed_at": "2026-10-10T18:37:00+09:00" }
```
- `observed_at` 은 **분 단위로 내려서** 저장합니다 (18:37:42 → 18:37:00). 같은 주차장·같은 분에 다시 보내면 덮어써서 중복이 생기지 않습니다 (네트워크 재전송 OK).
- `disabled_demand` 는 모르면 빼도 됩니다 (= `disabled_occupied` 로 저장). 장애인면 수는 DB 의 주차장 정보 값을 씁니다.
- 0행이면 없는 주차장 → 404. `general_occupancy` 가 0~1 밖이거나 `disabled_occupied` 가 장애인면 수보다 크면 DB 오류 → 400.
- 이렇게 들어간 기록은 `is_dummy = false` 로 표시돼 더미와 구분됩니다.

---

### ⑱ 주차장 × 1시간 점유율 표 `GET /api/admin/festivals/{id}/lots/hourly` 🔒

백엔드 main 에 있는 더미 `GET /api/v1/stats/hourly-matrix` 를 진짜 데이터로 바꿀 때 쓰는 함수입니다.
(`device_id` → `lot_id`, `hour_start` → `hour_start`, `actual_utilization_rate`(0~100) → `general_occupancy_pct`)

| 쿼리 파라미터 | 필수 | 기본값 | 설명 |
|---|---|---|---|
| `from`, `to` | ✔ | | 기간 (`from` 이상 `to` 미만). 최대 31일 |
| `radius` | | 1000 | |

```sql
SELECT * FROM api_lot_hourly(:id, :from, :to, :radius);
-- 축제 말고 주차장 번호로 고르기: api_lot_hourly(NULL, :from, :to, p_lot_ids => ARRAY[66, 86])
```
```json
[ { "lot_id": 66, "lot_name": "양림동 공영주차장", "distance_m": 166, "hour_start": "2026-12-24T17:00:00+09:00",
    "general_occupancy_pct": 99.7, "disabled_spaces": 1, "disabled_occupied": 0.8,
    "disabled_occupancy_pct": 81.7, "disabled_demand": 0.9, "samples": 60 } ]
```
- 가까운 주차장 순 → 시각 순. 양림 크리스마스 12/24 하루·반경 500m 는 384행입니다.
- `samples` = 그 1시간에 들어온 기록 수 (1분 기록 60, 더미 1시간 기록 1)

---

### ⑲ 데이터 기간·건수 `GET /api/data-info`

```sql
SELECT * FROM api_data_info();   -- 약 0.2초. 화면 열 때 한 번만
```
```json
{ "server_time": "2026-12-17T20:41:00+09:00",
  "occupancy_from": "2026-09-01T00:00:00+09:00", "occupancy_to": "2027-01-31T23:00:00+09:00",
  "occupancy_rows": 3196632, "real_occupancy_last": null,
  "violations_total": 9040, "violations_ai": 11, "violations_officer": 0,
  "ai_violation_last": "2026-12-24T18:58:00+09:00",
  "festivals": 23, "parking_lots": 1762, "disabled_spaces": 1601 }
```
- 프론트 "시연 시각" 입력칸의 범위·기본값, 백엔드 상태 확인 화면에 쓰세요.
- `real_occupancy_last` 가 `null` 이면 아직 센서·시뮬레이터 데이터가 한 번도 안 들어온 것(더미만 있음).
- `occupancy_rows` 는 빠르게 세느라 대략값입니다.

---

### ⑳ 관리 구역 목록 `GET /api/admin/festivals/{id}/zones?at=&radius=500` 🔒

```sql
SELECT * FROM api_festival_zones(:id, :at, :radius);   -- radius 기본 500
```
- 축제 반경 안 주차장 전체, **확인 우선순위 높은 순** (같으면 가까운 순). 양림 크리스마스 17곳, 충장 86곳, 외곽 축제 3개(고싸움놀이·무등산 인문·서창억새)는 0행.
- `priority` = 미처리 × 3 + 확인중 × 1 + 최근 30분 안 탐지면 2 (프론트 시안 규칙)
- 칸: `lot_id, name, category, district, distance_m, disabled_spaces, disabled_estimated, disabled_occupied, disabled_free, disabled_demand, additional_needed, status(부족/혼잡/여유/정보없음), observed_at, violations_today, unconfirmed(미처리), in_progress(확인중), recent_30min, priority, devices, devices_issue, lat, lon`
- 예 (양림 12/24 18:30): `{"lot_id": 66, "name": "양림동 공영주차장", "distance_m": 166, "disabled_spaces": 1, "disabled_occupied": 1, "disabled_demand": 2, "additional_needed": 1, "status": "부족", "devices": 2, "devices_issue": 0, ...}`

### ㉑ 위반 의심 목록 `GET /api/admin/festivals/{id}/detections?day=2026-12-24&at=&radius=500` 🔒

```sql
SELECT * FROM api_festival_detections(:id, :day, :at, :radius);   -- id 가 NULL 이면 전체 주차장
```
- 그날 0시 ~ `at`(없으면 하루 전체), **최근 것부터**. `number` = 그날 시각 순서 번호(1부터, 프론트 "탐지 #N")
- 칸: `violation_id, number, detected_at, detected_time('HH:MI'), lot_id, lot_name, slot_no, device_id, violation_type, confidence(AI 신뢰도 %, 단속원 등록이면 null), status, plate_number, detected_by, image_path, video_path, ended_at, ongoing, duration_min, handled_at, handle_memo`
- 프론트 `type_index`/`result_index` 대신 `violation_type`·`status` 글자를 그대로 쓰면 돼요.

### ㉒ 처리 기록 `GET /api/admin/violations/{id}/logs` · 메모 `POST /api/admin/violations/{id}/logs` 🔒

```sql
SELECT * FROM api_violation_log(:violationId);                       -- 기록된 순서
SELECT * FROM api_violation_add_memo(:violationId, :userId, :memo);  -- 상태는 그대로, 메모만
```
- 기록은 자동으로 쌓여요: 위반 등록 → `AI 위반 의심 탐지`, ⑪ 상태 변경 → `현장 확인 시작` / `확인 완료 · 계도` / `미처리로 되돌림`
- 칸: `log_id, at, action, status, user_id, user_name, memo, is_dummy`
- 메모: viewer·없는 사용자 → `42501`(403), 빈 메모 → `22023`(400), 없는 위반 → 0행(404)

### ㉓ 일별 요약 `GET /api/admin/festivals/{id}/daily-summary?from=&to=&radius=500` 🔒

```sql
SELECT * FROM api_festival_daily_summary(:id, :from, :to, :radius);   -- 기간 생략 = 축제 기간 전체
```
- 하루 = 한 줄: `day, total, unreviewed(미처리), in_progress(확인중), completed(정상이용+계도+과태료+오탐), hourly_counts(0~23시 24칸), zone_counts({"주차장번호": 건수})`
- 프론트 `hourly_counts` 는 09~22시 14칸 → 파이썬 `row["hourly_counts"][9:23]`
- 예: `{"day": "2026-12-24", "total": 10, "unreviewed": 3, "in_progress": 2, "completed": 5, "hourly_counts": [0,0,…,1,1,0,1,…], "zone_counts": {"66": 2, "86": 2, "112": 1}}`

### ㉔ 지역별 합계 `GET /api/admin/stats/districts?from=&to=` 🔒

```sql
SELECT * FROM api_violation_by_district(:from, :to);   -- 기간 생략 = 최근 4주
```
- 서비스 중인 지역마다 1줄. 지금은 5개 구 5줄 (동·서·남·북·광산 순, 지역을 추가하면 늘어남 → [EXTENSION.md](EXTENSION.md)): `district, total, unreviewed, in_progress, completed`

### ㉕ 장비 `GET /api/admin/devices?festivalId=&at=&radius=500` · `GET /api/admin/devices/{deviceId}` 🔒

```sql
SELECT * FROM api_device_list(:festivalId, :at, :radius, NULL);    -- festivalId NULL = 전체 205대
SELECT * FROM api_device_list(NULL, :at, 500, :deviceId);          -- 장비 1대 상세
```
- ⚠️ **장비는 더미**예요 (실제 데이터 없음). 축제 500m 안 장애인면 있는 주차장마다 AI 카메라 1대(`CAM-0066`) + 약 40% 는 차량 감지 센서(`SNS-0066`).
- `is_real = true` 인 장비는 **`CAM-0066` 양림동 공영주차장 1대뿐** = 실제 AI(지아이랩 시연 영상) 위반 결과가 들어오는 카메라. 시연 때 "이 카메라에서 AI 가 잡은 위반"으로 보여 주기.
- 칸: `device_id, device_type, installed_on, is_real, memo, lot_id, lot_name, district, distance_m, status, last_received_at, hourly_statuses(최근 6시간, 오래된→최근), lat, lon`
- `status`: `ok` 정상 / `warn` 확인 필요 / `unk` 상태 미확인 / `null` 설치 전 (프론트 값과 같음)
- 위반에도 `device_id` 가 붙어요 (그 주차장 카메라). 새 위반이 들어오면 자동으로 붙음.
- 실제 장비 신호가 생기면 `device_status_log(device_id, observed_at, status)` 에 넣으면 더미 대신 그 값을 씀.

### ㉖ 사전 준비 체크리스트 `GET /api/admin/festivals/{id}/checklist` · `PUT …/checklist/{itemNo}` 🔒

```sql
SELECT * FROM api_festival_checklist(:id);                                   -- 항상 6줄
SELECT * FROM api_festival_checklist_set(:id, :itemNo, :checked, :userId);   -- checked = true/false
```
- 항목 6개(프론트와 같음): 1 관리 대상 주차구역 확정, 2 기존 장비 작동 사전 점검, 3 미설치 구역 장비 설치 요청, 4 안내 표지·노면 표시 정비, 5 유관부서(교통·경찰) 협조 요청, 6 현장 확인 동선 확정
- 서버에 저장돼서 다른 공무원도 같은 상태를 봐요. 칸: `item_no, label, checked, checked_by, checked_by_name, checked_at`
- viewer·없는 사용자 → `42501`(403), 없는 축제 → 0행(404), 없는 항목 번호 → `23503`(400)

### ㉗ 지난 회차 위반 수 `GET /api/admin/festivals/{id}/past-counts?radius=500` 🔒 (더미)

```sql
SELECT * FROM api_festival_past_counts(:id, :radius);   -- radius 기본 500
```
- ⚠️ 작년 자료가 없어서 **"작년에도 같은 축제가 같은 날짜에 열렸다"고 가정한 더미**예요 (`is_dummy` 항상 true).
- 반경 안 주차장 전체, 많은 순. 칸: `lot_id, name, distance_m, disabled_spaces, past_count, past_start, past_end(올해 기간 - 1년), is_dummy`
- 예 (양림 크리스마스): `{"lot_id": 86, "name": "사직동 공영주차장", "past_count": 23, "past_start": "2025-12-01", "past_end": "2025-12-31"}`, 17곳 합계 152건
- 프론트 `past_counts` = `[{"zone_id": lot_id, "count": past_count}, …]`

### 그 밖에 바뀐 것 (09)
- 축제에 `short_name`(약칭) 칸 추가 — 예: 23번 `양림 크리스마스`, 11번 `충장축제`. ① `api_festival_list` 맨 뒤 칸에도 `short_name` 이 나와요 (12/19 추가, 기존 칸 순서 그대로)
- ⑯ `api_kpi_daily` 맨 뒤에 `in_progress`(확인중), `normal_use`(정상이용) 칸 추가, 처리율 = (정상이용+계도+과태료+오탐)/전체. 기존 칸은 그대로
- 더미 위반 중 일부가 `확인중`(미처리의 약 1/4), `정상이용`(오탐의 약 절반)으로 바뀜 → 화면에서 새 상태가 보이게

---

## 3. 공통 에러 응답 (제안)

```json
{ "error": "NOT_FOUND", "message": "축제를 찾을 수 없습니다" }
```
| 상황 | 코드 |
|---|---|
| 없는 축제 / 위반 번호 | 404 |
| 파라미터 형식 오류, DB 제약 위반 (잘못된 상태값 등) | 400 |
| 로그인 안 한 사용자가 🔒 API 호출 | 401 |
| 로그인했지만 권한(role) 부족 | 403 |

## 4. 성능 참고 (로컬, 충장축제 반경 1km 기준)

| 함수 | 시간 |
|---|---|
| ② KPI, ③ 지도, ⑧ TOP, ⑨ 목록, ⑫ 주변 | 50ms 이하 |
| ④ 전·중·후, ⑤ 시간대별, ⑥ 날짜별, ⑦ 주차장별 부족 | 약 0.15~0.4초 (1분 기록이 있는 10/10 포함. 1시간 기록만 있는 기간은 0.1초 이하) |
| `festival_shortage` 합계 | 약 0.15초 |
| 비엔날레처럼 70일짜리 축제의 ④~⑥ | 약 0.2~0.3초 |

②·③·⑨·⑫ 는 10초마다 불러도 충분히 빠릅니다. ④~⑦ 은 지난 데이터라 값이 잘 안 바뀌므로 백엔드에서 10분 정도 캐시해도 됩니다.

## 5. 아직 정해지지 않은 것

- 실제 운영 때 점유 데이터를 어디서 받을지 (지금은 더미). 받게 되면 ⑰ `api_occupancy_upsert` 로 1분마다 넣으면 API 는 그대로 동작합니다.
- 실제로 모든 주차장이 1분마다 쌓이면 ④~⑦ 이 계산할 행이 60배가 되어 느려질 수 있습니다. 그때는 1시간 요약 테이블을 따로 만들어 주기적으로 채우는 방식으로 바꿀 예정입니다 (API 응답 모양은 그대로).
- 다가오는 축제의 "예측" 은 아직 없습니다. 지금 ⑦ 은 지난 기록(더미) 기준이라, 예측 모델이 생기면 같은 응답 모양으로 함수만 추가할 예정입니다.
- 엔드포인트 경로와 세션/JWT 방식은 백엔드팀이 확정해 주세요. 계정·비밀번호 확인은 ⑬ DB 함수가 합니다.
