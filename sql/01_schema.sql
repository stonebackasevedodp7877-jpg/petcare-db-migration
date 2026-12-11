-- =============================================================================
-- 01_schema.sql  -  the NEW database (target of the migration)
-- Crescent Tails Pet Care (fictional). MySQL 8.0, InnoDB, utf8mb4.
--
-- Design goals
--   * 3rd normal form: each fact is stored once (a client's phone lives in one place,
--     not on every booking row like in the old workbook).
--   * Rules enforced by the database itself: primary/foreign keys, UNIQUE, CHECK, ENUM.
--   * A booking can only include pets that belong to the booking's client. This is enforced
--     with composite foreign keys (see booking_pet), not by application code.
--   * Money is DECIMAL, never FLOAT. A booking's amount is a generated column, so it can
--     never disagree with quantity x unit price (the old "Total" column often did).
-- =============================================================================
DROP DATABASE IF EXISTS petcare;
CREATE DATABASE petcare CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE petcare;

-- ---------------------------------------------------------------- reference tables
CREATE TABLE staff (
    staff_id    SMALLINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    initials    VARCHAR(3)  NOT NULL,
    first_name  VARCHAR(40) NOT NULL,
    last_name   VARCHAR(40) NOT NULL,
    hired_on    DATE        NOT NULL,
    left_on     DATE        NULL,
    is_active   BOOLEAN AS (left_on IS NULL) VIRTUAL,
    CONSTRAINT uq_staff_initials UNIQUE (initials),
    CONSTRAINT ck_staff_dates CHECK (left_on IS NULL OR left_on >= hired_on)
);

CREATE TABLE service (
    service_id  TINYINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    code        VARCHAR(10)  NOT NULL,
    name        VARCHAR(40)  NOT NULL,
    unit        ENUM('visit','night') NOT NULL,
    list_price  DECIMAL(7,2) NOT NULL,
    allows_dogs BOOLEAN      NOT NULL,
    allows_cats BOOLEAN      NOT NULL,
    CONSTRAINT uq_service_code UNIQUE (code),
    CONSTRAINT uq_service_name UNIQUE (name),
    CONSTRAINT ck_service_price CHECK (list_price >= 0),
    CONSTRAINT ck_service_species CHECK (allows_dogs OR allows_cats)
);

CREATE TABLE vaccine (
    vaccine_id            TINYINT UNSIGNED PRIMARY KEY,
    code                  VARCHAR(12) NOT NULL UNIQUE,
    name                  VARCHAR(40) NOT NULL,
    required_for_all      BOOLEAN NOT NULL,      -- must be current for any booking
    required_for_boarding BOOLEAN NOT NULL       -- must be current for overnight boarding
);
-- reference data that did not exist in the workbook (agreed with the owner)
INSERT INTO vaccine VALUES
    (1, 'RABIES',     'Rabies',                               TRUE,  TRUE),
    (2, 'DISTEMPER',  'Distemper combo (DHPP dogs / FVRCP cats)', FALSE, FALSE),
    (3, 'BORDETELLA', 'Bordetella (kennel cough)',             FALSE, TRUE);

-- ---------------------------------------------------------------- clients and pets
CREATE TABLE client (
    client_id    INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    first_name   VARCHAR(40)  NOT NULL,
    last_name    VARCHAR(40)  NOT NULL,
    phone        CHAR(10)     NOT NULL,          -- current number, digits only
    email        VARCHAR(100) NULL,
    street       VARCHAR(80)  NULL,
    city         VARCHAR(40)  NULL,
    state        CHAR(2)      NOT NULL DEFAULT 'LA',
    zip          CHAR(5)      NULL,
    client_since DATE         NOT NULL,
    CONSTRAINT uq_client_phone UNIQUE (phone),
    CONSTRAINT uq_client_email UNIQUE (email),
    CONSTRAINT ck_client_phone CHECK (phone REGEXP '^[0-9]{10}$'),
    CONSTRAINT ck_client_zip   CHECK (zip IS NULL OR zip REGEXP '^[0-9]{5}$'),
    CONSTRAINT ck_client_email CHECK (email IS NULL OR email REGEXP '^[a-z0-9._%+-]+@[a-z0-9.-]+[.][a-z]{2,}$'),
    INDEX ix_client_name (last_name, first_name)
);

-- every phone number a client has ever used, so old numbers still find the right person
CREATE TABLE client_phone (
    phone       CHAR(10)     NOT NULL PRIMARY KEY,
    client_id   INT UNSIGNED NOT NULL,
    is_current  BOOLEAN      NOT NULL,
    CONSTRAINT fk_client_phone_client FOREIGN KEY (client_id) REFERENCES client (client_id)
);

