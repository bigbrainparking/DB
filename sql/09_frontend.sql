-- =====================================================================
-- 프론트(Frontend PR #1, Streamlit ADM-01~08) 연결용 추가 (2026-12-19)
-- 팀 결정과 대응표는 docs/FRONTEND_MAPPING.md
--
--   1) 축제 약칭 (festival.short_name)
--   2) 위반 상태값 추가: 미처리 → 확인중 → 정상이용 / 계도 / 과태료부과 / 오탐
--      + 일별 KPI(api_kpi_daily) 처리율 기준 수정
--   3) 처리 기록 여러 줄 (violation_log) + 메모 + 자동 기록 트리거
--   4) AI 신뢰도(violation.confidence), 탐지 장비(violation.device_id)
--   5) 장비(device) — 실제 데이터가 없어 더미. 양림동 공영주차장 카메라 1대만 '실제 AI 카메라'
--   6) 관리 구역 = 축제 반경 500m 안 주차장 전체 (api_festival_zones)
--   7) 프론트 모양 그대로의 함수: 위반 의심 목록, 일별 요약, 지역별 합계
--   8) 사전 준비 체크리스트 (서버에 저장) + 지난 회차 위반 수 (더미)
--
-- 여러 번 실행해도 됩니다. load_all.sql 마지막에 자동 실행되고,
-- 이미 데이터가 들어 있는 서버에는 이 파일만 따로 실행해도 됩니다.
--   - 처리 기록·체크리스트(사람이 남긴 것)는 지워지지 않음
--   - 장비 더미는 매번 같은 값으로 다시 만들어짐 (seed 고정과 같은 방식: hashtext)
-- ⚠️ 06_api.sql 을 다시 실행하면 api_ 함수가 모두 지워지므로 08, 09, 10 도 다시 실행해야 합니다.
-- =====================================================================
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------
-- 1) 축제 약칭 — 카드·차트처럼 좁은 곳에 쓸 짧은 이름
-- ---------------------------------------------------------------------
ALTER TABLE festival ADD COLUMN IF NOT EXISTS short_name text;
UPDATE festival f SET short_name = s.short_name
FROM (VALUES
    (1, '고싸움놀이'), (2, '금남로 차 없는 거리'), (3, '양동통맥'), (4, '국가유산 야행'),
    (5, '사직연등'), (6, '스트릿컬처페스타'), (7, '무등산 인문'), (8, '사직단오제'),
    (9, '광주비엔날레'), (10, '그라제'), (11, '충장축제'), (12, '버스킹 월드컵'),
    (13, '펫크닉'), (14, '사운드파크'), (15, '서창억새'), (16, '굿모닝양림'),
    (17, '김치축제'), (18, '프린지페스티벌'), (19, '비엔날레 콘서트1'), (20, '비엔날레 콘서트2'),
    (21, '비엔날레 콘서트3'), (22, '비엔날레 콘서트4'), (23, '양림 크리스마스')
) AS s(festival_id, short_name)
WHERE f.festival_id = s.festival_id;
UPDATE festival SET short_name = name WHERE short_name IS NULL;   -- 새 축제가 생기면 일단 원래 이름

-- ① 축제 목록에 short_name 칸 추가 (백엔드 요청 12/19). 06_api.sql 과 같은 내용 + 맨 뒤 short_name
DROP FUNCTION IF EXISTS api_festival_list(date);
CREATE FUNCTION api_festival_list(p_today date DEFAULT (now() AT TIME ZONE 'Asia/Seoul')::date)
RETURNS TABLE (
    festival_id int, name text, venue text, district text,
    start_date date, end_date date,
    status text,            -- 예정 / 진행중 / 종료
    d_day int,              -- 시작일까지 남은 날 (음수면 이미 시작)
    lat double precision, lon double precision,
    lots_1km int,           -- 반경 1km 주차장 수
    disabled_spaces_1km int,-- 반경 1km 장애인 전용면 합계
    has_data boolean,       -- 축제 기간에 점유 기록(더미)이 있는지. false 면 분석 화면이 비어 있음
    short_name text         -- 약칭 (09 에서 추가, 맨 뒤라 기존 칸 순서는 그대로)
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
                     AND o.observed_at <  (f.end_date + 1)::timestamp AT TIME ZONE 'Asia/Seoul'),
           f.short_name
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


-- ---------------------------------------------------------------------
-- 2) 위반 상태값 추가
--   미처리   : AI 가 찾았고 아직 아무도 안 봄            (프론트 unc)
--   확인중   : 담당자가 현장 확인하러 감                  (프론트 prog)
--   정상이용 : 가 보니 등록 차량·정상 이용 = 위반 아님   (프론트 done + 정상 이용 확인)
--   계도 / 과태료부과 / 오탐                             (프론트 done + 각 결과)
-- ---------------------------------------------------------------------
DO $$
DECLARE c text;
BEGIN
    FOR c IN SELECT conname FROM pg_constraint
             WHERE conrelid = 'violation'::regclass AND contype = 'c'
               AND pg_get_constraintdef(oid) LIKE '%status%'
    LOOP
        EXECUTE format('ALTER TABLE violation DROP CONSTRAINT %I', c);
    END LOOP;
END $$;
ALTER TABLE violation ADD CONSTRAINT violation_status_check
    CHECK (status IN ('미처리','확인중','정상이용','계도','과태료부과','오탐'));

