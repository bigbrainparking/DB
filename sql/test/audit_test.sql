-- 활동 기록 시험 (15_audit.sql) — 마지막에 ROLLBACK 하므로 데이터가 남지 않음
--   끝에 '활동 기록 시험 통과' 가 나오면 정상. 틀리면 그 자리에서 ERROR 로 멈춤
\set ON_ERROR_STOP on
BEGIN;
DO $$
DECLARE a int; u int; n int; r record;
BEGIN
    a := api_user_create('audittest_admin', 'audittest-pw', '시험관리자', 'admin');
    PERFORM api_employee_set_no((SELECT employee_id FROM app_user WHERE user_id = a), 'AUDIT-001');
    PERFORM set_config('app.user_id', a::text, true);
    PERFORM set_config('app.ip', '10.0.0.9', true);
    u := api_user_create('audittest_user', 'audittest-pw', '시험사람', 'viewer');
    PERFORM api_user_update(u, p_role => 'officer', p_phone => '010-1234-5678');
    PERFORM api_user_reset_password(u, 'audittest-temp');

    SELECT * INTO r FROM audit_log WHERE target_type = 'user' AND target_id = u::text AND action = '권한 변경';
    ASSERT r.user_id = a AND r.employee_no = 'AUDIT-001' AND r.ip = '10.0.0.9', '누가 바꿨는지';
    ASSERT r.detail->'role' = '["viewer","officer"]', '바뀐 권한';
    ASSERT r.detail->>'phone' = '바뀜', '전화번호 값은 안 남음';
    ASSERT EXISTS (SELECT 1 FROM audit_log WHERE target_id = u::text AND action = '비밀번호 초기화'), '비밀번호 초기화';

    -- 바뀐 것이 없거나 로그인만 하면 계정 기록이 안 늘어남
    SELECT count(*) INTO n FROM audit_log;
    PERFORM api_user_update(u, p_role => 'officer');
    PERFORM api_login('audittest_user', 'audittest-temp', '1.2.3.4');
    ASSERT (SELECT count(*) FROM audit_log) = n, '쓸데없는 기록 없음';

    -- 조회 기록과 10분 안 중복 건너뛰기
    ASSERT api_audit_write(u, '위반 상세 조회', 'violation', '1', '1.2.3.4'), '조회 기록';
    ASSERT api_audit_write(u, '위반 목록 조회', p_ip => '1.2.3.4', p_skip_minutes => 10), '목록 첫 번째';
    ASSERT NOT api_audit_write(u, '위반 목록 조회', p_ip => '1.2.3.4', p_skip_minutes => 10), '목록 두 번째는 건너뜀';
    ASSERT (SELECT count(*) FROM api_activity_list(u)) = 3, '로그인 + 상세 + 목록';

    -- 고치거나 지울 수 없음
    BEGIN
        DELETE FROM audit_log;
        RAISE EXCEPTION '지워짐' USING ERRCODE = 'P0004';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    -- 계정을 지워도 기록은 남음
    DELETE FROM app_user WHERE user_id = u;
    ASSERT (SELECT count(*) FROM audit_log WHERE user_id = u) = 2, '계정 삭제 뒤에도 남음';
END $$;
ROLLBACK;
\echo '활동 기록 시험 통과 (넣은 시험 데이터는 모두 되돌림)'
