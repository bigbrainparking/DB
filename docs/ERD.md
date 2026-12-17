# ERD (테이블 관계도)

GitHub 에서 이 파일을 열면 아래 그림이 자동으로 그려집니다.

```mermaid
erDiagram
    festival ||--o{ festival_parking : "주변 주차장"
    parking_lot ||--o{ festival_parking : "가까운 축제"
    parking_lot ||--o{ disabled_space : "장애인면 N개"
    parking_lot ||--o{ occupancy_log : "1시간마다 기록"
    disabled_space ||--o{ violation : "위반 발생"

    festival {
        int festival_id PK
        text name
        date start_date
        date end_date
        text district
        geography geom
    }
    parking_lot {
        int lot_id PK
        text name
        text district
        text category "공영/민영/부설/공유"
        int total_spaces
        int disabled_spaces
        bool disabled_estimated "3% 추정값 여부"
        geography geom
    }
    disabled_space {
        int lot_id PK,FK
        int slot_no PK
    }
    festival_parking {
        int festival_id PK,FK
        int lot_id PK,FK
        int distance_m "2km 이내"
    }
    occupancy_log {
        int lot_id PK,FK
        timestamptz observed_at PK
        numeric general_occupancy
        int disabled_total
        int disabled_occupied
        int disabled_demand
        bool is_dummy
    }
    violation {
        bigint violation_id PK
        int lot_id FK
        int slot_no FK
        timestamptz detected_at
        text plate_number
        text violation_type
        text detected_by "dummy/ai/officer"
        text status
        text image_path
        text video_path
        timestamptz ended_at "NULL=진행 중"
    }
```

## 테이블 한 줄 설명

| 테이블 | 무엇을 담나 | 데이터 출처 |
|---|---|---|
| `festival` | 광주 5개 구 축제 (이름, 기간, 위치) | 공공데이터 |
| `parking_lot` | 주차장 (면수, 장애인면 수, 위치) | 공공데이터 |
| `disabled_space` | 장애인 전용 주차면 1칸 = 1행 | `parking_lot` 에서 자동 계산 |
| `festival_parking` | 축제장 반경 2km 안 주차장과 거리 | PostGIS 로 자동 계산 |
| `occupancy_log` | 주차장별 1시간 단위 점유 기록 | **더미** |
| `violation` | 장애인면 위반 차량 기록 | **더미** → 나중에 AI 결과 |

## 전·중·후 구분

따로 테이블에 저장하지 않고 `v_festival_phase` 뷰가 축제 날짜로 계산합니다.

- **전**: 시작 7일 전 ~ 시작 하루 전
- **중**: 축제 기간
- **후**: 끝난 다음 날 ~ 7일 후

## 뷰와 함수 (백엔드가 바로 쓰면 되는 것)

| 이름 | 용도 |
|---|---|
| `v_festival_phase` | 축제별 전·중·후 날짜 범위 |
| `v_festival_lot_hourly` | 축제 주변 주차장의 시간별 기록 + 전·중·후 |
| `v_festival_phase_summary` | 축제별 전·중·후 평균 점유율, 위반 건수 비교 |
| `festival_shortage(축제ID, 반경m)` | 축제 기간 하루마다 "반경 안 장애인면이 몇 면 더 필요한지" |
| `v_parking_latest` | 지도용: 주차장별 가장 최근 상태 |

백엔드 API 에서 쓰는 `api_` 로 시작하는 함수 12개는 [API.md](API.md) 에 정리되어 있습니다.
