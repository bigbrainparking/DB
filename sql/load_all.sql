-- 전체 순서대로 실행 (레포 최상위 폴더에서):  psql -U parking -d parking -f sql/load_all.sql
\set ON_ERROR_STOP on
\echo '1/5 스키마 생성'
\ir 01_schema.sql
\echo '2/5 공공데이터 적재'
\i sql/02_load_public.sql
\echo '3/5 좌표·장애인면·축제 주변 주차장 계산'
\ir 03_derive.sql
\echo '4/5 더미 점유·위반 데이터 적재 (1~2분 걸릴 수 있음)'
\i sql/04_load_dummy.sql
\echo '5/5 뷰·함수 생성'
\ir 05_views.sql
\echo '완료!'
