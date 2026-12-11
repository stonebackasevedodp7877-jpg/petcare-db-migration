-- =============================================================================
-- 06_app_objects.sql  -  what the business uses every day AFTER the migration
--   views      : v_booking_detail, v_client_balance, v_vaccine_alerts, v_monthly_revenue
--   trigger    : trg_payment_check (no payment on an unfinished booking, no overpaying)
--   procedures : sp_add_booking, sp_complete_booking, sp_record_payment, sp_client_statement
-- The procedures check the business rules the old workbook could not enforce.
-- =============================================================================
USE petcare;

-- ---------------------------------------------------------------- views
CREATE OR REPLACE VIEW v_booking_detail AS
SELECT b.booking_id, b.start_date, b.end_date, s.code AS service, st.initials AS sitter,
       c.client_id, CONCAT(c.first_name, ' ', c.last_name) AS client,
       GROUP_CONCAT(p.name ORDER BY p.name SEPARATOR ', ') AS pets,
       b.quantity, b.unit_price, b.amount, b.status,
       COALESCE(pay.paid, 0) AS paid,
       IF(b.status = 'Completed', b.amount - COALESCE(pay.paid, 0), 0) AS balance_due
FROM booking b
JOIN client c   ON c.client_id = b.client_id
JOIN service s  ON s.service_id = b.service_id
JOIN staff st   ON st.staff_id = b.staff_id
JOIN booking_pet bp ON bp.booking_id = b.booking_id
JOIN pet p      ON p.pet_id = bp.pet_id
LEFT JOIN (SELECT booking_id, SUM(amount) AS paid FROM payment GROUP BY booking_id) pay
       ON pay.booking_id = b.booking_id
GROUP BY b.booking_id, b.start_date, b.end_date, s.code, st.initials, c.client_id, c.first_name, c.last_name,
         b.quantity, b.unit_price, b.amount, b.status, pay.paid;

CREATE OR REPLACE VIEW v_client_balance AS
SELECT c.client_id, CONCAT(c.first_name, ' ', c.last_name) AS client, c.phone,
       COUNT(b.booking_id) AS completed_bookings,
       COALESCE(SUM(b.amount), 0) AS billed,
       COALESCE(SUM(pay.paid), 0) AS paid,
       COALESCE(SUM(b.amount), 0) - COALESCE(SUM(pay.paid), 0) AS balance_due,
       MAX(b.end_date) AS last_completed
FROM client c
LEFT JOIN booking b ON b.client_id = c.client_id AND b.status = 'Completed'
LEFT JOIN (SELECT booking_id, SUM(amount) AS paid FROM payment GROUP BY booking_id) pay
       ON pay.booking_id = b.booking_id
GROUP BY c.client_id, c.first_name, c.last_name, c.phone;

-- scheduled bookings where a pet's required vaccine is missing or runs out before the booking ends
CREATE OR REPLACE VIEW v_vaccine_alerts AS
SELECT b.booking_id, b.start_date, b.end_date, s.code AS service,
       c.client_id, CONCAT(c.first_name, ' ', c.last_name) AS client, c.phone,
       p.pet_id, p.name AS pet, vac.code AS vaccine, pv.expires_on,
       IF(pv.expires_on IS NULL, 'no record', 'expires before the booking ends') AS problem
FROM booking b
JOIN service s      ON s.service_id = b.service_id
JOIN client c       ON c.client_id = b.client_id
JOIN booking_pet bp ON bp.booking_id = b.booking_id
JOIN pet p          ON p.pet_id = bp.pet_id
JOIN vaccine vac    ON vac.required_for_all OR (vac.required_for_boarding AND s.code = 'BOARD')
LEFT JOIN pet_vaccination pv ON pv.pet_id = p.pet_id AND pv.vaccine_id = vac.vaccine_id
WHERE b.status = 'Scheduled'
  AND (pv.expires_on IS NULL OR pv.expires_on < b.end_date);

