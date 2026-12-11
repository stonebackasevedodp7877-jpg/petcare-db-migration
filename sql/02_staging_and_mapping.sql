-- =============================================================================
-- 02_staging_and_mapping.sql
--   stg_*   : the old workbook, one table per sheet, every column as text (loaded as-is)
--   map_*   : the mapping document as data: every spelling found in the workbook -> clean value
--   migration_run / migration_exception : run log and the row-by-row exception log
--   wrk_*   : scratch tables the migration procedures fill and empty on every run
-- =============================================================================
USE petcare;

-- ---------------------------------------------------------------- staging (raw text)
CREATE TABLE stg_clients (
    source_row INT PRIMARY KEY,
    client_name VARCHAR(255), phone VARCHAR(255), email VARCHAR(255), address VARCHAR(255),
    city VARCHAR(255), state VARCHAR(255), zip VARCHAR(255), date_added VARCHAR(255), notes VARCHAR(255)
);
CREATE TABLE stg_pets (
    source_row INT PRIMARY KEY,
    owner_phone VARCHAR(255), pet_name VARCHAR(255), pet_type VARCHAR(255), breed VARCHAR(255),
    birthday VARCHAR(255), weight VARCHAR(255), sex VARCHAR(255), fixed VARCHAR(255),
    rabies_exp VARCHAR(255), distemper_exp VARCHAR(255), bordetella_exp VARCHAR(255), notes VARCHAR(255)
);
CREATE TABLE stg_bookings (
    source_row INT PRIMARY KEY,
    booking_no VARCHAR(255), start_date VARCHAR(255), end_date VARCHAR(255), client VARCHAR(255),
    client_phone VARCHAR(255), pets VARCHAR(255), service VARCHAR(255), sitter VARCHAR(255),
    qty VARCHAR(255), price VARCHAR(255), total VARCHAR(255), paid VARCHAR(255), paid_date VARCHAR(255),
    method VARCHAR(255), status VARCHAR(255), notes VARCHAR(255)
);
CREATE TABLE stg_sitters (
    source_row INT PRIMARY KEY,
    initials VARCHAR(255), sitter_name VARCHAR(255), start_date VARCHAR(255), active VARCHAR(255), last_day VARCHAR(255)
);
CREATE TABLE stg_price_list (
    source_row INT PRIMARY KEY,
    service VARCHAR(255), price VARCHAR(255), per VARCHAR(255)
);

-- ---------------------------------------------------------------- mapping tables
-- keys are lower-case with single spaces (see fn_key in 03_cleaning_functions.sql)
CREATE TABLE map_service (
    legacy_text  VARCHAR(60) PRIMARY KEY,
    service_code VARCHAR(10) NOT NULL
);
INSERT INTO map_service VALUES
    ('30-minute walk','WALK30'), ('30 min walk','WALK30'), ('walk 30','WALK30'), ('walk (30)','WALK30'), ('30min','WALK30'),
    ('60-minute walk','WALK60'), ('60 min walk','WALK60'), ('1 hr walk','WALK60'), ('walk 60','WALK60'), ('hour walk','WALK60'),
    ('drop-in visit','DROPIN'), ('drop-in','DROPIN'), ('drop in','DROPIN'), ('drop in visit','DROPIN'), ('di','DROPIN'),
    ('overnight boarding','BOARD'), ('boarding','BOARD'), ('board','BOARD'),
    ('house sitting','HOUSE'), ('housesit','HOUSE'), ('house sit','HOUSE'), ('overnight sitting','HOUSE');

-- species rules are not in the workbook; they come from the owner (see docs/mapping.md)
CREATE TABLE map_service_rule (
    service_code VARCHAR(10) PRIMARY KEY,
    allows_dogs  BOOLEAN NOT NULL,
    allows_cats  BOOLEAN NOT NULL
);
INSERT INTO map_service_rule VALUES
    ('WALK30', TRUE, FALSE), ('WALK60', TRUE, FALSE), ('DROPIN', TRUE, TRUE),
    ('BOARD', TRUE, FALSE), ('HOUSE', TRUE, TRUE);

CREATE TABLE map_species (
    legacy_text VARCHAR(40) PRIMARY KEY,
    species     ENUM('Dog','Cat') NOT NULL
);
INSERT INTO map_species VALUES ('dog','Dog'), ('canine','Dog'), ('k9','Dog'), ('pup','Dog'),
                               ('cat','Cat'), ('feline','Cat'), ('kitty','Cat');

CREATE TABLE map_yes_no (
    legacy_text VARCHAR(20) PRIMARY KEY,
    yes_no      BOOLEAN NOT NULL
);
INSERT INTO map_yes_no VALUES ('y',TRUE), ('yes',TRUE), ('paid',TRUE), ('spayed',TRUE), ('neutered',TRUE),
                              ('n',FALSE), ('no',FALSE), ('n/a',FALSE);