-- 더미에도 새 상태가 보이게: 더미 미처리의 약 1/4 → 확인중, 더미 오탐의 약 절반 → 정상이용
-- (사람이 손댄 위반(handled_at 있음)은 건드리지 않음. 한 번 바뀌면 다시 실행해도 그대로)
DROP TRIGGER IF EXISTS violation_log_upd ON violation;   -- 더미 바꾸는 건 처리 기록에 안 남김 (아래 3번에서 다시 만듦)
UPDATE violation SET status = '확인중'
WHERE detected_by = 'dummy' AND handled_at IS NULL AND status = '미처리'
  AND abs(hashtext('prog' || violation_id)) % 4 = 0;
UPDATE violation SET status = '정상이용'
WHERE detected_by = 'dummy' AND handled_at IS NULL AND status = '오탐'
  AND abs(hashtext('normal' || violation_id)) % 2 = 0;


-- ---------------------------------------------------------------------
-- 4) AI 신뢰도·탐지 장비 칸 (5번 장비보다 먼저 칸만 만들어 둠)
-- ---------------------------------------------------------------------
ALTER TABLE violation ADD COLUMN IF NOT EXISTS confidence smallint
    CHECK (confidence IS NULL OR confidence BETWEEN 0 AND 100);   -- AI 신뢰도 %. 단속원 등록이면 NULL
ALTER TABLE violation ADD COLUMN IF NOT EXISTS device_id text;    -- 찾은 장비 (device.device_id)

-- 더미 위반의 신뢰도: 60~99% (위반 번호로 고정된 값)
UPDATE violation SET confidence = 60 + abs(hashtext('conf' || violation_id)) % 40
WHERE confidence IS NULL AND detected_by = 'dummy';


-- ---------------------------------------------------------------------
-- 5) 장비 (더미)
--   - 축제 반경 500m 안의 장애인면 있는 주차장마다 AI 카메라 1대 ('CAM-0066')
--   - 그 중 약 40% 는 차량 감지 센서도 1대 ('SNS-0066')
--   - 양림동 공영주차장(lot 66) 카메라 = 실제 AI 결과가 들어오는 카메라 (is_real = true)
--     (data/manual/camera_zone_map.csv 의 1번 칸, AI 위반 11건이 이 주차장)
--   - 상태(정상/확인 필요/미확인)는 저장하지 않고 device_status_at() 이 시각마다 계산
--     실제 장비 신호가 오면 device_status_log 에 넣으면 그 값을 먼저 씀
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS device CASCADE;
CREATE TABLE device (
    device_id    text PRIMARY KEY,
    lot_id       integer NOT NULL REFERENCES parking_lot(lot_id) ON DELETE CASCADE,
    device_type  text NOT NULL CHECK (device_type IN ('AI 카메라','차량 감지 센서')),
    installed_on date NOT NULL,
    is_real      boolean NOT NULL DEFAULT false,   -- true = 실제 AI 결과가 들어오는 장비
    memo         text
);
CREATE INDEX idx_device_lot ON device (lot_id);

WITH lots AS (
    SELECT DISTINCT fp.lot_id
    FROM festival_parking fp JOIN parking_lot p ON p.lot_id = fp.lot_id
    WHERE fp.distance_m <= 500 AND p.disabled_spaces > 0
)
INSERT INTO device (device_id, lot_id, device_type, installed_on, is_real, memo)
SELECT 'CAM-' || lpad(lot_id::text, 4, '0'), lot_id, 'AI 카메라',
       date '2025-03-01' + abs(hashtext('cam' || lot_id)) % 240,
       lot_id = 66,
       CASE WHEN lot_id = 66 THEN '실제 AI 카메라 (지아이랩 시연 영상 → AI 위반 탐지 결과 연결)' ELSE '더미' END
FROM lots
UNION ALL
SELECT 'SNS-' || lpad(lot_id::text, 4, '0'), lot_id, '차량 감지 센서',
       date '2025-03-01' + abs(hashtext('sns' || lot_id)) % 240, false, '더미'
FROM lots WHERE abs(hashtext('sns?' || lot_id)) % 100 < 40;

-- 실제 장비가 보내는 상태 (지금은 비어 있음. 사람이 남긴 기록이라 다시 실행해도 유지)
CREATE TABLE IF NOT EXISTS device_status_log (
    device_id   text        NOT NULL,
    observed_at timestamptz NOT NULL,
    status      text        NOT NULL CHECK (status IN ('ok','warn','unk')),
    PRIMARY KEY (device_id, observed_at)
);

