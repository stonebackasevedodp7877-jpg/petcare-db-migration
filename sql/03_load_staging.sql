-- =============================================================================
-- 03_load_staging.sql  -  load the extracted CSV files into the stg_* tables, unchanged.
-- Run from the project folder with --local-infile=1 (paths are relative to it).
-- =============================================================================
USE petcare;
TRUNCATE stg_clients; TRUNCATE stg_pets; TRUNCATE stg_bookings; TRUNCATE stg_sitters; TRUNCATE stg_price_list;

LOAD DATA LOCAL INFILE 'data/staging/clients.csv' INTO TABLE stg_clients
    CHARACTER SET utf8mb4 FIELDS TERMINATED BY ',' ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES;
LOAD DATA LOCAL INFILE 'data/staging/pets.csv' INTO TABLE stg_pets
    CHARACTER SET utf8mb4 FIELDS TERMINATED BY ',' ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES;
LOAD DATA LOCAL INFILE 'data/staging/bookings.csv' INTO TABLE stg_bookings
    CHARACTER SET utf8mb4 FIELDS TERMINATED BY ',' ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES;
LOAD DATA LOCAL INFILE 'data/staging/sitters.csv' INTO TABLE stg_sitters
    CHARACTER SET utf8mb4 FIELDS TERMINATED BY ',' ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES;
LOAD DATA LOCAL INFILE 'data/staging/price_list.csv' INTO TABLE stg_price_list
    CHARACTER SET utf8mb4 FIELDS TERMINATED BY ',' ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES;

SELECT 'Clients' AS sheet, COUNT(*) AS rows_staged FROM stg_clients
UNION ALL SELECT 'Pets',       COUNT(*) FROM stg_pets
UNION ALL SELECT 'Bookings',   COUNT(*) FROM stg_bookings
UNION ALL SELECT 'Sitters',    COUNT(*) FROM stg_sitters
UNION ALL SELECT 'Price List', COUNT(*) FROM stg_price_list;
