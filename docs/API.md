# 백엔드 API 명세 (초안)

DB 담당이 정리한 **"대시보드 화면에 필요한 데이터 → API → DB 함수"** 대응표입니다.
백엔드 프레임워크(Spring, FastAPI, Express …)와 상관없이 쓸 수 있도록, 계산은 전부 DB 함수(`sql/06_api.sql`)에 넣어 두었습니다.

> **백엔드가 할 일은 API 하나당 SQL 한 줄 실행 + 결과를 JSON 으로 돌려주기** 입니다.
> 엔드포인트 이름·경로는 제안이니 백엔드팀이 편하게 바꿔도 됩니다. 바꾸면 이 문서도 같이 고쳐 주세요.

## 0. 먼저 알아둘 것

### 접속
- 로컬: `localhost:5432`, DB `parking`, 사용자 `parking` (비밀번호는 README 참고)
- 6주차부터 가비아 서버로 옮깁니다. 접속 정보는 환경변수로 받아 주세요.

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

### 갱신 주기: 1분
- **점유 기록**(주차장별 일반면 점유율·장애인면 사용 수)은 주차장마다 **1분에 1행**씩 쌓는 것을 기준으로 합니다. 센서/카메라 쪽은 ⑬ `api_occupancy_upsert` 를 1분마다 호출하면 됩니다.
- **위반 기록**은 AI 가 찾는 즉시 ⑩ 으로 넣습니다.
- **프론트(또는 백엔드)는 ② KPI, ③ 지도, ⑨ 위반 피드, ⑫ 주변 주차장을 1분마다 다시 불러와 주세요.** 1분보다 자주 불러도 값이 안 바뀝니다.
- ①, ④~⑧ 은 지난 기간 통계라 1분마다 부를 필요가 없습니다. 화면을 열 때·축제/반경을 바꿀 때만 부르거나 10분 정도 캐시하세요.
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
| ⑪ | 위반 처리 (계도/과태료/오탐) | `PATCH /api/admin/violations/{violationId}` | `api_violation_set_status` |
| ⑬ | 점유 기록 넣기 (센서/AI 가 1분마다 호출) | `POST /api/occupancy` | `api_occupancy_upsert` |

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
최신순. 실시간 피드는 `to = 지금`, `status = 미처리` 로 1분마다 다시 불러오면 됩니다 (②·③ 과 같은 주기).

```json
[
  { "violation_id": 3163, "detected_at": "2026-10-10T18:23:00+09:00",
    "lot_id": 163, "lot_name": "자연생활주차장", "slot_no": 1, "distance_m": 330,
    "plate_number": "145허2724", "violation_type": "무표지주차", "status": "과태료부과",
    "detected_by": "dummy", "image_path": null, "lat": 35.1503431, "lon": 126.9195223 }
]
```
- `slot_no` = 그 주차장의 몇 번째 장애인면인지
- `detected_by`: `dummy`(더미) / `ai`(번호판 인식) / `officer`(단속원 직접 입력)
- 더미 차량번호는 형식만 맞춘 가짜입니다.

---

### ⑩ 위반 등록 `POST /api/violations` (AI → 백엔드 → DB)

```json
// 요청 본문
{ "lot_id": 163, "slot_no": 1, "detected_at": "2026-10-10T18:20:00+09:00",
  "plate_number": "12가3456", "violation_type": "무표지주차",
  "detected_by": "ai", "image_path": "captures/2026/10/10/xxx.jpg" }
```
```sql
SELECT api_violation_create(:lot_id, :slot_no, :detected_at, :plate_number, :violation_type, :detected_by, :image_path);
```
```json
// 응답 201
{ "violation_id": 9030 }
```
DB 가 거절하는 경우 → 400 으로 돌려주세요.
- 없는 주차장/면 번호 (`lot_id`, `slot_no` 조합이 `disabled_space` 에 없음)
- `violation_type` 이 `무표지주차` / `표지부당사용` / `주차방해` 가 아님
- `detected_by` 가 `ai` / `officer` 가 아님

AI 팀과 정할 것: 카메라 ↔ (`lot_id`, `slot_no`) 매핑표, 이미지 저장 위치.

---

### ⑪ 위반 처리 `PATCH /api/admin/violations/{violationId}` 🔒

```json
{ "status": "과태료부과" }
```
```sql
SELECT * FROM api_violation_set_status(:violationId, :status);
```
- 0행이면 없는 번호 → 404, 허용 안 되는 상태값이면 DB 오류 → 400
- 응답: `{ "violation_id": 3163, "status": "과태료부과" }`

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

### ⑬ 점유 기록 넣기 `POST /api/occupancy` (센서/카메라 집계 → 백엔드 → DB, 1분마다)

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

## 3. 공통 에러 응답 (제안)

```json
{ "error": "NOT_FOUND", "message": "축제를 찾을 수 없습니다" }
```
| 상황 | 코드 |
|---|---|
| 없는 축제 / 위반 번호 | 404 |
| 파라미터 형식 오류, DB 제약 위반 (잘못된 상태값 등) | 400 |
| 로그인 안 한 사용자가 🔒 API 호출 | 401 |

## 4. 성능 참고 (로컬, 충장축제 반경 1km 기준)

| 함수 | 시간 |
|---|---|
| ② KPI, ③ 지도, ⑧ TOP, ⑨ 목록, ⑫ 주변 | 50ms 이하 |
| ④ 전·중·후, ⑤ 시간대별, ⑥ 날짜별, ⑦ 주차장별 부족 | 약 0.15~0.4초 (1분 기록이 있는 10/10 포함. 1시간 기록만 있는 기간은 0.1초 이하) |
| `festival_shortage` 합계 | 약 0.15초 |
| 비엔날레처럼 70일짜리 축제의 ④~⑥ | 약 0.2~0.3초 |

②·③·⑨·⑫ 는 1분마다 부르는 것을 기준으로 해도 충분히 빠릅니다. ④~⑦ 은 지난 데이터라 값이 잘 안 바뀌므로 백엔드에서 10분 정도 캐시해도 됩니다.

## 5. 아직 정해지지 않은 것

- 실제 운영 때 점유 데이터를 어디서 받을지 (지금은 더미). 받게 되면 ⑬ `api_occupancy_upsert` 로 1분마다 넣으면 API 는 그대로 동작합니다.
- 실제로 모든 주차장이 1분마다 쌓이면 ④~⑦ 이 계산할 행이 60배가 되어 느려질 수 있습니다. 그때는 1시간 요약 테이블을 따로 만들어 주기적으로 채우는 방식으로 바꿀 예정입니다 (API 응답 모양은 그대로).
- 다가오는 축제의 "예측" 은 아직 없습니다. 지금 ⑦ 은 지난 기록(더미) 기준이라, 예측 모델이 생기면 같은 응답 모양으로 함수만 추가할 예정입니다.
- 엔드포인트 경로·인증 방식은 백엔드팀이 확정해 주세요.
