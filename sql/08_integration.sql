-- =====================================================================
-- 백엔드·프론트 연결용 추가 (2026-12-17, 팀 연결 체크리스트 docs/INTEGRATION.md 와 짝)
--
--   1) 위반 처리 기록: 누가·언제·어떤 메모로 계도/과태료/오탐 처리했는지 (violation 칸 3개 추가)
--      api_violation_set_status 에 처리자·메모를 받도록 확장 (예전처럼 2개 인자로 불러도 됨)
--   2) api_violation_detail : 위반 하나 상세 (팝업·증거 사진/영상·처리 이력)
--   3) api_lot_hourly       : 주차장 × 1시간 점유율 표 (백엔드의 더미 hourly-matrix 를 진짜로 바꿀 때)
--   4) api_data_info        : DB 에 들어 있는 데이터 기간·건수 (프론트 시연 시각 기본값, 상태 확인)
--
-- 여러 번 실행해도 됩니다. load_all.sql 마지막에 자동 실행되고,
-- 이미 데이터가 들어 있는 서버에는 이 파일만 따로 실행해도 됩니다 (데이터는 지워지지 않음).
-- ⚠️ 06_api.sql 을 다시 실행하면 api_ 함수가 모두 지워지므로 이 파일도 다시 실행해야 합니다.
-- =====================================================================
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------
-- 1) 위반 처리 기록 칸
-- ---------------------------------------------------------------------
ALTER TABLE violation ADD COLUMN IF NOT EXISTS handled_at  timestamptz;  -- 마지막으로 상태를 바꾼 시각
ALTER TABLE violation ADD COLUMN IF NOT EXISTS handled_by  integer;      -- 처리한 사용자 (app_user.user_id)
ALTER TABLE violation ADD COLUMN IF NOT EXISTS handle_memo text;         -- 처리 메모 ("현장 계도 완료" 등)
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'violation_handled_by_fkey') THEN
        ALTER TABLE violation ADD CONSTRAINT violation_handled_by_fkey
            FOREIGN KEY (handled_by) REFERENCES app_user(user_id) ON DELETE SET NULL;
    END IF;
END $$;


-- ---------------------------------------------------------------------
-- 1-2) 위반 처리 상태 바꾸기 (⑪, 확장판)
--   p_status  : '계도' / '과태료부과' / '오탐' / '미처리'(잘못 누른 걸 되돌릴 때)
--   p_user_id : 로그인한 사용자 번호 (토큰에서 꺼낸 값). viewer(조회만) 면 DB 오류 → 403
--   p_memo    : 처리 메모 (생략 가능)
--   없는 위반 번호면 0행 → 404, 허용 안 되는 상태값이면 DB 오류 → 400
--   '미처리' 로 되돌리면 처리 시각·처리자·메모가 지워짐
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_violation_set_status(bigint, text);
DROP FUNCTION IF EXISTS api_violation_set_status(bigint, text, int, text);
CREATE FUNCTION api_violation_set_status(
    p_violation_id bigint,
    p_status       text,
    p_user_id      int  DEFAULT NULL,
    p_memo         text DEFAULT NULL)
RETURNS TABLE (violation_id bigint, status text, handled_at timestamptz,
               handled_by int, handled_by_name text, handle_memo text)
-- SECURITY DEFINER: 백엔드 계정은 사용자 테이블을 직접 못 보지만 처리자 권한·이름 확인은 해야 해서
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_role text;
BEGIN
    IF p_user_id IS NOT NULL THEN
        SELECT u.role INTO v_role FROM app_user u WHERE u.user_id = p_user_id AND u.is_active;
        IF v_role IS NULL THEN
            RAISE EXCEPTION '없거나 비활성화된 사용자입니다 (user_id=%)', p_user_id USING ERRCODE = '42501';
        ELSIF v_role = 'viewer' THEN
            RAISE EXCEPTION '조회 전용 계정은 위반을 처리할 수 없습니다' USING ERRCODE = '42501';
        END IF;
    END IF;

    RETURN QUERY
    UPDATE violation v
       SET status      = p_status,
           handled_at  = CASE WHEN p_status = '미처리' THEN NULL ELSE now() END,
           handled_by  = CASE WHEN p_status = '미처리' THEN NULL ELSE p_user_id END,
           handle_memo = CASE WHEN p_status = '미처리' THEN NULL ELSE p_memo END
     WHERE v.violation_id = p_violation_id
    RETURNING v.violation_id, v.status, v.handled_at, v.handled_by,
              (SELECT u.name FROM app_user u WHERE u.user_id = v.handled_by),
              v.handle_memo;
