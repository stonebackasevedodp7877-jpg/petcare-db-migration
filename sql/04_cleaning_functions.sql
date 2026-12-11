-- =============================================================================
-- 04_cleaning_functions.sql  -  small reusable functions that turn messy text into clean values.
-- Each one returns NULL when the text cannot be understood; the migration then decides whether
-- that means "reject the row" or "keep the row and flag it".
-- =============================================================================
USE petcare;

DROP FUNCTION IF EXISTS fn_clean;
DROP FUNCTION IF EXISTS fn_key;
DROP FUNCTION IF EXISTS fn_phone;
DROP FUNCTION IF EXISTS fn_email;
DROP FUNCTION IF EXISTS fn_parse_date;
DROP FUNCTION IF EXISTS fn_parse_month_year;
DROP FUNCTION IF EXISTS fn_money;
DROP FUNCTION IF EXISTS fn_weight_lb;
DROP FUNCTION IF EXISTS fn_proper;
DROP FUNCTION IF EXISTS fn_initials;

DELIMITER //

-- trim, turn tabs into spaces, squeeze repeated spaces; '' becomes NULL
CREATE FUNCTION fn_clean(s VARCHAR(255)) RETURNS VARCHAR(255) DETERMINISTIC NO SQL
BEGIN
    RETURN NULLIF(TRIM(REGEXP_REPLACE(COALESCE(s, ''), '[[:space:]]+', ' ')), '');
END //

-- lookup key for the map_* tables: cleaned and lower-case
CREATE FUNCTION fn_key(s VARCHAR(255)) RETURNS VARCHAR(255) DETERMINISTIC NO SQL
BEGIN
    RETURN LOWER(fn_clean(s));
END //

-- any US phone format -> 10 digits ('(504) 555-0123', '+1 504 555 0123', '504.555.0123')
CREATE FUNCTION fn_phone(s VARCHAR(255)) RETURNS CHAR(10) DETERMINISTIC NO SQL
BEGIN
    DECLARE d VARCHAR(255) DEFAULT REGEXP_REPLACE(COALESCE(s, ''), '[^0-9]', '');
    IF CHAR_LENGTH(d) = 11 AND LEFT(d, 1) = '1' THEN SET d = SUBSTRING(d, 2); END IF;
    RETURN IF(CHAR_LENGTH(d) = 10, d, NULL);
END //

-- lower-case e-mail if it looks valid, else NULL
CREATE FUNCTION fn_email(s VARCHAR(255)) RETURNS VARCHAR(100) DETERMINISTIC NO SQL
BEGIN
    DECLARE e VARCHAR(255) DEFAULT LOWER(fn_clean(s));
    RETURN IF(e REGEXP '^[a-z0-9._%+-]+@[a-z0-9.-]+[.][a-z]{2,}$', e, NULL);
END //

-- dates typed in any of the formats found in the workbook:
--   2025-03-04 | 3/4/2025 | 3/4/25 | 45720 (an Excel serial number that lost its date format)
-- impossible dates such as 11/31/2025 return NULL
CREATE FUNCTION fn_parse_date(s VARCHAR(255)) RETURNS DATE DETERMINISTIC NO SQL
BEGIN
    DECLARE t VARCHAR(255) DEFAULT fn_clean(s);
    DECLARE d DATE DEFAULT NULL;
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET d = NULL;
    IF t IS NULL THEN RETURN NULL; END IF;
    IF t REGEXP '^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}$' THEN
        SET d = STR_TO_DATE(t, '%Y-%m-%d');
    ELSEIF t REGEXP '^[0-9]{1,2}/[0-9]{1,2}/[0-9]{4}$' THEN
        SET d = STR_TO_DATE(t, '%m/%d/%Y');
    ELSEIF t REGEXP '^[0-9]{1,2}/[0-9]{1,2}/[0-9]{2}$' THEN
        SET d = STR_TO_DATE(t, '%m/%d/%y');
    ELSEIF t REGEXP '^[0-9]{5}$' THEN
        SET d = DATE_ADD('1899-12-30', INTERVAL CAST(t AS UNSIGNED) DAY);
    END IF;
    -- STR_TO_DATE accepts some impossible dates (e.g. day 31 in a 30-day month) in loose modes,
    -- so round-trip check: the parsed date must give back the same day and month
    IF d IS NOT NULL AND t REGEXP '/' AND
       (CAST(SUBSTRING_INDEX(t, '/', 1) AS UNSIGNED) <> MONTH(d) OR
        CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(t, '/', 2), '/', -1) AS UNSIGNED) <> DAY(d)) THEN
        SET d = NULL;
    END IF;
    RETURN d;
