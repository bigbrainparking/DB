-- =====================================================================
-- 로그인(사용자·기관·로그인 기록) + 알림 + 일별 KPI
-- 지아이파킹 DB(tbl_user, tbl_organization, tbl_login_log, tbl_notification_log, tbl_kpi_daily)를 참고해
-- 우리 서비스에 필요한 만큼만 PostgreSQL 로 만들었다.
--
-- ⚠️ 사용자·기관·로그인 기록은 CREATE TABLE IF NOT EXISTS 라서 load_all.sql 을 다시 돌려도 지워지지 않는다.
--    (더미 데이터를 다시 넣을 때마다 계정을 다시 만들 필요 없음)
--    알림은 위반 기록에 딸린 데이터라 매번 새로 만든다.
--
-- 비밀번호는 DB 안에서 bcrypt(pgcrypto) 로 해시해서 저장한다. 원문 비밀번호는 어디에도 남지 않는다.
-- 백엔드 계정(parking_app)은 사용자 테이블을 직접 볼 수 없고, 아래 api_ 함수로만 다룬다 (deploy/grant_app_user.sql).
-- =====================================================================
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ---------------------------------------------------------------------
-- 1) 기관 (구청, 경찰서, 축제 운영본부 등)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS organization (
    org_id      serial PRIMARY KEY,
    name        text NOT NULL UNIQUE,
    district    text,                                  -- 담당 구 (동구, 서구 …). 전체면 NULL
    created_at  timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- 2) 사용자
--    role: admin(관리자: 계정 관리 가능) / officer(공무원: 위반 처리 가능) / viewer(조회만)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS app_user (
    user_id              serial PRIMARY KEY,
    login_id             text NOT NULL UNIQUE CHECK (login_id ~ '^[A-Za-z0-9_.-]{3,30}$'),
    password_hash        text NOT NULL,                -- bcrypt 해시 (원문 저장 안 함)
    name                 text NOT NULL,
    role                 text NOT NULL DEFAULT 'officer' CHECK (role IN ('admin','officer','viewer')),
    org_id               integer REFERENCES organization(org_id) ON DELETE SET NULL,
    email                text,
    phone                text,
    is_active            boolean NOT NULL DEFAULT true,
    must_change_password boolean NOT NULL DEFAULT true, -- 관리자가 만들어 준 임시 비밀번호면 첫 로그인 때 바꾸게
    failed_count         integer NOT NULL DEFAULT 0,   -- 연속 로그인 실패 횟수
    locked_until         timestamptz,                  -- 5번 틀리면 10분 잠금
    last_login_at        timestamptz,
    password_changed_at  timestamptz NOT NULL DEFAULT now(),
    created_at           timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- 3) 로그인 기록 (성공·실패 모두)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS login_log (
    log_id      bigserial PRIMARY KEY,
    user_id     integer REFERENCES app_user(user_id) ON DELETE SET NULL,
    login_id    text NOT NULL,                         -- 없는 아이디로 시도한 것도 남기려고 따로 저장
    result      text NOT NULL CHECK (result IN ('ok','wrong_password','no_user','locked','inactive')),
    ip          text,
    logged_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS login_log_user_time ON login_log (user_id, logged_at DESC);

-- ---------------------------------------------------------------------
-- 4) 알림 (관제 화면의 종 모양 배지·알림 목록)
--    type: violation(위반 발생, AI·단속원이 등록하면 자동 생성) / shortage(장애인면 부족) / system(기타)
--    관제센터 화면을 여럿이 같이 보는 구조라 "읽음"은 사용자별이 아니라 알림 하나에 한 번 (누가 읽었는지는 남김)
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS notification CASCADE;
CREATE TABLE notification (
    notification_id bigserial PRIMARY KEY,
    type            text NOT NULL CHECK (type IN ('violation','shortage','system')),
    title           text NOT NULL,
    body            text,
    violation_id    bigint  REFERENCES violation(violation_id) ON DELETE CASCADE,
    festival_id     integer REFERENCES festival(festival_id) ON DELETE CASCADE,
    lot_id          integer REFERENCES parking_lot(lot_id) ON DELETE CASCADE,
    created_at      timestamptz NOT NULL DEFAULT now(),
    read_at         timestamptz,                       -- NULL 이면 안 읽음
    read_by         integer REFERENCES app_user(user_id) ON DELETE SET NULL
);
CREATE INDEX notification_unread ON notification (created_at DESC) WHERE read_at IS NULL;

