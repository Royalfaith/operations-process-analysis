-- =====================================================================
-- Operations & Process Analysis: File 02 of 04
-- Import the flattened event log, build the cleaned event table, then
-- BUILD the case table (case_log) from the events in SQL.
-- The shipped data/processed/case_log.csv is the same table exported
-- for convenience (and as the Excel Data_Cleaned source); it is loaded
-- into case_log_staging only as a reference for reconciliation checks.
-- Requires MySQL 8.x.
--
-- SETUP (one time):
--   * MySQL Workbench, Server, Options: enable "Allow LOAD DATA LOCAL
--     INFILE" (or start the server with --local-infile=1).
--   * Edit the two file paths below to point at this repo's
--     data/processed/ folder on your machine.
--   * event_log.csv is the flattened XES event log (262,200 events).
--     Flattening kept, per event: case id, requested amount, registration
--     date (case attribute), event order, activity, lifecycle transition,
--     resource, timestamp. Events were sorted by timestamp within case
--     (original order breaks ties). Events with no org:resource in the
--     source (18,010) are labelled 'UNKNOWN'.
-- =====================================================================
USE operations_process;

-- Long cases have variant strings past MySQL's 1,024-byte default limit.
SET SESSION group_concat_max_len = 1000000;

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
--    * timestamps truncated to whole seconds (drop fractional + '+00:00')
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
-- 3. Build case_log FROM event_log (the preparation step, in SQL)
--    One row per application:
--    * outcome by priority Activated > Declined > Cancelled > Open
--    * duration = last event - first event, in days
--    * variant = full activity sequence ordered by event_index
--    * service_days_total = sum of START -> next COMPLETE durations
--      (next-event pairing within case+activity, same method as Q4)
--    * has_repeat_w = 1 if any W_ activity COMPLETEs more than once
--    * amount_band from requested amount (right-closed bands, as shipped)
-- ---------------------------------------------------------------------
WITH svc AS (
  SELECT case_id, activity, lifecycle, event_ts,
         LEAD(lifecycle) OVER w AS next_l,
         LEAD(event_ts)  OVER w AS next_ts
  FROM event_log
  WHERE is_work_item = 1 AND lifecycle IN ('START', 'COMPLETE')
  WINDOW w AS (PARTITION BY case_id, activity ORDER BY event_index)
),
service_totals AS (
  SELECT case_id,
         SUM(CASE WHEN lifecycle = 'START' AND next_l = 'COMPLETE'
                  THEN TIMESTAMPDIFF(SECOND, event_ts, next_ts) / 86400.0
                  ELSE 0 END) AS service_days_total
  FROM svc
  GROUP BY case_id
),
repeat_flags AS (
  SELECT case_id, MAX(n_completes > 1) AS has_repeat_w
  FROM (
    SELECT case_id, activity, COUNT(*) AS n_completes
    FROM event_log
    WHERE is_work_item = 1 AND lifecycle = 'COMPLETE'
    GROUP BY case_id, activity
  ) t
  GROUP BY case_id
),
case_agg AS (
  SELECT
    case_id,
    MIN(amount_req) AS amount_req,
    MIN(reg_date)   AS reg_date,
    MIN(event_ts)   AS start_ts,
    MAX(event_ts)   AS end_ts,
    TIMESTAMPDIFF(SECOND, MIN(event_ts), MAX(event_ts)) / 86400.0 AS duration_days,
    COUNT(*) AS n_events,
    COUNT(DISTINCT CASE WHEN resource <> 'UNKNOWN' THEN resource END) AS n_resources,
    SUM(activity = 'W_Nabellen offertes' AND lifecycle = 'START') AS n_nabellen_starts,
    MAX(activity = 'A_ACTIVATED') AS has_activated,
    MAX(activity = 'A_DECLINED')  AS has_declined,
    MAX(activity = 'A_CANCELLED') AS has_cancelled,
    GROUP_CONCAT(activity ORDER BY event_index SEPARATOR ' > ') AS variant
  FROM event_log
  GROUP BY case_id
)
INSERT INTO case_log (case_id, amount_req, amount_band, reg_date, start_ts, end_ts,
                      duration_days, outcome, n_events, n_resources, variant,
                      n_nabellen_starts, service_days_total, has_repeat_w)
SELECT
  c.case_id,
  c.amount_req,
  CASE WHEN c.amount_req <= 5000  THEN '<=5000'
       WHEN c.amount_req <= 10000 THEN '5000-10000'
       WHEN c.amount_req <= 20000 THEN '10000-20000'
       WHEN c.amount_req <= 30000 THEN '20000-30000'
       WHEN c.amount_req <= 50000 THEN '30000-50000'
       ELSE '>50000' END,
  c.reg_date,
  c.start_ts,
  c.end_ts,
  CAST(c.duration_days AS DECIMAL(12,4)),
  CASE WHEN c.has_activated THEN 'Approved (activated)'
       WHEN c.has_declined  THEN 'Declined'
       WHEN c.has_cancelled THEN 'Cancelled'
       ELSE 'Open (no terminal state)' END,
  c.n_events,
  c.n_resources,
  c.variant,
  c.n_nabellen_starts,
  CAST(COALESCE(s.service_days_total, 0) AS DECIMAL(12,4)),
  COALESCE(r.has_repeat_w, 0)
FROM case_agg c
LEFT JOIN service_totals s ON s.case_id = c.case_id
LEFT JOIN repeat_flags   r ON r.case_id = c.case_id;

-- ---------------------------------------------------------------------
-- 4. Data-quality checks (expected values from the published log stats)
-- ---------------------------------------------------------------------

-- Row counts: 262,200 events; 13,087 cases built and in the reference.
SELECT (SELECT COUNT(*) FROM event_log_staging) AS events_staging,
       (SELECT COUNT(*) FROM event_log)         AS events_cleaned,
       (SELECT COUNT(*) FROM case_log_staging)  AS cases_reference_csv,
       (SELECT COUNT(*) FROM case_log)          AS cases_built_in_sql;

-- Published coverage: 2011-10-01 to 2012-03-14.
SELECT MIN(event_ts) AS first_event, MAX(event_ts) AS last_event,
       COUNT(DISTINCT case_id) AS cases
FROM event_log;

-- Reconciliation, built table vs shipped reference CSV (all must be 0):
-- outcome mismatches:
SELECT COUNT(*) AS outcome_mismatches
FROM case_log c
JOIN case_log_staging s ON s.case_id = CAST(c.case_id AS CHAR)
WHERE c.outcome <> s.outcome;

-- variant mismatches:
SELECT COUNT(*) AS variant_mismatches
FROM case_log c
JOIN case_log_staging s ON s.case_id = CAST(c.case_id AS CHAR)
WHERE c.variant <> s.variant;

-- duration: max abs difference in days (expect < 0.001; second truncation
-- plus DECIMAL(12,4) rounding accounts for the tiny residue).
SELECT MAX(ABS(c.duration_days - CAST(s.duration_days AS DECIMAL(12,4)))) AS max_duration_diff_days
FROM case_log c
JOIN case_log_staging s ON s.case_id = CAST(c.case_id AS CHAR);

-- Lifecycle coverage (see METHODOLOGY.md):
--  * 45,137 W_ STARTs have no preceding SCHEDULE in their stream (direct
--    starts): their queue wait is unobservable, so Q4 waits cover the
--    26,233 SCHEDULEs that are followed by a START.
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
