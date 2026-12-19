# AI 위반 결과를 DB 에 넣기

AI 노트북(04B)이 찾은 위반(무표지주차·주차방해)을 DB `violation` 테이블에 넣는 방법입니다.
넣으면 DB 트리거가 **알림도 자동으로** 만들어서, 관제 화면 위반 목록·알림에 바로 보입니다.

```
[Colab 04A] 영상 → frames.csv          (zones.json: 카메라 화면의 주차칸 좌표)
[Colab 04B] 판단 → events_raw.csv / events.csv
[Colab 06]  DB 연동 내보내기 → events_db.csv + media_ai.zip (증거 사진·영상)   ← 지금은 이것
        ↓  (구글 드라이브에서 PC 로 내려받기 → 서버로 복사)
[서버] deploy/03_load_ai_events.sh   → scripts/load_ai_events.py 가 SQL 만들기
        ↓                               (data/manual/camera_zone_map.csv 로 칸 → DB 장애인면 변환)
[DB]   violation (+ notification 자동)
```

## 1. 어떤 파일을 넣나요

| 파일 (드라이브 `bigbrain_work/pipeline/`) | 들어 있는 것 | 언제 |
|---|---|---|
| **`db_export/events_db.csv`** | 06 노트북 결과. `events.csv` 형식 + `ended_at`(출차), `confidence`(AI 신뢰도 %), `device_id`(`CAM-0066`), 증거 `image_path`·`video_path` | **지금 (추천)** |
| **`db_export/media_ai.zip`** | 위반마다 증거 사진 1장 + 영상(최대 20초) 1개. 경로 `ai/20261224/…` | events_db.csv 와 같이 |
| `events_raw.csv` | 모든 영상의 위반 (테스트 영상 포함). 영상 이름, 칸 번호, 영상 몇 초에 시작·끝났는지 | 06 전 (신뢰도·사진 없음) |
| `events.csv` | 주차칸 좌표를 지정한 영상(디오라마)만. 시각·이미지 경로까지 계산된 것 | 디오라마 영상을 찍으면 |

스크립트가 칸 이름을 보고 둘 중 어떤 파일인지 알아서 구분합니다.
현재 `events.csv` 는 비어 있어요 (테스트 영상은 04B 가 일부러 빼기 때문). **06 노트북의 `events_db.csv` 를 쓰세요** (테스트 영상까지 포함하고 신뢰도·증거 파일이 붙어 있음).

## 2. 카메라 칸 → DB 장애인면 매핑 (`data/manual/camera_zone_map.csv`)

| video | zone_slot_no | lot_id | slot_no | 뜻 |
|---|---|---|---|---|
| `*` | 1 | 66 | 1 | 모든 영상의 1번 칸 → **양림동 공영주차장** 장애인면 1번 (양림 크리스마스 축제에서 166m) |
| `*` | 2 | 86 | 1 | 디오라마에 칸이 2개면 → 사직동 공영주차장 1번 (466m) |
| `*` | 3 | 86 | 2 | 칸이 3개면 → 사직동 공영주차장 2번 |

- `video` 에 영상 이름(확장자 빼고)을 적으면 그 영상만 따로 정할 수 있어요. `*` 는 "나머지 전부".
- `start` 칸(비워 둠)에 `2026-12-24T18:10:00+09:00` 처럼 적으면 그 영상의 시작 시각이 됩니다.
  비워 두면: 영상 이름이 `20250817_182931` 꼴이면 **시연일(기본 12/24) + 18:29:31**, 아니면 시연일 18:00.
  → 테스트 영상 7개가 12/24 18:29 ~ 18:59 에 차례로 들어가서 양림 크리스마스 18시 시연 화면에 보여요.
- 시연 시나리오(양림 12/24 18시 반경 500m) 안에 들어가는 장애인면으로 골랐어요. 다른 주차장을 쓰려면 이 표만 고치면 됩니다.
  DB 에 없는 주차장·면 번호를 적으면 아무것도 안 넣고 "DB 에 없는 장애인면" 오류로 멈춰요.