-- 위반이 새로 등록되면 알림 자동 생성 (더미 위반 9천 건은 알림을 만들지 않음)
-- 알림은 관제 화면에서 여럿이 같이 보므로 차량번호는 넣지 않음 (번호는 ⑪-2 위반 상세에서만, 2026-12-19)
CREATE OR REPLACE FUNCTION notify_new_violation() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.detected_by <> 'dummy' THEN
        INSERT INTO notification (type, title, body, violation_id, lot_id, created_at)
        SELECT 'violation',
               format('[%s] %s %s번 면', NEW.violation_type, p.name, NEW.slot_no),
               CASE WHEN NEW.violation_type = '주차방해' AND NEW.plate_number IS NULL THEN '적재물(물건) 방치 · ' ELSE '' END
                 || CASE NEW.detected_by WHEN 'ai' THEN 'AI' ELSE '단속원' END || ' 감지',
               NEW.violation_id, NEW.lot_id, NEW.detected_at
        FROM parking_lot p WHERE p.lot_id = NEW.lot_id;
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS violation_notify ON violation;
CREATE TRIGGER violation_notify AFTER INSERT ON violation
    FOR EACH ROW EXECUTE FUNCTION notify_new_violation();


-- =====================================================================
-- 로그인 API  (SECURITY DEFINER: 백엔드 계정이 사용자 테이블을 직접 못 봐도 이 함수로는 쓸 수 있게)
-- =====================================================================

-- 사용자 만들기 (관리자 화면 / 처음 관리자 계정 만들 때). 새 user_id 를 돌려줌
CREATE FUNCTION api_user_create(
    p_login_id text, p_password text, p_name text,
    p_role text DEFAULT 'officer', p_org_id int DEFAULT NULL,
    p_email text DEFAULT NULL, p_phone text DEFAULT NULL)
RETURNS int
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_id int;
BEGIN
    IF length(p_password) < 8 THEN
        RAISE EXCEPTION '비밀번호는 8자 이상이어야 합니다' USING ERRCODE = '22023';
    END IF;
    INSERT INTO app_user (login_id, password_hash, name, role, org_id, email, phone)
    VALUES (p_login_id, crypt(p_password, gen_salt('bf', 10)), p_name, p_role, p_org_id, p_email, p_phone)
    RETURNING user_id INTO v_id;
    RETURN v_id;
END $$;

-- 로그인. 항상 1행을 돌려주고 result 로 결과를 알려줌 (ok 일 때만 사용자 정보가 채워짐)
--   result: ok / wrong_password / no_user / locked / inactive
--   백엔드는 ok 면 세션·JWT 발급, 아니면 401 (wrong_password 와 no_user 는 화면에 똑같이 "아이디 또는 비밀번호가 틀립니다")
CREATE FUNCTION api_login(p_login_id text, p_password text, p_ip text DEFAULT NULL)
RETURNS TABLE (result text, user_id int, login_id text, name text, role text,
               org_id int, org_name text, must_change_password boolean, locked_until timestamptz)
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
#variable_conflict use_column
DECLARE u app_user%ROWTYPE; v_result text;
BEGIN
    SELECT * INTO u FROM app_user a WHERE a.login_id = p_login_id FOR UPDATE;

    IF NOT FOUND THEN
        v_result := 'no_user';
    ELSIF NOT u.is_active THEN
        v_result := 'inactive';
    ELSIF u.locked_until IS NOT NULL AND u.locked_until > now() THEN
        v_result := 'locked';
    ELSIF u.password_hash = crypt(p_password, u.password_hash) THEN
        v_result := 'ok';
        UPDATE app_user a SET failed_count = 0, locked_until = NULL, last_login_at = now()
        WHERE a.user_id = u.user_id;
    ELSE
        v_result := 'wrong_password';
        UPDATE app_user a
           SET failed_count = a.failed_count + 1,
               locked_until = CASE WHEN a.failed_count + 1 >= 5 THEN now() + interval '10 minutes' END
        WHERE a.user_id = u.user_id
        RETURNING a.locked_until INTO u.locked_until;
    END IF;

    INSERT INTO login_log (user_id, login_id, result, ip) VALUES (u.user_id, p_login_id, v_result, p_ip);

    IF v_result = 'ok' THEN
        RETURN QUERY
        SELECT v_result, u.user_id, u.login_id, u.name, u.role, u.org_id, o.name, u.must_change_password, NULL::timestamptz
        FROM (SELECT 1) x LEFT JOIN organization o ON o.org_id = u.org_id;
    ELSE
        RETURN QUERY SELECT v_result, NULL::int, NULL::text, NULL::text, NULL::text, NULL::int, NULL::text, NULL::boolean,
                            CASE WHEN v_result IN ('locked','wrong_password') THEN u.locked_until END;
    END IF;
