-- =====================================================================
-- 백엔드 API 용 함수 모음 (대시보드 화면 1개 = 함수 1개)
--
-- 백엔드는 각 API 에서 "SELECT * FROM 함수이름(파라미터)" 한 줄만 실행하면 됩니다.
-- 자세한 설명과 응답 예시는 docs/API.md 를 보세요.
--
-- 공통 파라미터
--   p_festival_id : 축제 번호 (festival.festival_id)
--   p_radius      : 축제장에서 몇 m 안의 주차장을 볼지 (기본 1000m, 최대 2000m — festival_parking 이 2km 까지만 계산돼 있음)
--   p_at          : "지금" 으로 볼 시각. 실서비스에서는 now(), 시연 때는 더미 기간(2026-09-01~2027-01-31) 안의 시각을 넣기
--
-- 시간은 모두 한국시간(Asia/Seoul) 기준으로 계산하므로 백엔드 DB 접속의 시간대 설정과 상관없이 같은 결과가 나옵니다.
--
-- 갱신 주기: 점유 기록은 주차장마다 1분에 1행(api_occupancy_upsert), 대시보드는 1분마다 다시 조회.
--   "지금 상태" 함수(②③⑫)는 주차장마다 p_at 이전 1시간 안의 가장 최근 기록을 씀 (05_views.sql 의 occ_at)
--   통계 함수(④⑤⑥⑦)는 주차장 × 1시간 평균으로 먼저 묶어서 계산 (occ_hourly) → 1분/1시간 기록이 섞여도 같은 기준
-- =====================================================================

-- 여러 번 실행해도 되도록 api_ 로 시작하는 함수를 먼저 모두 지운다
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT p.oid::regprocedure AS sig
             FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'public' AND p.proname LIKE 'api\_%'
    LOOP
        EXECUTE 'DROP FUNCTION ' || r.sig;
    END LOOP;
END $$;


-- ---------------------------------------------------------------------
-- 장애인면 상태 판정 규칙 (지도 마커 색)
--   부족     : 장애인면을 원하는 차량 수 > 장애인면 수   (빨강)
--   혼잡     : 장애인면 사용률 80% 이상                  (주황)
--   여유     : 그 외                                      (초록)
--   정보없음 : 그 시각 점유 기록이 없음 (장애인면 0면 등) (회색)
-- ---------------------------------------------------------------------
CREATE FUNCTION api_lot_status(p_total int, p_occupied int, p_demand int)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE
        WHEN p_total IS NULL OR p_occupied IS NULL OR p_total = 0 THEN '정보없음'
        WHEN p_demand > p_total                                   THEN '부족'
        WHEN p_occupied::numeric / p_total >= 0.8                 THEN '혼잡'
        ELSE '여유'
    END;
$$;

-- 축제 날짜 기준으로 어떤 날이 전/중/후/평시 인지
CREATE FUNCTION api_phase_of(p_festival_id int, p_day date)
RETURNS text LANGUAGE sql STABLE AS $$
    SELECT coalesce((SELECT phase FROM v_festival_phase
                     WHERE festival_id = p_festival_id AND p_day BETWEEN phase_start AND phase_end
                     LIMIT 1), '평시');
$$;


-- =====================================================================
-- 1) 축제 목록  — 첫 화면(대민·공무원 공통)
--    상태: 진행중 → 예정(가까운 순) → 종료(최근 순)
-- =====================================================================
CREATE FUNCTION api_festival_list(p_today date DEFAULT (now() AT TIME ZONE 'Asia/Seoul')::date)
RETURNS TABLE (
    festival_id int, name text, venue text, district text,
    start_date date, end_date date,
    status text,            -- 예정 / 진행중 / 종료
    d_day int,              -- 시작일까지 남은 날 (음수면 이미 시작)
    lat double precision, lon double precision,
    lots_1km int,           -- 반경 1km 주차장 수
    disabled_spaces_1km int,-- 반경 1km 장애인 전용면 합계
    has_data boolean        -- 축제 기간에 점유 기록(더미)이 있는지. false 면 분석 화면이 비어 있음
)
LANGUAGE sql STABLE AS $$
    SELECT f.festival_id, f.name, f.venue, f.district, f.start_date, f.end_date,
           CASE WHEN p_today < f.start_date THEN '예정'
                WHEN p_today <= f.end_date  THEN '진행중'
                ELSE '종료' END,
           f.start_date - p_today,
           f.lat, f.lon,
           coalesce(n.lots, 0), coalesce(n.disabled, 0),
           EXISTS (SELECT 1
                   FROM festival_parking fp
                   JOIN occupancy_log o ON o.lot_id = fp.lot_id
                   WHERE fp.festival_id = f.festival_id
                     AND o.observed_at >= f.start_date::timestamp AT TIME ZONE 'Asia/Seoul'
                     AND o.observed_at <  (f.end_date + 1)::timestamp AT TIME ZONE 'Asia/Seoul')
    FROM festival f
    LEFT JOIN LATERAL (
        SELECT count(*)::int AS lots, sum(p.disabled_spaces)::int AS disabled
        FROM festival_parking fp JOIN parking_lot p ON p.lot_id = fp.lot_id
        WHERE fp.festival_id = f.festival_id AND fp.distance_m <= 1000
    ) n ON true
    ORDER BY CASE WHEN p_today BETWEEN f.start_date AND f.end_date THEN 1
                  WHEN p_today < f.start_date THEN 2 ELSE 3 END,
             CASE WHEN p_today <= f.end_date THEN f.start_date END,
             f.end_date DESC;