CREATE OR REPLACE VIEW v_monthly_revenue AS
SELECT DATE_FORMAT(b.start_date, '%Y-%m') AS month, s.code AS service,
       COUNT(*) AS completed_bookings, SUM(b.quantity) AS visits_or_nights,
       SUM(b.amount) AS billed, COALESCE(SUM(pay.paid), 0) AS collected
FROM booking b
JOIN service s ON s.service_id = b.service_id
LEFT JOIN (SELECT booking_id, SUM(amount) AS paid FROM payment GROUP BY booking_id) pay
       ON pay.booking_id = b.booking_id
WHERE b.status = 'Completed'
GROUP BY DATE_FORMAT(b.start_date, '%Y-%m'), s.code;

DROP TRIGGER IF EXISTS trg_payment_check;
DROP PROCEDURE IF EXISTS sp_add_booking;
DROP PROCEDURE IF EXISTS sp_complete_booking;
DROP PROCEDURE IF EXISTS sp_record_payment;
DROP PROCEDURE IF EXISTS sp_client_statement;

DELIMITER //

-- ---------------------------------------------------------------- trigger
CREATE TRIGGER trg_payment_check BEFORE INSERT ON payment FOR EACH ROW
BEGIN
    DECLARE v_status VARCHAR(10);
    DECLARE v_amount DECIMAL(9,2);
    DECLARE v_paid   DECIMAL(9,2);
    SELECT status, amount INTO v_status, v_amount FROM booking WHERE booking_id = NEW.booking_id;
    IF v_status <> 'Completed' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Payment refused: the booking is not completed';
    END IF;
    SELECT COALESCE(SUM(amount), 0) INTO v_paid FROM payment WHERE booking_id = NEW.booking_id;
    IF v_paid + NEW.amount > v_amount THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Payment refused: more than the amount still owed';
    END IF;
END //

-- ---------------------------------------------------------------- new booking, with every rule checked
-- p_pet_ids is a comma list such as '12,13'. Returns the new booking_id.
CREATE PROCEDURE sp_add_booking(IN p_client_id INT UNSIGNED, IN p_service_code VARCHAR(10),
                                IN p_sitter VARCHAR(3), IN p_start DATE, IN p_quantity INT,
                                IN p_pet_ids VARCHAR(200), OUT p_booking_id INT UNSIGNED)