-- 장비 하나의 p_at 시각 상태
--   ok = 정상 작동, warn = 확인 필요(신호가 늦음), unk = 상태 미확인(신호 없음), NULL = 아직 설치 전
--   더미 규칙: 하루 단위로 4% 는 종일 미확인, 나머지는 시간마다 7% 확인 필요 (장비·시각으로 고정된 값)
DROP FUNCTION IF EXISTS device_status_at(text, timestamptz);
CREATE FUNCTION device_status_at(p_device_id text, p_at timestamptz, OUT status text, OUT last_received_at timestamptz)
LANGUAGE plpgsql STABLE AS $$
DECLARE d device%ROWTYPE; day_r int; hour_r int;
BEGIN
    -- 실제 장비 신호가 1시간 안에 있으면 그 값
    SELECT l.status, l.observed_at INTO status, last_received_at
    FROM device_status_log l
    WHERE l.device_id = p_device_id AND l.observed_at <= p_at AND l.observed_at > p_at - interval '1 hour'
    ORDER BY l.observed_at DESC LIMIT 1;
    IF FOUND THEN RETURN; END IF;

    SELECT * INTO d FROM device WHERE device_id = p_device_id;
    IF NOT FOUND OR (p_at AT TIME ZONE 'Asia/Seoul')::date < d.installed_on THEN
        status := NULL; last_received_at := NULL; RETURN;            -- 없는 장비, 설치 전
    END IF;
    IF d.is_real THEN
        status := 'ok'; last_received_at := date_trunc('minute', p_at); RETURN;
    END IF;

    day_r  := abs(hashtext(p_device_id || (p_at AT TIME ZONE 'Asia/Seoul')::date::text)) % 100;
    hour_r := abs(hashtext(p_device_id || date_trunc('hour', p_at)::text)) % 100;
    IF day_r < 4 THEN
        status := 'unk';  last_received_at := NULL;
    ELSIF hour_r < 7 THEN
        status := 'warn'; last_received_at := date_trunc('minute', p_at) - make_interval(mins => 15 + hour_r * 5);
    ELSE
        status := 'ok';   last_received_at := date_trunc('minute', p_at) - make_interval(mins => hour_r % 3);
    END IF;
END $$;

-- 위반 ↔ 장비: 그 주차장 카메라
UPDATE violation v SET device_id = d.device_id
FROM device d
WHERE d.lot_id = v.lot_id AND d.device_type = 'AI 카메라' AND v.device_id IS DISTINCT FROM d.device_id;


-- ---------------------------------------------------------------------
-- 3) 처리 기록 여러 줄 — "AI 탐지 → 현장 확인 시작 → 확인 완료·계도" + 메모
--    위반이 들어오거나 상태가 바뀌면 트리거가 자동으로 한 줄씩 남김
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS violation_log (
    log_id       bigserial PRIMARY KEY,
    violation_id bigint      NOT NULL,
    at           timestamptz NOT NULL DEFAULT now(),
    action       text        NOT NULL,   -- 'AI 탐지', '현장 확인 시작', '확인 완료 · 계도', '메모' ...
    status       text,                   -- 그때 바뀐 상태 (메모면 NULL)
    user_id      integer,                -- 남긴 사람 (자동이면 NULL)
    memo         text,
    is_dummy     boolean     NOT NULL DEFAULT false
);
CREATE INDEX IF NOT EXISTS idx_violation_log_v ON violation_log (violation_id, at);
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'violation_log_violation_fkey') THEN
        DELETE FROM violation_log l WHERE NOT EXISTS (SELECT 1 FROM violation v WHERE v.violation_id = l.violation_id);
        ALTER TABLE violation_log ADD CONSTRAINT violation_log_violation_fkey
            FOREIGN KEY (violation_id) REFERENCES violation(violation_id) ON DELETE CASCADE;
    END IF;
END $$;

-- 더미 위반의 처리 기록 (아직 기록이 없는 위반만). 처리된 위반은 10~30분 뒤 현장 확인, 10~40분 뒤 확인 완료
INSERT INTO violation_log (violation_id, at, action, status, is_dummy)
SELECT v.violation_id, x.at, x.action, x.status, true
FROM violation v
CROSS JOIN LATERAL (
    SELECT 10 + abs(hashtext('chk' || v.violation_id)) % 21 AS m1,
           10 + abs(hashtext('done' || v.violation_id)) % 31 AS m2
) r
CROSS JOIN LATERAL (VALUES
    (1, v.detected_at, CASE v.detected_by WHEN 'officer' THEN '단속원 등록' ELSE 'AI 위반 의심 탐지' END, '미처리'),
    (2, v.detected_at + make_interval(mins => r.m1), '현장 확인 시작', '확인중'),
    (3, v.detected_at + make_interval(mins => r.m1 + r.m2), '확인 완료 · ' || v.status, v.status)
) AS x(step, at, action, status)
WHERE v.detected_by = 'dummy'
  AND (x.step = 1 OR (x.step = 2 AND v.status <> '미처리') OR (x.step = 3 AND v.status NOT IN ('미처리','확인중')))
  AND NOT EXISTS (SELECT 1 FROM violation_log l WHERE l.violation_id = v.violation_id)
ORDER BY v.violation_id, x.step;

-- AI·단속원이 넣은 (더미 아닌) 기존 위반도 첫 줄만
INSERT INTO violation_log (violation_id, at, action, status)
SELECT v.violation_id, v.detected_at,
       CASE v.detected_by WHEN 'officer' THEN '단속원 등록' ELSE 'AI 위반 의심 탐지' END, '미처리'
FROM violation v
WHERE v.detected_by <> 'dummy'
  AND NOT EXISTS (SELECT 1 FROM violation_log l WHERE l.violation_id = v.violation_id);

-- 트리거: 새 위반 → 장비 자동 연결 + 첫 줄 기록 / 상태 변경 → 한 줄 기록
-- SECURITY DEFINER: 백엔드 계정(parking_app)에 violation_log 쓰기 권한을 따로 안 줘도 되게
CREATE OR REPLACE FUNCTION trg_violation_before_ins() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.device_id IS NULL THEN
        SELECT d.device_id INTO NEW.device_id FROM device d
        WHERE d.lot_id = NEW.lot_id AND d.device_type = 'AI 카메라' LIMIT 1;
    END IF;
    RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION trg_violation_log() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO violation_log (violation_id, at, action, status, is_dummy)
        VALUES (NEW.violation_id, NEW.detected_at,
                CASE NEW.detected_by WHEN 'officer' THEN '단속원 등록' ELSE 'AI 위반 의심 탐지' END,
                NEW.status, NEW.detected_by = 'dummy');
    ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
        INSERT INTO violation_log (violation_id, action, status, user_id, memo)
        VALUES (NEW.violation_id,
                CASE NEW.status
                    WHEN '확인중' THEN '현장 확인 시작'
                    WHEN '미처리' THEN '미처리로 되돌림'
                    ELSE '확인 완료 · ' || NEW.status END,
                NEW.status, NEW.handled_by, NEW.handle_memo);
    END IF;
    RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS violation_before_ins ON violation;
