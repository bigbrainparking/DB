# 확장 구조: 지역과 사람·부서

2026-12-30 추가. 6주차 멘토링(25~28분)에서 나온 두 가지를 반영했습니다.

| 멘토링에서 나온 말 | 예전 구조 | 지금 구조 |
|---|---|---|
| 순천시나 전국으로 넓힐 수 있나? 회사는 행정구역 코드로 관리한다 | 광주 5개 구 이름만 넣을 수 있었음 | `region` 표에 지역을 추가하면 됨 (`sql/13_region.sql`) |
| 공무원은 2년쯤마다 옮기고 부서 이름도 바뀐다. 안 변하는 건 사번뿐 | 계정에 기관 하나만 적고, 바꾸면 전 기록이 사라짐 | 계정·사람·부서·소속 이력을 나눔 (`sql/14_staff.sql`) |

**기존 API 는 받는 값과 돌려주는 칸이 하나도 바뀌지 않았습니다.** 백엔드·프론트 코드는 고치지 않아도 됩니다.

## 구조

```mermaid
erDiagram
    region ||--o{ region : "시도 → 시군구 / 옛 코드 → 새 코드"
    region ||--o{ festival : ""
    region ||--o{ parking_lot : ""
    region ||--o{ organization : "담당 지역"
    organization ||--o{ department : ""
    department ||--o{ department_name : "이름 이력"
    department ||--o{ department : "통합"
    employee ||--o| app_user : "로그인 계정"
    employee ||--o{ employee_assignment : "소속 이력"
    organization ||--o{ employee_assignment : ""
    department ||--o{ employee_assignment : ""

    region {
        text region_code PK "12210 = 전남광주통합특별시 동구"
        text parent_code FK
        text name
        bool is_service "데이터를 갖고 있는 지역"
        date valid_to "NULL = 지금도 쓰는 코드"
        text successor_code FK "이어받은 코드"
    }
    employee {
        int employee_id PK
        text employee_no "사번, 한 번 넣으면 못 바꿈"
        text name
    }
    app_user {
        int user_id PK
        text login_id
        text password_hash
        int employee_id FK
        int org_id FK "지금 기관"
    }
    department {
        int dept_id PK
        int org_id FK
        date closed_on "폐지된 날"
        int merged_into FK "통합된 부서"
    }
    department_name {
        int dept_id PK,FK
        date valid_from PK
        text name
    }
    employee_assignment {
        bigint assignment_id PK
        int employee_id FK
        int org_id FK
        int dept_id FK
        date start_date
        date end_date "NULL = 지금 소속"
    }
```

## 1. 지역

- `festival`, `parking_lot`, `organization` 에 `region_code` 가 생겼습니다. 화면에 나가는 `district`(이름)는 그대로이고, 둘 중 하나만 넣으면 나머지는 자동으로 채워집니다.
- 행정구역이 바뀌어도 옛 코드를 지우지 않고 새 코드로 이어 둡니다. 실제로 2026-07-01 에 전남광주통합특별시가 생기면서 광주 동구가 `29110` 에서 `12210` 으로 바뀌었습니다. 옛 코드로 된 자료를 넣어도 지금 코드로 저장됩니다.

### 새 지역 추가하기 (예: 순천시)

```sql
UPDATE region SET is_service = true WHERE region_code = '12150';   -- 표에 없는 지역이면 INSERT
INSERT INTO festival    (festival_id, name, start_date, end_date, lat, lon, coord_ok, region_code) VALUES (…, '12150');
INSERT INTO parking_lot (lot_id, source, name, total_spaces, disabled_spaces, lat, lon, coord_ok, region_code) VALUES (…, '12150');
SELECT derive_refresh();   -- 좌표, 장애인면, 축제 주변 2km 주차장 계산
```

축제 목록, 지도, 관리 구역, 지역별 합계에 바로 나옵니다. 점유 기록이 들어오기 전까지 주차장 상태는 "정보없음" 입니다.

### 행정구역이 개편되면