END $$;

-- 비밀번호 바꾸기 (본인). 지금 비밀번호가 맞으면 true
CREATE FUNCTION api_user_change_password(p_user_id int, p_old_password text, p_new_password text)
RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    IF length(p_new_password) < 8 THEN
        RAISE EXCEPTION '비밀번호는 8자 이상이어야 합니다' USING ERRCODE = '22023';
    END IF;
    UPDATE app_user a
       SET password_hash = crypt(p_new_password, gen_salt('bf', 10)),
           must_change_password = false, password_changed_at = now()
     WHERE a.user_id = p_user_id AND a.password_hash = crypt(p_old_password, a.password_hash);
    RETURN FOUND;
END $$;

-- 비밀번호 초기화 (관리자가 임시 비밀번호로). 다음 로그인 때 바꾸도록 표시되고 잠금도 풀림
CREATE FUNCTION api_user_reset_password(p_user_id int, p_temp_password text)
RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    IF length(p_temp_password) < 8 THEN
        RAISE EXCEPTION '비밀번호는 8자 이상이어야 합니다' USING ERRCODE = '22023';
    END IF;
    UPDATE app_user a
       SET password_hash = crypt(p_temp_password, gen_salt('bf', 10)),
           must_change_password = true, failed_count = 0, locked_until = NULL, password_changed_at = now()
     WHERE a.user_id = p_user_id;
    RETURN FOUND;
END $$;

-- 계정 정보 바꾸기 (관리자 화면). NULL 로 넘긴 항목은 그대로 둠
-- 지우기: p_email·p_phone 을 '' (빈 문자열), p_org_id 를 0 으로 넘기면 NULL 로 비움 (2026-12-19)
CREATE FUNCTION api_user_update(p_user_id int, p_name text DEFAULT NULL, p_role text DEFAULT NULL,
                                p_org_id int DEFAULT NULL, p_is_active boolean DEFAULT NULL,
                                p_email text DEFAULT NULL, p_phone text DEFAULT NULL)
RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    UPDATE app_user a
       SET name = COALESCE(p_name, a.name), role = COALESCE(p_role, a.role),
           is_active = COALESCE(p_is_active, a.is_active),
           org_id = CASE WHEN p_org_id = 0 THEN NULL ELSE COALESCE(p_org_id, a.org_id) END,
           email  = CASE WHEN btrim(p_email) = '' THEN NULL ELSE COALESCE(p_email, a.email) END,
           phone  = CASE WHEN btrim(p_phone) = '' THEN NULL ELSE COALESCE(p_phone, a.phone) END
     WHERE a.user_id = p_user_id;
    RETURN FOUND;
END $$;

