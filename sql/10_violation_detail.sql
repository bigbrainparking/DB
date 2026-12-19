-- =====================================================================
-- ⑪-2 위반 상세(api_violation_detail)에 AI 신뢰도·탐지 장비 칸 추가 (2026-12-19, 프론트·백엔드 요청)
--
--   결과 맨 뒤에 두 칸이 붙음 (앞의 칸 순서·이름은 그대로)
--     confidence : violation.confidence (AI 신뢰도 %, 단속원 등록이면 null)
--     device_id  : violation.device_id  (탐지 장비, 예: CAM-0066)
--   두 칸은 09_frontend.sql 에서 만들어지므로 08 이 아니라 09 다음에 실행해야 합니다.
--
-- 여러 번 실행해도 됩니다. 데이터는 바꾸지 않고 함수만 다시 만듭니다.
-- ⚠️ 08_integration.sql 을 다시 실행하면 예전 모양으로 돌아가므로 이 파일도 다시 실행하세요.
-- =====================================================================
\set ON_ERROR_STOP on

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
    festival_id int, festival_name text, festival_distance_m int,
    confidence smallint,   -- AI 신뢰도 % (0~100). 단속원 직접 등록이면 null
    device_id text         -- 찾은 장비 (device.device_id, 예: CAM-0066). 없으면 null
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
           f.festival_id, f.name, f.distance_m,
           v.confidence, v.device_id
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


-- 백엔드 계정 권한 (함수를 지우고 다시 만들었으므로)
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'parking_app') THEN
        GRANT EXECUTE ON FUNCTION api_violation_detail(bigint) TO parking_app;
    END IF;
END $$;

\echo '10_violation_detail.sql 완료'
