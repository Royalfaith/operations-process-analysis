-- =====================================================================
-- Operations & Process Analysis — File 04 of 04
-- Reusable views. vw_case_summary and vw_case_outcomes are derived
-- from event_log alone and should reproduce the shipped case_log.csv
-- columns (outcome, n_events, n_resources, n_nabellen_starts,
-- has_repeat_w) — a built-in reconciliation check.
-- =====================================================================
USE operations_process;

-- Per-case summary straight from the event log.
DROP VIEW IF EXISTS vw_case_summary;
CREATE VIEW vw_case_summary AS
SELECT
  e.case_id,
  MIN(e.amount_req) AS amount_req,
  MIN(e.reg_date)   AS reg_date,
  MIN(e.event_ts)   AS start_ts,
  MAX(e.event_ts)   AS end_ts,
  TIMESTAMPDIFF(SECOND, MIN(e.event_ts), MAX(e.event_ts)) / 86400.0 AS duration_days,
  COUNT(*) AS n_events,
  COUNT(DISTINCT CASE WHEN e.resource <> 'UNKNOWN' THEN e.resource END) AS n_resources,
  SUM(e.activity = 'W_Nabellen offertes' AND e.lifecycle = 'START') AS n_nabellen_starts,
  MAX(CASE WHEN e.activity = 'A_ACTIVATED' THEN 1 ELSE 0 END) AS has_activated,
  MAX(CASE WHEN e.activity = 'A_DECLINED'  THEN 1 ELSE 0 END) AS has_declined,
  MAX(CASE WHEN e.activity = 'A_CANCELLED' THEN 1 ELSE 0 END) AS has_cancelled
FROM event_log e
GROUP BY e.case_id;

-- Outcome labelling (priority: Activated > Declined > Cancelled > Open).
DROP VIEW IF EXISTS vw_case_outcomes;
CREATE VIEW vw_case_outcomes AS
SELECT
  case_id,
  CASE WHEN has_activated = 1 THEN 'Approved (activated)'
       WHEN has_declined  = 1 THEN 'Declined'
       WHEN has_cancelled = 1 THEN 'Cancelled'
       ELSE 'Open (no terminal state)' END AS outcome
FROM vw_case_summary;

-- Reconciliation: rows where the shipped case_log disagrees with the
-- event-derived outcome. Expected: 0 rows.
SELECT c.case_id, c.outcome AS case_log_outcome, v.outcome AS event_derived_outcome
FROM case_log c
JOIN vw_case_outcomes v ON v.case_id = c.case_id
WHERE c.outcome <> v.outcome;

-- Funnel snapshot view (cases ever reaching each stage).
DROP VIEW IF EXISTS vw_funnel;
CREATE VIEW vw_funnel AS
SELECT s.stage_label,
       s.stage_activity,
       (SELECT COUNT(DISTINCT e.case_id) FROM event_log e
         WHERE e.activity = s.stage_activity) AS cases_reaching
FROM (
  SELECT 'Submitted'              AS stage_label, 'A_SUBMITTED'       AS stage_activity UNION ALL
  SELECT 'Partly submitted', 'A_PARTLYSUBMITTED' UNION ALL
  SELECT 'Pre-accepted',     'A_PREACCEPTED'     UNION ALL
  SELECT 'Application accepted', 'A_ACCEPTED'    UNION ALL
  SELECT 'Finalized',        'A_FINALIZED'       UNION ALL
  SELECT 'Offer created',    'O_CREATED'         UNION ALL
  SELECT 'Offer sent',       'O_SENT'            UNION ALL
  SELECT 'Offer accepted',   'O_ACCEPTED'        UNION ALL
  SELECT 'Approved',         'A_APPROVED'        UNION ALL
  SELECT 'Registered',       'A_REGISTERED'      UNION ALL
  SELECT 'Activated (success)', 'A_ACTIVATED'
) s;

-- Waiting/service statistics per work activity (same FIFO pairing as Q4).
DROP VIEW IF EXISTS vw_activity_performance;
CREATE VIEW vw_activity_performance AS
WITH sched AS (
  SELECT case_id, activity, event_ts,
         ROW_NUMBER() OVER (PARTITION BY case_id, activity ORDER BY event_index) AS rn
  FROM event_log WHERE is_work_item = 1 AND lifecycle = 'SCHEDULE'
),
starts AS (
  SELECT case_id, activity, event_ts,
         ROW_NUMBER() OVER (PARTITION BY case_id, activity ORDER BY event_index) AS rn
  FROM event_log WHERE is_work_item = 1 AND lifecycle = 'START'
),
completes AS (
  SELECT case_id, activity, event_ts,
         ROW_NUMBER() OVER (PARTITION BY case_id, activity ORDER BY event_index) AS rn
  FROM event_log WHERE is_work_item = 1 AND lifecycle = 'COMPLETE'
),
waits AS (
  SELECT s.activity, TIMESTAMPDIFF(SECOND, sc.event_ts, s.event_ts) / 86400.0 AS wait_days
  FROM starts s
  JOIN sched sc ON sc.case_id = s.case_id AND sc.activity = s.activity AND sc.rn = s.rn
),
services AS (
  SELECT s.activity, TIMESTAMPDIFF(SECOND, s.event_ts, c.event_ts) / 86400.0 AS service_days
  FROM starts s
  JOIN completes c ON c.case_id = s.case_id AND c.activity = s.activity AND c.rn = s.rn
)
SELECT w.activity,
       w.wait_n, w.wait_mean_days,
       s.service_n, s.service_mean_days
FROM (
  SELECT activity, COUNT(*) AS wait_n,
         AVG(wait_days) AS wait_mean_days
  FROM waits GROUP BY activity
) w
JOIN (
  SELECT activity, COUNT(*) AS service_n,
         AVG(service_days) AS service_mean_days
  FROM services GROUP BY activity
) s ON s.activity = w.activity;
