-- 백엔드용 계정 parking_app 만들기 (이미 있으면 비밀번호만 새로 맞춤)
-- 비밀번호는 환경변수 APP_PASSWORD 에서 읽음 → 파일·명령어 기록에 비밀번호가 남지 않음
\set ON_ERROR_STOP on
\getenv app_pw APP_PASSWORD
SELECT format('CREATE ROLE parking_app LOGIN PASSWORD %L', :'app_pw')
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'parking_app') \gexec
SELECT format('ALTER ROLE parking_app LOGIN PASSWORD %L', :'app_pw') \gexec
\echo 'parking_app 계정 준비 완료'
