-- =====================================================================
-- 사람·부서 분리 (2026-12-30, 6주차 멘토링 반영) — 설명은 docs/EXTENSION.md
--
--   공무원은 2년쯤마다 부서를 옮기고, 부서도 이름이 바뀌거나 합쳐진다. 변하지 않는 것은 사번뿐이다.
--
--   app_user (이미 있음)  : 로그인 계정 — 아이디·비밀번호·권한
--   employee              : 사람 — 사번(employee_no)
--   department            : 부서 — 번호는 그대로, 폐지·통합은 closed_on / merged_into
--   department_name       : 부서 이름 이력
--   employee_assignment   : 소속 이력 — 언제부터 언제까지 어느 기관·부서였는지
--
--   app_user.org_id 는 "지금 기관" 으로 계속 쓴다. 그래서 로그인·계정 함수(⑬⑭)는 하나도 바뀌지 않는다.
--   지금 화면에서 계정을 만들거나 기관을 바꿔도 트리거가 소속 이력을 자동으로 남긴다.
--
-- 여러 번 실행해도 됩니다. 사람·부서·이력은 load_all.sql 을 다시 돌려도 지워지지 않습니다.
-- 전부 한 트랜잭션이라 중간에 오류가 나면 아무것도 안 바뀝니다. 13_region.sql 다음에 실행하세요.
-- =====================================================================
\set ON_ERROR_STOP on
BEGIN;
CREATE EXTENSION IF NOT EXISTS btree_gist;   -- 소속 기간이 겹치지 않게 막는 제약에 필요

-- ---------------------------------------------------------------------
-- 1) 테이블
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS employee (
    employee_id serial PRIMARY KEY,
    employee_no text UNIQUE CHECK (employee_no ~ '^[A-Za-z0-9-]{3,20}$'),  -- 사번. 아직 모르면 NULL, 한 번 넣으면 안 바뀜
    name        text NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE app_user ADD COLUMN IF NOT EXISTS employee_id integer UNIQUE REFERENCES employee(employee_id);

CREATE TABLE IF NOT EXISTS department (
    dept_id     serial PRIMARY KEY,
    org_id      integer NOT NULL REFERENCES organization(org_id) ON DELETE CASCADE,
    opened_on   date NOT NULL,
    closed_on   date,                                          -- 마지막으로 있던 날 (NULL = 지금도 있음)
    merged_into integer REFERENCES department(dept_id) ON DELETE SET NULL,  -- 통합돼서 들어간 부서
    CHECK (merged_into IS NULL OR (closed_on IS NOT NULL AND merged_into <> dept_id))
);

CREATE TABLE IF NOT EXISTS department_name (
    dept_id    integer NOT NULL REFERENCES department(dept_id) ON DELETE CASCADE,
    name       text NOT NULL CHECK (btrim(name) <> ''),
    valid_from date NOT NULL,                                  -- 이 이름을 쓰기 시작한 날 (다음 이름 전날까지 씀)
    PRIMARY KEY (dept_id, valid_from)
);

CREATE TABLE IF NOT EXISTS employee_assignment (
    assignment_id bigserial PRIMARY KEY,
    employee_id integer NOT NULL REFERENCES employee(employee_id) ON DELETE CASCADE,
    org_id      integer REFERENCES organization(org_id) ON DELETE SET NULL,
    org_name    text NOT NULL,                                 -- 그때 기관 이름 (기관이 지워져도 이력은 남게)
    dept_id     integer REFERENCES department(dept_id) ON DELETE SET NULL,
    start_date  date NOT NULL,
    end_date    date,                                          -- 마지막 날 (NULL = 지금 소속)
    reason      text,                                          -- '인사이동', '부서 통합' …
    CHECK (end_date IS NULL OR end_date >= start_date),
    -- 한 사람이 같은 날 두 군데 소속일 수 없음
    CONSTRAINT employee_assignment_no_overlap
        EXCLUDE USING gist (employee_id WITH =, daterange(start_date, end_date, '[]') WITH &&)
);

-- 어떤 날의 부서 이름
CREATE OR REPLACE FUNCTION dept_name_at(p_dept_id int, p_day date) RETURNS text
LANGUAGE sql STABLE SET search_path = public, pg_temp AS $$
    SELECT name FROM department_name WHERE dept_id = p_dept_id AND valid_from <= p_day
    ORDER BY valid_from DESC LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION today_kst() RETURNS date
LANGUAGE sql STABLE AS $$ SELECT (now() AT TIME ZONE 'Asia/Seoul')::date $$;


-- ---------------------------------------------------------------------
-- 2) 소속 바꾸기 (안에서만 쓰는 함수): 지금 소속을 전날로 닫고 새 소속을 시작
--    p_org_id 가 NULL 이면 소속 없음. 같은 날 다시 바꾸면 그날 기록을 고침
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION staff_set_assignment(p_employee_id int, p_org_id int, p_dept_id int, p_date date, p_reason text)
RETURNS void
LANGUAGE plpgsql SET search_path = public, pg_temp AS $$
DECLARE cur employee_assignment%ROWTYPE; v_last date;
BEGIN
    PERFORM 1 FROM employee WHERE employee_id = p_employee_id FOR UPDATE;   -- 동시에 두 번 바꾸는 것 방지
    SELECT * INTO cur FROM employee_assignment WHERE employee_id = p_employee_id AND end_date IS NULL;
    IF FOUND THEN
        IF p_date < cur.start_date THEN
            RAISE EXCEPTION '이동일(%)이 지금 소속 시작일(%)보다 빠릅니다', p_date, cur.start_date USING ERRCODE = '22023';
        ELSIF p_date = cur.start_date THEN
            DELETE FROM employee_assignment WHERE assignment_id = cur.assignment_id;
        ELSE
            UPDATE employee_assignment SET end_date = p_date - 1 WHERE assignment_id = cur.assignment_id;
        END IF;
    ELSE
        SELECT max(end_date) INTO v_last FROM employee_assignment WHERE employee_id = p_employee_id;
        IF p_date <= v_last THEN
            RAISE EXCEPTION '이동일(%)이 지난 소속 종료일(%)과 겹칩니다', p_date, v_last USING ERRCODE = '22023';
        END IF;
    END IF;
    IF p_org_id IS NOT NULL THEN
        INSERT INTO employee_assignment (employee_id, org_id, org_name, dept_id, start_date, reason)
        SELECT p_employee_id, o.org_id, o.name, p_dept_id, p_date, p_reason FROM organization o WHERE o.org_id = p_org_id;
    END IF;
