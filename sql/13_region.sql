-- =====================================================================
-- 지역 확장: 행정구역 코드로 지역 관리 (2026-12-30, 6주차 멘토링 반영) — 설명은 docs/EXTENSION.md
--
--   전: festival·parking_lot 의 district 가 '동구','서구'… 5개만 허용 (다른 지역은 테이블을 고쳐야 했음)
--   후: region 테이블에 지역을 한 줄 추가하면 끝. 테이블·함수는 그대로
--
--   1) region : 행정구역 코드표 (시도 2자리 / 시군구 5자리 / 읍면동 10자리)
--      코드가 바뀌어도 옛 코드를 지우지 않고 valid_to + successor_code 로 이어 둠
--      예) 2026-07-01 전남광주통합특별시 출범: 광주 동구 29110 → 12210
--   2) festival·parking_lot·organization 에 region_code 추가 (district 이름은 그대로 두고 자동으로 맞춤)
--   3) api_violation_by_district : 5개 구 고정 → region 의 서비스 지역 (받는 값·칸은 그대로)
--   4) derive_refresh() : 축제·주차장을 추가한 뒤 좌표·장애인면·주변 주차장을 채움
--
-- 여러 번 실행해도 됩니다. 이미 데이터가 있는 서버에는 이 파일만 따로 실행해도 됩니다 (데이터는 안 지워짐).
-- 전부 한 트랜잭션이라 중간에 오류가 나면 아무것도 안 바뀝니다.
-- ⚠️ 09_frontend.sql 을 다시 실행하면 3) 이 옛날 모양으로 돌아가므로 이 파일도 다시 실행해야 합니다.
-- =====================================================================
\set ON_ERROR_STOP on
BEGIN;

-- ---------------------------------------------------------------------
-- 1) 행정구역 코드표
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS region (
    region_code    text PRIMARY KEY CHECK (region_code ~ '^([0-9]{2}|[0-9]{5}|[0-9]{10})$'),
    parent_code    text REFERENCES region(region_code),     -- 시군구 → 시도
    level          text NOT NULL CHECK (level IN ('시도','시군구','읍면동')),
    name           text NOT NULL,                           -- '동구', '순천시' (화면의 district 와 같은 값)
    is_service     boolean NOT NULL DEFAULT false,          -- 우리 서비스가 데이터를 갖고 있는 지역
    sort_order     integer NOT NULL DEFAULT 100,            -- 화면에 나오는 순서
    valid_from     date,                                    -- 이 코드를 쓰기 시작한 날 (모르면 NULL)
    valid_to       date,                                    -- 마지막으로 쓴 날 (NULL = 지금도 씀)
    successor_code text REFERENCES region(region_code),     -- 폐지된 뒤 이어받은 코드
    CHECK (valid_to IS NULL OR valid_from IS NULL OR valid_to >= valid_from),
    CHECK (successor_code IS NULL OR (valid_to IS NOT NULL AND successor_code <> region_code)),
    CHECK (NOT is_service OR valid_to IS NULL)
);

-- 지금 코드 (이미 있으면 그대로 둠 → 서버에서 고친 값이 다시 실행해도 유지됨)
INSERT INTO region (region_code, parent_code, level, name, is_service, sort_order, valid_from) VALUES
    ('12',    NULL, '시도',   '전남광주통합특별시', false, 1,  '2026-07-01'),
    ('12210', '12', '시군구', '동구',   true,  1,  '2026-07-01'),
    ('12240', '12', '시군구', '서구',   true,  2,  '2026-07-01'),
    ('12270', '12', '시군구', '남구',   true,  3,  '2026-07-01'),
    ('12300', '12', '시군구', '북구',   true,  4,  '2026-07-01'),
    ('12330', '12', '시군구', '광산구', true,  5,  '2026-07-01'),
    -- 아직 데이터가 없는 지역 (확장할 때 is_service 만 true 로)
    ('12110', '12', '시군구', '목포시', false, 11, '2026-07-01'),
    ('12130', '12', '시군구', '여수시', false, 12, '2026-07-01'),
    ('12150', '12', '시군구', '순천시', false, 13, '2026-07-01'),
    ('12170', '12', '시군구', '나주시', false, 14, '2026-07-01'),
    ('12190', '12', '시군구', '광양시', false, 15, '2026-07-01')