- `events.csv`(영상 이름 칸 없음)는 매핑을 쓰지 않고, 04A 의 `zones.json` 에 적은 `lot_id`·`slot_no` 를 그대로 씁니다.
  디오라마용 `zones.json` 에도 위 표와 같은 값(예: `"lot_id": 66`, 1번 칸 `"slot_no": 1`)을 적어 주세요.
  (04A 기본값 163번 = 동구 자연생활주차장은 양림에서 1.1km 라 500m 시연 화면에 안 나와요.)

## 3. 서버(가비아)에서 넣기

### 3-A. 06 노트북 결과 (events_db.csv + media_ai.zip) — 지금은 이것

**① PC 에서 파일 준비** — 구글 드라이브 `bigbrain_work/pipeline/db_export/` 의 `events_db.csv`, `media_ai.zip` 을 `다운로드` 폴더로 내려받기

**② PC PowerShell 에서 서버로 복사** (한 줄씩)
```powershell
cd $HOME\Downloads
scp -i "$HOME\.ssh\SSH_KeyPair-261130232012.pem" events_db.csv media_ai.zip ubuntu@1.201.107.224:~/
ssh -i "$HOME\.ssh\SSH_KeyPair-261130232012.pem" ubuntu@1.201.107.224
```

**③ 서버** (`ubuntu@…$` 에서, 한 줄씩)
```bash
sudo -i
apt-get install -y unzip
mkdir -p /opt/parking-media
unzip -o /home/ubuntu/media_ai.zip -d /opt/parking-media
cd /opt/parking-db
git pull
bash deploy/03_load_ai_events.sh /home/ubuntu/events_db.csv --reset
```
- `apt-get install -y unzip` 은 처음 한 번만 (이미 있으면 그냥 넘어가요).
- `--reset` 은 예전에 `events_raw.csv` 로 넣은 AI 기록 11건을 지우고 새 파일로 다시 넣어요. 더미·단속원 기록은 그대로예요. (그 11건에 남긴 처리 기록·메모도 같이 지워져요.)
- 사진·영상은 `/opt/parking-media/ai/20261224/…` 에 풀리고, DB 의 `image_path`·`video_path` 는 `ai/20261224/…` (앞의 `/opt/parking-media/` 를 뺀 경로)예요.
- 확인: `ls /opt/parking-media/ai/20261224 | head` 로 파일이 보이면 OK.

결과 예시:
```
12건 → /opt/parking-db/data/ai/ai_events_load.sql
  20250817_182931  주차장 66 1번 면  2026-12-24T18:29:34 ~ 18:29:55  무표지주차  357더3975  신뢰도 87%  CAM-0066
  ...
```

### 3-B. 예전 방식 (events_raw.csv)

**① PC 에서 파일 준비** — 구글 드라이브 `bigbrain_work/pipeline/events_raw.csv` 를 내려받기 (예: `다운로드` 폴더)

**② PC PowerShell 에서 서버로 복사** (한 줄씩)
```powershell
cd $HOME\Downloads
scp -i "$HOME\.ssh\SSH_KeyPair-261130232012.pem" events_raw.csv ubuntu@1.201.107.224:~/
```

**③ 서버 접속 → 최신 코드 받기 → 넣기**
```powershell
ssh -i "$HOME\.ssh\SSH_KeyPair-261130232012.pem" ubuntu@1.201.107.224
```
```bash
sudo -i
cd /opt/parking-db
git pull
bash deploy/03_load_ai_events.sh /home/ubuntu/events_raw.csv
```

