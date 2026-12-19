-- =====================================================================
-- 프론트 저장 기능 테스트 준비 (2026-12-19, 프론트 요청)
--   서버에서 한 번 실행:  $D exec -T db psql -U parking -d parking -f sql/test/frontend_test_setup.sql
--   테스트 끝나면:        $D exec -T db psql -U parking -d parking -f sql/test/frontend_test_cleanup.sql
--
-- 하는 일
--   1) 지금 상태를 test_bak 스키마에 저장 (위반 상태·메모, 처리 기록 번호, 체크리스트, 알림 읽음, 사용자·기관 번호)
--   2) 테스트용 위반 1건 추가 — 양림 크리스마스 12/24 17:50, 반경 500m 안 (CAM-0066 실제 카메라 주차장은 피함)
--      → 트리거가 처리 기록 첫 줄 + 알림 1건을 자동으로 만듦
--   3) 테스트용 알림 1건 추가 (system, 제목 [테스트])
--   마지막에 테스트에 쓸 번호(violation_id, notification_id, festival_id)를 보여 줌
--
-- 이미 준비돼 있으면(test_bak 가 있으면) 아무것도 안 하고 번호만 다시 보여 줌
-- =====================================================================
\set ON_ERROR_STOP on

DO $$
DECLARE
    v_fid  int;
    v_lot  int;
    v_slot int;
    v_vid  bigint;
    v_nid  bigint;
BEGIN
    IF EXISTS (SELECT 1 FROM information_schema.schemata WHERE schema_name = 'test_bak') THEN
        RAISE NOTICE '이미 준비돼 있음 (test_bak 있음). 아래 번호를 그대로 쓰면 됨';
        RETURN;
    END IF;

    CREATE SCHEMA test_bak;

    -- 1) 지금 상태 저장
    CREATE TABLE test_bak.violation AS
        SELECT violation_id, status, handled_at, handled_by, handle_memo FROM violation;
    CREATE TABLE test_bak.notification AS
        SELECT notification_id, read_at, read_by FROM notification;
    CREATE TABLE test_bak.festival_checklist AS SELECT * FROM festival_checklist;
    CREATE TABLE test_bak.marker (key text PRIMARY KEY, val bigint);
    INSERT INTO test_bak.marker VALUES
        ('max_violation_log', (SELECT coalesce(max(log_id), 0) FROM violation_log)),
        ('max_user_id',       (SELECT coalesce(max(user_id), 0) FROM app_user)),
        ('max_org_id',        (SELECT coalesce(max(org_id), 0) FROM organization)),
        ('max_login_log',     (SELECT coalesce(max(log_id), 0) FROM login_log));

    -- 2) 테스트용 위반: 양림 크리스마스 반경 500m 안, 실제 카메라 주차장(66)·디오라마 2번(86) 말고 가장 가까운 곳
    SELECT festival_id INTO v_fid FROM festival
    WHERE name LIKE '%양림%크리스마스%' ORDER BY festival_id LIMIT 1;
    IF v_fid IS NULL THEN
        RAISE EXCEPTION '양림 크리스마스 축제를 못 찾음';
    END IF;

    SELECT p.lot_id, min(d.slot_no) INTO v_lot, v_slot
    FROM festival f
    JOIN parking_lot p ON ST_DWithin(p.geom, f.geom, 500)
    JOIN disabled_space d ON d.lot_id = p.lot_id
    WHERE f.festival_id = v_fid AND p.lot_id NOT IN (66, 86)
    GROUP BY p.lot_id, p.geom, f.geom
    ORDER BY ST_Distance(p.geom, f.geom)
    LIMIT 1;
    IF v_lot IS NULL THEN
        RAISE EXCEPTION '양림 500m 안에 쓸 주차장이 없음';
    END IF;

    INSERT INTO violation (lot_id, slot_no, detected_at, plate_number, violation_type, detected_by, status)
    VALUES (v_lot, v_slot, '2026-12-24 17:50:00+09', '00테0000', '무표지주차', 'officer', '미처리')
    RETURNING violation_id INTO v_vid;

    -- 3) 테스트용 알림 (지금 시각, 맨 위에 보이게)
    INSERT INTO notification (type, title, body, festival_id)
    VALUES ('system', '[테스트] 프론트 저장 테스트용 알림', '테스트가 끝나면 지워집니다', v_fid)
    RETURNING notification_id INTO v_nid;

    INSERT INTO test_bak.marker VALUES
        ('test_violation_id', v_vid), ('test_notification_id', v_nid), ('festival_id', v_fid);
END $$;

-- 테스트에 쓸 번호
SELECT m.key AS 항목, m.val AS 번호,
       CASE m.key
         WHEN 'test_violation_id'    THEN '상태 변경·메모 테스트용 위반 (차량번호 00테0000)'
         WHEN 'test_notification_id' THEN '읽음 테스트용 알림 ([테스트] 제목)'
         WHEN 'festival_id'          THEN '체크리스트 테스트할 축제 (양림 크리스마스)'
       END AS 설명
FROM test_bak.marker m
WHERE m.key IN ('test_violation_id', 'test_notification_id', 'festival_id')
ORDER BY m.key;

-- 테스트 위반 때문에 자동으로 생긴 알림 번호
SELECT n.notification_id AS 자동알림번호, n.title
FROM notification n
WHERE n.violation_id = (SELECT val FROM test_bak.marker WHERE key = 'test_violation_id');
