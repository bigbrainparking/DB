-- 시연용 사번 채우기: 사번이 비어 있는 계정에만 DEMO-사용자번호 (예: DEMO-0002) 를 넣음
--   진짜 공무원 사번이 아니라 시연용 값. 이미 사번이 있는 사람은 건드리지 않아서 여러 번 실행해도 됨
--   ⚠️ 사번은 api_employee_set_no 로는 다시 바꿀 수 없음. 실제 서비스에서는 이 파일 대신 진짜 사번을 넣기
--   $P < deploy/fill_demo_employee_no.sql
\set ON_ERROR_STOP on
BEGIN;
SELECT count(api_employee_set_no(u.employee_id, 'DEMO-' || lpad(u.user_id::text, 4, '0'))) AS 새로_넣은_사번
FROM app_user u JOIN employee e ON e.employee_id = u.employee_id
WHERE e.employee_no IS NULL;
COMMIT;
SELECT user_id AS 번호, login_id AS 아이디, name AS 이름, employee_no AS 사번 FROM api_employee_list() WHERE user_id IS NOT NULL ORDER BY user_id;