$$;


-- =====================================================================
-- 2) 상단 숫자 카드(KPI) — 관제 화면 맨 위
--    p_at 시각 현재(주차장마다 가장 최근 기록) 반경 안 장애인면 현황 + 오늘(0시~p_at) 위반 건수
-- =====================================================================
CREATE FUNCTION api_festival_kpi(
    p_festival_id int,
    p_at          timestamptz DEFAULT now(),
    p_radius      int DEFAULT 1000)
RETURNS TABLE (
    festival_id int, name text,
    observed_at timestamptz,       -- 실제로 본 기록 중 가장 최근 시각 (기록이 없으면 NULL)
    phase text,                    -- 전 / 중 / 후 / 평시
    lots int,                      -- 반경 안 주차장 수 (좌표 있는 곳)
    lots_with_data int,            -- 그 중 점유 기록이 있는 곳 (= 장애인면이 있는 곳)
    disabled_capacity int,         -- 장애인면 합계
    disabled_occupied int,         -- 사용 중
    disabled_free int,             -- 빈 면
    disabled_demand int,           -- 장애인면을 원한 차량 수
    additional_needed int,         -- 지금 더 필요한 장애인면 (수요 - 면수, 0 이상)
    avg_general_occupancy numeric, -- 일반면 평균 점유율 (0~1)
    violations_today int,          -- 오늘 0시 ~ p_at 위반 건수
    violations_unhandled int       -- 그 중 '미처리'
)
LANGUAGE sql STABLE AS $$
    WITH lots AS (
        SELECT lot_id FROM festival_parking
        WHERE festival_id = p_festival_id AND distance_m <= p_radius
    ), snap AS (
        SELECT count(*)::int AS n, sum(o.disabled_total)::int AS cap, sum(o.disabled_occupied)::int AS occ,
               sum(o.disabled_demand)::int AS dem, round(avg(o.general_occupancy), 3) AS gen,
               max(o.observed_at) AS at
        FROM occ_at(p_at) o JOIN lots ON lots.lot_id = o.lot_id
    ), vio AS (
        SELECT count(*)::int AS n, (count(*) FILTER (WHERE v.status = '미처리'))::int AS un
        FROM violation v JOIN lots ON lots.lot_id = v.lot_id
        WHERE v.detected_at >= date_trunc('day', p_at, 'Asia/Seoul') AND v.detected_at <= p_at
    )
    SELECT f.festival_id, f.name, snap.at,
           api_phase_of(f.festival_id, (p_at AT TIME ZONE 'Asia/Seoul')::date),
           (SELECT count(*)::int FROM lots), snap.n,
           snap.cap, snap.occ, snap.cap - snap.occ, snap.dem,
           CASE WHEN snap.n > 0 THEN greatest(snap.dem - snap.cap, 0) END, snap.gen,
           vio.n, vio.un
    FROM festival f, snap, vio
    WHERE f.festival_id = p_festival_id;
$$;


-- =====================================================================
-- 3) 지도 — 축제 주변 주차장 GeoJSON (대민 페이지에서도 그대로 사용 가능, 차량번호 없음)
--    Leaflet / 카카오맵 / Mapbox 에 바로 넣을 수 있는 FeatureCollection 을 jsonb 한 덩어리로 돌려준다
-- =====================================================================
CREATE FUNCTION api_festival_map(
    p_festival_id int,
    p_at          timestamptz DEFAULT now(),
    p_radius      int DEFAULT 1000)
