# 활동 기록: 누가 언제 무엇을 했는지

2026-12-30 추가 (`sql/15_audit.sql`). 6주차 멘토링(21~23분)의 "계정이 유출되면 어디까지 털렸는지 확인할 수 있어야 한다"를 반영했습니다.

| 무엇 | 어디에 | 지금 쌓이나 |
|---|---|---|
| 로그인 성공·실패 | `login_log` | ✅ 자동 |
| 위반 처리·메모 | `violation_log` | ✅ 자동 |
| 계정 생성·수정·삭제, 권한 변경, 비밀번호 변경·초기화 | `audit_log` | ✅ 자동. 단 **누가** 바꿨는지는 백엔드가 알려줘야 남음 (아래 2) |
| 위반 상세(차량번호)·증거 사진/영상 조회 | `audit_log` | ❌ 백엔드 연결 필요 (아래 1) |

- 기록은 추가만 됩니다. 수정·삭제하면 오류가 납니다.
- 비밀번호·이메일·전화번호는 값을 적지 않고 "바뀜"만 남깁니다.
- 계정을 지워도 기록은 남습니다.

## 한 계정이 한 일 모아 보기

```sql
SELECT * FROM api_activity_list(3);                                                   -- 3번 사용자, 최근 30일
SELECT * FROM api_activity_list(3, '2026-12-24 00:00+09', '2026-12-25 00:00+09');     -- 기간 정하기
```
로그인, 위반 처리, 조회, 계정 변경이 시간순(최신 먼저)으로 한 번에 나옵니다. 관리자만 볼 수 있게 해 주세요.

## 백엔드에 연결하기

기존 함수는 바뀌지 않아서, 연결하지 않아도 지금 기능은 그대로 동작합니다.

### 1. 조회 기록
차량번호나 증거 파일을 돌려주기 직전에 부릅니다.

```python
fetch_one("SELECT api_audit_write(%s, %s, %s, %s, %s) AS ok",
          (user.user_id, "위반 상세 조회", "violation", str(violation_id), client_ip))
fetch_one("SELECT api_audit_write(%s, %s, %s, %s, %s) AS ok",
          (user.user_id, "증거 파일 열람", "media", path, client_ip))
# 10초마다 다시 부르는 목록은 10분에 한 번만 남기기 (마지막 값 10)
fetch_one("SELECT api_audit_write(%s, %s, NULL, NULL, %s, 10) AS ok",
          (user.user_id, "위반 목록 조회", client_ip))
```
쓸 수 있는 활동 이름: `위반 목록 조회`, `위반 상세 조회`, `증거 파일 열람`, `계정 목록 조회`, `보고서 내려받기`. 다른 이름이면 DB 오류가 납니다.
nginx 뒤에 있으면 `client_ip` 가 127.0.0.1 로 나올 수 있으니 로그인 기록과 같은 방식으로 실제 주소를 넘기세요.

### 2. 계정을 바꾼 사람
계정 함수(`api_user_create`, `api_user_update`, `api_user_reset_password`)를 부르기 전에 **같은 연결, 같은 트랜잭션**에서 한 줄 실행합니다.

```python
cursor.execute("SELECT set_config('app.user_id', %s, true), set_config('app.ip', %s, true)", (str(admin.user_id), client_ip))
cursor.execute("SELECT api_user_update(%s, p_role => %s)", (user_id, role))
```
지금 백엔드의 `fetch_one` 은 부를 때마다 새로 연결하므로, `fetch_one` 을 두 번 부르면 남지 않습니다.

## 참고: 보관 기간
[개인정보의 안전성 확보조치 기준 제8조](https://itwiki.kr/w/개인정보의%20안전성%20확보조치%20기준%20제8조)는 접속기록을 1년 이상(5만 명 이상이거나 고유식별정보·민감정보를 다루면 2년 이상) 보관하고, 위·변조되지 않게 하라고 정합니다. 지금은 자동으로 지우는 기능이 없어 계속 쌓입니다. DB 관리자(`parking`)는 트리거를 끌 수 있으므로, 실제 운영에서는 기록을 다른 서버에도 복사해 두는 것이 안전합니다.

## 서버에 반영하기

```bash
P="docker exec -i parking-db psql -U parking -d parking"
$P < sql/15_audit.sql
$P < sql/test/audit_test.sql      # '활동 기록 시험 통과' 가 나오면 끝
```
