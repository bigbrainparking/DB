-- =====================================================================
-- 프론트 저장 기능 테스트 정리 — frontend_test_setup.sql 실행 전 상태로 되돌림
--   $D exec -T db psql -U parking -d parking -f sql/test/frontend_test_cleanup.sql
--
--   1) 테스트용 위반·알림 삭제 (처리 기록·자동 알림은 CASCADE 로 같이 지워짐)
--   2) 기존 위반 상태·처리자·메모를 준비 때 값으로 되돌리고, 그 뒤에 생긴 처리 기록(메모 포함) 삭제
--   3) 알림 읽음 상태를 준비 때 값으로 되돌림 ("모두 읽음"을 눌렀어도 원래대로)
--   4) 체크리스트를 준비 때 그대로 되돌림 (모든 축제)
--   5) 준비 뒤에 만든 계정 중 아이디가 test_ 로 시작하는 것 + 그 로그인 기록 삭제
--      준비 뒤에 만든 기관 중 이름이 '테스트' 로 시작하는 것 삭제
--   6) test_bak 삭제
--   준비 뒤에 생긴 다른 데이터(AI 적재 위반 등)는 건드리지 않음
--   전부 한 트랜잭션: 중간에 오류 나면 아무것도 안 바뀜
-- =====================================================================
\set ON_ERROR_STOP on
BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM information_schema.schemata WHERE schema_name = 'test_bak') THEN
        RAISE EXCEPTION 'test_bak 이 없음 — 준비(frontend_test_setup.sql)를 안 했거나 이미 정리함';
    END IF;
END $$;

CREATE TEMP TABLE m AS SELECT key, val FROM test_bak.marker;

-- 정리 전에 바뀐 것 보여 주기 (프론트가 공유한 목록과 맞춰 보기용)
SELECT '바뀐 위반' AS 구분, v.violation_id::text AS 번호,
       b.status || ' → ' || v.status AS 내용
FROM violation v JOIN test_bak.violation b USING (violation_id)
WHERE (v.status, v.handled_at, v.handled_by, v.handle_memo)
      IS DISTINCT FROM (b.status, b.handled_at, b.handled_by, b.handle_memo)
UNION ALL
SELECT '새 처리기록', l.violation_id::text, l.action || coalesce(' / ' || l.memo, '')
FROM violation_log l
WHERE l.log_id > (SELECT val FROM m WHERE key = 'max_violation_log')
  AND l.violation_id IN (SELECT violation_id FROM test_bak.violation)
UNION ALL
SELECT '읽음 바뀐 알림', count(*)::text, '건'
FROM notification n JOIN test_bak.notification b USING (notification_id)
WHERE (n.read_at, n.read_by) IS DISTINCT FROM (b.read_at, b.read_by)
UNION ALL
SELECT '새 계정', a.user_id::text, a.login_id
FROM app_user a WHERE a.user_id > (SELECT val FROM m WHERE key = 'max_user_id')
UNION ALL
SELECT '새 기관', o.org_id::text, o.name
FROM organization o WHERE o.org_id > (SELECT val FROM m WHERE key = 'max_org_id');

-- 1) 테스트용 위반·알림
DELETE FROM violation  WHERE violation_id    = (SELECT val FROM m WHERE key = 'test_violation_id');
DELETE FROM notification WHERE notification_id = (SELECT val FROM m WHERE key = 'test_notification_id');

-- 2) 기존 위반 되돌리기 (상태가 바뀌면 트리거가 기록을 남기지만 바로 아래에서 지움)
UPDATE violation v
   SET status = b.status, handled_at = b.handled_at, handled_by = b.handled_by, handle_memo = b.handle_memo
FROM test_bak.violation b
WHERE v.violation_id = b.violation_id
  AND (v.status, v.handled_at, v.handled_by, v.handle_memo)
      IS DISTINCT FROM (b.status, b.handled_at, b.handled_by, b.handle_memo);

DELETE FROM violation_log l
WHERE l.log_id > (SELECT val FROM m WHERE key = 'max_violation_log')
  AND l.violation_id IN (SELECT violation_id FROM test_bak.violation);

-- 3) 알림 읽음 되돌리기
UPDATE notification n
   SET read_at = b.read_at, read_by = b.read_by
FROM test_bak.notification b
WHERE n.notification_id = b.notification_id
  AND (n.read_at, n.read_by) IS DISTINCT FROM (b.read_at, b.read_by);

-- 4) 체크리스트 되돌리기
DELETE FROM festival_checklist;
INSERT INTO festival_checklist SELECT * FROM test_bak.festival_checklist;

-- 5) 테스트 계정·기관
DELETE FROM login_log
WHERE user_id IN (SELECT user_id FROM app_user
                  WHERE user_id > (SELECT val FROM m WHERE key = 'max_user_id') AND login_id LIKE 'test\_%')
   OR (log_id > (SELECT val FROM m WHERE key = 'max_login_log') AND login_id LIKE 'test\_%' AND result = 'no_user');
-- 14_staff.sql 이 적용된 뒤라면 테스트 계정에 딸린 사람·소속 이력도 같이 지움
CREATE TEMP TABLE test_emp (employee_id int);
DO $$
BEGIN
    IF to_regclass('public.employee') IS NOT NULL THEN
        INSERT INTO test_emp SELECT employee_id FROM app_user
        WHERE user_id > (SELECT val FROM m WHERE key = 'max_user_id') AND login_id LIKE 'test\_%';
    END IF;
END $$;
DELETE FROM app_user
WHERE user_id > (SELECT val FROM m WHERE key = 'max_user_id') AND login_id LIKE 'test\_%';
DO $$
BEGIN
    IF to_regclass('public.employee') IS NOT NULL THEN
        DELETE FROM employee WHERE employee_id IN (SELECT employee_id FROM test_emp);
    END IF;
END $$;
DELETE FROM organization
WHERE org_id > (SELECT val FROM m WHERE key = 'max_org_id') AND name LIKE '테스트%';

-- 규칙에 안 맞아서 남은 새 계정·기관 (있으면 직접 확인)
SELECT '남은 새 계정' AS 구분, a.user_id::text AS 번호, a.login_id AS 내용
FROM app_user a WHERE a.user_id > (SELECT val FROM m WHERE key = 'max_user_id')
UNION ALL
SELECT '남은 새 기관', o.org_id::text, o.name
FROM organization o WHERE o.org_id > (SELECT val FROM m WHERE key = 'max_org_id');

-- 6) 백업 지우기
DROP SCHEMA test_bak CASCADE;

COMMIT;