RETURNS jsonb
LANGUAGE sql STABLE AS $$
    WITH lots AS (
        SELECT p.lot_id, p.name, p.category, p.lot_type, p.fee_type,
               coalesce(p.address_road, p.address_jibun) AS address, p.geom,
               fp.distance_m, p.total_spaces, p.disabled_spaces, p.disabled_estimated,
               o.general_occupancy, o.disabled_occupied, o.disabled_demand, o.observed_at,
               (SELECT count(*)::int FROM violation v
                WHERE v.lot_id = p.lot_id
                  AND v.detected_at >= date_trunc('day', p_at, 'Asia/Seoul') AND v.detected_at <= p_at) AS violations_today
        FROM festival_parking fp
        JOIN parking_lot p ON p.lot_id = fp.lot_id
        LEFT JOIN occ_at(p_at) o ON o.lot_id = p.lot_id
        WHERE fp.festival_id = p_festival_id AND fp.distance_m <= p_radius
    )
    SELECT jsonb_build_object(
        'type', 'FeatureCollection',
        'festival', (SELECT jsonb_build_object('festival_id', f.festival_id, 'name', f.name, 'venue', f.venue,
                                               'start_date', f.start_date, 'end_date', f.end_date,
                                               'lat', f.lat, 'lon', f.lon)
                     FROM festival f WHERE f.festival_id = p_festival_id),
        'observed_at', (SELECT max(observed_at) FROM lots),
        'radius_m', p_radius,
        'features', coalesce(jsonb_agg(
            jsonb_build_object(
                'type', 'Feature',
                'geometry', ST_AsGeoJSON(l.geom, 6)::jsonb,
                'properties', jsonb_build_object(
                    'lot_id', l.lot_id, 'name', l.name, 'category', l.category, 'lot_type', l.lot_type,
                    'fee_type', l.fee_type, 'address', l.address, 'distance_m', l.distance_m,
                    'total_spaces', l.total_spaces, 'disabled_spaces', l.disabled_spaces,
                    'disabled_estimated', l.disabled_estimated,
                    'general_occupancy', l.general_occupancy,
                    'disabled_occupied', l.disabled_occupied,
                    'disabled_free', l.disabled_spaces - l.disabled_occupied,
                    'disabled_demand', l.disabled_demand,
                    'additional_needed', CASE WHEN l.disabled_demand IS NOT NULL THEN greatest(l.disabled_demand - l.disabled_spaces, 0) END,
                    'status', api_lot_status(l.disabled_spaces, l.disabled_occupied, l.disabled_demand),
                    'violations_today', l.violations_today,
                    'observed_at', l.observed_at)
            ) ORDER BY l.distance_m), '[]'::jsonb))
    FROM lots l;
$$;