CREATE TRIGGER violation_before_ins BEFORE INSERT ON violation
    FOR EACH ROW EXECUTE FUNCTION trg_violation_before_ins();
DROP TRIGGER IF EXISTS violation_log_ins ON violation;
CREATE TRIGGER violation_log_ins AFTER INSERT ON violation
    FOR EACH ROW EXECUTE FUNCTION trg_violation_log();
DROP TRIGGER IF EXISTS violation_log_upd ON violation;
CREATE TRIGGER violation_log_upd AFTER UPDATE OF status ON violation
    FOR EACH ROW EXECUTE FUNCTION trg_violation_log();

-- 처리 기록 보기 (위반 상세 팝업의 "처리 기록", 기록된 순서)
DROP FUNCTION IF EXISTS api_violation_log(bigint);
CREATE FUNCTION api_violation_log(p_violation_id bigint)
RETURNS TABLE (log_id bigint, at timestamptz, action text, status text,
               user_id int, user_name text, memo text, is_dummy boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$   -- 사용자 이름 때문에
    SELECT l.log_id, l.at, l.action, l.status, l.user_id, u.name, l.memo, l.is_dummy
    FROM violation_log l LEFT JOIN app_user u ON u.user_id = l.user_id
    WHERE l.violation_id = p_violation_id
    ORDER BY l.log_id;   -- 기록된 순서 (시연 때 AI 위반 시각이 미래 날짜여도 순서가 맞게)
$$;

-- 메모만 남기기 (상태는 그대로). 조회 전용(viewer) 계정이면 DB 오류 42501 → 403
DROP FUNCTION IF EXISTS api_violation_add_memo(bigint, int, text);
CREATE FUNCTION api_violation_add_memo(p_violation_id bigint, p_user_id int, p_memo text)
RETURNS TABLE (log_id bigint, at timestamptz, action text, user_id int, memo text)
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
#variable_conflict use_column
DECLARE v_role text;
BEGIN
    SELECT u.role INTO v_role FROM app_user u WHERE u.user_id = p_user_id AND u.is_active;
    IF v_role IS NULL OR v_role = 'viewer' THEN
        RAISE EXCEPTION '메모를 남길 수 없는 계정입니다 (user_id=%)', p_user_id USING ERRCODE = '42501';
    END IF;
    IF coalesce(trim(p_memo), '') = '' THEN
        RAISE EXCEPTION '메모 내용이 비어 있습니다' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM violation v WHERE v.violation_id = p_violation_id) THEN
        RETURN;   -- 0행 → 404
    END IF;
    RETURN QUERY
    INSERT INTO violation_log AS l (violation_id, action, user_id, memo)
    VALUES (p_violation_id, '메모', p_user_id, trim(p_memo))
    RETURNING l.log_id, l.at, l.action, l.user_id, l.memo;
END $$;


-- ---------------------------------------------------------------------
-- 2-2) 일별 KPI 다시 만들기 — 새 상태값 반영 (칸 2개를 맨 뒤에 추가, 기존 칸은 그대로)
--      처리율 = (정상이용+계도+과태료부과+오탐) / 전체   ※ 확인중은 아직 처리 안 된 것으로 봄
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_kpi_daily(int, date, date, int);
CREATE FUNCTION api_kpi_daily(
    p_festival_id int  DEFAULT NULL,
    p_from        date DEFAULT ((now() AT TIME ZONE 'Asia/Seoul')::date - 6),
    p_to          date DEFAULT ((now() AT TIME ZONE 'Asia/Seoul')::date),
    p_radius      int  DEFAULT 1000)
