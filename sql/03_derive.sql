-- 적재한 공공데이터로부터 계산해서 채우는 값들

-- 위경도 → PostGIS 좌표
UPDATE festival    SET geom = ST_SetSRID(ST_MakePoint(lon, lat), 4326)::geography WHERE coord_ok;
UPDATE parking_lot SET geom = ST_SetSRID(ST_MakePoint(lon, lat), 4326)::geography WHERE coord_ok;

-- 장애인 전용 주차면을 면 단위로 펼치기 (면수 3면 → slot 1,2,3)
INSERT INTO disabled_space (lot_id, slot_no)
SELECT lot_id, generate_series(1, disabled_spaces)
FROM parking_lot
WHERE disabled_spaces > 0;

-- 축제장 반경 2km 안의 주차장과 거리
INSERT INTO festival_parking (festival_id, lot_id, distance_m)
SELECT f.festival_id, p.lot_id, round(ST_Distance(f.geom, p.geom))::int
FROM festival f
JOIN parking_lot p ON ST_DWithin(f.geom, p.geom, 2000);

ANALYZE;