END $$;

-- 계정(app_user)이 생기거나 이름·기관이 바뀌면 사람·소속 이력도 맞춤 → 기존 계정 화면을 그대로 써도 이력이 남음
CREATE OR REPLACE FUNCTION trg_app_user_staff() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_org int; v_open boolean;
BEGIN
    IF NEW.employee_id IS NULL THEN
        INSERT INTO employee (name) VALUES (NEW.name) RETURNING employee_id INTO NEW.employee_id;
    ELSIF TG_OP = 'UPDATE' AND NEW.name IS DISTINCT FROM OLD.name THEN
        UPDATE employee SET name = NEW.name WHERE employee_id = NEW.employee_id;
    END IF;
    SELECT org_id INTO v_org FROM employee_assignment WHERE employee_id = NEW.employee_id AND end_date IS NULL;
    v_open := FOUND;
    -- 뒤 조건: 기관이 지워져서 소속의 org_id 가 먼저 비워진 경우에도 소속을 닫음
    IF NEW.org_id IS DISTINCT FROM v_org OR (NEW.org_id IS NULL AND v_open) THEN
        PERFORM staff_set_assignment(NEW.employee_id, NEW.org_id, NULL, today_kst(),
                                     CASE TG_OP WHEN 'INSERT' THEN '계정 생성' ELSE '계정 정보 수정' END);
    END IF;
    RETURN NEW;
END $$;

-- 이미 있는 계정 옮기기 (사번은 비워 둠. 소속 시작일은 계정 만든 날)
DROP TRIGGER IF EXISTS app_user_staff ON app_user;
DO $$
DECLARE u record; v_emp int;
BEGIN
    FOR u IN SELECT * FROM app_user WHERE employee_id IS NULL ORDER BY user_id LOOP
        INSERT INTO employee (name) VALUES (u.name) RETURNING employee_id INTO v_emp;
        UPDATE app_user SET employee_id = v_emp WHERE user_id = u.user_id;
        PERFORM staff_set_assignment(v_emp, u.org_id, NULL, (u.created_at AT TIME ZONE 'Asia/Seoul')::date, '기존 계정에서 옮김');
    END LOOP;
END $$;
CREATE TRIGGER app_user_staff BEFORE INSERT OR UPDATE OF name, org_id ON app_user
    FOR EACH ROW EXECUTE FUNCTION trg_app_user_staff();


