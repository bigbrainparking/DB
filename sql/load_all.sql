-- 전체 순서대로 실행 (레포 최상위 폴더에서):  psql -U parking -d parking -f sql/load_all.sql
\set ON_ERROR_STOP on
\echo '1/9 스키마 생성'
\ir 01_schema.sql
\echo '2/9 공공데이터 적재'
\i sql/02_load_public.sql
\echo '3/9 좌표·장애인면·축제 주변 주차장 계산'
\ir 03_derive.sql
\echo '4/9 더미 점유·위반 데이터 적재 (1~2분 걸릴 수 있음)'
\i sql/04_load_dummy.sql
\echo '5/9 뷰·함수 생성'
\ir 05_views.sql
\echo '6/9 백엔드 API 함수 생성'
\ir 06_api.sql
\echo '7/9 로그인·알림·일별 KPI (계정은 다시 실행해도 유지)'
\ir 07_auth_notice.sql
\echo '8/9 백엔드·프론트 연결용 추가 (위반 처리 기록·상세·주차장별 시간표·데이터 범위)'
\ir 08_integration.sql
\echo '9/9 프론트 연결용 추가 (상태값·처리 기록·장비 더미·관리 구역·체크리스트)'
\ir 09_frontend.sql
\echo '+ 위반 상세에 신뢰도·장비 칸 추가'
\ir 10_violation_detail.sql
\echo '+ 알림에서 차량번호 빼기'
\ir 11_notice_no_plate.sql
\echo '+ 계정 수정에서 이메일·전화·기관 비우기'
\ir 12_user_update_clear.sql
\echo '+ 지역 확장 (행정구역 코드)'
\ir 13_region.sql
\echo '+ 사람·부서 분리 (사번, 소속 이력)'
\ir 14_staff.sql
\echo '+ 활동 기록 (누가 무엇을 봤는지·계정 변경)'
\ir 15_audit.sql
\echo '완료!'
