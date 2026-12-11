-- =============================================================================
-- 09_procedure_tests.sql  -  try the new system the way staff will use it, good calls and bad calls
--   Each test says what should happen: 'OK' or a piece of the expected error message.
--   Test pets, clients and dates are picked by query, so the file works on any run date.
--   These tests ADD rows. run_project.sh runs the migration again afterwards, and
--   08_reconciliation.sql (check R7) proves the rerun gives back exactly the same tables.
-- =============================================================================
USE petcare;

DROP TABLE IF EXISTS proc_test_result;
CREATE TABLE proc_test_result (
    test_no  INT AUTO_INCREMENT PRIMARY KEY,
    test     VARCHAR(80)  NOT NULL,
    expected VARCHAR(80)  NOT NULL,
    got      VARCHAR(255) NOT NULL,
    result   CHAR(4)      NOT NULL
);

DROP PROCEDURE IF EXISTS t_run;
DELIMITER //
-- runs one statement and records whether it succeeded or which error it raised
CREATE PROCEDURE t_run(IN p_test VARCHAR(80), IN p_sql TEXT, IN p_expect VARCHAR(80))
BEGIN
    DECLARE v_got VARCHAR(255) DEFAULT 'OK';
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
        GET DIAGNOSTICS CONDITION 1 v_got = MESSAGE_TEXT;
    SET @t_sql = p_sql;
    PREPARE t_stmt FROM @t_sql;
    EXECUTE t_stmt;
    DEALLOCATE PREPARE t_stmt;
    INSERT INTO proc_test_result (test, expected, got, result)
    VALUES (p_test, p_expect, v_got,
            IF((p_expect = 'OK' AND v_got = 'OK') OR (p_expect <> 'OK' AND LOCATE(p_expect, v_got) > 0), 'PASS', 'FAIL'));
END //
DELIMITER ;

-- ---------------------------------------------------------------- pick test data
SET @start = CURDATE() + INTERVAL 30 DAY;            -- a date after every migrated booking

-- a dog whose rabies AND bordetella cover a 3-night boarding stay
SELECT p.pet_id, p.client_id INTO @dog, @dog_client
FROM pet p
JOIN pet_vaccination r ON r.pet_id = p.pet_id AND r.vaccine_id = 1 AND r.expires_on >= @start + INTERVAL 3 DAY
JOIN pet_vaccination b ON b.pet_id = p.pet_id AND b.vaccine_id = 3 AND b.expires_on >= @start + INTERVAL 3 DAY
WHERE p.species = 'Dog' ORDER BY p.pet_id LIMIT 1;

-- a cat with current rabies, owned by a different client
SELECT p.pet_id, p.client_id INTO @cat, @cat_client
FROM pet p JOIN pet_vaccination r ON r.pet_id = p.pet_id AND r.vaccine_id = 1 AND r.expires_on >= @start + INTERVAL 7 DAY
WHERE p.species = 'Cat' AND p.client_id <> @dog_client ORDER BY p.pet_id LIMIT 1;

-- a second dog for house-sitting, from a third client
SELECT p.pet_id, p.client_id INTO @dog2, @dog2_client
FROM pet p JOIN pet_vaccination r ON r.pet_id = p.pet_id AND r.vaccine_id = 1 AND r.expires_on >= @start + INTERVAL 7 DAY
WHERE p.species = 'Dog' AND p.client_id NOT IN (@dog_client, @cat_client) ORDER BY p.pet_id LIMIT 1;

-- a dog with no current rabies record on the test date
SELECT p.pet_id, p.client_id INTO @unvaxed, @unvaxed_client
FROM pet p LEFT JOIN pet_vaccination r ON r.pet_id = p.pet_id AND r.vaccine_id = 1
WHERE p.species = 'Dog' AND (r.expires_on IS NULL OR r.expires_on < @start) ORDER BY p.pet_id LIMIT 1;

SELECT @start AS test_start_date, @dog AS dog, @dog_client AS dog_client, @cat AS cat, @cat_client AS cat_client,
       @dog2 AS dog2, @dog2_client AS dog2_client, @unvaxed AS unvaccinated_dog;

SET @bookings_before = (SELECT COUNT(*) FROM booking);
SET @payments_before = (SELECT COUNT(*) FROM payment);
SET @d = QUOTE(@start);