END //

-- 'Mar 2019' -> 2019-03-01 (used for birthdays where only month and year are known)
CREATE FUNCTION fn_parse_month_year(s VARCHAR(255)) RETURNS DATE DETERMINISTIC NO SQL
BEGIN
    DECLARE t VARCHAR(255) DEFAULT fn_clean(s);
    IF t REGEXP '^[A-Za-z]{3} [0-9]{4}$' THEN
        RETURN STR_TO_DATE(CONCAT('1 ', t), '%e %b %Y');
    END IF;
    RETURN NULL;
END //

-- '$1,250.00', '25', '25.0', '$25' -> 25.00 ; 'TBD', 'free?' -> NULL
CREATE FUNCTION fn_money(s VARCHAR(255)) RETURNS DECIMAL(9,2) DETERMINISTIC NO SQL
BEGIN
    DECLARE t VARCHAR(255) DEFAULT REPLACE(REPLACE(COALESCE(fn_clean(s), ''), '$', ''), ',', '');
    RETURN IF(t REGEXP '^-?[0-9]+([.][0-9]+)?$', CAST(t AS DECIMAL(9,2)), NULL);
END //

-- '45', '45 lbs', '45lb' -> 45.0 ; '20.4 kg' -> 45.0 (converted) ; anything else -> NULL
-- (TRIM() around REGEXP_SUBSTR works around a MySQL 8.0 quirk: CAST of a REGEXP_SUBSTR result to DECIMAL drops the decimals)
CREATE FUNCTION fn_weight_lb(s VARCHAR(255)) RETURNS DECIMAL(6,1) DETERMINISTIC NO SQL
BEGIN
    DECLARE t VARCHAR(255) DEFAULT LOWER(COALESCE(fn_clean(s), ''));
    DECLARE n DECIMAL(8,2);
    IF t REGEXP '^[0-9]+([.][0-9]+)? ?(lb|lbs)?$' THEN
        RETURN CAST(TRIM(REGEXP_SUBSTR(t, '[0-9]+([.][0-9]+)?')) AS DECIMAL(6,1));
    ELSEIF t REGEXP '^[0-9]+([.][0-9]+)? ?kg$' THEN
        SET n = CAST(TRIM(REGEXP_SUBSTR(t, '[0-9]+([.][0-9]+)?')) AS DECIMAL(8,2));
        RETURN ROUND(n * 2.20462, 1);
    END IF;
    RETURN NULL;
END //

-- 'JOHN SMITH' / 'john smith' -> 'John Smith'. Mixed-case text ('LeBlanc') is left as typed.
CREATE FUNCTION fn_proper(s VARCHAR(255)) RETURNS VARCHAR(255) DETERMINISTIC NO SQL
BEGIN
    DECLARE t VARCHAR(255) DEFAULT fn_clean(s);
    DECLARE result VARCHAR(255) DEFAULT '';
    DECLARE i INT DEFAULT 1;
    DECLARE ch VARCHAR(1);
    DECLARE start_word BOOLEAN DEFAULT TRUE;
    IF t IS NULL THEN RETURN NULL; END IF;
    IF BINARY t <> BINARY UPPER(t) AND BINARY t <> BINARY LOWER(t) THEN RETURN t; END IF;
    WHILE i <= CHAR_LENGTH(t) DO
        SET ch = SUBSTRING(t, i, 1);
        SET result = CONCAT(result, IF(start_word, UPPER(ch), LOWER(ch)));
        SET start_word = ch IN (' ', '-', '''');
        SET i = i + 1;
    END WHILE;
    RETURN result;
END //

-- sitter initials: 'J.D.', 'jd', 'JD ' -> 'JD'
CREATE FUNCTION fn_initials(s VARCHAR(255)) RETURNS VARCHAR(20) DETERMINISTIC NO SQL
BEGIN
    RETURN NULLIF(UPPER(REGEXP_REPLACE(COALESCE(s, ''), '[^A-Za-z]', '')), '');
END //

DELIMITER ;

-- quick self-test
SELECT fn_phone('+1 (504) 555-0123') AS phone, fn_email(' JANE.DOE@EXAMPLE.COM ') AS email,
       fn_parse_date('3/4/25') AS d1, fn_parse_date('45720') AS d2, fn_parse_date('11/31/2025') AS bad,
       fn_parse_month_year('Mar 2019') AS my, fn_money('$1,250.00') AS money, fn_weight_lb('20.4 kg') AS kg,
       fn_proper('  JOHN  SMITH ') AS proper, fn_proper('LeBlanc') AS kept, fn_initials('J.D.') AS initials;
