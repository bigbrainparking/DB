-- 자주 쓸 만한 예시 쿼리 모음. 하나씩 복사해서 실행해 보세요.

-- ① 구별 주차장 수와 장애인 전용면 합계
SELECT district, count(*) AS lots, sum(total_spaces) AS total, sum(disabled_spaces) AS disabled,
       sum(disabled_spaces) FILTER (WHERE disabled_estimated) AS disabled_estimated
FROM parking_lot GROUP BY district ORDER BY lots DESC;

-- ② 충장축제(11번) 반경 1km 안 주차장, 가까운 순
SELECT p.name, fp.distance_m, p.total_spaces, p.disabled_spaces
FROM festival_parking fp JOIN parking_lot p USING (lot_id)
WHERE fp.festival_id = 11 AND fp.distance_m <= 1000
ORDER BY fp.distance_m LIMIT 10;

-- ③ 충장축제 전·중·후 비교 (점유율, 위반 건수)
SELECT * FROM v_festival_phase_summary WHERE festival_id = 11;

-- ④ 충장축제 기간 동안 반경 1km 에 장애인면이 몇 면 더 필요했나
SELECT * FROM festival_shortage(11, 1000);

-- ⑤ 위반이 가장 많은 주차장 TOP 10 (2026-09~2027-01 더미 기준)
SELECT p.name, p.district, count(*) AS violations
FROM violation v JOIN parking_lot p USING (lot_id)
GROUP BY p.name, p.district ORDER BY violations DESC LIMIT 10;

-- ⑥ 특정 지점(위도, 경도) 반경 500m 안 주차장 — 지도에서 클릭한 위치 검색용
SELECT name, round(ST_Distance(geom, ST_MakePoint(126.9180, 35.1480)::geography)) AS distance_m
FROM parking_lot
WHERE ST_DWithin(geom, ST_MakePoint(126.9180, 35.1480)::geography, 500)
ORDER BY distance_m;

-- ⑦ 백엔드 API 함수 (06_api.sql, 설명은 docs/API.md) — 충장축제 2026-10-10 18시 기준
SELECT * FROM api_festival_list('2026-10-08');
SELECT * FROM api_festival_kpi(11, '2026-10-10 18:00+09');
SELECT jsonb_pretty(api_festival_map(11, '2026-10-10 18:00+09', 300));
SELECT * FROM api_festival_phase_compare(11);
SELECT * FROM api_festival_shortage_lots(11) LIMIT 10;
SELECT * FROM api_festival_violation_top(11, '중', 1000, 5);