-- =====================================================================
-- 4) 전·중·후 비교 — 막대/표 비교 차트
-- =====================================================================
CREATE FUNCTION api_festival_phase_compare(p_festival_id int, p_radius int DEFAULT 1000)
RETURNS TABLE (
    phase text, phase_start date, phase_end date,
    days int,                        -- 점유 기록이 있는 날 수 (0 이면 더미 기간 밖)
    avg_general_occupancy numeric,   -- 일반면 평균 점유율
    avg_disabled_occupancy numeric,  -- 장애인면 평균 사용률
    disabled_capacity int,           -- 반경 안 장애인면 합계
    peak_disabled_demand int,        -- 가장 붐빈 시각의 장애인면 수요
    peak_additional_needed int,      -- 가장 모자랐던 시각에 더 필요했던 면수
    violations int,
    violations_per_day numeric
)
LANGUAGE sql STABLE AS $$
    WITH ph AS (
        SELECT * FROM v_festival_phase WHERE festival_id = p_festival_id
    ), lots AS (
        SELECT lot_id FROM festival_parking WHERE festival_id = p_festival_id AND distance_m <= p_radius
    ), la AS (
        SELECT array_agg(lot_id) AS a FROM lots
    ), hourly AS (
        SELECT ph.phase, o.observed_at,
               sum(o.disabled_total) AS cap, sum(o.disabled_occupied) AS occ,
               sum(o.disabled_demand) AS dem, avg(o.general_occupancy) AS gen
        FROM ph CROSS JOIN la
        JOIN LATERAL occ_hourly(ph.phase_start::timestamp AT TIME ZONE 'Asia/Seoul',
                                (ph.phase_end + 1)::timestamp AT TIME ZONE 'Asia/Seoul', la.a) o ON true
        JOIN lots ON lots.lot_id = o.lot_id
        GROUP BY ph.phase, o.observed_at
    ), agg AS (
        SELECT phase,
               count(DISTINCT (observed_at AT TIME ZONE 'Asia/Seoul')::date)::int AS days,
               round(avg(gen), 3)                                   AS gen,
               round(sum(occ)::numeric / nullif(sum(cap), 0), 3)   AS dis_occ,
               max(cap)::int                                        AS cap,
               max(dem)::int                                        AS dem,
               max(greatest(dem - cap, 0))::int                     AS short
        FROM hourly GROUP BY phase
    ), vio AS (
        SELECT ph.phase, count(*)::int AS n
        FROM ph
        JOIN violation v
          ON v.detected_at >= ph.phase_start::timestamp AT TIME ZONE 'Asia/Seoul'
         AND v.detected_at <  (ph.phase_end + 1)::timestamp AT TIME ZONE 'Asia/Seoul'
        JOIN lots ON lots.lot_id = v.lot_id
        GROUP BY ph.phase
    )
    SELECT ph.phase, ph.phase_start, ph.phase_end,
           coalesce(agg.days, 0), agg.gen, agg.dis_occ, agg.cap, agg.dem, agg.short,
           coalesce(vio.n, 0),
           round(coalesce(vio.n, 0)::numeric / nullif(agg.days, 0), 1)
    FROM ph
    LEFT JOIN agg ON agg.phase = ph.phase
    LEFT JOIN vio ON vio.phase = ph.phase
    ORDER BY ph.phase_order;
$$;


-- =====================================================================
-- 5) 시간대별(0~23시) 전·중·후 비교 — 꺾은선 차트 3줄
-- =====================================================================
CREATE FUNCTION api_festival_hourly(p_festival_id int, p_radius int DEFAULT 1000)
RETURNS TABLE (
    phase text, hour int,
    avg_general_occupancy numeric,
    avg_disabled_occupancy numeric,
    avg_disabled_demand numeric,     -- 그 시간대 장애인면 수요 (하루 평균)
    disabled_capacity int,
    avg_additional_needed numeric,   -- 그 시간대 평균 부족 면수
    violations_per_day numeric
)
LANGUAGE sql STABLE AS $$
    WITH ph AS (
        SELECT * FROM v_festival_phase WHERE festival_id = p_festival_id
    ), lots AS (
        SELECT lot_id FROM festival_parking WHERE festival_id = p_festival_id AND distance_m <= p_radius
    ), la AS (
        SELECT array_agg(lot_id) AS a FROM lots
    ), hourly AS (
        SELECT ph.phase, o.observed_at,
               sum(o.disabled_total) AS cap, sum(o.disabled_occupied) AS occ,
               sum(o.disabled_demand) AS dem, avg(o.general_occupancy) AS gen
        FROM ph CROSS JOIN la
        JOIN LATERAL occ_hourly(ph.phase_start::timestamp AT TIME ZONE 'Asia/Seoul',
                                (ph.phase_end + 1)::timestamp AT TIME ZONE 'Asia/Seoul', la.a) o ON true
        JOIN lots ON lots.lot_id = o.lot_id
        GROUP BY ph.phase, o.observed_at
    ), days AS (
        SELECT phase, count(DISTINCT (observed_at AT TIME ZONE 'Asia/Seoul')::date) AS n
        FROM hourly GROUP BY phase
    ), agg AS (
        SELECT phase, extract(hour FROM observed_at AT TIME ZONE 'Asia/Seoul')::int AS hr,
               round(avg(gen), 3)                                 AS gen,
               round(sum(occ)::numeric / nullif(sum(cap), 0), 3) AS dis_occ,
               round(avg(dem), 1)                                 AS dem,
               max(cap)::int                                      AS cap,
               round(avg(greatest(dem - cap, 0)), 1)              AS short
        FROM hourly GROUP BY 1, 2
    ), vio AS (
        SELECT ph.phase, extract(hour FROM v.detected_at AT TIME ZONE 'Asia/Seoul')::int AS hr, count(*) AS n
        FROM ph
        JOIN violation v
          ON v.detected_at >= ph.phase_start::timestamp AT TIME ZONE 'Asia/Seoul'
         AND v.detected_at <  (ph.phase_end + 1)::timestamp AT TIME ZONE 'Asia/Seoul'
        JOIN lots ON lots.lot_id = v.lot_id
        GROUP BY 1, 2
    )
    SELECT ph.phase, h.hr, agg.gen, agg.dis_occ, agg.dem, agg.cap, agg.short,
           round(coalesce(vio.n, 0)::numeric / nullif(days.n, 0), 2)
    FROM ph
    CROSS JOIN generate_series(0, 23) AS h(hr)
    LEFT JOIN days ON days.phase = ph.phase
    LEFT JOIN agg  ON agg.phase = ph.phase AND agg.hr = h.hr
    LEFT JOIN vio  ON vio.phase = ph.phase AND vio.hr = h.hr
    ORDER BY ph.phase_order, h.hr;