BEGIN
    DECLARE v_service_id TINYINT UNSIGNED;
    DECLARE v_unit VARCHAR(5);
    DECLARE v_price DECIMAL(7,2);
    DECLARE v_staff_id SMALLINT UNSIGNED;
    DECLARE v_end DATE;
    DECLARE v_listed INT;
    DECLARE v_msg VARCHAR(255);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;

    SET p_booking_id = NULL;
    IF NOT EXISTS (SELECT 1 FROM client WHERE client_id = p_client_id) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Booking refused: client not found';
    END IF;
    SELECT service_id, unit, list_price INTO v_service_id, v_unit, v_price FROM service WHERE code = p_service_code;
    IF v_service_id IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Booking refused: unknown service code';
    END IF;
    IF p_start IS NULL OR p_start < CURDATE() THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Booking refused: start date is in the past';
    END IF;
    IF p_quantity IS NULL OR p_quantity < 1 OR (v_unit = 'visit' AND p_quantity <> 1) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Booking refused: quantity must be 1 per visit, or 1+ nights';
    END IF;
    SET v_end = IF(v_unit = 'night', DATE_ADD(p_start, INTERVAL p_quantity DAY), p_start);

    SELECT staff_id INTO v_staff_id FROM staff
    WHERE initials = p_sitter AND hired_on <= p_start AND (left_on IS NULL OR left_on >= v_end);
    IF v_staff_id IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Booking refused: sitter not employed on those dates';
    END IF;

    -- pets: every id must exist and belong to this client
    SELECT COUNT(*) INTO v_listed
    FROM JSON_TABLE(CONCAT('[', p_pet_ids, ']'), '$[*]' COLUMNS (pet_id INT PATH '$')) j;
    IF v_listed = 0 OR v_listed <> (
        SELECT COUNT(*) FROM pet p
        JOIN JSON_TABLE(CONCAT('[', p_pet_ids, ']'), '$[*]' COLUMNS (pet_id INT PATH '$')) j ON j.pet_id = p.pet_id
        WHERE p.client_id = p_client_id) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Booking refused: a pet is missing or belongs to another client';
    END IF;

    IF EXISTS (SELECT 1 FROM pet p
               JOIN JSON_TABLE(CONCAT('[', p_pet_ids, ']'), '$[*]' COLUMNS (pet_id INT PATH '$')) j ON j.pet_id = p.pet_id
               JOIN service s ON s.service_id = v_service_id
               WHERE (p.species = 'Dog' AND NOT s.allows_dogs) OR (p.species = 'Cat' AND NOT s.allows_cats)) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Booking refused: service not offered for this kind of pet';
    END IF;

    -- vaccines: rabies for everyone, bordetella too for boarding, valid until the last day
    SELECT CONCAT('Booking refused: ', p.name, ' needs a current ', v.name, ' record') INTO v_msg
    FROM pet p
    JOIN JSON_TABLE(CONCAT('[', p_pet_ids, ']'), '$[*]' COLUMNS (pet_id INT PATH '$')) j ON j.pet_id = p.pet_id
    JOIN vaccine v ON v.required_for_all OR (v.required_for_boarding AND p_service_code = 'BOARD')
    LEFT JOIN pet_vaccination pv ON pv.pet_id = p.pet_id AND pv.vaccine_id = v.vaccine_id
    WHERE pv.expires_on IS NULL OR pv.expires_on < v_end
    ORDER BY p.name, v.vaccine_id LIMIT 1;
    IF v_msg IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    -- a sitter can only stay at one house at a time
    IF p_service_code = 'HOUSE' AND EXISTS (
        SELECT 1 FROM booking b JOIN service s ON s.service_id = b.service_id
        WHERE b.staff_id = v_staff_id AND s.code = 'HOUSE' AND b.status <> 'Cancelled'
          AND b.start_date < v_end AND p_start < b.end_date) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Booking refused: sitter already has a house-sitting job on those nights';
    END IF;

    START TRANSACTION;
        INSERT INTO booking (client_id, service_id, staff_id, start_date, end_date, quantity, unit_price, status)
        VALUES (p_client_id, v_service_id, v_staff_id, p_start, v_end, p_quantity, v_price, 'Scheduled');
        SET p_booking_id = LAST_INSERT_ID();
        INSERT INTO booking_pet (booking_id, pet_id, client_id)
        SELECT p_booking_id, j.pet_id, p_client_id
        FROM JSON_TABLE(CONCAT('[', p_pet_ids, ']'), '$[*]' COLUMNS (pet_id INT PATH '$')) j;
    COMMIT;
END //

CREATE PROCEDURE sp_complete_booking(IN p_booking_id INT UNSIGNED)
BEGIN
    UPDATE booking SET status = 'Completed' WHERE booking_id = p_booking_id AND status = 'Scheduled';
    IF ROW_COUNT() = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Only a scheduled booking can be completed';
    END IF;
END //

CREATE PROCEDURE sp_record_payment(IN p_booking_id INT UNSIGNED, IN p_amount DECIMAL(9,2),
                                   IN p_method VARCHAR(10), IN p_paid_on DATE)
BEGIN
    IF p_method NOT IN ('Cash', 'Card', 'Venmo', 'Zelle', 'Check') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Payment refused: unknown payment method';
    END IF;
    INSERT INTO payment (booking_id, paid_on, amount, method)     -- trg_payment_check runs here
    VALUES (p_booking_id, COALESCE(p_paid_on, CURDATE()), p_amount, p_method);
END //

-- one client's bookings and what they owe
CREATE PROCEDURE sp_client_statement(IN p_client_id INT UNSIGNED)
BEGIN
    SELECT booking_id, start_date, end_date, service, pets, amount, status, paid, balance_due
    FROM v_booking_detail WHERE client_id = p_client_id AND status <> 'Cancelled'
    ORDER BY start_date;
    SELECT client, completed_bookings, billed, paid, balance_due
    FROM v_client_balance WHERE client_id = p_client_id;
END //

DELIMITER ;
