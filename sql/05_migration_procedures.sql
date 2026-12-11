-- =============================================================================
-- 05_migration_procedures.sql  -  TRANSFORM + LOAD: staging (raw text) -> new tables
--
--   CALL sp_run_migration('2026-12-01');
--
-- * Re-runnable: every run empties the target tables and rebuilds them inside ONE transaction,
--   so a failed run leaves the database exactly as it was, and a second run gives the same result.
-- * Stable IDs: new keys are numbered from the order of the source rows, not from AUTO_INCREMENT,
--   so client 17 is the same client after every run.
-- * Nothing is dropped silently: every row that is rejected, merged into another row, fixed or
--   flagged gets a line in migration_exception with its sheet row number and the rule that fired.
-- =============================================================================
USE petcare;

DROP PROCEDURE IF EXISTS sp_log_exceptions;
DROP PROCEDURE IF EXISTS sp_migrate_staff;
DROP PROCEDURE IF EXISTS sp_migrate_services;
DROP PROCEDURE IF EXISTS sp_migrate_clients;
DROP PROCEDURE IF EXISTS sp_migrate_pets;
DROP PROCEDURE IF EXISTS sp_migrate_bookings;
DROP PROCEDURE IF EXISTS sp_table_fingerprint;
DROP PROCEDURE IF EXISTS sp_run_migration;

DELIMITER //

-- ---------------------------------------------------------------- sitters -> staff
CREATE PROCEDURE sp_migrate_staff(IN p_run INT)
BEGIN
    INSERT INTO staff (staff_id, initials, first_name, last_name, hired_on, left_on)
    SELECT ROW_NUMBER() OVER (ORDER BY source_row),
           fn_initials(initials),
           SUBSTRING_INDEX(fn_clean(sitter_name), ' ', 1),
           TRIM(SUBSTRING(fn_clean(sitter_name), LOCATE(' ', fn_clean(sitter_name)) + 1)),
           fn_parse_date(start_date),       -- NOT NULL: a sitter without a start date stops the run
           fn_parse_date(last_day)
    FROM stg_sitters;
END //

-- ---------------------------------------------------------------- price list -> service
CREATE PROCEDURE sp_migrate_services(IN p_run INT)
BEGIN
    INSERT INTO service (service_id, code, name, unit, list_price, allows_dogs, allows_cats)
    SELECT ROW_NUMBER() OVER (ORDER BY p.source_row), m.service_code, fn_clean(p.service),
           fn_key(p.per), fn_money(p.price), r.allows_dogs, r.allows_cats
    FROM stg_price_list p
    JOIN map_service m      ON m.legacy_text = fn_key(p.service)
    JOIN map_service_rule r ON r.service_code = m.service_code;
    IF (SELECT COUNT(*) FROM service) <> (SELECT COUNT(*) FROM stg_price_list) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Price List has a service that is not in map_service';
    END IF;
END //

