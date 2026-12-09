-- 대시보드/백엔드가 바로 쓸 수 있는 뷰와 함수
-- '전' = 시작 7일 전 ~ 하루 전, '중' = 축제 기간, '후' = 끝난 다음날 ~ 7일 후

-- 1) 축제별 전·중·후 기간
CREATE OR REPLACE VIEW v_festival_phase AS
SELECT festival_id, '전'::text AS phase, start_date - 7 AS phase_start, start_date - 1 AS phase_end, 1 AS phase_order FROM festival
UNION ALL
SELECT festival_id, '중', start_date, end_date, 2 FROM festival
UNION ALL
SELECT festival_id, '후', end_date + 1, end_date + 7, 3 FROM festival;

-- 2) 축제 주변(2km) 주차장의 시간대별 기록 + 전/중/후 구분
CREATE OR REPLACE VIEW v_festival_lot_hourly AS
SELECT fp.festival_id, ph.phase, ph.phase_order, fp.lot_id, fp.distance_m,
       o.observed_at, o.general_occupancy,
       o.disabled_total, o.disabled_occupied, o.disabled_demand
FROM festival_parking fp
JOIN v_festival_phase ph ON ph.festival_id = fp.festival_id
JOIN occupancy_log o
  ON o.lot_id = fp.lot_id
 AND (o.observed_at AT TIME ZONE 'Asia/Seoul')::date BETWEEN ph.phase_start AND ph.phase_end;

-- 3) 축제별 전·중·후 요약 (대시보드 비교 차트용)
CREATE OR REPLACE VIEW v_festival_phase_summary AS
WITH occ AS (
    SELECT festival_id, phase, phase_order,
           round(avg(general_occupancy), 3)                                        AS avg_general_occupancy,
           round(sum(disabled_occupied)::numeric / nullif(sum(disabled_total), 0), 3) AS avg_disabled_occupancy,
           count(DISTINCT (observed_at AT TIME ZONE 'Asia/Seoul')::date)           AS days
    FROM v_festival_lot_hourly
    GROUP BY festival_id, phase, phase_order
), vio AS (
    SELECT fp.festival_id, ph.phase, count(*) AS violations
    FROM festival_parking fp
    JOIN v_festival_phase ph ON ph.festival_id = fp.festival_id
    JOIN violation v
      ON v.lot_id = fp.lot_id
     AND (v.detected_at AT TIME ZONE 'Asia/Seoul')::date BETWEEN ph.phase_start AND ph.phase_end
    GROUP BY fp.festival_id, ph.phase
)
SELECT f.festival_id, f.name, occ.phase, occ.days,
       occ.avg_general_occupancy, occ.avg_disabled_occupancy,
       coalesce(vio.violations, 0)                                  AS violations,
       round(coalesce(vio.violations, 0)::numeric / occ.days, 1)    AS violations_per_day
FROM occ
JOIN festival f USING (festival_id)
LEFT JOIN vio ON vio.festival_id = occ.festival_id AND vio.phase = occ.phase
ORDER BY f.festival_id, occ.phase_order;

-- 4) "반경 내 장애인 주차면이 몇 면 더 필요한가" (공무원 알림용)
--    축제 기간 하루마다, 반경 안 장애인면 수요가 가장 많았던 시각 기준
CREATE OR REPLACE FUNCTION festival_shortage(p_festival_id int, p_radius_m int DEFAULT 1000)
RETURNS TABLE (day date, peak_hour int, lots int, capacity int, peak_demand int, additional_needed int)
LANGUAGE sql STABLE AS $$
    WITH hourly AS (
        SELECT (o.observed_at AT TIME ZONE 'Asia/Seoul')::date             AS day,
               extract(hour FROM o.observed_at AT TIME ZONE 'Asia/Seoul')::int AS hr,
               count(*)::int                 AS lots,
               sum(o.disabled_total)::int    AS capacity,
               sum(o.disabled_demand)::int   AS demand
        FROM festival f
        JOIN festival_parking fp ON fp.festival_id = f.festival_id AND fp.distance_m <= p_radius_m
        JOIN occupancy_log o     ON o.lot_id = fp.lot_id
        WHERE f.festival_id = p_festival_id
          AND (o.observed_at AT TIME ZONE 'Asia/Seoul')::date BETWEEN f.start_date AND f.end_date
        GROUP BY 1, 2
    )
    SELECT DISTINCT ON (day) day, hr, lots, capacity, demand, greatest(demand - capacity, 0)
    FROM hourly
    ORDER BY day, demand DESC;
$$;

-- 5) 지도용: 주차장 현재(가장 최근) 상태
CREATE OR REPLACE VIEW v_parking_latest AS
SELECT DISTINCT ON (p.lot_id)
       p.lot_id, p.name, p.district, p.lat, p.lon, p.total_spaces, p.disabled_spaces,
       o.observed_at, o.general_occupancy, o.disabled_occupied,
       p.disabled_spaces - o.disabled_occupied AS disabled_free
FROM parking_lot p
JOIN occupancy_log o USING (lot_id)
ORDER BY p.lot_id, o.observed_at DESC;
