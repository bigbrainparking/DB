-- =====================================================================
-- 축제 전·중·후 교통/주차 분석 DB 스키마 (PostgreSQL 16 + PostGIS)
-- 로컬 Docker 와 가비아 서버에서 똑같이 실행할 수 있게 작성
-- 여러 번 실행해도 되도록 기존 테이블을 지우고 다시 만든다 (개발용)
-- =====================================================================
CREATE EXTENSION IF NOT EXISTS postgis;

DROP VIEW  IF EXISTS v_parking_latest, v_festival_phase_summary,
                     v_festival_lot_hourly, v_festival_phase CASCADE;
DROP FUNCTION IF EXISTS festival_shortage(int, int);
DROP TABLE IF EXISTS violation_log, violation, occupancy_log, festival_parking,
                     disabled_space, parking_lot, festival CASCADE;

-- ---------------------------------------------------------------------
-- 1) 축제 (공공데이터: 구별 문화축제 CSV + 전국문화축제표준데이터)
-- ---------------------------------------------------------------------
CREATE TABLE festival (
    festival_id   integer PRIMARY KEY,
    name          text    NOT NULL,
    venue         text,                       -- 개최장소
    start_date    date    NOT NULL,
    end_date      date    NOT NULL,
    description   text,
    organizer     text,                       -- 주관기관
    host          text,                       -- 주최기관
    phone         text,
    homepage      text,
    address_road  text,
    address_jibun text,
    lat           double precision,
    lon           double precision,
    data_date     date,                       -- 데이터기준일자
    district      text CHECK (district IN ('동구','서구','남구','북구','광산구')),
    coord_ok      boolean NOT NULL DEFAULT false,
    geom          geography(Point, 4326),     -- 위경도 → 거리 계산용 (자동 생성)
    CHECK (end_date >= start_date)
);

-- ---------------------------------------------------------------------
-- 2) 주차장 (공공데이터: 구별 주차장정보, 북구 공유주차장, 서구 공유시설)
-- ---------------------------------------------------------------------
CREATE TABLE parking_lot (
    lot_id             integer PRIMARY KEY,
    source             text NOT NULL,         -- 어느 원본 파일에서 왔는지
    source_id          text,                  -- 원본의 관리번호/일련번호
    name               text NOT NULL,
    district           text CHECK (district IN ('동구','서구','남구','북구','광산구')),
    category           text,                  -- 공영 / 민영 / 부설 / 공유 / 기타
    lot_type           text,                  -- 노외 / 노상
    address_road       text,
    address_jibun      text,
    total_spaces       integer CHECK (total_spaces >= 0),      -- 총 주차면
    disabled_spaces    integer CHECK (disabled_spaces >= 0),   -- 장애인 전용 주차면
    disabled_estimated boolean NOT NULL DEFAULT false,         -- true = 총면수 3% 로 추정한 값
    ev_spaces          integer,
    fee_type           text,                  -- 무료 / 유료 / 혼합
    base_minutes       integer,
    base_fee           integer,
    extra_minutes      integer,
    extra_fee          text,                  -- 원본에 '200+400' 같은 값이 있어 텍스트
    weekday_open       text,
    weekday_close      text,
    phone              text,
    manager            text,                  -- 관리기관
    lat                double precision,
    lon                double precision,
    coord_ok           boolean NOT NULL DEFAULT false,
    data_date          date,
    geom               geography(Point, 4326)
);

-- ---------------------------------------------------------------------
-- 3) 장애인 전용 주차면 (주차장 1곳 = 장애인면 N개)
--    AI(번호판 인식)가 "몇 번 면에 위반 차량"인지 기록할 수 있도록 면 단위로 분리
-- ---------------------------------------------------------------------
CREATE TABLE disabled_space (
    lot_id   integer NOT NULL REFERENCES parking_lot(lot_id) ON DELETE CASCADE,
    slot_no  integer NOT NULL,                -- 주차장 안에서의 면 번호 (1, 2, 3 ...)
    PRIMARY KEY (lot_id, slot_no)
);

