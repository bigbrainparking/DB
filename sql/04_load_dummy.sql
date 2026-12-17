-- 더미 점유·위반 데이터 적재 (먼저 python scripts/generate_dummy.py 실행)
TRUNCATE occupancy_log;
TRUNCATE violation RESTART IDENTITY;
\copy occupancy_log (lot_id,observed_at,general_occupancy,disabled_total,disabled_occupied,disabled_demand) FROM 'data/dummy/occupancy_log.csv' WITH (FORMAT csv, HEADER true)
\copy violation (lot_id,slot_no,detected_at,plate_number,violation_type,detected_by,status) FROM 'data/dummy/violation.csv' WITH (FORMAT csv, HEADER true)
-- 더미 위반의 종료(출차) 시각: 발생 후 5~90분 (번호로 정해서 누가 돌려도 같은 값)
UPDATE violation SET ended_at = detected_at + make_interval(mins => 5 + (violation_id * 37 % 86)::int)
WHERE detected_by = 'dummy';
ANALYZE occupancy_log;
ANALYZE violation;
