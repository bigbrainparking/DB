-- 더미 점유·위반 데이터 적재 (먼저 python scripts/generate_dummy.py 실행)
TRUNCATE occupancy_log;
TRUNCATE violation RESTART IDENTITY;
\copy occupancy_log (lot_id,observed_at,general_occupancy,disabled_total,disabled_occupied,disabled_demand) FROM 'data/dummy/occupancy_log.csv' WITH (FORMAT csv, HEADER true)
\copy violation (lot_id,slot_no,detected_at,plate_number,violation_type,detected_by,status) FROM 'data/dummy/violation.csv' WITH (FORMAT csv, HEADER true)
ANALYZE occupancy_log;
ANALYZE violation;