$$;


-- =====================================================================
-- 6) 날짜별 추이 (시작 7일 전 ~ 끝난 7일 후) — 꺾은선/막대 차트
-- =====================================================================
CREATE FUNCTION api_festival_daily(p_festival_id int, p_radius int DEFAULT 1000)
RETURNS TABLE (
    day date, phase text,
    avg_general_occupancy numeric,
    disabled_capacity int,
    peak_disabled_demand int,   -- 그날 가장 붐빈 시각의 장애인면 수요
    peak_hour int,              -- 그 시각 (0~23)
    additional_needed int,      -- 그 시각에 더 필요했던 면수
    violations int
)
LANGUAGE sql STABLE AS $$
    WITH f AS (
        SELECT * FROM festival WHERE festival_id = p_festival_id
    ), lots AS (
        SELECT lot_id FROM festival_parking WHERE festival_id = p_festival_id AND distance_m <= p_radius
    ), la AS (
        SELECT array_agg(lot_id) AS a FROM lots
    ), hourly AS (
        SELECT o.observed_at, sum(o.disabled_total) AS cap, sum(o.disabled_demand) AS dem, avg(o.general_occupancy) AS gen
        FROM f CROSS JOIN la
        JOIN LATERAL occ_hourly((f.start_date - 7)::timestamp AT TIME ZONE 'Asia/Seoul',
                                (f.end_date + 8)::timestamp AT TIME ZONE 'Asia/Seoul', la.a) o ON true
        JOIN lots ON lots.lot_id = o.lot_id
        GROUP BY o.observed_at
    ), peak AS (
        SELECT DISTINCT ON (d) (observed_at AT TIME ZONE 'Asia/Seoul')::date AS d,
               extract(hour FROM observed_at AT TIME ZONE 'Asia/Seoul')::int AS hr, cap, dem
        FROM hourly ORDER BY d, dem DESC, observed_at
    ), gen AS (
        SELECT (observed_at AT TIME ZONE 'Asia/Seoul')::date AS d, round(avg(gen), 3) AS gen
        FROM hourly GROUP BY 1
    ), vio AS (
        SELECT (v.detected_at AT TIME ZONE 'Asia/Seoul')::date AS d, count(*)::int AS n
        FROM f
        JOIN violation v
          ON v.detected_at >= (f.start_date - 7)::timestamp AT TIME ZONE 'Asia/Seoul'
         AND v.detected_at <  (f.end_date + 8)::timestamp AT TIME ZONE 'Asia/Seoul'
        JOIN lots ON lots.lot_id = v.lot_id
        GROUP BY 1
    )
    SELECT ds.d::date,
           api_phase_of(p_festival_id, ds.d::date),
           gen.gen, peak.cap::int, peak.dem::int, peak.hr,
           CASE WHEN peak.dem IS NOT NULL THEN greatest(peak.dem - peak.cap, 0)::int END,
           coalesce(vio.n, 0)
    FROM f
    CROSS JOIN generate_series(f.start_date - 7, f.end_date + 7, interval '1 day') AS ds(d)
    LEFT JOIN peak ON peak.d = ds.d::date
    LEFT JOIN gen  ON gen.d  = ds.d::date
    LEFT JOIN vio  ON vio.d  = ds.d::date
    ORDER BY ds.d;
$$;