-- ---------------------------------------------------------------- clients
CREATE PROCEDURE sp_migrate_clients(IN p_run INT)
BEGIN
    DELETE FROM wrk_client;

    -- 1. parse every row
    INSERT INTO wrk_client (source_row, full_name, phone, email, email_raw, street, city, state, zip, added_on)
    SELECT source_row, fn_clean(client_name), fn_phone(phone), fn_email(email), fn_clean(email),
           fn_clean(address), fn_proper(city),
           CASE WHEN fn_key(state) IN ('la', 'louisiana') THEN 'LA' ELSE UPPER(LEFT(fn_clean(state), 2)) END,
           CASE CHAR_LENGTH(REGEXP_REPLACE(zip, '[^0-9]', ''))
                WHEN 5 THEN REGEXP_REPLACE(zip, '[^0-9]', '')
                WHEN 9 THEN LEFT(REGEXP_REPLACE(zip, '[^0-9]', ''), 5) END,      -- ZIP+4 -> ZIP
           fn_parse_date(date_added)
    FROM stg_clients;

    -- names were typed as 'First Last' or 'Last, First', in any case
    UPDATE wrk_client
    SET first_name = fn_proper(IF(full_name LIKE '%,%', TRIM(SUBSTRING_INDEX(full_name, ',', -1)),
                                  SUBSTRING_INDEX(full_name, ' ', 1))),
        last_name  = fn_proper(IF(full_name LIKE '%,%', TRIM(SUBSTRING_INDEX(full_name, ',', 1)),
                                  NULLIF(TRIM(SUBSTRING(full_name, LOCATE(' ', full_name) + 1)), full_name)));

    -- 2. rows that cannot become a client
    UPDATE wrk_client w JOIN stg_clients s USING (source_row)
    SET w.reject_rule = CASE
        WHEN fn_clean(CONCAT(s.client_name, s.phone, s.email, s.address, s.city, s.state, s.zip,
                             s.date_added, s.notes)) IS NULL         THEN 'C_BLANK'
        WHEN LOWER(w.full_name) LIKE 'test%'                         THEN 'C_TEST'
        WHEN w.phone IS NULL                                         THEN 'C_NO_CONTACT'
        WHEN w.first_name IS NULL OR w.last_name IS NULL             THEN 'C_NO_NAME'
        WHEN w.added_on IS NULL                                      THEN 'C_BAD_DATE'
    END;

    -- 3. find duplicates: same phone number = same client ...
    UPDATE wrk_client w
    JOIN (SELECT phone, MIN(source_row) AS g FROM wrk_client WHERE reject_rule IS NULL GROUP BY phone) x USING (phone)
    SET w.grp = x.g
    WHERE w.reject_rule IS NULL;
    -- ... and two groups that share an e-mail address are also the same client (new phone number)
    UPDATE wrk_client w
    JOIN (SELECT w1.grp AS old_grp, MIN(e.g) AS new_grp
          FROM wrk_client w1
          JOIN (SELECT email, MIN(grp) AS g FROM wrk_client
                WHERE reject_rule IS NULL AND email IS NOT NULL GROUP BY email) e ON e.email = w1.email
          WHERE w1.reject_rule IS NULL
          GROUP BY w1.grp) m ON m.old_grp = w.grp
    SET w.grp = LEAST(w.grp, m.new_grp)
    WHERE w.reject_rule IS NULL;

    -- 4. in each group the most recently added row wins; IDs follow the order of first appearance
    UPDATE wrk_client w
    JOIN (SELECT source_row,
                 ROW_NUMBER() OVER (PARTITION BY grp ORDER BY added_on DESC, source_row DESC) AS rn,
                 DENSE_RANK() OVER (ORDER BY grp) AS new_id
          FROM wrk_client WHERE reject_rule IS NULL) r USING (source_row)
    SET w.is_survivor = (r.rn = 1), w.client_id = r.new_id;

    INSERT INTO client (client_id, first_name, last_name, phone, email, street, city, state, zip, client_since)
    SELECT s.client_id, s.first_name, s.last_name, s.phone,
           (SELECT o.email FROM wrk_client o WHERE o.grp = s.grp AND o.email IS NOT NULL
            ORDER BY o.added_on DESC, o.source_row DESC LIMIT 1),          -- newest valid e-mail
           s.street, s.city, s.state, s.zip,
           (SELECT MIN(o.added_on) FROM wrk_client o WHERE o.grp = s.grp) -- first time we saw them
    FROM wrk_client s
    WHERE s.is_survivor;

    INSERT INTO client_phone (phone, client_id, is_current)
    SELECT w.phone, w.client_id, MAX(w.phone = c.phone)
    FROM wrk_client w JOIN client c ON c.client_id = w.client_id
    WHERE w.reject_rule IS NULL
    GROUP BY w.phone, w.client_id;

    -- 5. exception log
    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Clients', source_row, 'REJECTED', reject_rule,
           LEFT(CONCAT('name="', COALESCE(full_name, ''), '"'), 255)
    FROM wrk_client WHERE reject_rule IS NOT NULL;

    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail, merged_into_row)
    SELECT p_run, 'Clients', d.source_row, 'MERGED',
           IF(d.phone = s.phone, 'C_DUP_PHONE', 'C_DUP_EMAIL'),
           IF(d.phone = s.phone, 'same phone number as the kept row',
                                 CONCAT('same e-mail; old phone ', d.phone, ' kept in client_phone')),
           s.source_row
    FROM wrk_client d JOIN wrk_client s ON s.grp = d.grp AND s.is_survivor
    WHERE d.reject_rule IS NULL AND NOT d.is_survivor;

    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Clients', source_row, 'FLAGGED', 'C_BAD_EMAIL',
           LEFT(CONCAT('not a valid e-mail, stored as blank: ', email_raw), 255)
    FROM wrk_client WHERE reject_rule IS NULL AND email_raw IS NOT NULL AND email IS NULL;
