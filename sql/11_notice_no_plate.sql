-- =====================================================================
-- ⑮ 알림에서 차량번호 빼기 (2026-12-19, 프론트·백엔드 요청)
--
--   상단 알림은 여럿이 같이 보는 화면이라 차량번호를 넣지 않음. 번호는 ⑪-2 위반 상세에서만.
--     전: body = "차량번호 12가3456 · AI 감지"
--     후: body = "AI 감지"  (적재물이면 "적재물(물건) 방치 · AI 감지", 종류는 title 에 이미 있음)
--   1) 새 위반 알림을 만드는 트리거 함수(notify_new_violation) 고치기  ← 07_auth_notice.sql 도 같이 고침
--   2) 이미 쌓인 알림 body 에서 "차량번호 … · " 부분 지우기
--
-- 여러 번 실행해도 됩니다. 알림의 읽음 여부·시각은 그대로 둡니다.
-- =====================================================================
\set ON_ERROR_STOP on

-- 위반이 새로 등록되면 알림 자동 생성 (더미 위반 9천 건은 알림을 만들지 않음)
-- 알림은 관제 화면에서 여럿이 같이 보므로 차량번호는 넣지 않음 (번호는 ⑪-2 위반 상세에서만, 2026-12-19)
CREATE OR REPLACE FUNCTION notify_new_violation() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.detected_by <> 'dummy' THEN
        INSERT INTO notification (type, title, body, violation_id, lot_id, created_at)
        SELECT 'violation',
               format('[%s] %s %s번 면', NEW.violation_type, p.name, NEW.slot_no),
               CASE WHEN NEW.violation_type = '주차방해' AND NEW.plate_number IS NULL THEN '적재물(물건) 방치 · ' ELSE '' END
                 || CASE NEW.detected_by WHEN 'ai' THEN 'AI' ELSE '단속원' END || ' 감지',
               NEW.violation_id, NEW.lot_id, NEW.detected_at
        FROM parking_lot p WHERE p.lot_id = NEW.lot_id;
    END IF;
    RETURN NEW;
END $$;

-- 이미 쌓인 알림 정리
UPDATE notification
SET body = regexp_replace(body, '^차량번호 [^·]*· ', '')
WHERE type = 'violation' AND body LIKE '차량번호 %';

\echo '11_notice_no_plate.sql 완료'