-- ---------------------------------------------------------------- sp_add_booking
CALL t_run('valid 3-night boarding for a vaccinated dog',
     CONCAT('CALL sp_add_booking(', @dog_client, ',''BOARD'',''JD'',', @d, ',3,''', @dog, ''',@b1)'), 'OK');
CALL t_run('client that does not exist',
     CONCAT('CALL sp_add_booking(999999,''WALK30'',''JD'',', @d, ',1,''', @dog, ''',@x)'), 'client not found');
CALL t_run('service code that does not exist',
     CONCAT('CALL sp_add_booking(', @dog_client, ',''SWIM'',''JD'',', @d, ',1,''', @dog, ''',@x)'), 'unknown service code');
CALL t_run('start date in the past',
     CONCAT('CALL sp_add_booking(', @dog_client, ',''WALK30'',''JD'',', QUOTE(CURDATE() - INTERVAL 1 DAY), ',1,''', @dog, ''',@x)'),
     'start date is in the past');
CALL t_run('two walks typed as one visit',
     CONCAT('CALL sp_add_booking(', @dog_client, ',''WALK30'',''JD'',', @d, ',2,''', @dog, ''',@x)'), 'quantity must be');
CALL t_run('sitter who left the business',
     CONCAT('CALL sp_add_booking(', @dog_client, ',''WALK30'',''RW'',', @d, ',1,''', @dog, ''',@x)'), 'not employed');
CALL t_run('pet that belongs to another client',
     CONCAT('CALL sp_add_booking(', @dog_client, ',''WALK30'',''JD'',', @d, ',1,''', @cat, ''',@x)'), 'belongs to another client');
CALL t_run('dog walk booked for a cat',
     CONCAT('CALL sp_add_booking(', @cat_client, ',''WALK30'',''JD'',', @d, ',1,''', @cat, ''',@x)'), 'not offered for this kind of pet');
CALL t_run('dog without a current rabies record',
     CONCAT('CALL sp_add_booking(', @unvaxed_client, ',''WALK30'',''JD'',', @d, ',1,''', @unvaxed, ''',@x)'), 'needs a current Rabies');
CALL t_run('house-sitting 5 nights (sitter MR)',
     CONCAT('CALL sp_add_booking(', @cat_client, ',''HOUSE'',''MR'',', @d, ',5,''', @cat, ''',@b2)'), 'OK');
CALL t_run('same sitter at a second house on overlapping nights',
     CONCAT('CALL sp_add_booking(', @dog2_client, ',''HOUSE'',''MR'',', QUOTE(@start + INTERVAL 2 DAY), ',3,''', @dog2, ''',@x)'),
     'already has a house-sitting job');
CALL t_run('same nights with a different sitter (TL) is fine',
     CONCAT('CALL sp_add_booking(', @dog2_client, ',''HOUSE'',''TL'',', QUOTE(@start + INTERVAL 2 DAY), ',3,''', @dog2, ''',@b3)'), 'OK');

-- ---------------------------------------------------------------- complete and pay
CALL t_run('payment before the booking is completed (trigger)',
     CONCAT('CALL sp_record_payment(', @b1, ',165,''Card'',NULL)'), 'not completed');
CALL t_run('complete the boarding booking',      CONCAT('CALL sp_complete_booking(', @b1, ')'), 'OK');
CALL t_run('complete the same booking twice',    CONCAT('CALL sp_complete_booking(', @b1, ')'), 'Only a scheduled booking');
CALL t_run('payment method that is not accepted',
     CONCAT('CALL sp_record_payment(', @b1, ',165,''Bitcoin'',NULL)'), 'unknown payment method');
CALL t_run('pay part of it ($100)',              CONCAT('CALL sp_record_payment(', @b1, ',100,''Venmo'',NULL)'), 'OK');
CALL t_run('pay more than the $65 still owed',   CONCAT('CALL sp_record_payment(', @b1, ',70,''Cash'',NULL)'), 'more than the amount still owed');
CALL t_run('pay the rest ($65)',                 CONCAT('CALL sp_record_payment(', @b1, ',65,''Cash'',NULL)'), 'OK');

-- ---------------------------------------------------------------- the tables protect themselves too
CALL t_run('direct insert: pet of another client into a booking (composite FK)',
     CONCAT('INSERT INTO booking_pet (booking_id, pet_id, client_id) VALUES (', @b1, ',', @cat, ',', @dog_client, ')'),
     'foreign key constraint fails');
CALL t_run('direct insert: booking that ends before it starts (CHECK)',
     CONCAT('INSERT INTO booking (client_id, service_id, staff_id, start_date, end_date, quantity, unit_price, status) ',
            'VALUES (', @dog_client, ',4,1,', @d, ',', QUOTE(@start - INTERVAL 1 DAY), ',1,55,''Scheduled'')'),
     'is violated');
CALL t_run('direct insert: second client with the same phone (UNIQUE)',
     CONCAT('INSERT INTO client (first_name, last_name, phone, client_since) SELECT ''Test'', ''Copy'', phone, CURDATE() ',
            'FROM client WHERE client_id = ', @dog_client),
     'Duplicate entry');
CALL t_run('direct insert: payment of $0 (CHECK)',
     CONCAT('INSERT INTO payment (booking_id, paid_on, amount, method) VALUES (', @b1, ', CURDATE(), 0, ''Cash'')'),
     'is violated');

-- ---------------------------------------------------------------- results
SELECT test_no, test, expected, got, result FROM proc_test_result ORDER BY test_no;

SELECT 'refused calls left nothing behind' AS check_name,
       (SELECT COUNT(*) FROM booking) - @bookings_before AS new_bookings, 3 AS expected_bookings,
       (SELECT COUNT(*) FROM payment) - @payments_before AS new_payments, 2 AS expected_payments,
       IF((SELECT COUNT(*) FROM booking) - @bookings_before = 3 AND (SELECT COUNT(*) FROM payment) - @payments_before = 2,
          'PASS', 'FAIL') AS result;

SELECT CONCAT(SUM(result = 'PASS'), ' of ', COUNT(*), ' procedure tests passed') AS summary FROM proc_test_result;

-- the statement a client would get for the booking made above
CALL sp_client_statement(@dog_client);

DROP PROCEDURE t_run;