ON CONFLICT (region_code) DO NOTHING;

-- 2026-06-30 까지 쓰던 코드 (옛 코드로 된 공공데이터가 들어와도 지금 코드로 바꿔 줌)
INSERT INTO region (region_code, parent_code, level, name, valid_to, successor_code) VALUES
    ('29',    NULL, '시도',   '광주광역시', '2026-06-30', '12'),
    ('46',    NULL, '시도',   '전라남도',   '2026-06-30', '12'),
    ('29110', '29', '시군구', '동구',       '2026-06-30', '12210'),
    ('29140', '29', '시군구', '서구',       '2026-06-30', '12240'),
    ('29155', '29', '시군구', '남구',       '2026-06-30', '12270'),
    ('29170', '29', '시군구', '북구',       '2026-06-30', '12300'),
    ('29200', '29', '시군구', '광산구',     '2026-06-30', '12330'),
    ('46150', '46', '시군구', '순천시',     '2026-06-30', '12150')
ON CONFLICT (region_code) DO NOTHING;

-- 폐지된 코드 → 지금 코드 (여러 번 바뀌었어도 끝까지 따라감). 없는 코드면 NULL
CREATE OR REPLACE FUNCTION region_current(p_code text) RETURNS text
LANGUAGE sql STABLE SET search_path = public, pg_temp AS $$
    WITH RECURSIVE r AS (
        SELECT region_code, successor_code, 1 AS n FROM region WHERE region_code = p_code
        UNION ALL
        SELECT x.region_code, x.successor_code, r.n + 1
        FROM r JOIN region x ON x.region_code = r.successor_code WHERE r.n < 20
    )
    SELECT region_code FROM r ORDER BY n DESC LIMIT 1;
$$;

-- 이름('동구') → 지금 코드. 서비스 지역을 먼저 찾고, 같은 이름이 여러 곳이면 NULL (코드로 넣어야 함)
CREATE OR REPLACE FUNCTION region_by_name(p_name text) RETURNS text
LANGUAGE sql STABLE SET search_path = public, pg_temp AS $$
    SELECT CASE WHEN count(*) FILTER (WHERE is_service) = 1 THEN min(region_code) FILTER (WHERE is_service)
                WHEN count(*) = 1 THEN min(region_code) END
    FROM region WHERE name = p_name AND level = '시군구' AND valid_to IS NULL;
$$;


-- ---------------------------------------------------------------------
-- 2) 축제·주차장·기관에 지역 코드 붙이기
--    region_code 를 넣으면 district 이름이, district 이름만 넣으면 region_code 가 자동으로 채워짐
--    → 기존 CSV 적재와 함수는 고치지 않아도 됨
-- ---------------------------------------------------------------------
ALTER TABLE festival     ADD COLUMN IF NOT EXISTS region_code text REFERENCES region(region_code);
ALTER TABLE parking_lot  ADD COLUMN IF NOT EXISTS region_code text REFERENCES region(region_code);
ALTER TABLE organization ADD COLUMN IF NOT EXISTS region_code text REFERENCES region(region_code);
CREATE INDEX IF NOT EXISTS idx_festival_region ON festival (region_code);
CREATE INDEX IF NOT EXISTS idx_parking_region  ON parking_lot (region_code);

-- 5개 구만 허용하던 제한 없애기 (이제 region 에 있는 지역인지로 확인)
ALTER TABLE festival    DROP CONSTRAINT IF EXISTS festival_district_check;
ALTER TABLE parking_lot DROP CONSTRAINT IF EXISTS parking_lot_district_check;

