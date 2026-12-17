-- 대시보드/백엔드가 바로 쓸 수 있는 뷰와 함수
-- '전' = 시작 7일 전 ~ 하루 전, '중' = 축제 기간, '후' = 끝난 다음날 ~ 7일 후
--
-- 점유 기록 간격: 실서비스는 주차장마다 1분에 1행. 더미는 1시간에 1행(시연일 축제 주변만 1분).
-- 간격이 섞여 있어도 결과가 같은 기준이 되도록
--   - "지금 상태"(KPI·지도·주변 주차장)  → occ_at(시각): 주차장마다 그 시각 이전 1시간 안의 가장 최근 기록
--   - 통계(전·중·후, 시간대별, 날짜별) → occ_hourly / v_occupancy_hourly: 주차장 × 1시간으로 먼저 평균
-- 을 거쳐서 계산한다. (1분 기록 60행을 그대로 더하면 1시간 기록보다 60배로 세어지므로)

DROP FUNCTION IF EXISTS occ_at(timestamptz), occ_hourly(timestamptz, timestamptz, int[]) CASCADE;
DROP VIEW IF EXISTS v_occupancy_hourly CASCADE;

-- 0-1) 주차장별 "그 시각 현재" 상태: p_at 이전 1시간 안에서 가장 최근 기록 1행
--      1시간 넘게 기록이 없는 주차장은 안 나옴 (= 화면에서 '정보없음')
CREATE FUNCTION occ_at(p_at timestamptz)
RETURNS SETOF occupancy_log
LANGUAGE sql STABLE AS $$
    SELECT DISTINCT ON (lot_id) *
    FROM occupancy_log
    WHERE observed_at <= p_at AND observed_at > p_at - interval '1 hour'
    ORDER BY lot_id, observed_at DESC;
$$;

-- 0-2) 주차장 × 1시간 평균 (p_from 이상 p_to 미만). observed_at = 그 시간의 정시
--      p_lots: 계산할 주차장 번호 배열. 함수 안으로 펼쳐져(inline) 인덱스를 타도록 일부러 단순하게 씀
CREATE FUNCTION occ_hourly(p_from timestamptz, p_to timestamptz, p_lots int[])
RETURNS TABLE (lot_id int, observed_at timestamptz, general_occupancy numeric,
               disabled_total int, disabled_occupied numeric, disabled_demand numeric, samples int)
LANGUAGE sql STABLE AS $$
    SELECT o.lot_id, date_trunc('hour', o.observed_at),
           avg(o.general_occupancy), max(o.disabled_total),
           avg(o.disabled_occupied), avg(o.disabled_demand), count(*)::int
    FROM occupancy_log o
    WHERE o.observed_at >= p_from AND o.observed_at < p_to
      AND o.lot_id = ANY (p_lots)
    GROUP BY 1, 2;
$$;

-- 0-3) 전체 주차장 × 1시간 평균 (아래 2), 3) 뷰용)
CREATE VIEW v_occupancy_hourly AS
SELECT o.lot_id, date_trunc('hour', o.observed_at) AS observed_at,
       avg(o.general_occupancy) AS general_occupancy, max(o.disabled_total) AS disabled_total,
       avg(o.disabled_occupied) AS disabled_occupied, avg(o.disabled_demand) AS disabled_demand,
       count(*)::int AS samples
FROM occupancy_log o
GROUP BY 1, 2;

-- 1) 축제별 전·중·후 기간
CREATE OR REPLACE VIEW v_festival_phase AS
SELECT festival_id, '전'::text AS phase, start_date - 7 AS phase_start, start_date - 1 AS phase_end, 1 AS phase_order FROM festival
UNION ALL
SELECT festival_id, '중', start_date, end_date, 2 FROM festival
UNION ALL
SELECT festival_id, '후', end_date + 1, end_date + 7, 3 FROM festival;

-- 2) 축제 주변(2km) 주차장의 시간대별 기록(1시간 평균) + 전/중/후 구분
CREATE OR REPLACE VIEW v_festival_lot_hourly AS
SELECT fp.festival_id, ph.phase, ph.phase_order, fp.lot_id, fp.distance_m,
       o.observed_at, o.general_occupancy,
       o.disabled_total, o.disabled_occupied, o.disabled_demand
FROM festival_parking fp
JOIN v_festival_phase ph ON ph.festival_id = fp.festival_id
JOIN v_occupancy_hourly o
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
               round(sum(o.disabled_demand))::int AS demand
        FROM festival f
        JOIN festival_parking fp ON fp.festival_id = f.festival_id AND fp.distance_m <= p_radius_m
        CROSS JOIN (SELECT array_agg(lot_id) AS a FROM festival_parking
                    WHERE festival_id = p_festival_id AND distance_m <= p_radius_m) la
        JOIN LATERAL occ_hourly(f.start_date::timestamp AT TIME ZONE 'Asia/Seoul',
                                (f.end_date + 1)::timestamp AT TIME ZONE 'Asia/Seoul', la.a) o ON o.lot_id = fp.lot_id
        WHERE f.festival_id = p_festival_id
        GROUP BY 1, 2
    )
    SELECT DISTINCT ON (day) day, hr, lots, capacity, demand, greatest(demand - capacity, 0)
    FROM hourly
    ORDER BY day, demand DESC;
$$;

-- 5) 지도용: 주차장 현재(가장 최근) 상태. 시각을 정해서 보려면 occ_at(시각) 사용
CREATE OR REPLACE VIEW v_parking_latest AS
SELECT DISTINCT ON (p.lot_id)
       p.lot_id, p.name, p.district, p.lat, p.lon, p.total_spaces, p.disabled_spaces,
       o.observed_at, o.general_occupancy, o.disabled_occupied,
       p.disabled_spaces - o.disabled_occupied AS disabled_free
FROM parking_lot p
JOIN occupancy_log o USING (lot_id)
ORDER BY p.lot_id, o.observed_at DESC;