-- ---------------------------------------------------------------------
-- 3) 사람 API (관리자 화면용. 전부 새로 추가된 함수라 기존 API 와 무관)
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS api_employee_list();
CREATE FUNCTION api_employee_list()
RETURNS TABLE (employee_id int, employee_no text, name text, user_id int, login_id text,
               org_id int, org_name text, dept_id int, dept_name text, since date)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT e.employee_id, e.employee_no, e.name, u.user_id, u.login_id,
           a.org_id, a.org_name, a.dept_id, dept_name_at(a.dept_id, today_kst()), a.start_date
    FROM employee e
    LEFT JOIN app_user u ON u.employee_id = e.employee_id
    LEFT JOIN employee_assignment a ON a.employee_id = e.employee_id AND a.end_date IS NULL
    ORDER BY e.employee_id;
$$;

-- 사번 넣기. 이미 사번이 있으면 바꿀 수 없음 (변하지 않는 기준이라서). 없는 사람이면 false
CREATE OR REPLACE FUNCTION api_employee_set_no(p_employee_id int, p_employee_no text) RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    IF p_employee_no IS NULL THEN
        RAISE EXCEPTION '사번이 비어 있습니다' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (SELECT 1 FROM employee WHERE employee_id = p_employee_id AND employee_no <> p_employee_no) THEN
        RAISE EXCEPTION '사번은 한 번 정하면 바꿀 수 없습니다' USING ERRCODE = '22023';
    END IF;
    UPDATE employee SET employee_no = p_employee_no WHERE employee_id = p_employee_id;
    RETURN FOUND;
END $$;

-- 인사이동. 부서를 주면 기관은 그 부서의 기관으로 정해짐. 없는 사람이면 false
CREATE OR REPLACE FUNCTION api_employee_move(p_employee_id int, p_dept_id int, p_date date DEFAULT NULL,
                                             p_reason text DEFAULT '인사이동') RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE d department%ROWTYPE; v_date date := coalesce(p_date, today_kst());
BEGIN
    IF v_date > today_kst() THEN
        RAISE EXCEPTION '앞으로의 날짜로는 이동할 수 없습니다 (%)', v_date USING ERRCODE = '22023';
    END IF;
    SELECT * INTO d FROM department WHERE dept_id = p_dept_id AND closed_on IS NULL AND opened_on <= v_date;
    IF NOT FOUND THEN
        RAISE EXCEPTION '% 에 없거나 폐지된 부서입니다 (dept_id=%)', v_date, p_dept_id USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM employee WHERE employee_id = p_employee_id) THEN RETURN false; END IF;
    PERFORM staff_set_assignment(p_employee_id, d.org_id, d.dept_id, v_date, p_reason);
    UPDATE app_user SET org_id = d.org_id WHERE employee_id = p_employee_id AND org_id IS DISTINCT FROM d.org_id;
    RETURN true;
END $$;

-- 소속 이력. dept_name = 그 소속이 시작될 때 이름, dept_name_last = 끝날 때(지금 소속이면 오늘) 이름
DROP FUNCTION IF EXISTS api_employee_history(int);
CREATE FUNCTION api_employee_history(p_employee_id int)
RETURNS TABLE (start_date date, end_date date, org_name text, dept_id int, dept_name text, dept_name_last text, reason text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT a.start_date, a.end_date, a.org_name, a.dept_id,
           dept_name_at(a.dept_id, a.start_date), dept_name_at(a.dept_id, coalesce(a.end_date, today_kst())), a.reason
    FROM employee_assignment a WHERE a.employee_id = p_employee_id ORDER BY a.start_date;
$$;


-- ---------------------------------------------------------------------
-- 4) 부서 API
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION api_department_create(p_org_id int, p_name text, p_date date DEFAULT NULL) RETURNS int
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_id int; v_date date := coalesce(p_date, today_kst());
BEGIN
    INSERT INTO department (org_id, opened_on) VALUES (p_org_id, v_date) RETURNING dept_id INTO v_id;
    INSERT INTO department_name (dept_id, name, valid_from) VALUES (v_id, btrim(p_name), v_date);
    RETURN v_id;
END $$;

-- 부서 이름 바꾸기. 부서 번호와 소속된 사람은 그대로, 이름 이력만 한 줄 늘어남. 없는 부서면 false
CREATE OR REPLACE FUNCTION api_department_rename(p_dept_id int, p_name text, p_date date DEFAULT NULL) RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_date date := coalesce(p_date, today_kst()); v_last date;
BEGIN
    PERFORM 1 FROM department WHERE dept_id = p_dept_id AND closed_on IS NULL FOR UPDATE;
    IF NOT FOUND THEN RETURN false; END IF;
    SELECT max(valid_from) INTO v_last FROM department_name WHERE dept_id = p_dept_id;
    IF v_date < v_last OR v_date > today_kst() THEN
        RAISE EXCEPTION '이름을 바꾸는 날은 % 부터 오늘까지만 됩니다', v_last USING ERRCODE = '22023';
    END IF;
    INSERT INTO department_name (dept_id, name, valid_from) VALUES (p_dept_id, btrim(p_name), v_date)
    ON CONFLICT (dept_id, valid_from) DO UPDATE SET name = EXCLUDED.name;
    RETURN true;
