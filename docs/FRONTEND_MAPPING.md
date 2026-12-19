# 프론트 화면 ↔ DB 대응표

Frontend [PR #1](https://github.com/bigbrainparking/Frontend/pull/1) (Streamlit, `feature/frontend-review`) 의 화면과 임시 데이터(`mocks/*.json`, `docs/provisional_data_contract.md`)를
DB 에 이미 있는 것과 하나씩 맞춰 본 표입니다. 팀 회의 때 **"정할 것"** 칸을 보면서 정하면 돼요.

> 2026-12-19 기준. 프론트는 아직 DB·백엔드에 연결하지 않고 자체 더미 JSON 만 씁니다.
> 프론트 `data/repository.py` 의 조회 함수 8개를 백엔드 API 로 바꿔 끼우는 구조라서, 아래 표도 그 8개 기준으로 정리했어요.

## 12/19 결정·반영 (`sql/09_frontend.sql`)

| 항목 | 결정 | DB 함수 (API.md 번호) |
|---|---|---|
| 시연 기준 | 양림 크리스마스 **2026-12-24 18:00, 반경 500m** | 모든 API 에 `at` |
| 관리 구역 | **반경 500m 안 주차장 전체** (양림 17곳, 충장 86곳, 외곽 3개 축제는 0곳) | ⑳ `api_festival_zones` |
| 상태값 | `미처리 → 확인중 → 정상이용 / 계도 / 과태료부과 / 오탐` | ⑪, ㉒ 처리 기록 |
| 장비 | **더미**로 만듦 (205대). `CAM-0066` 양림동 공영주차장 1대만 실제 AI 카메라 | ㉕ `api_device_list` |
| 그 밖에 | 위반 의심 목록, 일별 요약, 지역별 합계, 체크리스트, 축제 약칭, AI 신뢰도 | ㉑ ㉓ ㉔ ㉖ |
| 지난 회차 위반 수 | "작년에도 같은 축제가 같은 날짜에 열렸다"고 가정한 **더미** | ㉗ `api_festival_past_counts` |
| 지도 | **카카오맵(진짜 지도)**. `lat`/`lon`, ③ GeoJSON 그대로 (coordinates 는 [경도, 위도]) | ③ `api_festival_map` |

아래 본문은 처음 비교한 내용이에요. 🔧 표시 중 위 표에 있는 것은 이제 DB 에 들어갔어요.

표시: ✅ DB 에 있음 · 🔧 DB 에 추가하면 됨 (DB 담당이 할 일) · 🎨 프론트가 DB 에 맞추면 됨 · ❓ 팀이 정할 것

---

## 0. 먼저 정해야 할 큰 것 4가지

| # | 차이 | 프론트 지금 | DB 지금 | 추천 |
|---|---|---|---|---|
| A | **축제** | 지어낸 축제 8개 (`f1`~`f8`, 예: 빛고을 국화축제, 상무 시민의 날) | 공공데이터 광주 축제 **23개** (`festival_id` 숫자) | 🎨 프론트가 ① `api_festival_list` 23개를 씀 |
| B | **기간·시연 시각** | 2026-09-01 ~ 11-30, 기준 시각 14:30 | 2026-09-01 ~ **2027-01-31**, 시연 = 양림 크리스마스 **12/24 18시** | 🎨 프론트 날짜 범위를 ⑲ `api_data_info` 로 받기 + 시연 프리셋에 12/24 18:00 추가 |
| C | **주차장 묶는 방법** | 축제마다 "관리 구역" 3~4곳 고정 (26곳) | 축제장에서 **반경**(500m·1km 등) 안의 모든 주차장 (충장 1km = 176곳) | ❓ → 🔧 DB 에 "관리 대상 구역" 표를 추가 (아래 2번) |
| D | **서비스 핵심 숫자** | 점유·빈 면·**추가 필요 면수**가 화면에 없음. 위반 의심 건수 중심 | 점유율·장애인면 수요·부족 면수가 핵심 (멘토링 때 정한 "반경 내 추가 필요 면수" 알림) | 🎨 프론트에 ② KPI 카드, ⑦ 추가 필요 면수를 넣기 (아래 9번) |

---

## 1. `get_scenario()` — 시연 기준

| 프론트 필드 | 뜻 | DB | 상태 |
|---|---|---|---|
| `min_date`, `max_date` | 고를 수 있는 날짜 | ⑲ `api_data_info` → `occupancy_from`, `occupancy_to` | ✅ |
| `default_date`, `reference_time` | 기본 기준일·시각 | 모든 API 의 `at` 파라미터 (예: `2026-12-24T18:00:00+09:00`) | 🎨 기본값을 12/24 18:00 으로 |
| `districts` | 5개 구 | 고정값 `동구, 서구, 남구, 북구, 광산구` (festival·parking_lot `district`) | ✅ |
| `presets` | 날짜 바로가기 5개 | 시연 시나리오 (INTEGRATION.md 4번) | ❓ 시연 시나리오 확정 후 |
| `detection_types` | 위반 유형 3개 | `violation_type` 3개 (아래 표) | ❓ 이름 맞추기 |
| `review_results` | 확인 결과 3개 | `status` (아래 5번) | ❓ |

**위반 유형 이름 맞추기**

| 프론트 | DB `violation_type` | 비고 |
|---|---|---|
| 표지 미확인 차량 주차 의심 | `무표지주차` | AI 가 등록 명단에 없는 차를 찾으면 이것 |
| 주차 방해 의심 (물건 적치) | `주차방해` | AI 적재물 탐지(박스·콘) |
| 구역선 침범·진입 방해 의심 | `주차방해` | DB 는 적치·이중주차·침범을 모두 `주차방해` 하나로 봄 |
| (없음) | `표지부당사용` | 표지는 있는데 본인 탑승 아님 → 사람이 확인해야 알 수 있음 |

추천: 화면 글자는 프론트 문구를 써도 되고, **값은 DB 3개 그대로** 주고받기. "구역선 침범"을 따로 세고 싶으면 DB 에 4번째 유형을 추가할게요. ❓

---

## 2. `list_festivals()`, `list_parking_zones()` — 축제·관리 구역

| 프론트 필드 | DB | 상태 |
|---|---|---|
| `id` (`"f1"`) | `festival_id` (숫자 1~23) | 🎨 문자로 바꿔 쓰거나 숫자 그대로 |
| `name`, `district`, `venue`, `start_date`, `end_date` | ① 같은 이름 | ✅ |
| `short_name` (약칭) | 없음 | 🔧 23개 약칭 칸 추가 (예: "충장 거리축제") |
| `map_x`, `map_y` (개략도 SVG 좌표) | `lat`, `lon` (진짜 위경도) | ❓ 아래 "지도" 참고 |
| 구역 `id`, `festival_id`, `name` | 주차장 `lot_id`, `name` + 축제와의 거리 `distance_m` | 🔧 관리 대상 구역 표 |
| 구역 `accessible_spaces` | `disabled_spaces` (+ 3% 추정이면 `disabled_estimated = true`) | ✅ |

**관리 대상 구역 (추천 🔧)**: 반경 안 주차장이 너무 많아서(충장 1km 176곳) 프론트 화면처럼 "축제별 3~5곳"을 보여 주려면 DB 에 표 하나가 필요해요.

```
festival_zone (festival_id, lot_id, zone_no, is_auto)
  기본값: 축제마다 가까운 순서로 "장애인면이 있는 공영주차장" 4곳 자동 선택
  공무원이 화면에서 구역을 더하거나 빼면 그대로 저장
```
→ 함수 `api_festival_zones(festival_id, at)` 로 구역별 장애인면·사용·빈 면·오늘 위반 수까지 한 번에 돌려주기.

**지도**: 프론트는 진짜 지도 대신 그림(SVG) 위에 점을 찍어요.
- 방법 1 (추천): 프론트가 `lat`/`lon` 으로 진짜 지도 사용 (Streamlit `st.map`, `pydeck`, `folium`). ③ `api_festival_map` GeoJSON 을 그대로 쓸 수 있음. 🎨
- 방법 2: 지금 그림을 유지하고, DB 가 위경도를 그림 좌표(0~1000)로 바꿔 `map_x`, `map_y` 로 같이 줌. 🔧 (광주 경계 기준으로 간단히 계산 가능)

---

## 3. `list_devices()`, `list_device_snapshots()` — 장비 (ADM-07 장비 현황)

DB 에 **장비 개념이 아직 없어요.** 지금은 AI 카메라 칸 ↔ 주차면 대응만 CSV(`data/manual/camera_zone_map.csv`)로 있습니다.

| 프론트 필드 | DB | 상태 |
|---|---|---|
| 장비 `id`, `zone_id`, `device_type`(AI 카메라/차량 감지 센서), `installed_on` | 없음 | 🔧 `device` 표 |
| 스냅샷 `status`(ok/warn/unk), `last_received_time`, `hourly_statuses` | 없음 | 🔧 `device_status` 표 + 더미 |

추가안 🔧:
```
device        (device_id 'CAM-0066-1', lot_id, slot_no, device_type, installed_on)
device_status (device_id, observed_at, status 'ok'/'warn'/'unk')  -- 1시간마다 1줄 (더미)
```
- AI 실제 카메라(양림동 공영주차장 1번 면)는 `CAM-…` 하나로 등록하고, 나머지 관리 구역은 더미 장비.
- `last_received_time` = 그 장비의 마지막 위반·점유 기록 시각으로 계산.
- 위반에도 `device_id` 칸을 붙여서 "탐지 장비"를 보여 줌.

❓ 장비 화면(ADM-07)을 시연에 넣을지 먼저 정하기. 안 넣으면 DB 는 안 만들어도 돼요.

---

## 4. `list_detections()` — 위반 의심 기록 (현장 관리 ADM-03, 상세 팝업)

| 프론트 필드 | DB | 상태 |
|---|---|---|
| `id` (`"f1-1009-3"`) | `violation_id` (숫자) | 🎨 |
| `date`, `detected_time` | `detected_at` 하나 (날짜+시각, KST) | 🎨 백엔드가 나눠 줘도 됨 |
| `festival_id` | ⑨ `api_violation_list(p_festival_id …)` 로 걸러서 조회 / 상세 ⑪-2 `festival_id` | ✅ |
| `zone_id` | `lot_id` (+ `slot_no` 면 번호) | ✅ (2번 관리 구역과 연결) |
| `device_id` | 없음 | 🔧 3번과 같이 |
| `number` (그날 화면 번호 1,2,3…) | 없음 | 🎨 프론트가 시각 순서로 매기면 됨 |
| `type_index` | `violation_type` | ✅ (1번 표) |
| `confidence_pct` (AI 신뢰도 %) | 없음 | 🔧 `violation.confidence` 칸. AI 04B 판단 결과의 확정 비율을 넣기 |
| `status` unc/prog/done, `result_index` | `status` 미처리/계도/과태료부과/오탐 | ❓ 5번 |
| `illustration` (그림용 차 색·위치) | 없음 | 🎨 시연 그림용이라 DB 불필요. 대신 `image_path`·`video_path` 로 진짜 캡처를 보여 주기 |
| `logs` (처리 기록 여러 줄) | `handled_at`·`handled_by`·`handle_memo` **한 번만** | 🔧 `violation_log` 표 |
| (프론트에 없음) | `plate_number` 차량번호, `ongoing`·`duration_min` 진행 중·위반 시간 | 🎨 공무원 상세 화면에 보여 주기 추천 |

**처리 기록 여러 줄 🔧**
```
violation_log (log_id, violation_id, at, action, user_id, memo)
  action 예: 'AI 탐지', '현장 확인 시작', '확인 완료·계도', '메모'
```
- AI 가 위반을 넣으면 'AI 탐지' 1줄 자동, 상태를 바꿀 때마다 1줄 자동 (트리거).
- 함수 `api_violation_log(violation_id)`, `api_violation_add_memo(violation_id, user_id, memo)`.

---

## 5. 확인 상태·결과 맞추기 ❓

| 프론트 | DB 지금 | 추천 DB (🔧) |
|---|---|---|
| `unc` 미확인 | `미처리` | `미처리` |
| `prog` 확인 중 | (없음) | **`확인중` 추가** |
| `done` + 정상 이용 확인 | (없음, `오탐`과 비슷) | **`정상이용` 추가** (등록 차량이었음 = 위반 아님) |
| `done` + 계도 안내 | `계도` | `계도` |
| (없음) | `과태료부과` | 그대로 둠 (프론트 결과 목록에 추가 🎨) |
| `done` + 오탐 판정 | `오탐` | `오탐` |

→ 상태 하나로 합치면: `미처리 → 확인중 → (정상이용 / 계도 / 과태료부과 / 오탐)`.
처리율·KPI(⑯ `api_kpi_daily`)도 이 기준으로 고칠게요.

---

## 6. `list_daily_summaries()` — 일별 집계 (운영 결과 ADM-06, 전체 통계 ADM-08)

| 프론트 필드 | DB | 상태 |
|---|---|---|
| `date`, `festival_id`, `total` | ⑯ `api_kpi_daily(festival_id, from, to)` → `day`, `violations` | ✅ |
| `unreviewed`, `completed` | `unhandled`, `warned + fined + false_alarm` | ✅ (5번 정하면 칸 이름 조정) |
| `hourly_counts` (09~22시 14칸) | ⑤ `api_festival_hourly` 는 **하루 평균**만 있음 | 🔧 날짜별·시간별 건수 칸 추가 |
| `zone_counts` (구역별 건수) | ⑧ `api_festival_violation_top` 은 **기간 전체** 합계 | 🔧 날짜별 구역별 건수 (2번 관리 구역 기준) |

추가안 🔧: `api_festival_daily_summary(festival_id, from, to)` 한 함수가 프론트 `DailySummary` 모양 그대로 돌려주게 만들기
(`date, total, unreviewed, completed, hourly_counts int[], zone_counts jsonb`).

---

## 7. `get_preparation()` — 사전 준비 (ADM-02)

| 프론트 필드 | DB | 상태 |
|---|---|---|
| `checklist_items` 6개 (구역 확정, 장비 점검, 표지 정비 …) | 없음 | 🔧 `checklist_item` 표 (6개 그대로 넣기) |
| `initial_checklists` (축제별 체크 여부) | 없음 | 🔧 `festival_checklist (festival_id, item_no, checked, checked_by, checked_at)` — 체크하면 서버에 저장돼서 다른 사람도 보임 |
| `past_counts` (구역별 지난 회차 위반) | 지난해 자료 없음 | ❓ 같은 구역의 **지난 30일 위반 수**(더미)로 대신할지, "자료 없음"으로 둘지 |

여기에 **DB 핵심 숫자를 넣기 좋아요** (9번).

---

## 8. 프론트 화면별 정리

| 화면 | 지금 쓰는 데이터 | 바로 쓸 수 있는 DB | 추가 필요 |
|---|---|---|---|
| ADM-01 홈 | 진행·예정·종료 축제 수, 결과 보고서 | ① `status`, `d_day` | — |
| ADM-02 사전 준비 | 체크리스트, 구역·장비, 지난 위반 | ⑦ 추가 필요 면수, ④ 전·중·후 | 체크리스트, 관리 구역, 장비 |
| ADM-03 현장 관리 | 구역 우선순위(미확인×3 …), 오늘 위반 | ② KPI, ⑨ 위반 피드, ⑪ 처리 | 확인중 상태, 처리 기록 |
| ADM-05 관리 지도 | 개략도 위 구역·장비 | ③ 지도 GeoJSON | 지도 방식(2번), 장비 |
| ADM-06 운영 결과 | 일별 집계·시간대·구역별 | ⑯ 일별 KPI, ④ 전·중·후 | 날짜별 시간대·구역별 건수 |
| ADM-07 장비 현황 | 장비·상태 | — | 장비 표 전체 (❓ 시연에 넣을지) |
| ADM-08 전체 통계 | 주간·지역별·행사별 | ⑯ (기간 지정), ⑧ | 지역별 합계 함수 (간단) |

---

## 9. 프론트에 넣으면 좋을 DB 핵심 숫자 (추천 🎨)

멘토링에서 정한 주제가 "축제 장애인 주차장 **예측 및 준비**"라서, 아래 숫자가 화면에 꼭 있으면 좋아요. 백엔드는 ② ③ 이 이미 [PR #3](https://github.com/bigbrainparking/Backend/pull/3) 에 있어요.

| 화면 | 넣을 것 | API |
|---|---|---|
| 사전 준비 | 축제 기간 **추가로 준비할 장애인면 수**, 가장 모자란 주차장·시각 | ⑦ `api_festival_shortage_lots` |
| 사전 준비 / 운영 결과 | 축제 전·중·후 점유율·위반 비교 | ④ `api_festival_phase_compare` |
| 현장 관리 상단 | 장애인면 수·사용·빈 면·수요·**추가 필요**·오늘 위반·미처리 | ② `api_festival_kpi` |
| 관리 지도 | 마커 색 (부족/혼잡/여유/정보없음), 빈 면 | ③ `api_festival_map` |
| 운영 결과 | 주차장 × 시간 점유율 히트맵 | ⑱ `api_lot_hourly` |

---

## 10. 정리: DB 담당이 할 일

| 순서 | 할 일 | 상태 |
|---|---|---|
| 1 | 상태값에 `확인중`, `정상이용` 추가 + KPI 처리율 수정 | ✅ 12/19 |
| 2 | `violation_log` 처리 기록 여러 줄 + 메모 함수 | ✅ 12/19 |
| 3 | 관리 구역 함수 `api_festival_zones` (반경 500m 전체, 표는 안 만듦) | ✅ 12/19 |
| 4 | `api_festival_daily_summary` (프론트 `DailySummary` 모양) | ✅ 12/19 |
| 5 | 체크리스트 표 2개 + 함수 | ✅ 12/19 |
| 6 | `violation.confidence` 칸 (더미는 60~99%) | ✅ 12/19 · AI 결과에 신뢰도 넣는 건 AI 와 같이 |
| 7 | `festival.short_name` 23개 | ✅ 12/19 |
| 8 | `device` 더미 + `violation.device_id` | ✅ 12/19 |
| 9 | 지난 회차 위반 수 (`past_counts`) — 더미 | ✅ 12/19 |
| 10 | 지도 — 카카오맵으로 결정, DB 추가 필요 없음 | ✅ 12/19 |

서버 반영: `sql/09_frontend.sql` 한 파일만 실행 (데이터 안 지워짐, [INTEGRATION.md](INTEGRATION.md) 부록 참고).