END //

-- ---------------------------------------------------------------- pets + vaccinations
CREATE PROCEDURE sp_migrate_pets(IN p_run INT)
BEGIN
    DELETE FROM wrk_pet;

    INSERT INTO wrk_pet (source_row, client_id, name, species, breed, birthday_raw, birth_date, birth_is_estimate,
                         weight_raw, weight_lb, sex, is_fixed, rabies_raw, rabies, distemper_raw, distemper,
                         bordetella_raw, bordetella)
    SELECT p.source_row, cp.client_id, fn_proper(p.pet_name), ms.species, fn_clean(p.breed),
           fn_clean(p.birthday),
           COALESCE(fn_parse_date(p.birthday), fn_parse_month_year(p.birthday)),
           fn_parse_month_year(p.birthday) IS NOT NULL,
           fn_clean(p.weight), fn_weight_lb(p.weight),
           IF(UPPER(fn_clean(p.sex)) IN ('M', 'F'), UPPER(fn_clean(p.sex)), NULL),
           yn.yes_no,
           fn_clean(p.rabies_exp), fn_parse_date(p.rabies_exp),
           fn_clean(p.distemper_exp), fn_parse_date(p.distemper_exp),
           fn_clean(p.bordetella_exp), fn_parse_date(p.bordetella_exp)
    FROM stg_pets p
    LEFT JOIN client_phone cp ON cp.phone = fn_phone(p.owner_phone)   -- old numbers still match
    LEFT JOIN map_species ms  ON ms.legacy_text = fn_key(p.pet_type)
    LEFT JOIN map_yes_no yn   ON yn.legacy_text = fn_key(p.fixed);

    UPDATE wrk_pet w JOIN stg_pets s USING (source_row)
    SET w.reject_rule = CASE
        WHEN w.client_id IS NULL THEN 'P_NO_OWNER'
        WHEN w.species IS NULL   THEN 'P_BAD_SPECIES'
        WHEN w.name IS NULL      THEN 'P_NO_NAME'
    END;

    -- the same pet name under the same client = the same pet; the first row is kept
    UPDATE wrk_pet w
    JOIN (SELECT source_row,
                 MIN(source_row) OVER (PARTITION BY client_id, LOWER(name)) AS g
          FROM wrk_pet WHERE reject_rule IS NULL) r USING (source_row)
    SET w.grp = r.g, w.is_survivor = (w.source_row = r.g);
    UPDATE wrk_pet w
    JOIN (SELECT source_row, DENSE_RANK() OVER (ORDER BY grp) AS new_id
          FROM wrk_pet WHERE reject_rule IS NULL) r USING (source_row)
    SET w.pet_id = r.new_id;

    -- merge: take the kept row's value; if it is blank there, take it from the duplicate
    INSERT INTO pet (pet_id, client_id, name, species, breed, birth_date, birth_date_is_estimate,
                     weight_lb, sex, is_fixed)
    SELECT pet_id, MAX(client_id),
           MAX(CASE WHEN is_survivor THEN name END),
           MAX(CASE WHEN is_survivor THEN species END),
           COALESCE(MAX(CASE WHEN is_survivor THEN breed END), MAX(breed)),
           COALESCE(MAX(CASE WHEN is_survivor THEN birth_date END), MAX(birth_date)),
           COALESCE(MAX(CASE WHEN is_survivor THEN birth_is_estimate END), MAX(birth_is_estimate)),
           COALESCE(MAX(CASE WHEN is_survivor THEN weight_lb END), MAX(weight_lb)),
           COALESCE(MAX(CASE WHEN is_survivor THEN sex END), MAX(sex)),
           COALESCE(MAX(CASE WHEN is_survivor THEN is_fixed END), MAX(is_fixed))
    FROM wrk_pet WHERE reject_rule IS NULL
    GROUP BY pet_id;

    INSERT INTO pet_vaccination (pet_id, vaccine_id, expires_on)
    SELECT pet_id, vaccine_id, expires_on FROM (
        SELECT pet_id, 1 AS vaccine_id, COALESCE(MAX(CASE WHEN is_survivor THEN rabies END), MAX(rabies)) AS expires_on
        FROM wrk_pet WHERE reject_rule IS NULL GROUP BY pet_id
        UNION ALL
        SELECT pet_id, 2, COALESCE(MAX(CASE WHEN is_survivor THEN distemper END), MAX(distemper))
        FROM wrk_pet WHERE reject_rule IS NULL GROUP BY pet_id
        UNION ALL
        SELECT pet_id, 3, COALESCE(MAX(CASE WHEN is_survivor THEN bordetella END), MAX(bordetella))
        FROM wrk_pet WHERE reject_rule IS NULL GROUP BY pet_id
    ) v WHERE expires_on IS NOT NULL;

    -- exception log
    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Pets', w.source_row, 'REJECTED', w.reject_rule,
           LEFT(CONCAT('owner phone="', s.owner_phone, '" pet="', s.pet_name, '" type="', s.pet_type, '"'), 255)
    FROM wrk_pet w JOIN stg_pets s USING (source_row) WHERE w.reject_rule IS NOT NULL;

    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail, merged_into_row)
    SELECT p_run, 'Pets', source_row, 'MERGED', 'P_DUP', 'same client and pet name as the kept row', grp
    FROM wrk_pet WHERE reject_rule IS NULL AND NOT is_survivor;

    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Pets', source_row, action, rule_code, LEFT(detail, 255) FROM (
        SELECT source_row, 'FLAGGED' AS action, 'P_BAD_DATE' AS rule_code,
               CONCAT('birthday not a date, stored as blank: ', birthday_raw) AS detail
        FROM wrk_pet WHERE is_survivor AND birthday_raw IS NOT NULL AND birth_date IS NULL
        UNION ALL
        SELECT source_row, 'FLAGGED', 'P_APPROX_BIRTH', CONCAT('only month and year known: ', birthday_raw)
        FROM wrk_pet WHERE is_survivor AND birth_is_estimate
        UNION ALL
        SELECT w.source_row, 'FIXED', 'P_KG_CONVERTED', CONCAT(w.weight_raw, ' -> ', w.weight_lb, ' lb')
        FROM wrk_pet w JOIN wrk_pet s ON s.grp = w.grp AND s.is_survivor        -- the row whose weight was used
        WHERE LOWER(w.weight_raw) LIKE '%kg%' AND w.weight_lb IS NOT NULL AND (w.is_survivor OR s.weight_lb IS NULL)
        UNION ALL
        SELECT source_row, 'FLAGGED', 'P_BAD_WEIGHT', CONCAT('weight not understood: ', weight_raw)
        FROM wrk_pet WHERE is_survivor AND weight_raw IS NOT NULL AND weight_lb IS NULL
        UNION ALL
        SELECT source_row, 'FLAGGED', 'P_BAD_VAX_DATE', CONCAT('Rabies Exp: ', rabies_raw)
        FROM wrk_pet WHERE is_survivor AND rabies_raw IS NOT NULL AND LOWER(rabies_raw) <> 'n/a' AND rabies IS NULL
        UNION ALL
        SELECT source_row, 'FLAGGED', 'P_BAD_VAX_DATE', CONCAT('Distemper Exp: ', distemper_raw)
        FROM wrk_pet WHERE is_survivor AND distemper_raw IS NOT NULL AND LOWER(distemper_raw) <> 'n/a' AND distemper IS NULL
        UNION ALL
        SELECT source_row, 'FLAGGED', 'P_BAD_VAX_DATE', CONCAT('Bordetella Exp: ', bordetella_raw)
        FROM wrk_pet WHERE is_survivor AND bordetella_raw IS NOT NULL AND LOWER(bordetella_raw) <> 'n/a' AND bordetella IS NULL
    ) f;
