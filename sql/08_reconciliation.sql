-- =============================================================================
-- 08_reconciliation.sql  -  prove that nothing was lost or changed by accident
--   R1  every source row is accounted for: loaded + merged + rejected = rows in the sheet
--   R2  every booking row ends up in exactly one of those three places
--   R3  money: the totals typed in the workbook + the logged corrections = the new booking amounts
--   R4  field by field: each loaded booking still has the source row's client, date, service,
--       sitter and price (re-read from the raw text, independently of the migration code path)
--   R5  per-client booking counts match between the sheet and the database
--   R6  integrity checks that must be zero
--   R7  re-run check: the last two runs produced identical tables (row counts + checksums)
-- =============================================================================
USE petcare;
SET @run = (SELECT MAX(run_id) FROM migration_run WHERE status = 'succeeded');

-- R1 ------------------------------------------------------------------------------------------
SELECT 'R1' AS chk, a.sheet, a.source_rows, a.loaded, COALESCE(e.merged, 0) AS merged,
       COALESCE(e.rejected, 0) AS rejected,
       IF(a.source_rows = a.loaded + COALESCE(e.merged, 0) + COALESCE(e.rejected, 0), 'PASS', 'FAIL') AS result
FROM (SELECT 'Clients' AS sheet, (SELECT COUNT(*) FROM stg_clients) AS source_rows, (SELECT COUNT(*) FROM client) AS loaded
      UNION ALL SELECT 'Pets', (SELECT COUNT(*) FROM stg_pets), (SELECT COUNT(*) FROM pet)
      UNION ALL SELECT 'Bookings', (SELECT COUNT(*) FROM stg_bookings), (SELECT COUNT(*) FROM booking)
      UNION ALL SELECT 'Sitters', (SELECT COUNT(*) FROM stg_sitters), (SELECT COUNT(*) FROM staff)
      UNION ALL SELECT 'Price List', (SELECT COUNT(*) FROM stg_price_list), (SELECT COUNT(*) FROM service)) a
LEFT JOIN (SELECT sheet, SUM(action = 'MERGED') AS merged, SUM(action = 'REJECTED') AS rejected
           FROM migration_exception WHERE run_id = @run GROUP BY sheet) e ON e.sheet = a.sheet;

-- source-row status for the Bookings sheet (used by R2-R5)
-- (a normal work table, because MySQL cannot read one TEMPORARY table twice in a query)
DROP TABLE IF EXISTS rec_booking_rows;
CREATE TABLE rec_booking_rows (PRIMARY KEY (source_row)) AS
SELECT s.source_row,
       (SELECT COUNT(*) FROM booking b WHERE b.legacy_source_row = s.source_row) AS times_loaded,
       (SELECT COUNT(*) FROM migration_exception e WHERE e.run_id = @run AND e.sheet = 'Bookings'
          AND e.source_row = s.source_row AND e.action IN ('MERGED', 'REJECTED')) AS times_set_aside
FROM stg_bookings s;