-- 사용자 목록 (관리자 화면). 비밀번호 해시는 절대 안 나감
CREATE FUNCTION api_user_list()
RETURNS TABLE (user_id int, login_id text, name text, role text, org_id int, org_name text,
               email text, phone text, is_active boolean, locked boolean,
               last_login_at timestamptz, created_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT a.user_id, a.login_id, a.name, a.role, a.org_id, o.name, a.email, a.phone, a.is_active,
           (a.locked_until IS NOT NULL AND a.locked_until > now()), a.last_login_at, a.created_at
    FROM app_user a LEFT JOIN organization o ON o.org_id = a.org_id
    ORDER BY a.user_id;
$$;

-- 기관 만들기 / 목록
CREATE FUNCTION api_org_create(p_name text, p_district text DEFAULT NULL)
RETURNS int
LANGUAGE sql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    INSERT INTO organization (name, district) VALUES (p_name, p_district) RETURNING org_id;
$$;

CREATE FUNCTION api_org_list()
RETURNS TABLE (org_id int, name text, district text, users int)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT o.org_id, o.name, o.district, (SELECT count(*)::int FROM app_user a WHERE a.org_id = o.org_id)
    FROM organization o ORDER BY o.org_id;
$$;

-- 로그인 기록 (관리자 화면). p_user_id 가 NULL 이면 전체
CREATE FUNCTION api_login_log(p_user_id int DEFAULT NULL, p_limit int DEFAULT 100)
RETURNS TABLE (log_id bigint, logged_at timestamptz, login_id text, user_name text, result text, ip text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT l.log_id, l.logged_at, l.login_id, a.name, l.result, l.ip
    FROM login_log l LEFT JOIN app_user a ON a.user_id = l.user_id
    WHERE p_user_id IS NULL OR l.user_id = p_user_id
    ORDER BY l.logged_at DESC, l.log_id DESC
    LIMIT p_limit;
$$;


-- =====================================================================
-- 알림 API
-- =====================================================================

-- 알림 목록 (최신순). p_unread_only = true 면 안 읽은 것만
CREATE FUNCTION api_notification_list(p_unread_only boolean DEFAULT false, p_limit int DEFAULT 50, p_offset int DEFAULT 0)
RETURNS TABLE (notification_id bigint, type text, title text, body text, created_at timestamptz,
               is_read boolean, read_at timestamptz, read_by_name text,
               violation_id bigint, festival_id int, lot_id int, lat double precision, lon double precision)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT n.notification_id, n.type, n.title, n.body, n.created_at,
           n.read_at IS NOT NULL, n.read_at, a.name,
           n.violation_id, n.festival_id, n.lot_id, p.lat, p.lon
    FROM notification n
    LEFT JOIN app_user a ON a.user_id = n.read_by
    LEFT JOIN parking_lot p ON p.lot_id = n.lot_id
    WHERE NOT p_unread_only OR n.read_at IS NULL
    ORDER BY n.created_at DESC, n.notification_id DESC
    LIMIT p_limit OFFSET p_offset;
$$;

-- 안 읽은 알림 수 (종 모양 배지 숫자). 10~30초마다 불러도 가벼움
CREATE FUNCTION api_notification_unread_count()
RETURNS int
LANGUAGE sql STABLE AS $$
    SELECT count(*)::int FROM notification WHERE read_at IS NULL;
$$;

-- 알림 읽음 처리. p_notification_id 가 NULL 이면 전부 읽음. 바뀐 개수를 돌려줌
CREATE FUNCTION api_notification_read(p_notification_id bigint DEFAULT NULL, p_user_id int DEFAULT NULL)
RETURNS int
LANGUAGE sql VOLATILE AS $$
    WITH u AS (
        UPDATE notification SET read_at = now(), read_by = p_user_id
        WHERE read_at IS NULL AND (p_notification_id IS NULL OR notification_id = p_notification_id)
        RETURNING 1)
    SELECT count(*)::int FROM u;
$$;

-- 알림 직접 만들기 (장애인면 부족 경고 등 백엔드가 판단해서 보내는 알림)
CREATE FUNCTION api_notification_create(p_type text, p_title text, p_body text DEFAULT NULL,
                                        p_festival_id int DEFAULT NULL, p_lot_id int DEFAULT NULL)
RETURNS bigint
LANGUAGE sql VOLATILE AS $$
    INSERT INTO notification (type, title, body, festival_id, lot_id)
    VALUES (p_type, p_title, p_body, p_festival_id, p_lot_id)
    RETURNING notification_id;
$$;


-- =====================================================================
-- 일별 KPI — 날짜별 위반·처리 결과 집계 (범정부 오피스 보고서, 관리자 통계 화면)
--   p_festival_id 가 NULL 이면 전체 주차장, 아니면 그 축제 반경 안 주차장만
--   기간을 생략하면 최근 7일 (한국 날짜 기준)
-- =====================================================================
CREATE FUNCTION api_kpi_daily(
    p_festival_id int  DEFAULT NULL,
    p_from        date DEFAULT ((now() AT TIME ZONE 'Asia/Seoul')::date - 6),
    p_to          date DEFAULT ((now() AT TIME ZONE 'Asia/Seoul')::date),
    p_radius      int  DEFAULT 1000)
RETURNS TABLE (
    day date,
    violations int,          -- 위반 전체
    no_sign int,             -- 무표지주차
    sign_misuse int,         -- 표지부당사용
    obstruction int,         -- 주차방해 (적재물·이중주차)
    unhandled int,           -- 미처리
    warned int,              -- 계도
    fined int,               -- 과태료부과
    false_alarm int,         -- 오탐
    handled_rate numeric,    -- 처리율 % = (계도+과태료+오탐) / 전체
    avg_duration_min numeric -- 평균 위반 시간(분), 끝난 위반만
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
           round(100.0 * count(*) FILTER (WHERE v.status <> '미처리') / NULLIF(count(v.violation_id), 0), 1),
           round(avg(extract(epoch FROM v.ended_at - v.detected_at) / 60)::numeric, 1)
    FROM days d LEFT JOIN v ON v.day = d.day
    GROUP BY d.day
    ORDER BY d.day;
$$;