CREATE OR REPLACE FUNCTION trg_region_sync() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_code text;
BEGIN
    IF NEW.region_code IS NOT NULL
       AND (TG_OP = 'INSERT' OR NEW.region_code IS DISTINCT FROM OLD.region_code
            OR NEW.district IS NOT DISTINCT FROM OLD.district) THEN
        v_code := region_current(NEW.region_code);        -- 옛 코드면 지금 코드로
        IF v_code IS NOT NULL THEN                        -- 없는 코드면 그대로 둬서 외래키 오류가 나게
            NEW.region_code := v_code;
            SELECT name INTO NEW.district FROM region WHERE region_code = v_code;
        END IF;
    ELSE
        NEW.region_code := region_by_name(NEW.district);
        -- 기관(organization)은 예전부터 아무 이름이나 받았으므로 못 찾아도 통과
        IF NEW.region_code IS NULL AND NEW.district IS NOT NULL AND TG_TABLE_NAME <> 'organization' THEN
            RAISE EXCEPTION '지역 "%" 을(를) region 에서 하나로 정할 수 없습니다. region_code 로 넣어 주세요', NEW.district
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS festival_region ON festival;
CREATE TRIGGER festival_region BEFORE INSERT OR UPDATE OF district, region_code ON festival
    FOR EACH ROW EXECUTE FUNCTION trg_region_sync();
DROP TRIGGER IF EXISTS parking_lot_region ON parking_lot;
CREATE TRIGGER parking_lot_region BEFORE INSERT OR UPDATE OF district, region_code ON parking_lot
    FOR EACH ROW EXECUTE FUNCTION trg_region_sync();
DROP TRIGGER IF EXISTS organization_region ON organization;
CREATE TRIGGER organization_region BEFORE INSERT OR UPDATE OF district, region_code ON organization
    FOR EACH ROW EXECUTE FUNCTION trg_region_sync();

-- 이미 들어 있는 데이터 채우기 (위 트리거가 region_code 를 넣어 줌)
UPDATE festival     SET district = district WHERE region_code IS NULL AND district IS NOT NULL;
UPDATE parking_lot  SET district = district WHERE region_code IS NULL AND district IS NOT NULL;
UPDATE organization SET district = district WHERE region_code IS NULL AND district IS NOT NULL;

-- 행정구역 개편 처리: 옛 코드를 닫고, 붙어 있던 축제·주차장·기관을 새 코드로 옮김 (새 코드는 region 에 먼저 추가)
--   p_date = 새 코드를 쓰기 시작하는 날. 옮긴 행 수를 돌려줌
--   여러 구가 하나로 합쳐질 때는 옛 코드마다 한 번씩 부르면 됨
CREATE OR REPLACE FUNCTION region_replace(p_old text, p_new text, p_date date) RETURNS int
LANGUAGE plpgsql SET search_path = public, pg_temp AS $$
DECLARE v_total int := 0; n int; v_service boolean;
BEGIN
    IF p_old = p_new OR NOT EXISTS (SELECT 1 FROM region WHERE region_code = p_new AND valid_to IS NULL) THEN
        RAISE EXCEPTION '새 코드 % 가 region 에 없거나 폐지된 코드입니다', p_new USING ERRCODE = '22023';
    END IF;
    SELECT is_service INTO v_service FROM region WHERE region_code = p_old AND valid_to IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION '옛 코드 % 가 region 에 없거나 이미 폐지됐습니다', p_old USING ERRCODE = '22023';
    END IF;
    UPDATE region SET valid_to = p_date - 1, successor_code = p_new, is_service = false WHERE region_code = p_old;
    IF v_service THEN UPDATE region SET is_service = true WHERE region_code = p_new; END IF;
    UPDATE festival     SET region_code = p_new WHERE region_code = p_old; GET DIAGNOSTICS n = ROW_COUNT; v_total := v_total + n;
    UPDATE parking_lot  SET region_code = p_new WHERE region_code = p_old; GET DIAGNOSTICS n = ROW_COUNT; v_total := v_total + n;
    UPDATE organization SET region_code = p_new WHERE region_code = p_old; GET DIAGNOSTICS n = ROW_COUNT; v_total := v_total + n;
    RETURN v_total;
END $$;
REVOKE EXECUTE ON FUNCTION region_replace(text, text, date) FROM PUBLIC;