-- =====================================================================
-- 7) 추가 필요 면수 — 주차장별 (공무원 알림 "어느 주차장에 몇 면 더 준비?")
--    축제 기간 중 각 주차장에서 장애인면이 가장 모자랐던 시각과 면수
--    반경 전체 합계는 05_views.sql 의 festival_shortage(축제번호, 반경) 를 쓰면 됨
-- =====================================================================
CREATE FUNCTION api_festival_shortage_lots(p_festival_id int, p_radius int DEFAULT 1000)
RETURNS TABLE (
    lot_id int, name text, category text, distance_m int,
    disabled_spaces int, disabled_estimated boolean,
    peak_demand int,          -- 가장 붐빈 시각의 장애인면 수요
    additional_needed int,    -- 그때 모자란 면수 = 추가로 준비하면 좋을 면수
    short_hours int,          -- 축제 기간 중 모자랐던 시간 수 (1시간 평균 기준)
    peak_at timestamptz,      -- 가장 모자랐던 시간(정시)
    lat double precision, lon double precision
)
LANGUAGE sql STABLE AS $$
    WITH f AS (
        SELECT * FROM festival WHERE festival_id = p_festival_id
    ), h AS (
        SELECT o.lot_id, o.observed_at, o.disabled_total, o.disabled_demand,
               o.disabled_demand - o.disabled_total AS short
        FROM f
        JOIN festival_parking fp ON fp.festival_id = f.festival_id AND fp.distance_m <= p_radius
        CROSS JOIN (SELECT array_agg(lot_id) AS a FROM festival_parking
                    WHERE festival_id = p_festival_id AND distance_m <= p_radius) la
        JOIN LATERAL occ_hourly(f.start_date::timestamp AT TIME ZONE 'Asia/Seoul',
                                (f.end_date + 1)::timestamp AT TIME ZONE 'Asia/Seoul', la.a) o ON o.lot_id = fp.lot_id
    ), peak AS (
        SELECT DISTINCT ON (lot_id) lot_id, observed_at, disabled_demand, short
        FROM h ORDER BY lot_id, short DESC, observed_at
    ), cnt AS (
        SELECT lot_id, count(*) FILTER (WHERE round(short) > 0)::int AS n FROM h GROUP BY lot_id
    )
    SELECT p.lot_id, p.name, p.category, fp.distance_m, p.disabled_spaces, p.disabled_estimated,
           round(peak.disabled_demand)::int, round(peak.short)::int, cnt.n, peak.observed_at, p.lat, p.lon
    FROM peak
    JOIN cnt USING (lot_id)
    JOIN parking_lot p ON p.lot_id = peak.lot_id
    JOIN festival_parking fp ON fp.festival_id = p_festival_id AND fp.lot_id = peak.lot_id
    WHERE round(peak.short) > 0
    ORDER BY peak.short DESC, cnt.n DESC, fp.distance_m;
$$;


-- =====================================================================
-- 8) 위반 많은 주차장 TOP N — 순위표
--    p_phase: '전' / '중' / '후' / NULL(전·중·후 전체)
-- =====================================================================
CREATE FUNCTION api_festival_violation_top(
    p_festival_id int,
    p_phase       text DEFAULT '중',
    p_radius      int  DEFAULT 1000,
    p_limit       int  DEFAULT 10)
RETURNS TABLE (
    rank int, lot_id int, name text, district text, distance_m int,
    disabled_spaces int,
    violations int, unhandled int,
    top_type text,              -- 가장 많은 위반 유형
    lat double precision, lon double precision
)
LANGUAGE sql STABLE AS $$
    WITH ph AS (
        SELECT * FROM v_festival_phase
        WHERE festival_id = p_festival_id AND (p_phase IS NULL OR phase = p_phase)
    ), v AS (
        SELECT v.lot_id, v.violation_type, v.status
        FROM ph
        JOIN violation v
          ON v.detected_at >= ph.phase_start::timestamp AT TIME ZONE 'Asia/Seoul'
         AND v.detected_at <  (ph.phase_end + 1)::timestamp AT TIME ZONE 'Asia/Seoul'
        JOIN festival_parking fp ON fp.festival_id = p_festival_id AND fp.lot_id = v.lot_id AND fp.distance_m <= p_radius
    ), agg AS (
        SELECT lot_id, count(*)::int AS n, (count(*) FILTER (WHERE status = '미처리'))::int AS un,
               mode() WITHIN GROUP (ORDER BY violation_type) AS top_type
        FROM v GROUP BY lot_id
    )
    SELECT (row_number() OVER (ORDER BY agg.n DESC, fp.distance_m))::int,
           p.lot_id, p.name, p.district, fp.distance_m, p.disabled_spaces,
           agg.n, agg.un, agg.top_type, p.lat, p.lon
    FROM agg
    JOIN parking_lot p ON p.lot_id = agg.lot_id
    JOIN festival_parking fp ON fp.festival_id = p_festival_id AND fp.lot_id = agg.lot_id
    ORDER BY agg.n DESC, fp.distance_m
    LIMIT p_limit;
