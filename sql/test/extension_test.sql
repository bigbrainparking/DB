-- =====================================================================
-- 확장 구조 시험 (13_region.sql, 14_staff.sql) — 마지막에 ROLLBACK 하므로 데이터가 남지 않음
--   psql -U parking -d parking -f sql/test/extension_test.sql
--   끝에 '모든 시험 통과' 가 나오면 정상. 틀리면 그 자리에서 ERROR 로 멈춤
-- =====================================================================
\set ON_ERROR_STOP on
BEGIN;

-- ── 1. 순천시로 넓히기: 데이터만 추가 ─────────────────────────────────
UPDATE region SET is_service = true WHERE region_code = '12150';
INSERT INTO festival (festival_id, name, start_date, end_date, lat, lon, coord_ok, region_code)
VALUES (900001, '[시험] 순천 축제', '2026-12-20', '2026-12-28', 34.9506, 127.4872, true, '12150');
INSERT INTO parking_lot (lot_id, source, name, total_spaces, disabled_spaces, lat, lon, coord_ok, region_code)
VALUES (900001, '시험', '[시험] 순천 주차장', 50, 2, 34.9510, 127.4880, true, '46150');   -- 일부러 옛 코드로
SELECT derive_refresh();
INSERT INTO violation (lot_id, slot_no, detected_at, violation_type) VALUES (900001, 1, '2026-12-24 18:00+09', '무표지주차');

DO $$
DECLARE n int; m int;
BEGIN
    ASSERT (SELECT district || region_code FROM parking_lot WHERE lot_id = 900001) = '순천시12150', '옛 코드 → 새 코드';
    ASSERT (SELECT district FROM api_festival_list('2026-12-24') WHERE festival_id = 900001) = '순천시', '축제 목록에 순천';
    ASSERT (SELECT count(*) FROM api_festival_zones(900001, '2026-12-24 18:10+09', 500)) = 1, '순천 관리 구역';
    ASSERT (SELECT total FROM api_violation_by_district('2026-12-24', '2026-12-24') WHERE district = '순천시') = 1, '순천 지역별 합계';
    ASSERT (SELECT count(*) FROM api_violation_by_district()) = 6, '지역 5 → 6줄';

    -- 이름이 같은 구가 생기면 시도 이름을 붙이고, 이름만으로는 못 넣게
    INSERT INTO region (region_code, level, name) VALUES ('99', '시도', '시험광역시');
    INSERT INTO region (region_code, parent_code, level, name, is_service) VALUES ('99110', '99', '시군구', '동구', true);
    ASSERT EXISTS (SELECT 1 FROM api_violation_by_district() WHERE district = '시험광역시 동구'), '같은 이름 구분';
    BEGIN
        INSERT INTO parking_lot (lot_id, source, name, district) VALUES (900002, '시험', 'x', '동구');
        RAISE EXCEPTION '막혀야 하는데 들어감' USING ERRCODE = 'P0004';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    -- 행정구역 개편
    SELECT count(*) INTO n FROM (SELECT 1 FROM festival WHERE region_code = '12270' UNION ALL
                                 SELECT 1 FROM parking_lot WHERE region_code = '12270' UNION ALL
                                 SELECT 1 FROM organization WHERE region_code = '12270') x;
    INSERT INTO region (region_code, parent_code, level, name) VALUES ('99120', '99', '시군구', '새남구');
    SELECT region_replace('12270', '99120', '2026-12-30') INTO m;
    ASSERT n = m AND n > 0, '개편 때 옮긴 수';
    ASSERT (SELECT district FROM parking_lot WHERE lot_id = 66) = '새남구', '개편 뒤 이름';
    ASSERT region_current('29155') = '99120', '두 번 바뀐 코드도 따라감';
END $$;

-- ── 2. 사람·부서 ─────────────────────────────────────────────────────
DO $$
DECLARE o1 int; o2 int; d1 int; d2 int; d3 int; u int; e int; v bigint; r record; t date := today_kst();
BEGIN
    o1 := api_org_create('[시험] 동구청', '서구');
    o2 := api_org_create('[시험] 서구청', '서구');
    ASSERT (SELECT region_code FROM organization WHERE org_id = o1) = '12240', '기관 지역 코드';
    d1 := api_department_create(o1, '마을자치과', t - 800);
    d2 := api_department_create(o1, '복지과', t - 800);
    d3 := api_department_create(o2, '교통과', t - 800);

    -- 계정 화면 그대로 만들어도 사람과 소속 이력이 생김
    u := api_user_create('exttest_kim', 'exttest-pass', '시험사람', 'officer', o1);
    SELECT employee_id INTO e FROM app_user WHERE user_id = u;
    ASSERT (SELECT count(*) FROM api_employee_history(e)) = 1, '첫 소속';
    UPDATE employee_assignment SET start_date = t - 700 WHERE employee_id = e;

    -- 사번: 한 번 넣으면 못 바꿈
    ASSERT api_employee_set_no(e, 'TEST-0001'), '사번 넣기';
    BEGIN
        PERFORM api_employee_set_no(e, 'TEST-0002');
        RAISE EXCEPTION '사번이 바뀜' USING ERRCODE = 'P0004';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;

    -- 이동 → 부서 이름 변경 → 부서 통합 → 다른 기관으로
    PERFORM api_employee_move(e, d1, t - 600);
    PERFORM api_department_rename(d1, '행정복지과', t - 500);
    ASSERT dept_name_at(d1, t - 550) = '마을자치과' AND dept_name_at(d1, t) = '행정복지과', '이름 이력';
    ASSERT api_department_merge(d1, d2, t - 400) = 1, '통합 때 옮긴 사람 수';
    PERFORM api_employee_move(e, d3, t);
    ASSERT (SELECT org_id FROM app_user WHERE user_id = u) = o2, '계정의 지금 기관도 바뀜';
    ASSERT (SELECT count(*) FROM api_employee_history(e)) = 4, '이력 4줄';
    ASSERT (SELECT count(*) FROM api_department_list(o1, t)) = 1, '폐지된 부서는 오늘 목록에 없음';
    ASSERT (SELECT count(*) FROM api_department_list(o1, t - 550)) = 2, '그때 목록에는 있음';

    -- 로그인은 이동과 상관없이 그대로
    ASSERT (SELECT result || org_name FROM api_login('exttest_kim', 'exttest-pass')) = 'ok[시험] 서구청', '로그인';

    -- 옛날에 처리한 위반은 그때 소속으로 보임
    SELECT max(violation_id) INTO v FROM violation;
    INSERT INTO violation_log (violation_id, at, action, user_id) VALUES (v, (t - 550)::timestamp AT TIME ZONE 'Asia/Seoul', '메모', u);
    SELECT * INTO r FROM api_violation_log_staff(v) x WHERE x.employee_no = 'TEST-0001';
    ASSERT r.dept_name = '마을자치과' AND r.org_name = '[시험] 동구청', '처리 당시 소속';

    -- 계정 화면에서 기관만 비워도 이력이 닫힘
    PERFORM api_user_update(u, p_org_id => 0);
    ASSERT NOT EXISTS (SELECT 1 FROM employee_assignment WHERE employee_id = e AND end_date IS NULL), '소속 닫기';
    -- 기관을 지워도 이력은 이름으로 남음
    DELETE FROM organization WHERE org_id = o1;
    ASSERT (SELECT count(*) FROM employee_assignment WHERE employee_id = e AND org_name = '[시험] 동구청') = 3, '지운 기관 이력';
END $$;

ROLLBACK;
\echo '모든 시험 통과 (넣은 시험 데이터는 모두 되돌림)'
