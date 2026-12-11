-- =============================================================================
-- 07_run_migration.sql  -  run the migration and show what happened to every row
-- The cutover date is the day the old workbook was frozen: bookings on or after it are "Scheduled".
-- =============================================================================
USE petcare;
CALL sp_run_migration('2026-12-01');

SET @run = (SELECT MAX(run_id) FROM migration_run WHERE status = 'succeeded');

SELECT sheet, action, rule_code, COUNT(*) AS `rows`
FROM migration_exception WHERE run_id = @run
GROUP BY sheet, action, rule_code
ORDER BY FIELD(sheet, 'Clients', 'Pets', 'Bookings'), FIELD(action, 'REJECTED', 'MERGED', 'FIXED', 'FLAGGED'), rule_code;