결과 예시 (테스트 영상 11건):
```
11건 → /opt/parking-db/data/ai/ai_events_load.sql
  20250817_182931  주차장 66 1번 면  2026-12-24T18:29:34 ~ 18:29:55  무표지주차  357더3975
  ...
 파일_건수 | 새로_넣음 | 이미_있음_건너뜀
        11 |        11 |                0
```
같은 파일로 다시 실행하면 `새로_넣음 0` 이 나옵니다 (중복으로 안 들어감).

**옵션**
- 매핑 표나 시연 날짜를 바꿨다면: `bash deploy/03_load_ai_events.sh /home/ubuntu/events_raw.csv --reset` (기존 AI 기록을 지우고 다시 넣음. 더미·단속원 기록은 그대로)
- 다른 날짜로: `--date 2026-10-10` (충장축제 시연일)

**확인**
```bash
docker exec parking-db psql -U parking -d parking -c "SELECT violation_id, lot_id, slot_no, detected_at, plate_number, violation_type FROM violation WHERE detected_by='ai' ORDER BY detected_at"
```

## 4. 로컬(Windows, Docker Desktop)에서 넣기

레포 폴더(`Documents\DB\DB`)에서:
```powershell
python scripts/load_ai_events.py $HOME\Downloads\events_raw.csv
docker compose exec -T db psql -U parking -d parking -f data/ai/ai_events_load.sql
```

## 5. 알아둘 것

- **DB 를 처음부터 다시 만들면** (`02_load_db.sh` / `load_all.sql`) 위반 테이블이 더미로 다시 채워져 AI 기록이 지워져요.
  서버의 `02_load_db.sh` 는 마지막으로 넣은 AI 기록(`data/ai/ai_events_load.sql`)을 **자동으로 다시 넣어요.** 로컬에서는 4번의 두 번째 줄만 다시 실행하세요.
- 같은 기록인지는 (AI, 주차장, 면, 감지 시각, 위반 종류)로 판단해요. 이미 있으면 종료 시각·이미지 경로만 새 값으로 고칩니다.
- 처리 상태는 `미처리` 로 들어가요. 관제 화면에서 계도/과태료부과/오탐으로 바꾸면 됩니다.
- **증거 사진·영상 위치 (12/19 결정: 서버 폴더)**: 파일은 서버 `/opt/parking-media/` 아래, DB 에는 그 아래 경로(`ai/20261224/xxx.jpg`)만 들어가요. 화면에 띄우는 건 백엔드가 **로그인한 사람에게만** 파일을 돌려주는 엔드포인트로 해요 (차량번호가 찍힌 사진이라 공개 URL 금지). `events_raw.csv` 로 넣은 예전 기록은 사진 경로가 없어요.
- `confidence`(AI 신뢰도 %)·`device_id` 는 `events_db.csv` 에 있으면 그대로 들어가요. `device_id` 가 비어 있으면 DB 가 그 주차장 카메라(`CAM-0066`)를 자동으로 붙여요.
- 차량번호가 들어 있어서 `data/ai/` 폴더는 Git 에 올리지 않아요.
- 주차방해(적재물) 알림 문구는 "적재물(물건) 방치 · AI 감지" 로 나와요.

## 6. 04B 노트북에 제안하는 작은 수정 (선택)

지금 스크립트는 수정 없이도 동작합니다. 디오라마 단계에서 아래를 넣으면 더 편해요 (6번 셀, `cols = [...]` 줄):

```python
out["ended_at"] = [(pd.Timestamp(starts[v]) + pd.Timedelta(seconds=round(float(t)))).isoformat() for v, t in zip(out.video, out.t_end)]
cols = ["video", "lot_id", "slot_no", "detected_at", "ended_at", "plate_number", "violation_type", "detected_by", "image_path"]
```
- `ended_at` → 위반 종료(출차) 시각이 DB 에 들어가 "진행 중/몇 분" 표시가 정확해짐
- `video` → 매핑 표(`camera_zone_map.csv`)를 events.csv 에도 쓸 수 있어 `zones.json` 의 lot_id 를 신경 안 써도 됨