SELECT 'R2..R6' AS chk, check_name, expected, actual, IF(expected = actual, 'PASS', 'FAIL') AS result
FROM (
    -- R2
    SELECT 'R2 booking rows not loaded and not set aside' AS check_name, 0 AS expected,
           (SELECT COUNT(*) FROM rec_booking_rows WHERE times_loaded + times_set_aside = 0) AS actual
    UNION ALL
    SELECT 'R2 booking rows counted twice', 0,
           (SELECT COUNT(*) FROM rec_booking_rows WHERE times_loaded + times_set_aside > 1)
    -- R3: dollars
    UNION ALL
    SELECT 'R3 typed Total + logged corrections = booking amounts ($)',
           (SELECT SUM(fn_money(s.total)) FROM stg_bookings s JOIN booking b ON b.legacy_source_row = s.source_row)
         + (SELECT COALESCE(SUM(b.amount - COALESCE(fn_money(s.total), 0)), 0)
            FROM migration_exception e
            JOIN stg_bookings s ON s.source_row = e.source_row
            JOIN booking b ON b.legacy_source_row = e.source_row
            WHERE e.run_id = @run AND e.rule_code = 'B_TOTAL_RECALC'),
           (SELECT SUM(amount) FROM booking)
    UNION ALL
    SELECT 'R3 rows marked paid in the sheet = payments loaded',
           (SELECT COUNT(*) FROM stg_bookings s JOIN booking b ON b.legacy_source_row = s.source_row
            JOIN map_yes_no y ON y.legacy_text = fn_key(s.paid) AND y.yes_no),
           (SELECT COUNT(*) FROM payment)
    UNION ALL
    SELECT 'R3 payments total = amounts of the paid bookings ($)',
           (SELECT SUM(b.amount) FROM booking b WHERE EXISTS (SELECT 1 FROM payment p WHERE p.booking_id = b.booking_id)),
           (SELECT SUM(amount) FROM payment)
    -- R4: re-read the raw text and compare with the loaded booking
    UNION ALL
    SELECT 'R4 loaded bookings whose client/date/service/sitter/price differ from the sheet', 0,
           (SELECT COUNT(*)
            FROM booking b
            JOIN stg_bookings s ON s.source_row = b.legacy_source_row
            JOIN service sv ON sv.service_id = b.service_id
            JOIN staff st ON st.staff_id = b.staff_id
            LEFT JOIN client_phone cp ON cp.phone = fn_phone(s.client_phone)
            LEFT JOIN map_service m ON m.legacy_text = fn_key(s.service)
            WHERE NOT (cp.client_id <=> b.client_id
                       AND fn_parse_date(s.start_date) <=> b.start_date
                       AND m.service_code <=> sv.code
                       AND fn_initials(s.sitter) <=> st.initials
                       AND fn_money(s.price) <=> b.unit_price))
    -- R5
    UNION ALL
    SELECT 'R5 clients whose booking count differs (sheet vs database)', 0,
           (SELECT COUNT(*) FROM (
                SELECT cp.client_id, COUNT(*) AS n
                FROM stg_bookings s JOIN rec_booking_rows r USING (source_row)
                JOIN client_phone cp ON cp.phone = fn_phone(s.client_phone)
                WHERE r.times_loaded = 1 GROUP BY cp.client_id) src
            LEFT JOIN (SELECT client_id, COUNT(*) AS n FROM booking GROUP BY client_id) tgt USING (client_id)
            WHERE NOT (src.n <=> tgt.n))
    -- R6
    UNION ALL
    SELECT 'R6 bookings with no pet', 0,
           (SELECT COUNT(*) FROM booking b WHERE NOT EXISTS (SELECT 1 FROM booking_pet bp WHERE bp.booking_id = b.booking_id))
    UNION ALL
    SELECT 'R6 booking pets that belong to another client', 0,
           (SELECT COUNT(*) FROM booking_pet bp JOIN pet p ON p.pet_id = bp.pet_id
            JOIN booking b ON b.booking_id = bp.booking_id WHERE p.client_id <> b.client_id)
    UNION ALL
    SELECT 'R6 bookings paid more than their amount', 0,
           (SELECT COUNT(*) FROM booking b JOIN (SELECT booking_id, SUM(amount) AS paid FROM payment GROUP BY booking_id) p
            USING (booking_id) WHERE p.paid > b.amount)
    UNION ALL
    SELECT 'R6 clients without a current phone in client_phone', 0,
           (SELECT COUNT(*) FROM client c WHERE NOT EXISTS
               (SELECT 1 FROM client_phone cp WHERE cp.client_id = c.client_id AND cp.is_current AND cp.phone = c.phone))
) checks;

-- R7: only meaningful once the migration has run at least twice
SELECT 'R7' AS chk, 'last two runs gave identical tables (row counts + checksums)' AS check_name,
       COUNT(*) AS runs_compared, COUNT(DISTINCT CAST(summary AS CHAR)) AS different_results,
       CASE WHEN COUNT(*) < 2 THEN 'SKIP (only one run so far)'
            WHEN COUNT(DISTINCT CAST(summary AS CHAR)) = 1 THEN 'PASS' ELSE 'FAIL' END AS result
FROM (SELECT summary FROM migration_run WHERE status = 'succeeded' ORDER BY run_id DESC LIMIT 2) last_two;

SELECT run_id, cutover_date, status, TIMESTAMPDIFF(MICROSECOND, started_at, finished_at) / 1e6 AS seconds,
       JSON_EXTRACT(summary, '$.booking') AS booking_rows_and_checksum
FROM migration_run ORDER BY run_id;

DROP TABLE rec_booking_rows;