-- ---------------------------------------------------------------------
-- 4) 축제 ↔ 주변 주차장 (반경 2km 이내, 거리 포함) — 02_derive.sql 에서 계산
-- ---------------------------------------------------------------------
CREATE TABLE festival_parking (
    festival_id integer NOT NULL REFERENCES festival(festival_id) ON DELETE CASCADE,
    lot_id      integer NOT NULL REFERENCES parking_lot(lot_id)   ON DELETE CASCADE,
    distance_m  integer NOT NULL,
    PRIMARY KEY (festival_id, lot_id)
);

-- ---------------------------------------------------------------------
-- 5) 점유 기록 — 주차장 1곳 × 1분 = 1행 (더미는 1시간 = 1행, 시연일 축제 주변만 1분)
-- ---------------------------------------------------------------------
CREATE TABLE occupancy_log (
    lot_id              integer     NOT NULL REFERENCES parking_lot(lot_id) ON DELETE CASCADE,
    observed_at         timestamptz NOT NULL,          -- 관측 시각 (분 단위)
    general_occupancy   numeric(4,3) NOT NULL CHECK (general_occupancy BETWEEN 0 AND 1), -- 일반면 점유율
    disabled_total      integer NOT NULL,              -- 장애인면 수
    disabled_occupied   integer NOT NULL,              -- 장애인면 중 정상(표지 부착) 차량이 쓰는 면 수
    disabled_demand     integer NOT NULL,              -- 장애인면을 원한 차량 수 (면이 모자라면 occupied 보다 큼)
    is_dummy            boolean NOT NULL DEFAULT true,
    PRIMARY KEY (lot_id, observed_at),
    CHECK (disabled_occupied <= disabled_total),
    CHECK (disabled_demand  >= disabled_occupied)
);

-- ---------------------------------------------------------------------
-- 6) 위반 기록 (더미 → 나중에 AI 번호판 인식 결과가 같은 테이블에 들어옴)
-- ---------------------------------------------------------------------
CREATE TABLE violation (
    violation_id   bigserial PRIMARY KEY,
    lot_id         integer     NOT NULL,
    slot_no        integer     NOT NULL,
    detected_at    timestamptz NOT NULL,
    plate_number   text,                       -- 차량번호 (더미는 가짜 번호)
    violation_type text NOT NULL CHECK (violation_type IN ('무표지주차','표지부당사용','주차방해')),
    detected_by    text NOT NULL DEFAULT 'dummy' CHECK (detected_by IN ('dummy','ai','officer')),
    status         text NOT NULL DEFAULT '미처리' CHECK (status IN ('미처리','계도','과태료부과','오탐')),
    image_path     text,                       -- AI 캡처 이미지 경로 (있으면)
    video_path     text,                       -- 증거 영상 경로 (있으면)
    ended_at       timestamptz,                -- 위반 종료(출차) 시각. NULL 이면 아직 진행 중
    CHECK (ended_at IS NULL OR ended_at >= detected_at),
    FOREIGN KEY (lot_id, slot_no) REFERENCES disabled_space(lot_id, slot_no) ON DELETE CASCADE
);

-- ---------------------------------------------------------------------
-- 인덱스 (지도 반경 검색, 기간 조회를 빠르게)
-- ---------------------------------------------------------------------
CREATE INDEX idx_festival_geom   ON festival    USING gist (geom);
CREATE INDEX idx_festival_dates  ON festival    (start_date, end_date);
CREATE INDEX idx_parking_geom    ON parking_lot USING gist (geom);
CREATE INDEX idx_parking_dist    ON parking_lot (district);
CREATE INDEX idx_occ_time        ON occupancy_log (observed_at);
CREATE INDEX idx_violation_time  ON violation (detected_at);
CREATE INDEX idx_violation_lot   ON violation (lot_id, detected_at);