END //

-- ---------------------------------------------------------------- bookings, booking pets, payments
CREATE PROCEDURE sp_migrate_bookings(IN p_run INT, IN p_cutover DATE)
BEGIN
    DECLARE v_max_date DATE DEFAULT DATE_ADD(p_cutover, INTERVAL 1 YEAR);
    DELETE FROM wrk_booking;
    DELETE FROM wrk_booking_pet;

    -- 1. parse every row; row_hash fingerprints the whole row to find copy-pasted duplicates
    INSERT INTO wrk_booking (source_row, row_hash, legacy_no, start_d, end_raw, end_d, client_id, service_id,
                             service_unit, staff_id, qty_raw, qty, price, total, is_paid, paid_raw, paid_on,
                             method, method_raw, status, status_raw)
    SELECT b.source_row,
           SHA2(CONCAT_WS(CHAR(31), b.booking_no, b.start_date, b.end_date, b.client, b.client_phone, b.pets,
                          b.service, b.sitter, b.qty, b.price, b.total, b.paid, b.paid_date, b.method,
                          b.status, b.notes), 256),
           LEFT(fn_clean(b.booking_no), 12), fn_parse_date(b.start_date), fn_clean(b.end_date), fn_parse_date(b.end_date),
           cp.client_id, sv.service_id, sv.unit, st.staff_id,
           fn_clean(b.qty), IF(fn_clean(b.qty) REGEXP '^[0-9]+$', CAST(fn_clean(b.qty) AS UNSIGNED), NULL),
           fn_money(b.price), fn_money(b.total),
           COALESCE(yn.yes_no, FALSE), fn_clean(b.paid_date), fn_parse_date(b.paid_date),
           pm.method, fn_clean(b.method), ms.status, fn_clean(b.status)
    FROM stg_bookings b
    LEFT JOIN client_phone cp       ON cp.phone = fn_phone(b.client_phone)
    LEFT JOIN map_service m         ON m.legacy_text = fn_key(b.service)
    LEFT JOIN service sv            ON sv.code = m.service_code
    LEFT JOIN staff st              ON st.initials = fn_initials(b.sitter)
    LEFT JOIN map_yes_no yn         ON yn.legacy_text = fn_key(b.paid)
    LEFT JOIN map_payment_method pm ON pm.legacy_text = fn_key(b.method)
    LEFT JOIN map_status ms         ON ms.legacy_text = fn_key(b.status);

    -- 2. one row per pet name: 'Max & Bella', 'Max, Bella', 'max/bella', 'Max and Bella' -> Max | Bella
    INSERT IGNORE INTO wrk_booking_pet (source_row, name_key)
    SELECT b.source_row, LOWER(TRIM(j.pet_name))
    FROM stg_bookings b,
         JSON_TABLE(CONCAT('["', REPLACE(
                        REGEXP_REPLACE(REPLACE(TRIM(b.pets), '"', ''),
                                       '[[:space:]]*(,|&|/|\\+|\\band\\b)[[:space:]]*', ',', 1, 0, 'i'),
                        ',', '","'), '"]'),
                    '$[*]' COLUMNS (pet_name VARCHAR(60) PATH '$')) j
    WHERE TRIM(j.pet_name) <> '';
    UPDATE wrk_booking_pet bp
    JOIN wrk_booking b USING (source_row)
    JOIN pet p ON p.client_id = b.client_id AND LOWER(p.name) = bp.name_key
    SET bp.pet_id = p.pet_id, bp.species = p.species;

    -- 3. exact copies of an earlier row are merged into it
    UPDATE wrk_booking w
    JOIN (SELECT source_row, FIRST_VALUE(source_row) OVER (PARTITION BY row_hash ORDER BY source_row) AS first_row
          FROM wrk_booking) d USING (source_row)
    SET w.reject_rule = 'B_DUP_ROW', w.booking_id = d.first_row     -- booking_id holds "copy of row" for now
    WHERE d.first_row <> w.source_row;

    -- 4. rules, checked in this order; the first one that fails decides the reason
    UPDATE wrk_booking w JOIN stg_bookings s USING (source_row)
    SET w.reject_rule = CASE
        WHEN LOWER(fn_clean(s.client)) = 'test' OR fn_key(s.pets) = 'test'                THEN 'B_TEST'
        WHEN w.start_d IS NULL OR w.start_d NOT BETWEEN '2020-01-01' AND v_max_date
          OR (w.end_raw IS NOT NULL AND (w.end_d IS NULL OR w.end_d NOT BETWEEN '2020-01-01' AND v_max_date))
          OR (w.paid_raw IS NOT NULL AND w.paid_on IS NULL)                               THEN 'B_BAD_DATE'
        WHEN w.end_d < w.start_d                                                          THEN 'B_END_BEFORE_START'
        WHEN w.client_id IS NULL                                                          THEN 'B_UNKNOWN_CLIENT'
        WHEN w.service_id IS NULL                                                         THEN 'B_UNKNOWN_SERVICE'
        WHEN w.staff_id IS NULL                                                           THEN 'B_UNKNOWN_SITTER'
        WHEN w.price IS NULL OR w.price < 0                                               THEN 'B_BAD_PRICE'
        WHEN NOT EXISTS (SELECT 1 FROM wrk_booking_pet bp WHERE bp.source_row = w.source_row)
          OR EXISTS (SELECT 1 FROM wrk_booking_pet bp WHERE bp.source_row = w.source_row AND bp.pet_id IS NULL)
                                                                                          THEN 'B_UNKNOWN_PET'
        WHEN EXISTS (SELECT 1 FROM wrk_booking_pet bp JOIN service sv ON sv.service_id = w.service_id
                     WHERE bp.source_row = w.source_row
                       AND ((bp.species = 'Dog' AND NOT sv.allows_dogs) OR (bp.species = 'Cat' AND NOT sv.allows_cats)))
                                                                                          THEN 'B_SPECIES_SERVICE'
        WHEN w.status_raw IS NOT NULL AND w.status IS NULL                                THEN 'B_UNKNOWN_STATUS'
        WHEN (w.qty_raw IS NOT NULL AND COALESCE(w.qty, 0) = 0)
          OR (w.service_unit = 'night' AND w.qty IS NULL AND w.end_d IS NULL)             THEN 'B_BAD_QTY'
    END
    WHERE w.reject_rule IS NULL;

    UPDATE wrk_booking w JOIN stg_bookings s USING (source_row)
    SET w.reject_detail = LEFT(CASE w.reject_rule
        WHEN 'B_TEST'             THEN CONCAT('test row: client="', s.client, '" pets="', s.pets, '"')
        WHEN 'B_BAD_DATE'         THEN CONCAT('Date="', s.start_date, '" End="', s.end_date, '" Paid Date="', s.paid_date, '"')
        WHEN 'B_END_BEFORE_START' THEN CONCAT('Date=', w.start_d, ' End=', w.end_d)
        WHEN 'B_UNKNOWN_CLIENT'   THEN CONCAT('Client Phone="', s.client_phone, '" (', s.client, ') not in Clients')
        WHEN 'B_UNKNOWN_SERVICE'  THEN CONCAT('Service="', s.service, '" not in map_service')
        WHEN 'B_UNKNOWN_SITTER'   THEN CONCAT('Sitter="', s.sitter, '" not in Sitters')
        WHEN 'B_BAD_PRICE'        THEN CONCAT('Price="', s.price, '" is not a number')
        WHEN 'B_UNKNOWN_PET'      THEN CONCAT('Pet(s)="', s.pets, '" not all found for this client')
        WHEN 'B_SPECIES_SERVICE'  THEN CONCAT('Service="', s.service, '" is not offered for Pet(s)="', s.pets, '"')
        WHEN 'B_UNKNOWN_STATUS'   THEN CONCAT('Status="', s.status, '"')
        WHEN 'B_BAD_QTY'          THEN CONCAT('Nights/Visits="', s.qty, '"')
        WHEN 'B_DUP_ROW'          THEN CONCAT('exact copy of row ', w.booking_id)
    END, 255)
    WHERE w.reject_rule IS NOT NULL;

    -- 5. fill in what can be worked out, and log each fix
    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Bookings', source_row, 'FIXED', 'B_QTY_DERIVED', 'Nights/Visits blank: worked out from the dates'
    FROM wrk_booking WHERE reject_rule IS NULL AND qty IS NULL;
    UPDATE wrk_booking
    SET end_d = CASE WHEN service_unit = 'visit' THEN start_d
                     WHEN end_d IS NULL THEN DATE_ADD(start_d, INTERVAL qty DAY) ELSE end_d END
    WHERE reject_rule IS NULL;
    UPDATE wrk_booking
    SET qty = COALESCE(qty, IF(service_unit = 'night', DATEDIFF(end_d, start_d), 1))
    WHERE reject_rule IS NULL;

    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Bookings', source_row, 'FIXED', 'B_STATUS_INFERRED',
           IF(start_d >= p_cutover, 'Status blank: future date -> Scheduled', 'Status blank: past date -> Completed')
    FROM wrk_booking WHERE reject_rule IS NULL AND status IS NULL;
    UPDATE wrk_booking SET status = IF(start_d >= p_cutover, 'Scheduled', 'Completed')
    WHERE reject_rule IS NULL AND status IS NULL;

    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Bookings', source_row, 'FIXED', 'B_TOTAL_RECALC',
           CONCAT('Total ', COALESCE(total, 'blank'), ' replaced by ', qty, ' x ', price, ' = ', qty * price)
    FROM wrk_booking WHERE reject_rule IS NULL AND (total IS NULL OR total <> qty * price);

    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Bookings', source_row, 'FLAGGED', 'B_NIGHTS_MISMATCH',
           CONCAT(qty, ' nights typed, dates span ', DATEDIFF(end_d, start_d))
    FROM wrk_booking WHERE reject_rule IS NULL AND service_unit = 'night' AND qty <> DATEDIFF(end_d, start_d);

    -- 6. load
    UPDATE wrk_booking w
    JOIN (SELECT source_row, ROW_NUMBER() OVER (ORDER BY start_d, client_id, service_id, source_row) AS new_id
          FROM wrk_booking WHERE reject_rule IS NULL) r USING (source_row)
    SET w.booking_id = r.new_id;

    INSERT INTO booking (booking_id, client_id, service_id, staff_id, start_date, end_date, quantity, unit_price,
                         status, legacy_booking_no, legacy_source_row)
    SELECT booking_id, client_id, service_id, staff_id, start_d, end_d, qty, price, status, legacy_no, source_row
    FROM wrk_booking WHERE reject_rule IS NULL;

    INSERT INTO booking_pet (booking_id, pet_id, client_id)
    SELECT w.booking_id, bp.pet_id, w.client_id
    FROM wrk_booking w JOIN wrk_booking_pet bp USING (source_row)
    WHERE w.reject_rule IS NULL;

    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Bookings', source_row, 'FLAGGED', 'B_PAID_NOT_COMPLETED', CONCAT('marked paid but status is ', status)
    FROM wrk_booking WHERE reject_rule IS NULL AND is_paid AND status <> 'Completed';
    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Bookings', source_row, 'FLAGGED', 'B_UNKNOWN_METHOD', CONCAT('Method="', method_raw, '" stored as blank')
    FROM wrk_booking WHERE reject_rule IS NULL AND is_paid AND method_raw IS NOT NULL AND method IS NULL;
    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Bookings', source_row, 'FIXED', 'B_PAID_NO_DATE', 'paid with no Paid Date: end date used'
    FROM wrk_booking WHERE reject_rule IS NULL AND is_paid AND status = 'Completed' AND paid_on IS NULL;

    INSERT INTO payment (payment_id, booking_id, paid_on, amount, method)
    SELECT ROW_NUMBER() OVER (ORDER BY booking_id), booking_id, COALESCE(paid_on, end_d), qty * price, method
    FROM wrk_booking WHERE reject_rule IS NULL AND is_paid AND status = 'Completed';

    -- 7. exception log for rejected / merged rows
    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail, merged_into_row)
    SELECT p_run, 'Bookings', source_row, IF(reject_rule = 'B_DUP_ROW', 'MERGED', 'REJECTED'), reject_rule,
           reject_detail, IF(reject_rule = 'B_DUP_ROW', booking_id, NULL)
    FROM wrk_booking WHERE reject_rule IS NOT NULL;

    -- 8. loaded, but worth a human look
    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Bookings', b.legacy_source_row, 'FLAGGED', 'B_PRICE_NOT_LIST',
           CONCAT('charged ', b.unit_price, ', list price ', s.list_price)
    FROM booking b JOIN service s USING (service_id)
    WHERE b.unit_price <> s.list_price;

    INSERT INTO migration_exception (run_id, sheet, source_row, action, rule_code, detail)
    SELECT p_run, 'Bookings', b.legacy_source_row, 'FLAGGED', 'B_RABIES_NOT_CURRENT',
           LEFT(CONCAT('no current rabies record on ', b.start_date, ' for ',
                       GROUP_CONCAT(p.name ORDER BY p.name SEPARATOR ', ')), 255)
    FROM booking b
    JOIN booking_pet bp USING (booking_id)
    JOIN pet p ON p.pet_id = bp.pet_id
    LEFT JOIN pet_vaccination v ON v.pet_id = p.pet_id AND v.vaccine_id = 1
    WHERE b.status <> 'Cancelled' AND (v.expires_on IS NULL OR v.expires_on < b.start_date)
    GROUP BY b.booking_id, b.legacy_source_row, b.start_date;