END $$;


-- ---------------------------------------------------------------------
-- 2) 위반 하나 상세 — 위반 목록에서 한 줄을 눌렀을 때 뜨는 팝업
--    증거 사진(image_path)·영상(video_path)·처리 이력·가장 가까운 진행/예정 축제까지 한 번에
--    없는 번호면 0행 → 404
--    ※ 신뢰도(confidence)·장비(device_id) 칸을 붙인 최신 모양은 10_violation_detail.sql 에서 다시 만듦
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_violation_detail(bigint);
CREATE FUNCTION api_violation_detail(p_violation_id bigint)
RETURNS TABLE (
    violation_id bigint, detected_at timestamptz, ended_at timestamptz,
    ongoing boolean, duration_min int,
    violation_type text, plate_number text, detected_by text,
    status text, handled_at timestamptz, handled_by int, handled_by_name text, handle_memo text,
    image_path text, video_path text,
    lot_id int, lot_name text, slot_no int, district text, category text, address text,
    disabled_spaces int, lat double precision, lon double precision,
    festival_id int, festival_name text, festival_distance_m int
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$   -- 처리자 이름(app_user) 때문에
    SELECT v.violation_id, v.detected_at, v.ended_at,
           (v.ended_at IS NULL OR v.ended_at > now()),
           (extract(epoch FROM COALESCE(v.ended_at, now()) - v.detected_at) / 60)::int,
           v.violation_type, v.plate_number, v.detected_by,
           v.status, v.handled_at, v.handled_by, u.name, v.handle_memo,
           v.image_path, v.video_path,
           p.lot_id, p.name, v.slot_no, p.district, p.category, coalesce(p.address_road, p.address_jibun),
           p.disabled_spaces, p.lat, p.lon,
           f.festival_id, f.name, f.distance_m
    FROM violation v
    JOIN parking_lot p ON p.lot_id = v.lot_id
    LEFT JOIN app_user u ON u.user_id = v.handled_by
    -- 위반 날짜가 전·중·후(시작 7일 전~끝난 7일 후) 안에 드는 축제 중 가장 가까운 곳 (2km 안)
    LEFT JOIN LATERAL (
        SELECT fe.festival_id, fe.name, fp.distance_m
        FROM festival_parking fp JOIN festival fe ON fe.festival_id = fp.festival_id
        WHERE fp.lot_id = v.lot_id
          AND (v.detected_at AT TIME ZONE 'Asia/Seoul')::date BETWEEN fe.start_date - 7 AND fe.end_date + 7
        ORDER BY fp.distance_m
        LIMIT 1
    ) f ON true
    WHERE v.violation_id = p_violation_id;
$$;


-- ---------------------------------------------------------------------
-- 3) 주차장 × 1시간 점유율 표 (히트맵·주차장별 시간대 그래프)
--    백엔드 main 의 GET /api/v1/stats/hourly-matrix (더미 3건) 를 실제 데이터로 바꿀 때 쓰기
--      device_id → lot_id/lot_name, hour_start → hour_start, actual_utilization_rate(0~100) → general_occupancy_pct
--    p_festival_id 를 주면 그 축제 반경 안 주차장만, NULL 이면 p_lot_ids 로 고른 주차장만
--    기간: p_from 이상 p_to 미만. 너무 길면 행이 많아지므로 31일까지만 계산 (넘으면 p_from+31일에서 자름)
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_lot_hourly(int, timestamptz, timestamptz, int, int[]);
CREATE FUNCTION api_lot_hourly(
    p_festival_id int,
    p_from        timestamptz,
    p_to          timestamptz,
    p_radius      int   DEFAULT 1000,
    p_lot_ids     int[] DEFAULT NULL)