$$;


-- =====================================================================
-- 9) 위반 목록 — 실시간 위반 알림 피드 / 처리 화면 (공무원 전용: 차량번호 포함)
--    p_festival_id 가 NULL 이면 전체 주차장
-- =====================================================================
CREATE FUNCTION api_violation_list(
    p_festival_id int         DEFAULT NULL,
    p_from        timestamptz DEFAULT NULL,
    p_to          timestamptz DEFAULT NULL,
    p_status      text        DEFAULT NULL,   -- '미처리' / '계도' / '과태료부과' / '오탐'
    p_radius      int         DEFAULT 1000,
    p_limit       int         DEFAULT 50,
    p_offset      int         DEFAULT 0)
RETURNS TABLE (
    violation_id bigint, detected_at timestamptz,
    lot_id int, lot_name text, slot_no int, distance_m int,
    plate_number text, violation_type text, status text, detected_by text, image_path text,
    lat double precision, lon double precision,
    video_path text, ended_at timestamptz,
    ongoing boolean,      -- 기준 시각(p_to, 없으면 지금)에 아직 위반 중인지
    duration_min int      -- 위반 시간(분). 진행 중이면 기준 시각까지
)
LANGUAGE sql STABLE AS $$
    SELECT v.violation_id, v.detected_at, v.lot_id, p.name, v.slot_no, fp.distance_m,
           v.plate_number, v.violation_type, v.status, v.detected_by, v.image_path, p.lat, p.lon,
           v.video_path, v.ended_at,
           (v.ended_at IS NULL OR v.ended_at > COALESCE(p_to, now())),
           (extract(epoch FROM LEAST(COALESCE(v.ended_at, 'infinity'), COALESCE(p_to, now())) - v.detected_at) / 60)::int
    FROM violation v
    JOIN parking_lot p ON p.lot_id = v.lot_id
    LEFT JOIN festival_parking fp ON fp.festival_id = p_festival_id AND fp.lot_id = v.lot_id
    WHERE (p_festival_id IS NULL OR fp.distance_m <= p_radius)
      AND (p_from   IS NULL OR v.detected_at >= p_from)
      AND (p_to     IS NULL OR v.detected_at <= p_to)
      AND (p_status IS NULL OR v.status = p_status)
    ORDER BY v.detected_at DESC, v.violation_id DESC
    LIMIT p_limit OFFSET p_offset;
$$;


-- =====================================================================
-- 10) 위반 등록 — AI(번호판 인식)가 위반을 찾으면 호출. 새 violation_id 를 돌려줌
-- =====================================================================
CREATE FUNCTION api_violation_create(
    p_lot_id         int,
    p_slot_no        int,
    p_detected_at    timestamptz,
    p_plate_number   text,
    p_violation_type text,                 -- '무표지주차' / '표지부당사용' / '주차방해'
    p_detected_by    text DEFAULT 'ai',    -- 'ai' / 'officer'
    p_image_path     text DEFAULT NULL,
    p_video_path     text DEFAULT NULL)
RETURNS bigint
LANGUAGE sql VOLATILE AS $$
    INSERT INTO violation (lot_id, slot_no, detected_at, plate_number, violation_type, detected_by, image_path, video_path)
    VALUES (p_lot_id, p_slot_no, p_detected_at, p_plate_number, p_violation_type, p_detected_by, p_image_path, p_video_path)
    RETURNING violation_id;
$$;


-- =====================================================================
-- 10-2) 위반 종료 — AI 가 위반 차량(또는 적재물)이 빠진 걸 확인하면 호출
--       없는 번호면 0행 → 404. 종료 시각이 발생 시각보다 빠르면 DB 오류 → 400
-- =====================================================================
CREATE FUNCTION api_violation_end(p_violation_id bigint, p_ended_at timestamptz DEFAULT now())
RETURNS TABLE (violation_id bigint, detected_at timestamptz, ended_at timestamptz, duration_min int)
LANGUAGE sql VOLATILE AS $$
    UPDATE violation SET ended_at = p_ended_at
    WHERE violation.violation_id = p_violation_id
    RETURNING violation.violation_id, violation.detected_at, violation.ended_at,
              (extract(epoch FROM violation.ended_at - violation.detected_at) / 60)::int;