RETURNS TABLE (
    day date,
    violations int,          -- 위반 의심 전체
    no_sign int,             -- 무표지주차
    sign_misuse int,         -- 표지부당사용
    obstruction int,         -- 주차방해 (적재물·이중주차·구역선 침범)
    unhandled int,           -- 미처리
    warned int,              -- 계도
    fined int,               -- 과태료부과
    false_alarm int,         -- 오탐
    handled_rate numeric,    -- 처리율 % = (정상이용+계도+과태료+오탐) / 전체
    avg_duration_min numeric,-- 평균 위반 시간(분), 끝난 위반만
    in_progress int,         -- 확인중 (새로 추가)
    normal_use int           -- 정상이용 (새로 추가)
)
LANGUAGE sql STABLE AS $$
    WITH days AS (SELECT generate_series(p_from, p_to, interval '1 day')::date AS day),
    v AS (
        SELECT (v.detected_at AT TIME ZONE 'Asia/Seoul')::date AS day, v.*
        FROM violation v
        WHERE v.detected_at >= (p_from::timestamp AT TIME ZONE 'Asia/Seoul')
          AND v.detected_at <  ((p_to + 1)::timestamp AT TIME ZONE 'Asia/Seoul')
          AND (p_festival_id IS NULL OR EXISTS (
                SELECT 1 FROM festival_parking fp
                WHERE fp.festival_id = p_festival_id AND fp.lot_id = v.lot_id AND fp.distance_m <= p_radius))
    )
    SELECT d.day,
           count(v.violation_id)::int,
           count(*) FILTER (WHERE v.violation_type = '무표지주차')::int,
           count(*) FILTER (WHERE v.violation_type = '표지부당사용')::int,
           count(*) FILTER (WHERE v.violation_type = '주차방해')::int,
           count(*) FILTER (WHERE v.status = '미처리')::int,
           count(*) FILTER (WHERE v.status = '계도')::int,
           count(*) FILTER (WHERE v.status = '과태료부과')::int,
           count(*) FILTER (WHERE v.status = '오탐')::int,
           round(100.0 * count(*) FILTER (WHERE v.status IN ('정상이용','계도','과태료부과','오탐'))
                 / NULLIF(count(v.violation_id), 0), 1),
           round(avg(extract(epoch FROM v.ended_at - v.detected_at) / 60)::numeric, 1),
           count(*) FILTER (WHERE v.status = '확인중')::int,
           count(*) FILTER (WHERE v.status = '정상이용')::int
    FROM days d LEFT JOIN v ON v.day = d.day
    GROUP BY d.day
    ORDER BY d.day;
$$;


-- ---------------------------------------------------------------------
-- 6) 관리 구역 — 축제 반경(기본 500m) 안 주차장 전체, 확인 우선순위 순
--    프론트 ParkingZone + 현장 관리 "먼저 확인할 구역"
--    priority = 미처리 × 3 + 확인중 × 1 + (최근 30분 안에 탐지가 있으면 2)   ← 프론트 시안 규칙 그대로
--    없는 축제면 0행
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_festival_zones(int, timestamptz, int);
CREATE FUNCTION api_festival_zones(
    p_festival_id int,
    p_at          timestamptz DEFAULT now(),
    p_radius      int DEFAULT 500)
RETURNS TABLE (
    lot_id int, name text, category text, district text, distance_m int,
    disabled_spaces int, disabled_estimated boolean,   -- 장애인면 수, true 면 총면수 3% 추정치
    disabled_occupied int, disabled_free int, disabled_demand int, additional_needed int,
    status text,                                        -- 부족 / 혼잡 / 여유 / 정보없음 (지도 색과 같음)
    observed_at timestamptz,
    violations_today int,                               -- 오늘 0시 ~ p_at 위반 의심
    unconfirmed int,                                    -- 그 중 미처리
    in_progress int,                                    -- 그 중 확인중
    recent_30min boolean,                               -- 최근 30분 안에 탐지가 있었는지
    priority int,                                       -- 확인 우선순위 점수 (클수록 먼저)
    devices int,                                        -- 설치 장비 수
    devices_issue int,                                  -- 그 중 확인 필요·미확인
    lat double precision, lon double precision
)
LANGUAGE sql STABLE AS $$
    WITH z AS (
        SELECT p.lot_id, p.name, p.category, p.district, fp.distance_m, p.disabled_spaces, p.disabled_estimated,
               p.lat, p.lon
        FROM festival_parking fp JOIN parking_lot p ON p.lot_id = fp.lot_id
        WHERE fp.festival_id = p_festival_id AND fp.distance_m <= p_radius
    ), vio AS (
        SELECT v.lot_id, count(*)::int AS n,
               count(*) FILTER (WHERE v.status = '미처리')::int AS un,
               count(*) FILTER (WHERE v.status = '확인중')::int AS prog,
               bool_or(v.detected_at > p_at - interval '30 minutes') AS recent
        FROM violation v JOIN z ON z.lot_id = v.lot_id
        WHERE v.detected_at >= date_trunc('day', p_at, 'Asia/Seoul') AND v.detected_at <= p_at
        GROUP BY v.lot_id
    ), dev AS (
        SELECT d.lot_id, count(*)::int AS n,
               count(*) FILTER (WHERE s.status IN ('warn','unk'))::int AS issue
        FROM device d JOIN z ON z.lot_id = d.lot_id
        LEFT JOIN LATERAL device_status_at(d.device_id, p_at) s ON true
        GROUP BY d.lot_id
    )
    SELECT z.lot_id, z.name, z.category, z.district, z.distance_m,
           z.disabled_spaces, z.disabled_estimated,
           o.disabled_occupied, z.disabled_spaces - o.disabled_occupied, o.disabled_demand,
           CASE WHEN o.disabled_demand IS NOT NULL THEN greatest(o.disabled_demand - z.disabled_spaces, 0) END,
           api_lot_status(z.disabled_spaces, o.disabled_occupied, o.disabled_demand),
           o.observed_at,
           coalesce(vio.n, 0), coalesce(vio.un, 0), coalesce(vio.prog, 0), coalesce(vio.recent, false),
           coalesce(vio.un, 0) * 3 + coalesce(vio.prog, 0) + CASE WHEN vio.recent THEN 2 ELSE 0 END,
           coalesce(dev.n, 0), coalesce(dev.issue, 0),
           z.lat, z.lon
    FROM z
    LEFT JOIN occ_at(p_at) o ON o.lot_id = z.lot_id
    LEFT JOIN vio ON vio.lot_id = z.lot_id
    LEFT JOIN dev ON dev.lot_id = z.lot_id
    ORDER BY 18 DESC, z.distance_m;   -- priority 높은 순, 같으면 가까운 순