RETURNS TABLE (
    lot_id int, lot_name text, distance_m int, hour_start timestamptz,
    general_occupancy_pct numeric,     -- 일반면 점유율 % (0~100)
    disabled_spaces int,
    disabled_occupied numeric,         -- 그 1시간 평균 장애인면 사용 수
    disabled_occupancy_pct numeric,    -- 장애인면 사용률 % (장애인면 0면이면 null)
    disabled_demand numeric,
    samples int                        -- 그 1시간에 들어온 기록 수 (1분 기록이면 최대 60, 더미 1시간 기록이면 1)
)
LANGUAGE sql STABLE AS $$
    WITH lots AS (
        SELECT p.lot_id, p.name, fp.distance_m
        FROM parking_lot p
        LEFT JOIN festival_parking fp ON fp.festival_id = p_festival_id AND fp.lot_id = p.lot_id
        WHERE (p_festival_id IS NOT NULL AND fp.distance_m <= p_radius)
           OR (p_festival_id IS NULL AND p.lot_id = ANY (p_lot_ids))
    )
    SELECT l.lot_id, l.name, l.distance_m, h.observed_at,
           round(100 * h.general_occupancy, 1),
           h.disabled_total,
           round(h.disabled_occupied, 1),
           round(100 * h.disabled_occupied / NULLIF(h.disabled_total, 0), 1),
           round(h.disabled_demand, 1),
           h.samples
    FROM occ_hourly(p_from, LEAST(p_to, p_from + interval '31 days'),
                    ARRAY(SELECT lot_id FROM lots)) h
    JOIN lots l ON l.lot_id = h.lot_id
    ORDER BY l.distance_m NULLS LAST, l.lot_id, h.observed_at;
$$;


-- ---------------------------------------------------------------------
-- 4) DB 에 들어 있는 데이터 범위 — 프론트 "시연 시각" 기본값, 백엔드 상태 확인 화면
--    점유 기록 전체를 훑는 부분이 있어 0.2~0.5초 걸림 → 화면 열 때 한 번만 부르기
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_data_info();
CREATE FUNCTION api_data_info()
RETURNS TABLE (
    server_time timestamptz,
    occupancy_from timestamptz, occupancy_to timestamptz,   -- 점유 기록이 있는 기간 (더미 포함)
    occupancy_rows bigint,
    real_occupancy_last timestamptz,  -- 센서/시뮬레이터가 실제로 넣은 마지막 점유 기록 (없으면 null)
    violations_total bigint, violations_ai bigint, violations_officer bigint,
    ai_violation_last timestamptz,    -- AI 가 넣은 마지막 위반 시각
    festivals int, parking_lots int, disabled_spaces int
)
LANGUAGE sql STABLE AS $$
    SELECT now(),
           (SELECT min(observed_at) FROM occupancy_log),
           (SELECT max(observed_at) FROM occupancy_log),
           (SELECT reltuples::bigint FROM pg_class WHERE oid = 'occupancy_log'::regclass),  -- 대략값 (빠름)
           (SELECT max(observed_at) FROM occupancy_log WHERE NOT is_dummy),
           (SELECT count(*) FROM violation),
           (SELECT count(*) FROM violation WHERE detected_by = 'ai'),
           (SELECT count(*) FROM violation WHERE detected_by = 'officer'),
           (SELECT max(detected_at) FROM violation WHERE detected_by = 'ai'),
           (SELECT count(*)::int FROM festival),
           (SELECT count(*)::int FROM parking_lot),
           (SELECT count(*)::int FROM disabled_space);
$$;

-- 백엔드 계정이 있으면 새 함수 실행 권한 주기 (load_all 직후엔 grant_app_user.sql 이 다시 줌)
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'parking_app') THEN
        GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO parking_app;
        GRANT SELECT, UPDATE ON violation TO parking_app;
    END IF;
END $$;