END //

-- ---------------------------------------------------------------- row count + checksum of every table
CREATE PROCEDURE sp_table_fingerprint(OUT p_summary JSON)
BEGIN
    SELECT JSON_OBJECT(
        'staff',           JSON_ARRAY((SELECT COUNT(*) FROM staff),
                                      (SELECT BIT_XOR(CRC32(CONCAT_WS('|', staff_id, initials, first_name, last_name, hired_on, IFNULL(left_on, '-')))) FROM staff)),
        'service',         JSON_ARRAY((SELECT COUNT(*) FROM service),
                                      (SELECT BIT_XOR(CRC32(CONCAT_WS('|', service_id, code, name, unit, list_price, allows_dogs, allows_cats))) FROM service)),
        'client',          JSON_ARRAY((SELECT COUNT(*) FROM client),
                                      (SELECT BIT_XOR(CRC32(CONCAT_WS('|', client_id, first_name, last_name, phone, IFNULL(email, '-'),
                                              IFNULL(street, '-'), IFNULL(city, '-'), state, IFNULL(zip, '-'), client_since))) FROM client)),
        'client_phone',    JSON_ARRAY((SELECT COUNT(*) FROM client_phone),
                                      (SELECT BIT_XOR(CRC32(CONCAT_WS('|', phone, client_id, is_current))) FROM client_phone)),
        'pet',             JSON_ARRAY((SELECT COUNT(*) FROM pet),
                                      (SELECT BIT_XOR(CRC32(CONCAT_WS('|', pet_id, client_id, name, species, IFNULL(breed, '-'),
                                              IFNULL(birth_date, '-'), birth_date_is_estimate, IFNULL(weight_lb, '-'),
                                              IFNULL(sex, '-'), IFNULL(is_fixed, '-')))) FROM pet)),
        'pet_vaccination', JSON_ARRAY((SELECT COUNT(*) FROM pet_vaccination),
                                      (SELECT BIT_XOR(CRC32(CONCAT_WS('|', pet_id, vaccine_id, expires_on))) FROM pet_vaccination)),
        'booking',         JSON_ARRAY((SELECT COUNT(*) FROM booking),
                                      (SELECT BIT_XOR(CRC32(CONCAT_WS('|', booking_id, client_id, service_id, staff_id, start_date, end_date,
                                              quantity, unit_price, status, IFNULL(legacy_booking_no, '-'), legacy_source_row))) FROM booking)),
        'booking_pet',     JSON_ARRAY((SELECT COUNT(*) FROM booking_pet),
                                      (SELECT BIT_XOR(CRC32(CONCAT_WS('|', booking_id, pet_id, client_id))) FROM booking_pet)),
        'payment',         JSON_ARRAY((SELECT COUNT(*) FROM payment),
                                      (SELECT BIT_XOR(CRC32(CONCAT_WS('|', payment_id, booking_id, paid_on, amount, IFNULL(method, '-')))) FROM payment))
    ) INTO p_summary;
