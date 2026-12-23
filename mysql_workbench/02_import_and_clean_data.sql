-- =====================================================================
-- Operations & Process Analysis — File 02 of 04
-- Import the flattened event log + case log, build the cleaned tables,
-- and run data-quality checks.
--
-- SETUP (one time):
--   * MySQL Workbench -> Server -> Options -> set "Allow LOAD DATA LOCAL
--     INFILE" ON, or start the server with --local-infile=1.
--   * Edit the two file paths below to point at this repo's
--     data/processed/ folder on your machine.
--   * event_log.csv and case_log.csv are the flattened extracts of the
--     raw XES log (data/raw/BPI_Challenge_2012.xes.gz). The XES -> CSV
--     flattening keeps, per event: case id, requested amount,
--     registration date (case attribute), event order, activity,
--     lifecycle transition, resource, timestamp. Events were sorted by
--     timestamp within case (original order breaks ties). Events with
--     no org:resource in the source (18,010) are labelled 'UNKNOWN'.
-- =====================================================================
USE operations_process;

-- ---------------------------------------------------------------------
-- 1. Import staging tables
-- ---------------------------------------------------------------------
LOAD DATA LOCAL INFILE 'C:/path/to/operations-process-analysis/data/processed/event_log.csv'
INTO TABLE event_log_staging
FIELDS TERMINATED BY ',' ENCLOSED BY '"'
LINES TERMINATED BY '\n'
IGNORE 1 LINES
(case_id, amount_req, reg_date, event_index, activity, lifecycle, resource, event_ts);

LOAD DATA LOCAL INFILE 'C:/path/to/operations-process-analysis/data/processed/case_log.csv'
INTO TABLE case_log_staging
FIELDS TERMINATED BY ',' ENCLOSED BY '"'
LINES TERMINATED BY '\n'
IGNORE 1 LINES
(case_id, amount_req, reg_date, start_ts, end_ts, duration_days, outcome,
 n_events, n_resources, variant, n_nabellen_starts, service_days_total,
 amount_band, has_repeat_w);

-- ---------------------------------------------------------------------
-- 2. Build cleaned event log
--    * timestamps truncated to seconds (drop fractional + '+00:00')
--    * missing resource -> 'UNKNOWN'
-- ---------------------------------------------------------------------
INSERT INTO event_log (case_id, amount_req, reg_date, event_index, activity,
                       lifecycle, resource, event_ts)
SELECT
  CAST(case_id AS UNSIGNED),
  CAST(NULLIF(amount_req, '') AS DECIMAL(12,2)),
  CAST(LEFT(reg_date, 19) AS DATETIME),
  CAST(event_index AS UNSIGNED),
  activity,
  lifecycle,
  IF(resource IS NULL OR resource = '', 'UNKNOWN', resource),
  CAST(LEFT(event_ts, 19) AS DATETIME)
FROM event_log_staging;

-- ---------------------------------------------------------------------
-- 3. Build cleaned case log
--    has_repeat_w arrives as True/False text -> 1/0.
-- ---------------------------------------------------------------------
INSERT INTO case_log (case_id, amount_req, amount_band, reg_date, start_ts, end_ts,
                      duration_days, outcome, n_events, n_resources, variant,
                      n_nabellen_starts, service_days_total, has_repeat_w)
SELECT
  CAST(case_id AS UNSIGNED),
  CAST(NULLIF(amount_req, '') AS DECIMAL(12,2)),
  amount_band,
  CAST(LEFT(reg_date, 19) AS DATETIME),
  CAST(LEFT(start_ts, 19) AS DATETIME),
  CAST(LEFT(end_ts, 19) AS DATETIME),
  CAST(duration_days AS DECIMAL(12,4)),
  outcome,
  CAST(n_events AS UNSIGNED),
  CAST(n_resources AS UNSIGNED),
  variant,
  CAST(n_nabellen_starts AS UNSIGNED),
  CAST(service_days_total AS DECIMAL(12,4)),
  CASE WHEN LOWER(has_repeat_w) IN ('true', '1') THEN 1 ELSE 0 END
FROM case_log_staging;

-- ---------------------------------------------------------------------
-- 4. Data-quality checks (expected values from the published log stats)
-- ---------------------------------------------------------------------

-- Row counts: 262,200 events / 13,087 cases in both staging and cleaned.
SELECT (SELECT COUNT(*) FROM event_log_staging) AS events_staging,
       (SELECT COUNT(*) FROM event_log)         AS events_cleaned,
       (SELECT COUNT(*) FROM case_log_staging)  AS cases_staging,
       (SELECT COUNT(*) FROM case_log)          AS cases_cleaned;

-- Published coverage: 2011-10-01 to 2012-03-14; every case starts with A_SUBMITTED.
SELECT MIN(event_ts) AS first_event, MAX(event_ts) AS last_event,
       COUNT(DISTINCT case_id) AS cases
FROM event_log;

SELECT activity, lifecycle, COUNT(*) AS events
FROM event_log
WHERE activity LIKE 'W\_%'
GROUP BY activity, lifecycle
ORDER BY activity, lifecycle;

-- Lifecycle anomalies to be aware of (see README limitations):
--  * 45,137 W_ STARTs have no matching SCHEDULE (direct starts) -> their
--    queue wait is unobservable; Q4 waits cover scheduled items only.
--  * 1,040 COMPLETEs have no START; 79 SCHEDULEs never started;
--    3 STARTs never completed.
--  * 'W_Wijzigen contractgegevens' is SCHEDULEd 12 times, never started.
SELECT lifecycle, COUNT(*) AS events
FROM event_log
WHERE activity = 'W_Wijzigen contractgegevens'
GROUP BY lifecycle;

-- Resource coverage: '112' is the automated system; 'UNKNOWN' = not recorded.
SELECT CASE WHEN resource = '112' THEN '112 (system)'
            WHEN resource = 'UNKNOWN' THEN 'UNKNOWN (not recorded)'
            ELSE 'identified human resource' END AS resource_kind,
       COUNT(*) AS events,
       ROUND(COUNT(*) * 100.0 / (SELECT COUNT(*) FROM event_log), 1) AS pct_events
FROM event_log
GROUP BY resource_kind;

-- Check: case_log.outcome vs outcome re-derived from events must agree.
-- (Outcome rule: A_ACTIVATED > A_DECLINED > A_CANCELLED > Open.)
SELECT c.outcome AS outcome_in_case_log,
       CASE WHEN MAX(e.activity = 'A_ACTIVATED')  THEN 'Approved (activated)'
            WHEN MAX(e.activity = 'A_DECLINED')   THEN 'Declined'
            WHEN MAX(e.activity = 'A_CANCELLED')  THEN 'Cancelled'
            ELSE 'Open (no terminal state)' END AS outcome_from_events,
       COUNT(DISTINCT c.case_id) AS cases
FROM case_log c
JOIN event_log e ON e.case_id = c.case_id
GROUP BY c.outcome, outcome_from_events
ORDER BY cases DESC;
