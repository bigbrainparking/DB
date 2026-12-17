-- 백엔드용 계정 parking_app 권한 주기
-- load_all.sql 이 테이블을 지우고 다시 만들기 때문에, 적재할 때마다 다시 실행해야 합니다.
-- (deploy/02_load_db.sh 가 자동으로 실행)
--
-- parking_app 이 할 수 있는 것: 모든 조회, api_* 함수 실행, 점유(occupancy_log)·위반(violation) 기록 추가·수정
-- 할 수 없는 것: 테이블 삭제·구조 변경, 축제·주차장 원본 데이터 수정
\set ON_ERROR_STOP on

GRANT CONNECT ON DATABASE parking TO parking_app;
GRANT USAGE ON SCHEMA public TO parking_app;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO parking_app;
GRANT INSERT, UPDATE ON occupancy_log, violation TO parking_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO parking_app;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO parking_app;

\echo 'parking_app 권한 설정 완료'