END //

-- ---------------------------------------------------------------- the whole migration
CREATE PROCEDURE sp_run_migration(IN p_cutover DATE)
BEGIN
    DECLARE v_run INT;
    DECLARE v_msg TEXT;
    DECLARE v_summary JSON;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        GET DIAGNOSTICS CONDITION 1 v_msg = MESSAGE_TEXT;
        ROLLBACK;                                   -- target tables go back to how they were
        UPDATE migration_run SET status = 'failed', error_message = v_msg, finished_at = NOW(3)
        WHERE run_id = v_run;
        RESIGNAL;
    END;

    INSERT INTO migration_run (cutover_date, started_at, status) VALUES (p_cutover, NOW(3), 'running');
    SET v_run = LAST_INSERT_ID();

    START TRANSACTION;
        DELETE FROM payment;
        DELETE FROM booking_pet;
        DELETE FROM booking;
        DELETE FROM pet_vaccination;
        DELETE FROM pet;
        DELETE FROM client_phone;
        DELETE FROM client;
        DELETE FROM service;
        DELETE FROM staff;

        CALL sp_migrate_staff(v_run);
        CALL sp_migrate_services(v_run);
        CALL sp_migrate_clients(v_run);
        CALL sp_migrate_pets(v_run);
        CALL sp_migrate_bookings(v_run, p_cutover);

        CALL sp_table_fingerprint(v_summary);
        UPDATE migration_run SET status = 'succeeded', finished_at = NOW(3), summary = v_summary
        WHERE run_id = v_run;
    COMMIT;

    SELECT run_id, status, TIMESTAMPDIFF(MICROSECOND, started_at, finished_at) / 1e6 AS seconds,
           (SELECT COUNT(*) FROM migration_exception e WHERE e.run_id = r.run_id) AS exceptions_logged
    FROM migration_run r WHERE run_id = v_run;
END //

DELIMITER ;
