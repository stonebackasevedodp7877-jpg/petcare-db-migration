-- =============================================================================
-- 10_reports.sql  -  questions the owner could not answer easily from the old workbook
--   Run on the freshly migrated data (cutover 2026-12-01). Completed work ends in November 2026,
--   so year-over-year numbers compare January-November of each year.
-- =============================================================================
USE petcare;

-- Q1  Revenue by service, Jan-Nov 2025 vs Jan-Nov 2026 (completed bookings, amount billed)
SELECT s.code AS service,
       SUM(IF(YEAR(b.start_date) = 2025, b.amount, 0)) AS billed_2025,
       SUM(IF(YEAR(b.start_date) = 2026, b.amount, 0)) AS billed_2026,
       ROUND(100 * (SUM(IF(YEAR(b.start_date) = 2026, b.amount, 0)) / NULLIF(SUM(IF(YEAR(b.start_date) = 2025, b.amount, 0)), 0) - 1), 1)
           AS change_pct
FROM booking b JOIN service s ON s.service_id = b.service_id
WHERE b.status = 'Completed' AND MONTH(b.start_date) <= 11
GROUP BY s.code
WITH ROLLUP;

-- Q2  Money still owed for completed work: total, and the ten largest balances
SELECT COUNT(*) AS clients_who_owe, SUM(balance_due) AS total_owed
FROM v_client_balance WHERE balance_due > 0;

SELECT client_id, client, completed_bookings, billed, paid, balance_due, last_completed
FROM v_client_balance WHERE balance_due > 0
ORDER BY balance_due DESC, client_id LIMIT 10;

-- Q3  Sitter workload in 2026 (completed bookings)
SELECT st.initials AS sitter, CONCAT(st.first_name, ' ', st.last_name) AS name,
       COUNT(*) AS bookings,
       SUM(IF(s.unit = 'visit', b.quantity, 0)) AS visits,
       SUM(IF(s.unit = 'night', b.quantity, 0)) AS nights,
       SUM(b.amount) AS billed,
       ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 1) AS pct_of_bookings
FROM booking b
JOIN staff st  ON st.staff_id = b.staff_id
JOIN service s ON s.service_id = b.service_id
WHERE b.status = 'Completed' AND YEAR(b.start_date) = 2026
GROUP BY st.staff_id, st.initials, st.first_name, st.last_name
ORDER BY bookings DESC;

-- Q4  Scheduled December bookings with a vaccine problem: call these owners before the visit
SELECT COUNT(DISTINCT booking_id) AS bookings_at_risk, COUNT(DISTINCT pet_id) AS pets, COUNT(DISTINCT client_id) AS clients
FROM v_vaccine_alerts;

SELECT start_date, service, client, pet, vaccine, expires_on, problem
FROM v_vaccine_alerts ORDER BY start_date, client, pet, vaccine LIMIT 15;

-- Q5  Past bookings that went ahead while a pet's rabies record was not current
--     (found during the migration and logged as B_RABIES_NOT_CURRENT; the new sp_add_booking refuses these)
SELECT s.code AS service, COUNT(*) AS flagged_bookings,
       ROUND(100 * COUNT(*) / t.total, 1) AS pct_of_that_service
FROM migration_exception e
JOIN booking b ON b.legacy_source_row = e.source_row
JOIN service s ON s.service_id = b.service_id
JOIN (SELECT service_id, COUNT(*) AS total FROM booking GROUP BY service_id) t ON t.service_id = b.service_id
WHERE e.run_id = (SELECT MAX(run_id) FROM migration_run WHERE status = 'succeeded')
  AND e.rule_code = 'B_RABIES_NOT_CURRENT'
GROUP BY s.code, t.total
ORDER BY flagged_bookings DESC;

-- Q6  Where the clients live, and how much they booked in the last 12 months before cutover
SELECT COALESCE(c.city, '(no address)') AS city, COUNT(DISTINCT c.client_id) AS clients,
       COUNT(b.booking_id) AS completed_bookings_last_12m,
       COALESCE(SUM(b.amount), 0) AS billed_last_12m
FROM client c
LEFT JOIN booking b ON b.client_id = c.client_id AND b.status = 'Completed'
                   AND b.start_date >= '2025-12-01' AND b.start_date < '2026-12-01'
GROUP BY COALESCE(c.city, '(no address)')
ORDER BY clients DESC;

-- Q7  What the migration did with the messy rows (the data-quality summary for the owner)
SELECT sheet, action, COUNT(*) AS rows_affected, COUNT(DISTINCT rule_code) AS rules
FROM migration_exception
WHERE run_id = (SELECT MAX(run_id) FROM migration_run WHERE status = 'succeeded')
GROUP BY sheet, action
ORDER BY FIELD(sheet, 'Clients', 'Pets', 'Bookings'), FIELD(action, 'REJECTED', 'MERGED', 'FIXED', 'FLAGGED');