CREATE TABLE map_payment_method (
    legacy_text VARCHAR(20) PRIMARY KEY,
    method      ENUM('Cash','Card','Venmo','Zelle','Check') NOT NULL
);
INSERT INTO map_payment_method VALUES ('cash','Cash'), ('card','Card'), ('cc','Card'), ('credit','Card'),
    ('venmo','Venmo'), ('zelle','Zelle'), ('check','Check'), ('chk','Check');

CREATE TABLE map_status (
    legacy_text VARCHAR(20) PRIMARY KEY,
    status      ENUM('Scheduled','Completed','Cancelled') NOT NULL
);
INSERT INTO map_status VALUES ('done','Completed'), ('completed','Completed'), ('complete','Completed'),
    ('cancelled','Cancelled'), ('canceled','Cancelled'), ('canc','Cancelled'),
    ('scheduled','Scheduled'), ('sched','Scheduled'), ('booked','Scheduled');

-- ---------------------------------------------------------------- run log + exception log
CREATE TABLE migration_run (
    run_id        INT AUTO_INCREMENT PRIMARY KEY,
    cutover_date  DATE        NOT NULL,
    started_at    DATETIME(3) NOT NULL,
    finished_at   DATETIME(3) NULL,
    status        ENUM('running','succeeded','failed') NOT NULL,
    error_message TEXT        NULL,
    summary       JSON        NULL     -- row counts and a checksum of every target table
);

CREATE TABLE migration_exception (
    exception_id  BIGINT AUTO_INCREMENT PRIMARY KEY,
    run_id        INT          NOT NULL,
    sheet         VARCHAR(20)  NOT NULL,
    source_row    INT          NOT NULL,
    action        ENUM('REJECTED','MERGED','FIXED','FLAGGED') NOT NULL,
    rule_code     VARCHAR(30)  NOT NULL,
    detail        VARCHAR(255) NULL,
    merged_into_row INT        NULL,     -- for MERGED rows: the row that was kept
    CONSTRAINT fk_exc_run FOREIGN KEY (run_id) REFERENCES migration_run (run_id),
    INDEX ix_exc_run_rule (run_id, rule_code),
    INDEX ix_exc_run_sheet_row (run_id, sheet, source_row)
);

-- ---------------------------------------------------------------- work tables
CREATE TABLE wrk_client (
    source_row INT PRIMARY KEY,
    full_name VARCHAR(120), first_name VARCHAR(40), last_name VARCHAR(40),
    phone CHAR(10), email VARCHAR(100), email_raw VARCHAR(255),
    street VARCHAR(80), city VARCHAR(40), state CHAR(2), zip CHAR(5), added_on DATE,
    reject_rule VARCHAR(30), grp INT, is_survivor BOOLEAN DEFAULT FALSE, client_id INT UNSIGNED,
    INDEX (phone), INDEX (email), INDEX (grp)
);
CREATE TABLE wrk_pet (
    source_row INT PRIMARY KEY,
    client_id INT UNSIGNED, name VARCHAR(40), species VARCHAR(10), breed VARCHAR(40),
    birthday_raw VARCHAR(255), birth_date DATE, birth_is_estimate BOOLEAN, weight_raw VARCHAR(255), weight_lb DECIMAL(6,1),
    sex VARCHAR(1), is_fixed BOOLEAN, rabies_raw VARCHAR(255), rabies DATE, distemper_raw VARCHAR(255), distemper DATE,
    bordetella_raw VARCHAR(255), bordetella DATE,
    reject_rule VARCHAR(30), grp INT, is_survivor BOOLEAN DEFAULT FALSE, pet_id INT UNSIGNED,
    INDEX (client_id, name), INDEX (grp)
);
CREATE TABLE wrk_booking (
    source_row INT PRIMARY KEY,
    row_hash CHAR(64), legacy_no VARCHAR(12), start_d DATE, end_raw VARCHAR(255), end_d DATE,
    client_id INT UNSIGNED, service_id TINYINT UNSIGNED, service_unit VARCHAR(5), staff_id SMALLINT UNSIGNED,
    qty_raw VARCHAR(255), qty INT, price DECIMAL(9,2), total DECIMAL(9,2),
    is_paid BOOLEAN, paid_raw VARCHAR(255), paid_on DATE, method VARCHAR(10), method_raw VARCHAR(255),
    status VARCHAR(10), status_raw VARCHAR(255),
    reject_rule VARCHAR(30), reject_detail VARCHAR(255), booking_id INT UNSIGNED,
    INDEX (row_hash)
);
CREATE TABLE wrk_booking_pet (
    source_row INT NOT NULL,
    name_key   VARCHAR(60) NOT NULL,
    pet_id     INT UNSIGNED NULL,
    species    VARCHAR(10) NULL,
    PRIMARY KEY (source_row, name_key)
);
