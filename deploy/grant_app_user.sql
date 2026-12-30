-- 백엔드용 계정 parking_app 권한 주기
-- load_all.sql 이 테이블을 지우고 다시 만들기 때문에, 적재할 때마다 다시 실행해야 합니다.
-- (deploy/02_load_db.sh 가 자동으로 실행)
--
-- parking_app 이 할 수 있는 것: 모든 조회, api_* 함수 실행, 점유(occupancy_log)·위반(violation) 기록 추가·수정
-- 할 수 없는 것: 테이블 삭제·구조 변경, 축제·주차장 원본 데이터 수정, 사용자 테이블 직접 조회(비밀번호 해시)
\set ON_ERROR_STOP on

GRANT CONNECT ON DATABASE parking TO parking_app;
GRANT USAGE ON SCHEMA public TO parking_app;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO parking_app;
GRANT INSERT, UPDATE ON occupancy_log, violation TO parking_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO parking_app;
GRANT INSERT, UPDATE ON notification TO parking_app;           -- 알림 읽음 처리·직접 만들기, 위반 등록 시 자동 알림
GRANT INSERT ON device_status_log TO parking_app;               -- 실제 장비 상태 신호 넣기 (09_frontend.sql)
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO parking_app;

-- 계정·로그인 기록은 직접 못 보게 (비밀번호 해시 보호). api_login, api_user_* 함수로만 다룸
REVOKE ALL ON app_user, organization, login_log, employee, employee_assignment, audit_log FROM parking_app;
-- 관리자가 DB 에서 직접 쓰는 함수 (행정구역 개편, 새 지역 계산, 소속 이력 내부 함수)
REVOKE EXECUTE ON FUNCTION region_replace(text, text, date), derive_refresh(),
    staff_set_assignment(int, int, int, date, text) FROM parking_app;

\echo 'parking_app 권한 설정 완료'