END $$;

-- 부서 통합: p_dept_id 를 닫고 지금 소속된 사람을 모두 p_into 로 옮김. 옮긴 사람 수를 돌려줌
CREATE OR REPLACE FUNCTION api_department_merge(p_dept_id int, p_into int, p_date date DEFAULT NULL) RETURNS int
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_date date := coalesce(p_date, today_kst()); e record; n int := 0;
BEGIN
    PERFORM 1 FROM department WHERE dept_id = p_dept_id AND closed_on IS NULL AND opened_on < v_date FOR UPDATE;
    IF NOT FOUND OR p_dept_id = p_into THEN
        RAISE EXCEPTION '통합할 수 없는 부서입니다 (dept_id=%, into=%)', p_dept_id, p_into USING ERRCODE = '22023';
    END IF;
    FOR e IN SELECT employee_id FROM employee_assignment WHERE dept_id = p_dept_id AND end_date IS NULL LOOP
        PERFORM api_employee_move(e.employee_id, p_into, v_date, '부서 통합');
        n := n + 1;
    END LOOP;
    -- 사람이 없는 부서여도 받는 부서가 살아 있는지 확인
    IF NOT EXISTS (SELECT 1 FROM department WHERE dept_id = p_into AND closed_on IS NULL AND opened_on <= v_date)
       OR v_date > today_kst() THEN
        RAISE EXCEPTION '받는 부서 또는 날짜가 맞지 않습니다 (into=%, 날짜=%)', p_into, v_date USING ERRCODE = '22023';
    END IF;
    UPDATE department SET closed_on = v_date - 1, merged_into = p_into WHERE dept_id = p_dept_id;
    RETURN n;
END $$;

-- p_day 에 있던 부서 목록 (그날 이름으로). p_org_id 가 NULL 이면 전체 기관
DROP FUNCTION IF EXISTS api_department_list(int, date);
CREATE FUNCTION api_department_list(p_org_id int DEFAULT NULL, p_day date DEFAULT NULL)
RETURNS TABLE (dept_id int, org_id int, org_name text, name text, opened_on date, closed_on date, merged_into int, members int)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT d.dept_id, d.org_id, o.name, dept_name_at(d.dept_id, x.day), d.opened_on, d.closed_on, d.merged_into,
           (SELECT count(*)::int FROM employee_assignment a
            WHERE a.dept_id = d.dept_id AND x.day BETWEEN a.start_date AND coalesce(a.end_date, x.day))
    FROM (SELECT coalesce(p_day, today_kst()) AS day) x
    JOIN department d ON x.day BETWEEN d.opened_on AND coalesce(d.closed_on, x.day)
    JOIN organization o ON o.org_id = d.org_id
    WHERE p_org_id IS NULL OR d.org_id = p_org_id
    ORDER BY d.org_id, d.dept_id;
$$;

-- 위반 처리 기록 + 처리한 사람의 사번과 "처리하던 날의" 소속 (㉒ api_violation_log 는 그대로 두고 따로 만듦)
DROP FUNCTION IF EXISTS api_violation_log_staff(bigint);
CREATE FUNCTION api_violation_log_staff(p_violation_id bigint)
RETURNS TABLE (log_id bigint, at timestamptz, action text, status text, memo text,
               user_name text, employee_no text, org_name text, dept_name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT l.log_id, l.at, l.action, l.status, l.memo, u.name, e.employee_no, a.org_name, dept_name_at(a.dept_id, x.day)
    FROM violation_log l
    CROSS JOIN LATERAL (SELECT (l.at AT TIME ZONE 'Asia/Seoul')::date AS day) x
    LEFT JOIN app_user u ON u.user_id = l.user_id
    LEFT JOIN employee e ON e.employee_id = u.employee_id
    LEFT JOIN employee_assignment a ON a.employee_id = e.employee_id
         AND x.day BETWEEN a.start_date AND coalesce(a.end_date, x.day)
    WHERE l.violation_id = p_violation_id
    ORDER BY l.log_id;
$$;

-- 안에서만 쓰는 함수는 백엔드 계정이 못 부르게. 사람·소속 테이블도 api_ 함수로만
REVOKE EXECUTE ON FUNCTION staff_set_assignment(int, int, int, date, text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'parking_app') THEN
        REVOKE ALL ON employee, employee_assignment FROM parking_app;
        GRANT SELECT ON department, department_name TO parking_app;
    END IF;
END $$;

COMMIT;
\echo '14_staff.sql 완료'
