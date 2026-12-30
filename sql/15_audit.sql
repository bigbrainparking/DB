-- =====================================================================
-- 활동 기록: 계정별로 누가 언제 무엇을 했는지 (2026-12-30, 6주차 멘토링 반영) — 설명은 docs/AUDIT.md
--
--   이미 있는 기록: 로그인(login_log), 위반 처리·메모(violation_log)
--   여기서 추가  : 차량번호·증거 사진/영상을 본 기록, 계정을 만들고 바꾼 기록 (audit_log)
--
--   - 계정 변경은 트리거가 자동으로 남김 (백엔드를 안 고쳐도 쌓임)
--   - 조회는 DB 가 누가 보는지 알 수 없어서 백엔드가 api_audit_write 를 불러야 쌓임
--   - 한 번 남은 기록은 수정·삭제할 수 없음. 비밀번호·전화번호 같은 값 자체는 적지 않음
--
-- 여러 번 실행해도 됩니다. load_all.sql 을 다시 돌려도 기록은 지워지지 않습니다.
-- 전부 한 트랜잭션이라 중간에 오류가 나면 아무것도 안 바뀝니다. 14_staff.sql 다음에 실행하세요.
-- =====================================================================
\set ON_ERROR_STOP on
BEGIN;

CREATE TABLE IF NOT EXISTS audit_log (
    audit_id    bigserial PRIMARY KEY,
    at          timestamptz NOT NULL DEFAULT now(),
    -- 한 사람. 계정이 지워져도 기록이 남도록 외래키 대신 그때 값을 적어 둠
    user_id     integer,               -- NULL = 누가 했는지 모름 (DB 에서 직접 바꿨거나 백엔드가 안 알려줌)
    login_id    text,
    employee_no text,                  -- 사번
    action      text NOT NULL,         -- 아래 api_audit_write 의 목록, 또는 '계정 생성' '권한 변경' …
    target_type text,                  -- 'violation' / 'media' / 'user'
    target_id   text,                  -- 위반 번호, 파일 경로, 사용자 번호
    ip          text,
    detail      jsonb                  -- {"role": ["officer","admin"]} 처럼 바뀐 내용
);
CREATE INDEX IF NOT EXISTS idx_audit_time   ON audit_log (at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_user   ON audit_log (user_id, at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_target ON audit_log (target_type, target_id, at DESC);

-- 기록은 추가만 가능
CREATE OR REPLACE FUNCTION trg_audit_append_only() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION '활동 기록은 수정하거나 지울 수 없습니다' USING ERRCODE = '42501';
END $$;
DROP TRIGGER IF EXISTS audit_append_only ON audit_log;
CREATE TRIGGER audit_append_only BEFORE UPDATE OR DELETE OR TRUNCATE ON audit_log
    FOR EACH STATEMENT EXECUTE FUNCTION trg_audit_append_only();

-- ---------------------------------------------------------------------
-- 1) 기록 남기기 (백엔드가 조회 API 에서 부름)
--    p_skip_minutes: 같은 사람이 같은 것을 이 시간 안에 또 보면 새로 안 남김
--                    (10초마다 다시 부르는 목록 화면은 10 정도로)
--    새로 남기면 true, 건너뛰면 false
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION api_audit_write(
    p_user_id int, p_action text, p_target_type text DEFAULT NULL, p_target_id text DEFAULT NULL,
    p_ip text DEFAULT NULL, p_skip_minutes int DEFAULT 0)
RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    IF p_action IS NULL OR p_action NOT IN ('위반 목록 조회','위반 상세 조회','증거 파일 열람','계정 목록 조회','보고서 내려받기') THEN
        RAISE EXCEPTION '모르는 활동 종류입니다: %', p_action USING ERRCODE = '22023';
    END IF;
    IF p_skip_minutes > 0 AND EXISTS (
        SELECT 1 FROM audit_log a
        WHERE a.user_id = p_user_id AND a.action = p_action AND a.at > now() - make_interval(mins => p_skip_minutes)
          AND a.target_type IS NOT DISTINCT FROM p_target_type
          AND a.target_id IS NOT DISTINCT FROM p_target_id AND a.ip IS NOT DISTINCT FROM p_ip) THEN
        RETURN false;
    END IF;
    INSERT INTO audit_log (user_id, login_id, employee_no, action, target_type, target_id, ip)
    SELECT p_user_id, u.login_id, e.employee_no, p_action, p_target_type, p_target_id, p_ip
    FROM (SELECT 1) x
    LEFT JOIN app_user u ON u.user_id = p_user_id
    LEFT JOIN employee e ON e.employee_id = u.employee_id;
    RETURN true;
END $$;

-- ---------------------------------------------------------------------
-- 2) 계정 변경 자동 기록
--    누가 바꿨는지는 백엔드가 같은 연결에서 app.user_id 를 정해 주면 남음 (docs/AUDIT.md). 안 정하면 NULL
--    로그인할 때 바뀌는 칸(실패 횟수, 마지막 로그인)은 login_log 에 있으므로 여기 안 남김
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_app_user_audit() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
    v_actor  int := CASE WHEN current_setting('app.user_id', true) ~ '^[0-9]{1,9}$'
                         THEN current_setting('app.user_id', true)::int END;
    v_ip     text := nullif(current_setting('app.ip', true), '');
    v_action text;
    v_detail jsonb := '{}';
    v_target int;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_target := NEW.user_id;  v_action := '계정 생성';
        v_detail := jsonb_build_object('login_id', NEW.login_id, 'role', NEW.role);
    ELSIF TG_OP = 'DELETE' THEN
        v_target := OLD.user_id;  v_action := '계정 삭제';
        v_detail := jsonb_build_object('login_id', OLD.login_id, 'role', OLD.role);
    ELSE
        v_target := NEW.user_id;  v_action := '계정 수정';
        IF NEW.password_hash IS DISTINCT FROM OLD.password_hash THEN
            v_action := CASE WHEN NEW.must_change_password THEN '비밀번호 초기화' ELSE '비밀번호 변경' END;
            -- 본인만 할 수 있는 일이라(지금 비밀번호를 알아야 함) 따로 안 알려줘도 본인으로 남김
            IF NOT NEW.must_change_password THEN v_actor := coalesce(v_actor, NEW.user_id); END IF;
        END IF;
        IF NEW.is_active IS DISTINCT FROM OLD.is_active THEN
            v_action := CASE WHEN NEW.is_active THEN '계정 활성화' ELSE '계정 비활성화' END;
        END IF;
        IF NEW.role IS DISTINCT FROM OLD.role THEN
            v_action := '권한 변경';  v_detail := v_detail || jsonb_build_object('role', jsonb_build_array(OLD.role, NEW.role));
        END IF;
        IF NEW.is_active IS DISTINCT FROM OLD.is_active THEN
            v_detail := v_detail || jsonb_build_object('is_active', jsonb_build_array(OLD.is_active, NEW.is_active));
        END IF;
        IF NEW.org_id IS DISTINCT FROM OLD.org_id THEN
            v_detail := v_detail || jsonb_build_object('org_id', jsonb_build_array(OLD.org_id, NEW.org_id));
        END IF;
        -- 개인정보라 값은 안 적고 바뀌었다는 것만
        IF NEW.name     IS DISTINCT FROM OLD.name     THEN v_detail := v_detail || '{"name": "바뀜"}'; END IF;
        IF NEW.email    IS DISTINCT FROM OLD.email    THEN v_detail := v_detail || '{"email": "바뀜"}'; END IF;
        IF NEW.phone    IS DISTINCT FROM OLD.phone    THEN v_detail := v_detail || '{"phone": "바뀜"}'; END IF;
        IF NEW.password_hash IS DISTINCT FROM OLD.password_hash THEN v_detail := v_detail || '{"password": "바뀜"}'; END IF;
        IF NEW.login_id IS DISTINCT FROM OLD.login_id THEN
            v_detail := v_detail || jsonb_build_object('login_id', jsonb_build_array(OLD.login_id, NEW.login_id));
        END IF;
        IF v_detail = '{}' THEN RETURN NULL; END IF;      -- 같은 값으로 저장 = 바뀐 것 없음
    END IF;
    INSERT INTO audit_log (user_id, login_id, employee_no, action, target_type, target_id, ip, detail)
    SELECT v_actor, u.login_id, e.employee_no, v_action, 'user', v_target::text, v_ip, v_detail
    FROM (SELECT 1) x
    LEFT JOIN app_user u ON u.user_id = v_actor
    LEFT JOIN employee e ON e.employee_id = u.employee_id;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS app_user_audit ON app_user;