$$;


-- ---------------------------------------------------------------------
-- 5-2) 장비 목록·상태 — 장비 현황(ADM-07), 구역 상세의 장비, 사전 준비의 "장비 점검"
--   p_festival_id 가 NULL 이면 전체 장비, 아니면 그 축제 반경 안 장비만
--   p_device_id 를 주면 그 장비 1대만 (장비 상세)
--   hourly_statuses = p_at 까지 최근 6시간 상태 (오래된 것 → 최근)
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_device_list(int, timestamptz, int, text);
CREATE FUNCTION api_device_list(
    p_festival_id int         DEFAULT NULL,
    p_at          timestamptz DEFAULT now(),
    p_radius      int         DEFAULT 500,
    p_device_id   text        DEFAULT NULL)
RETURNS TABLE (
    device_id text, device_type text, installed_on date, is_real boolean, memo text,
    lot_id int, lot_name text, district text, distance_m int,
    status text,                 -- ok 정상 / warn 확인 필요 / unk 상태 미확인 / NULL 설치 전
    last_received_at timestamptz,
    hourly_statuses text[],
    lat double precision, lon double precision
)
LANGUAGE sql STABLE AS $$
    SELECT d.device_id, d.device_type, d.installed_on, d.is_real, d.memo,
           p.lot_id, p.name, p.district, fp.distance_m,
           s.status, s.last_received_at,
           ARRAY(SELECT x.status FROM generate_series(5, 0, -1) k
                 CROSS JOIN LATERAL device_status_at(d.device_id, p_at - make_interval(hours => k)) x),
           p.lat, p.lon
    FROM device d
    JOIN parking_lot p ON p.lot_id = d.lot_id
    LEFT JOIN festival_parking fp ON fp.lot_id = d.lot_id AND fp.festival_id = p_festival_id
    LEFT JOIN LATERAL device_status_at(d.device_id, p_at) s ON true
    WHERE (p_device_id IS NULL OR d.device_id = p_device_id)
      AND (p_festival_id IS NULL OR fp.distance_m <= p_radius)
    ORDER BY fp.distance_m NULLS LAST, d.device_id;
$$;


-- ---------------------------------------------------------------------
-- 7-1) 위반 의심 목록 (프론트 Detection 모양) — 현장 관리·구역 상세·탐지 목록
--   p_day 하루 치. p_at 을 주면 그 시각까지만 (시연 시각). p_festival_id 가 NULL 이면 전체
--   number = 그날 그 축제 안에서 시각 순서 번호 (1부터). 목록은 최근 것부터
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_festival_detections(int, date, timestamptz, int);
CREATE FUNCTION api_festival_detections(
    p_festival_id int,
    p_day         date,
    p_at          timestamptz DEFAULT NULL,
    p_radius      int         DEFAULT 500)
RETURNS TABLE (
    violation_id bigint, number int,
    detected_at timestamptz, detected_time text,   -- 'HH:MI' (한국 시각)
    lot_id int, lot_name text, slot_no int, device_id text,
    violation_type text, confidence smallint, status text,
    plate_number text, detected_by text, image_path text, video_path text,
    ended_at timestamptz, ongoing boolean, duration_min int,
    handled_at timestamptz, handle_memo text
)
LANGUAGE sql STABLE AS $$
    WITH v AS (
        SELECT v.*, p.name AS lot_name,
               row_number() OVER (ORDER BY v.detected_at, v.violation_id)::int AS number
        FROM violation v
        JOIN parking_lot p ON p.lot_id = v.lot_id
        WHERE v.detected_at >= (p_day::timestamp AT TIME ZONE 'Asia/Seoul')
          AND v.detected_at <  ((p_day + 1)::timestamp AT TIME ZONE 'Asia/Seoul')
          AND (p_at IS NULL OR v.detected_at <= p_at)
          AND (p_festival_id IS NULL OR EXISTS (
                SELECT 1 FROM festival_parking fp
                WHERE fp.festival_id = p_festival_id AND fp.lot_id = v.lot_id AND fp.distance_m <= p_radius))
    )
    SELECT v.violation_id, v.number, v.detected_at,
           to_char(v.detected_at AT TIME ZONE 'Asia/Seoul', 'HH24:MI'),
           v.lot_id, v.lot_name, v.slot_no, v.device_id,
           v.violation_type, v.confidence, v.status,
           v.plate_number, v.detected_by, v.image_path, v.video_path,
           v.ended_at,
           v.ended_at IS NULL OR v.ended_at > coalesce(p_at, now()),
           (extract(epoch FROM least(coalesce(v.ended_at, coalesce(p_at, now())), coalesce(p_at, now())) - v.detected_at) / 60)::int,
           v.handled_at, v.handle_memo
    FROM v
    ORDER BY v.detected_at DESC, v.violation_id DESC;
$$;


-- ---------------------------------------------------------------------
-- 7-2) 일별 요약 (프론트 DailySummary 모양) — 운영 결과 보고서·전체 통계
--   기간을 생략하면 축제 기간 전체. 하루 = 한 줄
--   hourly_counts = 0~23시 24칸 (프론트 09~22시만 쓰면 hourly_counts[10:23], 파이썬은 [9:23])
--   zone_counts   = {"주차장번호": 건수} (위반이 있었던 주차장만)
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_festival_daily_summary(int, date, date, int);
CREATE FUNCTION api_festival_daily_summary(
    p_festival_id int,
    p_from        date DEFAULT NULL,
    p_to          date DEFAULT NULL,
    p_radius      int  DEFAULT 500)
