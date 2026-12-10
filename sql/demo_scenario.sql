-- ============================================================
-- 멘토링·발표 시연용: API 함수(06_api.sql)를 데모 순서대로 호출
--   장면 1. 양림 크리스마스 문화축제(23번) 2026-12-24 18시, 반경 500m
--   장면 2. 충장축제(11번) 2026-10-10 18시, 반경 1km
--   장면 3. "다음 축제 때 몇 면 더?" (전·중·후 비교, 추가 필요 면수)
--
-- 실행 (레포 폴더, DB 가 켜진 상태에서):
--   docker compose exec db psql -U parking -d parking -f sql/demo_scenario.sql
-- 또는 DBeaver 에서 블록 하나씩 선택해 Ctrl+Enter.
-- 숫자는 더미데이터 기준이라 generate_dummy.py 를 seed 42 로 만들었을 때 값입니다.
-- ============================================================
\pset pager off
\pset null '-'

\echo ''
\echo '===== 0. 축제 목록 (2026-12-24 기준) ====='
SELECT festival_id, name, status, d_day, lots_1km, disabled_spaces_1km
FROM api_festival_list('2026-12-24') LIMIT 5;

\echo ''
\echo '===== 장면 1. 양림 크리스마스 12/24 18시, 반경 500m — 상단 숫자 카드 ====='
SELECT name, phase, lots, disabled_capacity, disabled_occupied, disabled_free,
       disabled_demand, additional_needed, violations_today, violations_unhandled
FROM api_festival_kpi(23, '2026-12-24 18:00+09', 500);

\echo '----- 지도 마커 (가까운 순 10곳) -----'
SELECT f->'properties'->>'name'              AS 주차장,
       (f->'properties'->>'distance_m')::int AS 거리m,
       f->'properties'->>'disabled_spaces'   AS 장애인면,
       f->'properties'->>'disabled_demand'   AS 수요,
       f->'properties'->>'status'            AS 상태
FROM jsonb_array_elements(api_festival_map(23, '2026-12-24 18:00+09', 500)->'features') f
LIMIT 10;

\echo '----- 같은 시각, 반경 1km 로 넓히면 (부족이 사라짐) -----'
SELECT lots, disabled_capacity, disabled_demand, additional_needed
FROM api_festival_kpi(23, '2026-12-24 18:00+09', 1000);

\echo ''
\echo '===== 장면 2. 충장축제 10/10 18시, 반경 1km — 상단 숫자 카드 ====='
SELECT name, phase, lots, disabled_capacity, disabled_occupied, disabled_free,
       disabled_demand, additional_needed, avg_general_occupancy, violations_today
FROM api_festival_kpi(11, '2026-10-10 18:00+09', 1000);

\echo '----- 상태별 주차장 수 (지도 마커 색) -----'
SELECT f->'properties'->>'status' AS 상태, count(*) AS 주차장수
FROM jsonb_array_elements(api_festival_map(11, '2026-10-10 18:00+09', 1000)->'features') f
GROUP BY 1 ORDER BY 2 DESC;

\echo '----- 위반 많은 주차장 TOP 5 (축제 기간) -----'
SELECT * FROM api_festival_violation_top(11, '중', 1000, 5);

\echo ''
\echo '===== 장면 3. 다음 축제 준비 — 전·중·후 비교 ====='
SELECT phase, phase_start, phase_end, avg_general_occupancy, avg_disabled_occupancy,
       peak_disabled_demand, peak_additional_needed, violations_per_day
FROM api_festival_phase_compare(11, 1000);

\echo '----- 주차장별 추가 필요 면수 TOP 10 -----'
SELECT * FROM api_festival_shortage_lots(11, 1000) LIMIT 10;

\echo ''
\echo '===== (보너스) 대민 페이지: 충장로 근처 내 위치 반경 300m 빈 장애인면 ====='
SELECT * FROM api_parking_nearby(35.1480, 126.9180, 300, '2026-10-10 18:00+09', 5);