$$;


-- =====================================================================
-- 11) 위반 처리 상태 바꾸기 — 공무원이 "계도/과태료부과/오탐" 버튼을 누를 때
--     없는 번호면 빈 결과(0행) → 백엔드는 404 로 응답
-- =====================================================================
CREATE FUNCTION api_violation_set_status(p_violation_id bigint, p_status text)
RETURNS TABLE (violation_id bigint, status text)
LANGUAGE sql VOLATILE AS $$
    UPDATE violation SET status = p_status
    WHERE violation.violation_id = p_violation_id
    RETURNING violation.violation_id, violation.status;
$$;


-- =====================================================================
-- 12) 내 주변 주차장 — 대민 페이지 "지금 위치에서 가까운 장애인 주차면"
-- =====================================================================
CREATE FUNCTION api_parking_nearby(
    p_lat    double precision,
    p_lon    double precision,
    p_radius int         DEFAULT 500,
    p_at     timestamptz DEFAULT now(),
    p_limit  int         DEFAULT 30)
RETURNS TABLE (
    lot_id int, name text, category text, fee_type text, address text, distance_m int,
    total_spaces int, disabled_spaces int, disabled_free int,
    general_occupancy numeric, status text,
    lat double precision, lon double precision
)
LANGUAGE sql STABLE AS $$
    SELECT p.lot_id, p.name, p.category, p.fee_type, coalesce(p.address_road, p.address_jibun),
           round(ST_Distance(p.geom, ST_MakePoint(p_lon, p_lat)::geography))::int AS distance_m,
           p.total_spaces, p.disabled_spaces, p.disabled_spaces - o.disabled_occupied,
           o.general_occupancy, api_lot_status(p.disabled_spaces, o.disabled_occupied, o.disabled_demand),
           p.lat, p.lon
    FROM parking_lot p
    LEFT JOIN occ_at(p_at) o ON o.lot_id = p.lot_id
    WHERE p.coord_ok
      AND ST_DWithin(p.geom, ST_MakePoint(p_lon, p_lat)::geography, p_radius)
    ORDER BY distance_m
    LIMIT p_limit;
$$;


-- =====================================================================
-- 17) 점유 기록 넣기 (API.md ⑰) — 센서/카메라(AI) 집계가 주차장마다 1분에 한 번 호출
--     시각은 분 단위로 내려서 저장. 같은 주차장·같은 분에 또 들어오면 덮어씀 (재전송해도 중복 안 생김)
--     장애인면 수(disabled_total)는 parking_lot 의 값을 씀
-- =====================================================================
CREATE FUNCTION api_occupancy_upsert(
    p_lot_id            int,
    p_observed_at       timestamptz,
    p_general_occupancy numeric,   -- 일반면 점유율 0~1
    p_disabled_occupied int,       -- 장애인면 중 정상 차량이 쓰는 면 수
    p_disabled_demand   int DEFAULT NULL)  -- 장애인면을 원한 차량 수 (모르면 생략 → occupied 와 같게)
RETURNS TABLE (lot_id int, observed_at timestamptz)
LANGUAGE sql VOLATILE AS $$
    INSERT INTO occupancy_log AS o (lot_id, observed_at, general_occupancy, disabled_total,
                                    disabled_occupied, disabled_demand, is_dummy)
    SELECT p.lot_id, date_trunc('minute', p_observed_at), p_general_occupancy, p.disabled_spaces,
           p_disabled_occupied, greatest(coalesce(p_disabled_demand, p_disabled_occupied), p_disabled_occupied), false
    FROM parking_lot p WHERE p.lot_id = p_lot_id
    ON CONFLICT (lot_id, observed_at) DO UPDATE
       SET general_occupancy = EXCLUDED.general_occupancy,
           disabled_total    = EXCLUDED.disabled_total,
           disabled_occupied = EXCLUDED.disabled_occupied,
           disabled_demand   = EXCLUDED.disabled_demand,
           is_dummy          = false
    RETURNING o.lot_id, o.observed_at;
$$;
