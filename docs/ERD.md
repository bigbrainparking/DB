# ERD (테이블 관계도)

GitHub 에서 이 파일을 열면 아래 그림이 자동으로 그려집니다.

```mermaid
erDiagram
    festival ||--o{ festival_parking : "주변 주차장"
    parking_lot ||--o{ festival_parking : "가까운 축제"
    parking_lot ||--o{ disabled_space : "장애인면 N개"
    parking_lot ||--o{ occupancy_log : "1분마다 기록"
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
        timestamptz handled_at "08: 처리 시각"
        int handled_by FK "08: 처리한 사용자"
        text handle_memo "08: 처리 메모"
    }
```

### 로그인 · 알림 (sql/07_auth_notice.sql)

```mermaid
erDiagram
    organization ||--o{ app_user : "소속"
    app_user ||--o{ login_log : "로그인 시도"
    app_user ||--o{ notification : "읽음 처리"
    app_user ||--o{ violation : "위반 처리 (08)"
    violation ||--o| notification : "위반 알림 (자동)"
    festival ||--o{ notification : "부족 알림"
    parking_lot ||--o{ notification : ""
    organization {
        serial org_id PK
        text name
        text district
    }
    app_user {
        serial user_id PK
        text login_id "UNIQUE"
        text password_hash "bcrypt"
        text name
        text role "admin/officer/viewer"
        int org_id FK
        bool is_active
        bool must_change_password
        int failed_count "5번 틀리면 10분 잠금"
    }
    login_log {
        bigserial log_id PK
        int user_id FK
        text result "ok/wrong_password/no_user/locked/inactive"
        text ip
    }
    notification {
        bigserial notification_id PK
        text type "violation/shortage/system"
        text title
        bigint violation_id FK
        timestamptz read_at "NULL=안 읽음"
        int read_by FK
    }
```

지아이파킹 DB 의 `tbl_user`, `tbl_organization`, `tbl_login_log`, `tbl_notification_log`, `tbl_kpi_daily` 를 참고했습니다. 일별 KPI 는 테이블 대신 위반 기록에서 바로 계산하는 함수(`api_kpi_daily`)로 만들었습니다.

지역 코드와 사람·부서 테이블(`sql/13_region.sql`, `sql/14_staff.sql`)의 관계도는 [EXTENSION.md](EXTENSION.md) 에 있습니다.

## 테이블 한 줄 설명

| 테이블 | 무엇을 담나 | 데이터 출처 |
|---|---|---|
| `festival` | 광주 5개 구 축제 (이름, 기간, 위치) | 공공데이터 |
| `parking_lot` | 주차장 (면수, 장애인면 수, 위치) | 공공데이터 |
| `disabled_space` | 장애인 전용 주차면 1칸 = 1행 | `parking_lot` 에서 자동 계산 |
| `festival_parking` | 축제장 반경 2km 안 주차장과 거리 | PostGIS 로 자동 계산 |
| `occupancy_log` | 주차장별 점유 기록. 실서비스 1분에 1행 (더미는 1시간, 시연일 축제 주변만 1분) | **더미** |
| `violation` | 장애인면 위반 차량 기록 | **더미** → 나중에 AI 결과 |
| `organization` / `app_user` / `login_log` | 기관·사용자·로그인 기록 | 관리자가 만듦. 다시 적재해도 유지 |
| `region` | 행정구역 코드 (옛 코드 → 새 코드 포함) | 행정구역 코드. 다시 적재해도 유지 |
| `employee` / `department` / `department_name` / `employee_assignment` | 사람(사번)·부서·부서 이름 이력·소속 이력 | 관리자가 만듦. 다시 적재해도 유지 |
| `audit_log` | 활동 기록 (조회, 계정 변경). 추가만 가능 → [AUDIT.md](AUDIT.md) | 자동·백엔드. 다시 적재해도 유지 |
| `notification` | 관제 화면 알림 (위반 등록 시 자동) | 다시 적재하면 비워짐 |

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
