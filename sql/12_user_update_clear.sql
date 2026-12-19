-- =====================================================================
-- ⑭ 계정 수정(api_user_update)에서 이메일·전화번호·기관 비우기 (2026-12-19, 프론트·백엔드 요청)
--
--   NULL  → 지금처럼 안 바꿈
--   p_email, p_phone = '' (빈 문자열·공백만) → NULL 로 지움
--   p_org_id = 0 → NULL 로 지움 (기관 없음)
--   함수 이름·인자·반환값은 그대로 ← 07_auth_notice.sql 도 같이 고침
--
-- 여러 번 실행해도 됩니다. 데이터는 바꾸지 않고 함수만 바꿉니다.
-- =====================================================================
\set ON_ERROR_STOP on

-- 계정 정보 바꾸기 (관리자 화면). NULL 로 넘긴 항목은 그대로 둠
-- 지우기: p_email·p_phone 을 '' (빈 문자열), p_org_id 를 0 으로 넘기면 NULL 로 비움 (2026-12-19)
CREATE OR REPLACE FUNCTION api_user_update(p_user_id int, p_name text DEFAULT NULL, p_role text DEFAULT NULL,
                                p_org_id int DEFAULT NULL, p_is_active boolean DEFAULT NULL,
                                p_email text DEFAULT NULL, p_phone text DEFAULT NULL)
RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    UPDATE app_user a
       SET name = COALESCE(p_name, a.name), role = COALESCE(p_role, a.role),
           is_active = COALESCE(p_is_active, a.is_active),
           org_id = CASE WHEN p_org_id = 0 THEN NULL ELSE COALESCE(p_org_id, a.org_id) END,
           email  = CASE WHEN btrim(p_email) = '' THEN NULL ELSE COALESCE(p_email, a.email) END,
           phone  = CASE WHEN btrim(p_phone) = '' THEN NULL ELSE COALESCE(p_phone, a.phone) END
     WHERE a.user_id = p_user_id;
    RETURN FOUND;
END $$;

\echo '12_user_update_clear.sql 완료'