CREATE TRIGGER app_user_audit
    AFTER INSERT OR DELETE OR UPDATE OF login_id, password_hash, name, role, org_id, is_active, email, phone ON app_user
    FOR EACH ROW EXECUTE FUNCTION trg_app_user_audit();

-- ---------------------------------------------------------------------
-- 3) 한 계정이 한 일 모아 보기: 로그인 + 위반 처리 + 활동 기록 (계정이 털렸을 때 어디까지 봤는지)
--    p_user_id 가 NULL 이면 전체. 기간을 생략하면 최근 30일. 최신순
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_activity_list(int, timestamptz, timestamptz, int);
CREATE FUNCTION api_activity_list(
    p_user_id int DEFAULT NULL, p_from timestamptz DEFAULT now() - interval '30 days',
    p_to timestamptz DEFAULT now(), p_limit int DEFAULT 200)
RETURNS TABLE (at timestamptz, user_id int, login_id text, employee_no text, action text,
               target_type text, target_id text, ip text, detail jsonb)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT * FROM (
        SELECT a.at, a.user_id, a.login_id, a.employee_no, a.action, a.target_type, a.target_id, a.ip, a.detail
        FROM audit_log a
        UNION ALL
        SELECT l.logged_at, l.user_id, l.login_id, e.employee_no,
               CASE l.result WHEN 'ok' THEN '로그인' ELSE '로그인 실패' END, NULL, NULL, l.ip,
               CASE WHEN l.result <> 'ok' THEN jsonb_build_object('result', l.result) END
        FROM login_log l LEFT JOIN app_user u ON u.user_id = l.user_id LEFT JOIN employee e ON e.employee_id = u.employee_id
        UNION ALL
        SELECT v.at, v.user_id, u.login_id, e.employee_no, '위반 처리: ' || v.action, 'violation', v.violation_id::text, NULL, NULL
        FROM violation_log v LEFT JOIN app_user u ON u.user_id = v.user_id LEFT JOIN employee e ON e.employee_id = u.employee_id
        WHERE v.user_id IS NOT NULL
    ) x
    WHERE (p_user_id IS NULL OR x.user_id = p_user_id) AND x.at >= p_from AND x.at <= p_to
    ORDER BY x.at DESC
    LIMIT p_limit;
$$;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'parking_app') THEN
        REVOKE ALL ON audit_log FROM parking_app;      -- api_ 함수로만
    END IF;
END $$;

COMMIT;
\echo '15_audit.sql 완료'