```sql
INSERT INTO region (region_code, parent_code, level, name, valid_from) VALUES ('새코드', '12', '시군구', '새이름', '2027-07-01');
SELECT region_replace('옛코드', '새코드', '2027-07-01');   -- 옮긴 축제·주차장·기관 수
```

### 알아둘 것

- 코드값은 행정안전부가 낸 [2026-07-01 시행 코드표](https://www.mois.go.kr/frt/bbs/type001/commonSelectBoardArticle.do?bbsId=BBSMSTR_000000000052&nttId=127039)(`KIKcd_B.20260701`)와 대조했습니다. `13_region.sql` 의 19개(지금 코드 11개, 폐지된 옛 코드 8개) 모두 코드와 이름이 일치합니다. (2026-12-31 확인)
- 시군구(5자리)까지 연결돼 있습니다. 표는 읍면동(10자리)도 받지만, 주차장 원본에 행정동이 없어 아직 연결하지 않았습니다.
- `scripts/clean_public_data.py` 는 아직 광주 원본 파일 전용입니다. 다른 지역 CSV 는 형식에 맞는 정제 코드가 따로 필요합니다.
- 이름이 같은 구를 함께 서비스하면(광주 동구, 부산 동구) 이름만으로는 넣을 수 없고 `region_code` 로 넣어야 합니다.

## 2. 사람·부서

- 로그인 계정(`app_user`)과 사람(`employee`)을 나눴습니다. 비밀번호가 바뀌거나 부서를 옮겨도 사람 번호와 사번은 그대로입니다.
- 계정을 만들거나 기관을 바꾸면 **지금 화면을 그대로 써도** 소속 이력이 자동으로 남습니다.
- 부서는 번호로 관리합니다. 이름이 바뀌면 이름 이력만 늘고, 합쳐지면 어느 부서로 들어갔는지 남습니다.
- 위반을 처리한 사람이 나중에 부서를 옮겨도 **처리하던 날의 소속**을 볼 수 있습니다.
- 이미 있는 계정은 사번이 비어 있습니다. 시연용 사번(`DEMO-0002` 형식)은 `deploy/fill_demo_employee_no.sql` 로 한 번에 넣습니다. 실제 서비스에서는 `api_employee_set_no` 로 진짜 사번을 넣으세요. 한 번 넣은 사번은 바꿀 수 없습니다.

| 함수 | 하는 일 |
|---|---|
| `api_employee_list()` | 사람 목록 (사번, 계정, 지금 소속) |
| `api_employee_set_no(사람, 사번)` | 사번 넣기 (다른 값으로 바꾸면 오류) |
| `api_employee_move(사람, 부서, 날짜, 사유)` | 인사이동 |
| `api_employee_history(사람)` | 소속 이력 |
| `api_department_create(기관, 이름, 날짜)` / `_rename(부서, 이름, 날짜)` / `_merge(부서, 받는 부서, 날짜)` | 부서 만들기 / 이름 변경 / 통합 |
| `api_department_list(기관, 날짜)` | 그날 있던 부서 목록 |
| `api_violation_log_staff(위반번호)` | 처리 기록 + 처리자의 사번과 당시 소속 |
| `api_region_list(전체여부)` | 지역 목록 |

아직 백엔드 엔드포인트와 화면은 없습니다. DB 에 준비만 돼 있습니다.

## 서버에 반영하기

`load_all.sql` 을 다시 돌릴 필요 없이 두 파일만 실행합니다. 데이터는 지워지지 않고, 중간에 오류가 나면 그 파일은 하나도 적용되지 않습니다.

```bash
cd /opt/parking-db
git pull --ff-only
bash deploy/backup.sh
D="docker compose -f deploy/docker-compose.server.yml --env-file deploy/.env"
P="$D exec -T db psql -U parking -d parking"
$P -f sql/13_region.sql
$P -f sql/14_staff.sql
$P -f sql/test/extension_test.sql
```

마지막에 `모든 시험 통과` 가 나오면 끝입니다. 시험 데이터는 자동으로 되돌려집니다.
`06_api.sql` 을 따로 다시 실행했다면 07~15 를 순서대로, `09_frontend.sql` 을 다시 실행했다면 10~15 를 다시 실행하세요.