RETURNS TABLE (
    day date, total int,
    unreviewed int,     -- 미처리
    in_progress int,    -- 확인중
    completed int,      -- 정상이용 + 계도 + 과태료부과 + 오탐
    hourly_counts int[],
    zone_counts jsonb
)
LANGUAGE sql STABLE AS $$
    WITH f AS (
        SELECT coalesce(p_from, start_date) AS d1, coalesce(p_to, end_date) AS d2
        FROM festival WHERE festival_id = p_festival_id
    ), days AS (
        SELECT generate_series(f.d1, f.d2, interval '1 day')::date AS day FROM f
    ), v AS (
        SELECT (v.detected_at AT TIME ZONE 'Asia/Seoul')::date AS day,
               extract(hour FROM v.detected_at AT TIME ZONE 'Asia/Seoul')::int AS hr,
               v.lot_id, v.status
        FROM violation v, f
        WHERE v.detected_at >= (f.d1::timestamp AT TIME ZONE 'Asia/Seoul')
          AND v.detected_at <  ((f.d2 + 1)::timestamp AT TIME ZONE 'Asia/Seoul')
          AND EXISTS (SELECT 1 FROM festival_parking fp
                      WHERE fp.festival_id = p_festival_id AND fp.lot_id = v.lot_id AND fp.distance_m <= p_radius)
    )
    SELECT d.day,
           (SELECT count(*)::int FROM v WHERE v.day = d.day),
           (SELECT count(*)::int FROM v WHERE v.day = d.day AND v.status = '미처리'),
           (SELECT count(*)::int FROM v WHERE v.day = d.day AND v.status = '확인중'),
           (SELECT count(*)::int FROM v WHERE v.day = d.day AND v.status IN ('정상이용','계도','과태료부과','오탐')),
           ARRAY(SELECT (SELECT count(*)::int FROM v WHERE v.day = d.day AND v.hr = h)
                 FROM generate_series(0, 23) h ORDER BY h),
           coalesce((SELECT jsonb_object_agg(lot_id::text, n)
                     FROM (SELECT v.lot_id, count(*)::int AS n FROM v WHERE v.day = d.day GROUP BY v.lot_id) z),
                    '{}'::jsonb)
    FROM days d
    ORDER BY d.day;
$$;


-- ---------------------------------------------------------------------
-- 7-3) 지역(구)별 합계 — 전체 통계(ADM-08) "지역별 탐지"
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_violation_by_district(date, date);
CREATE FUNCTION api_violation_by_district(
    p_from date DEFAULT ((now() AT TIME ZONE 'Asia/Seoul')::date - 27),
    p_to   date DEFAULT ((now() AT TIME ZONE 'Asia/Seoul')::date))
RETURNS TABLE (district text, total int, unreviewed int, in_progress int, completed int)
LANGUAGE sql STABLE AS $$
    SELECT d.district,
           count(v.violation_id)::int,
           count(*) FILTER (WHERE v.status = '미처리')::int,
           count(*) FILTER (WHERE v.status = '확인중')::int,
           count(*) FILTER (WHERE v.status IN ('정상이용','계도','과태료부과','오탐'))::int
    FROM (VALUES ('동구',1),('서구',2),('남구',3),('북구',4),('광산구',5)) AS d(district, ord)
    LEFT JOIN parking_lot p ON p.district = d.district
    LEFT JOIN violation v ON v.lot_id = p.lot_id
         AND v.detected_at >= (p_from::timestamp AT TIME ZONE 'Asia/Seoul')
         AND v.detected_at <  ((p_to + 1)::timestamp AT TIME ZONE 'Asia/Seoul')
    GROUP BY d.district, d.ord
    ORDER BY d.ord;
$$;


-- ---------------------------------------------------------------------
-- 8) 사전 준비 체크리스트 — 체크하면 서버에 저장돼서 다른 공무원도 같은 상태를 봄
--    (사람이 남긴 기록이라 load_all 을 다시 돌려도 유지)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS checklist_item (
    item_no smallint PRIMARY KEY,
    label   text NOT NULL
);
INSERT INTO checklist_item (item_no, label) VALUES
    (1, '관리 대상 주차구역 확정'),
    (2, '기존 장비 작동 사전 점검'),
    (3, '미설치 구역 장비 설치 요청'),
    (4, '안내 표지·노면 표시 정비'),
    (5, '유관부서(교통·경찰) 협조 요청'),
    (6, '현장 확인 동선 확정')
ON CONFLICT (item_no) DO UPDATE SET label = EXCLUDED.label;

CREATE TABLE IF NOT EXISTS festival_checklist (
    festival_id integer  NOT NULL,                 -- festival 은 load_all 때 다시 만들어져서 FK 는 안 검
    item_no     smallint NOT NULL REFERENCES checklist_item(item_no) ON DELETE CASCADE,
    checked     boolean  NOT NULL DEFAULT false,
    checked_by  integer  REFERENCES app_user(user_id) ON DELETE SET NULL,
    checked_at  timestamptz,
    PRIMARY KEY (festival_id, item_no)
);