-- ---------------------------------------------------------------------
-- 3) 지역 API
-- ---------------------------------------------------------------------
-- 지역 목록 (지역 고르기 화면용). p_all = true 면 데이터가 아직 없는 지역까지
DROP FUNCTION IF EXISTS api_region_list(boolean);
CREATE FUNCTION api_region_list(p_all boolean DEFAULT false)
RETURNS TABLE (region_code text, name text, parent_code text, parent_name text, is_service boolean,
               festivals int, parking_lots int)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT r.region_code, r.name, r.parent_code, s.name, r.is_service,
           (SELECT count(*)::int FROM festival f WHERE f.region_code = r.region_code),
           (SELECT count(*)::int FROM parking_lot p WHERE p.region_code = r.region_code)
    FROM region r LEFT JOIN region s ON s.region_code = r.parent_code
    WHERE r.level = '시군구' AND r.valid_to IS NULL AND (p_all OR r.is_service)
    ORDER BY r.sort_order, r.region_code;
$$;

-- ㉔ 지역별 합계 — 받는 값·돌려주는 칸은 09 와 같고, 5개 구 고정 목록만 region 으로 바꿈
--   이름이 같은 지역이 둘 이상 서비스 중이면(예: 광주 동구·부산 동구) 시도 이름을 앞에 붙임
CREATE OR REPLACE FUNCTION api_violation_by_district(
    p_from date DEFAULT ((now() AT TIME ZONE 'Asia/Seoul')::date - 27),
    p_to   date DEFAULT ((now() AT TIME ZONE 'Asia/Seoul')::date))
RETURNS TABLE (district text, total int, unreviewed int, in_progress int, completed int)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    WITH d AS (
        SELECT r.region_code, r.sort_order,
               CASE WHEN count(*) OVER (PARTITION BY r.name) > 1 THEN concat_ws(' ', s.name, r.name) ELSE r.name END AS label
        FROM region r LEFT JOIN region s ON s.region_code = r.parent_code
        WHERE r.level = '시군구' AND r.is_service
    )
    SELECT d.label,
           count(v.violation_id)::int,
           count(*) FILTER (WHERE v.status = '미처리')::int,
           count(*) FILTER (WHERE v.status = '확인중')::int,
           count(*) FILTER (WHERE v.status IN ('정상이용','계도','과태료부과','오탐'))::int
    FROM d
    LEFT JOIN parking_lot p ON p.region_code = d.region_code
    LEFT JOIN violation v ON v.lot_id = p.lot_id
         AND v.detected_at >= (p_from::timestamp AT TIME ZONE 'Asia/Seoul')
         AND v.detected_at <  ((p_to + 1)::timestamp AT TIME ZONE 'Asia/Seoul')
    GROUP BY d.region_code, d.label, d.sort_order
    ORDER BY d.sort_order, d.region_code;
$$;


-- ---------------------------------------------------------------------
-- 4) 새 지역의 축제·주차장을 넣은 뒤 한 번 실행: 03_derive.sql 과 같은 계산을 빠진 것만 채움
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION derive_refresh() RETURNS void
LANGUAGE sql SET search_path = public, pg_temp AS $$
    UPDATE festival    SET geom = ST_SetSRID(ST_MakePoint(lon, lat), 4326)::geography WHERE coord_ok AND geom IS NULL;
    UPDATE parking_lot SET geom = ST_SetSRID(ST_MakePoint(lon, lat), 4326)::geography WHERE coord_ok AND geom IS NULL;
    INSERT INTO disabled_space (lot_id, slot_no)
    SELECT lot_id, generate_series(1, disabled_spaces) FROM parking_lot WHERE disabled_spaces > 0
    ON CONFLICT DO NOTHING;
    INSERT INTO festival_parking (festival_id, lot_id, distance_m)
    SELECT f.festival_id, p.lot_id, round(ST_Distance(f.geom, p.geom))::int
    FROM festival f JOIN parking_lot p ON ST_DWithin(f.geom, p.geom, 2000)
    ON CONFLICT DO NOTHING;
    UPDATE festival SET short_name = name WHERE short_name IS NULL;
$$;
REVOKE EXECUTE ON FUNCTION derive_refresh() FROM PUBLIC;

-- 백엔드 계정 권한 (계정이 있을 때만). grant_app_user.sql 을 따로 안 돌려도 되게
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'parking_app') THEN
        GRANT SELECT ON region TO parking_app;
    END IF;
END $$;

COMMIT;
\echo '13_region.sql 완료'
