# API 함수 시연 방법 (멘토링·발표용)

`sql/demo_scenario.sql` 하나만 실행하면 합의한 시연 순서대로 API 함수 결과가 차례로 나옵니다.

| 장면 | 내용 | 쓰는 함수 |
|---|---|---|
| 0 | 2026-12-24 기준 축제 목록 (양림 크리스마스가 "진행중") | `api_festival_list` |
| 1 | **양림 크리스마스(23번) 12/24 18시, 반경 500m**: 장애인면 19면 중 18면 사용, 수요 25대 → **6면 부족**, 위반 7건. 1km 로 넓히면 부족 0 | `api_festival_kpi`, `api_festival_map` |
| 2 | **충장축제(11번) 10/10 18시, 반경 1km**: 장애인면 221면, 수요 250대 → **29면 부족**, 마커 색별 주차장 수, 위반 TOP 5 | `api_festival_kpi`, `api_festival_map`, `api_festival_violation_top` |
| 3 | 다음 축제 준비: 전·중·후 비교, 주차장별 추가 필요 면수 TOP 10 | `api_festival_phase_compare`, `api_festival_shortage_lots` |
| 보너스 | 대민 페이지 "내 주변 주차장" | `api_parking_nearby` |

숫자는 `generate_dummy.py` 기본값(seed 42)으로 만든 더미 기준입니다.

## 실행 순서 (Windows, VS Code 터미널)

1. Docker Desktop 을 켭니다 (Engine running 이 될 때까지).
2. VS Code 에서 레포 폴더(`Documents\DB\DB`)를 열고 터미널(`Ctrl + \``)에서:

```bash
git pull                     # 최신 코드 받기 (demo_scenario.sql 포함)
docker compose up -d         # DB 켜기

# DB 를 아직 안 만들었거나, 더미를 새로 만들었으면 (약 1~2분)
python scripts/generate_dummy.py
docker compose exec db psql -U parking -d parking -f sql/load_all.sql

# 시연 실행
docker compose exec db psql -U parking -d parking -f sql/demo_scenario.sql
```

결과가 길면 위로 스크롤해서 `===== 장면 1` 부터 보면 됩니다.

## 한 줄씩 보여주고 싶을 때

- **psql 로 직접 들어가기**: `docker compose exec db psql -U parking -d parking` → 아래를 한 줄씩 붙여넣기 → 끝낼 때 `\q`
  ```sql
  SELECT * FROM api_festival_kpi(23, '2026-12-24 18:00+09', 500);
  SELECT * FROM api_festival_kpi(11, '2026-10-10 18:00+09', 1000);
  SELECT jsonb_pretty(api_festival_map(23, '2026-12-24 18:00+09', 500));
  ```
  가로로 긴 표가 잘려 보이면 먼저 `\x` 를 입력하면 세로로 보기 좋게 나옵니다.
- **DBeaver**: 호스트 `localhost`, 포트 `5432`, DB `parking`, 사용자 `parking`, 비밀번호 `parking1234` 로 접속 →
  `sql/demo_scenario.sql` 을 열고 `SELECT ... ;` 블록 하나를 드래그해서 `Ctrl + Enter`. (`\echo`, `\pset` 줄은 psql 전용이라 DBeaver 에서는 건너뛰세요.)

## 잘 안 될 때

| 증상 | 해결 |
|---|---|
| `function api_festival_kpi does not exist` | 06_api.sql 이 안 들어간 것 → `load_all.sql` 다시 실행 |
| 숫자가 전부 `-`(null) | 더미가 없거나 기간 밖 → `generate_dummy.py` 후 `load_all.sql` 다시 실행 |
| `port is already allocated` / 접속 거부 | Docker Desktop 이 켜져 있는지, 다른 PostgreSQL 이 5432 를 쓰는지 확인 |