-- 축제 하나의 체크리스트 (6줄, 아직 아무도 안 눌렀으면 checked = false)
DROP FUNCTION IF EXISTS api_festival_checklist(int);
CREATE FUNCTION api_festival_checklist(p_festival_id int)
RETURNS TABLE (item_no smallint, label text, checked boolean,
               checked_by int, checked_by_name text, checked_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$   -- 사용자 이름 때문에
    SELECT i.item_no, i.label, coalesce(c.checked, false), c.checked_by, u.name, c.checked_at
    FROM checklist_item i
    LEFT JOIN festival_checklist c ON c.item_no = i.item_no AND c.festival_id = p_festival_id
    LEFT JOIN app_user u ON u.user_id = c.checked_by
    ORDER BY i.item_no;
$$;

-- 체크 / 체크 해제. 조회 전용(viewer) 계정이면 42501 → 403, 없는 항목 번호면 23503 → 400
DROP FUNCTION IF EXISTS api_festival_checklist_set(int, int, boolean, int);
CREATE FUNCTION api_festival_checklist_set(p_festival_id int, p_item_no int, p_checked boolean, p_user_id int)
RETURNS TABLE (item_no smallint, checked boolean, checked_by int, checked_at timestamptz)
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
#variable_conflict use_column
DECLARE v_role text;
BEGIN
    SELECT u.role INTO v_role FROM app_user u WHERE u.user_id = p_user_id AND u.is_active;
    IF v_role IS NULL OR v_role = 'viewer' THEN
        RAISE EXCEPTION '체크리스트를 바꿀 수 없는 계정입니다 (user_id=%)', p_user_id USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM festival f WHERE f.festival_id = p_festival_id) THEN
        RETURN;   -- 0행 → 404
    END IF;
    RETURN QUERY
    INSERT INTO festival_checklist AS c (festival_id, item_no, checked, checked_by, checked_at)
    VALUES (p_festival_id, p_item_no, p_checked, p_user_id, now())
    ON CONFLICT (festival_id, item_no) DO UPDATE
        SET checked = EXCLUDED.checked, checked_by = EXCLUDED.checked_by, checked_at = EXCLUDED.checked_at
    RETURNING c.item_no, c.checked, c.checked_by, c.checked_at;
END $$;


-- ---------------------------------------------------------------------
-- 8-2) 지난 회차 위반 수 (더미) — 사전 준비 화면 "지난 회차 위반 의심 N건"
--   작년 자료가 없어서 "작년에도 같은 축제가 같은 날짜에 열렸다"고 가정한 더미 (팀 결정 2026-12-19)
--   올해 축제 기간에 그 주차장 위반 수 × 0.7~1.29 (주차장·축제마다 고정된 비율)
--   올해 축제 기간이 더미 데이터 밖(2026-09-01 이전)이면 장애인면 수 기준으로 0 ~ (면수×3+1)건
--   반경 안 주차장 전체 (관리 구역과 같은 기준), 많은 순
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_festival_past_counts(int, int);
CREATE FUNCTION api_festival_past_counts(p_festival_id int, p_radius int DEFAULT 500)
RETURNS TABLE (
    lot_id int, name text, distance_m int, disabled_spaces int,
    past_count int,          -- 지난 회차 위반 의심 건수 (더미)
    past_start date, past_end date,   -- 지난 회차 기간 = 올해 기간 - 1년
    is_dummy boolean         -- 항상 true (실제 작년 자료가 생기면 바꿈)
)
LANGUAGE sql STABLE AS $$
    WITH f AS (
        SELECT festival_id, start_date, end_date,
               start_date >= (SELECT min(observed_at AT TIME ZONE 'Asia/Seoul')::date FROM occupancy_log) AS has_data
        FROM festival WHERE festival_id = p_festival_id
    ), z AS (
        SELECT p.lot_id, p.name, fp.distance_m, p.disabled_spaces,
               abs(hashtext('past' || f.festival_id || '-' || p.lot_id)) % 60 AS h
        FROM f
        JOIN festival_parking fp ON fp.festival_id = f.festival_id AND fp.distance_m <= p_radius
        JOIN parking_lot p ON p.lot_id = fp.lot_id
    ), cur AS (
        SELECT v.lot_id, count(*)::int AS n
        FROM violation v, f
        WHERE v.detected_at >= (f.start_date::timestamp AT TIME ZONE 'Asia/Seoul')
          AND v.detected_at <  ((f.end_date + 1)::timestamp AT TIME ZONE 'Asia/Seoul')
          AND v.detected_by = 'dummy'
          AND v.lot_id IN (SELECT lot_id FROM z)
        GROUP BY v.lot_id
    )
    SELECT z.lot_id, z.name, z.distance_m, z.disabled_spaces,
           CASE WHEN f.has_data THEN round(coalesce(cur.n, 0) * (0.7 + z.h / 100.0))::int
                ELSE z.h % (greatest(z.disabled_spaces, 0) * 3 + 2) END,
           (f.start_date - interval '1 year')::date, (f.end_date - interval '1 year')::date,
           true
    FROM z CROSS JOIN f
    LEFT JOIN cur ON cur.lot_id = z.lot_id
    ORDER BY 5 DESC, z.distance_m;
$$;


-- ---------------------------------------------------------------------
-- 백엔드 계정 권한 (load_all 직후엔 deploy/grant_app_user.sql 이 다시 줌)
-- ---------------------------------------------------------------------
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'parking_app') THEN
        GRANT SELECT ON device, device_status_log, violation_log, checklist_item TO parking_app;
        GRANT INSERT ON device_status_log TO parking_app;
        GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO parking_app;
        GRANT SELECT, UPDATE ON violation TO parking_app;
    END IF;
END $$;

\echo '09_frontend.sql 완료'