CREATE TABLE pet (
    pet_id                 INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    client_id              INT UNSIGNED NOT NULL,
    name                   VARCHAR(40)  NOT NULL,
    species                ENUM('Dog','Cat') NOT NULL,
    breed                  VARCHAR(40)  NULL,
    birth_date             DATE         NULL,
    birth_date_is_estimate BOOLEAN      NOT NULL DEFAULT FALSE,   -- only month and year known
    weight_lb              DECIMAL(5,1) NULL,
    sex                    ENUM('M','F') NULL,
    is_fixed               BOOLEAN      NULL,                    -- spayed / neutered
    CONSTRAINT fk_pet_client FOREIGN KEY (client_id) REFERENCES client (client_id),
    CONSTRAINT uq_pet_name_per_client UNIQUE (client_id, name),
    CONSTRAINT uq_pet_client UNIQUE (pet_id, client_id),           -- target of a composite FK
    CONSTRAINT ck_pet_weight CHECK (weight_lb IS NULL OR (weight_lb > 0 AND weight_lb < 300))
);

CREATE TABLE pet_vaccination (
    pet_id      INT UNSIGNED     NOT NULL,
    vaccine_id  TINYINT UNSIGNED NOT NULL,
    expires_on  DATE             NOT NULL,
    PRIMARY KEY (pet_id, vaccine_id),
    CONSTRAINT fk_vax_pet     FOREIGN KEY (pet_id)     REFERENCES pet (pet_id),
    CONSTRAINT fk_vax_vaccine FOREIGN KEY (vaccine_id) REFERENCES vaccine (vaccine_id),
    INDEX ix_vax_expires (expires_on)
);

-- ---------------------------------------------------------------- bookings and money
CREATE TABLE booking (
    booking_id        INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    client_id         INT UNSIGNED      NOT NULL,
    service_id        TINYINT UNSIGNED  NOT NULL,
    staff_id          SMALLINT UNSIGNED NOT NULL,
    start_date        DATE              NOT NULL,
    end_date          DATE              NOT NULL,
    quantity          SMALLINT UNSIGNED NOT NULL,   -- visits, or nights
    unit_price        DECIMAL(7,2)      NOT NULL,
    amount            DECIMAL(9,2) AS (quantity * unit_price) STORED,
    status            ENUM('Scheduled','Completed','Cancelled') NOT NULL DEFAULT 'Scheduled',
    legacy_booking_no VARCHAR(12)       NULL,       -- kept for look-ups; NOT unique in the old sheet
    legacy_source_row INT               NULL,       -- row in the old Bookings sheet
    created_at        TIMESTAMP         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT fk_booking_client  FOREIGN KEY (client_id)  REFERENCES client (client_id),
    CONSTRAINT fk_booking_service FOREIGN KEY (service_id) REFERENCES service (service_id),
    CONSTRAINT fk_booking_staff   FOREIGN KEY (staff_id)   REFERENCES staff (staff_id),
    CONSTRAINT uq_booking_client UNIQUE (booking_id, client_id),   -- target of a composite FK
    CONSTRAINT ck_booking_dates CHECK (end_date >= start_date),
    CONSTRAINT ck_booking_qty   CHECK (quantity > 0),
    CONSTRAINT ck_booking_price CHECK (unit_price >= 0),
    INDEX ix_booking_start (start_date),
    INDEX ix_booking_client_start (client_id, start_date),
    INDEX ix_booking_staff_start (staff_id, start_date),
    INDEX ix_booking_status_start (status, start_date)
);

-- which pets are on a booking. client_id is repeated here on purpose: the two composite
-- foreign keys make it impossible to put another family's pet on a booking.
CREATE TABLE booking_pet (
    booking_id  INT UNSIGNED NOT NULL,
    pet_id      INT UNSIGNED NOT NULL,
    client_id   INT UNSIGNED NOT NULL,
    PRIMARY KEY (booking_id, pet_id),
    CONSTRAINT fk_bp_booking FOREIGN KEY (booking_id, client_id) REFERENCES booking (booking_id, client_id) ON DELETE CASCADE,
    CONSTRAINT fk_bp_pet     FOREIGN KEY (pet_id, client_id)     REFERENCES pet (pet_id, client_id),
    INDEX ix_bp_pet (pet_id)
);

CREATE TABLE payment (
    payment_id  INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    booking_id  INT UNSIGNED NOT NULL,
    paid_on     DATE         NOT NULL,
    amount      DECIMAL(9,2) NOT NULL,
    method      ENUM('Cash','Card','Venmo','Zelle','Check') NULL,
    CONSTRAINT fk_payment_booking FOREIGN KEY (booking_id) REFERENCES booking (booking_id),
    CONSTRAINT ck_payment_amount CHECK (amount > 0),
    INDEX ix_payment_booking (booking_id),
    INDEX ix_payment_paid_on (paid_on)
);
