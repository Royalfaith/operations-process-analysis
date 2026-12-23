-- =====================================================================
-- Operations & Process Analysis: File 03 of 04
-- Analysis queries Q1–Q14. Each result set is exported in
-- sql/results/ with the same numbering (e.g. Q4 -> 04_*.csv).
-- Requires MySQL 8.x (CTEs + window functions).
--
-- How to read this log (activity prefixes):
--   A_ application states (A_SUBMITTED, A_PREACCEPTED, A_DECLINED, ...)
--   O_ offer states       (O_CREATED, O_SENT, O_ACCEPTED, O_CANCELLED)
--   W_ work items with a lifecycle: SCHEDULE -> START -> COMPLETE
--         waiting time = START - SCHEDULE   (queue / scheduled delay)
--         service time = COMPLETE - START   (hands-on time)
-- Dutch W_ names translated:
--   W_Completeren aanvraag             complete the application
--   W_Nabellen incomplete dossiers     follow up incomplete files
--   W_Nabellen offertes                follow up / chase offers
--   W_Valideren aanvraag               validate the application
--   W_Afhandelen leads                 handle leads
--   W_Beoordelen fraude                assess fraud
--   W_Wijzigen contractgegevens        change contract details (scheduled only)
-- =====================================================================
USE operations_process;

-- =====================================================================
-- Q1. Funnel: cases reaching each application/offer stage
-- NOTE: counts are "cases that ever reach the stage". Offer stages loop
-- (O_SENT_BACK -> new O_CREATED), so stages are not perfectly nested:
-- A_APPROVED (2,246) exceeds O_ACCEPTED (2,243) by 3 cases, and the
-- 'pct_of_previous' column can show 100.1%. Read % of all cases instead.
-- =====================================================================
WITH reach AS (
  SELECT activity, COUNT(DISTINCT case_id) AS cases_reaching
  FROM event_log
  GROUP BY activity
),
stages AS (
  SELECT 1  AS ord, 'A_SUBMITTED'   AS stage_activity, 'Submitted'              AS stage_label UNION ALL
  SELECT 2,  'A_PARTLYSUBMITTED', 'Partly submitted' UNION ALL
  SELECT 3,  'A_PREACCEPTED',     'Pre-accepted'     UNION ALL
  SELECT 4,  'A_ACCEPTED',        'Application accepted' UNION ALL
  SELECT 5,  'A_FINALIZED',       'Finalized'        UNION ALL
  SELECT 6,  'O_CREATED',         'Offer created'    UNION ALL
  SELECT 7,  'O_SENT',            'Offer sent'       UNION ALL
  SELECT 8,  'O_ACCEPTED',        'Offer accepted'   UNION ALL
  SELECT 9,  'A_APPROVED',        'Approved'         UNION ALL
  SELECT 10, 'A_REGISTERED',      'Registered'       UNION ALL
  SELECT 11, 'A_ACTIVATED',       'Activated (success)'
)
SELECT s.stage_activity,
       s.stage_label,
       r.cases_reaching,
       ROUND(r.cases_reaching * 100.0 / (SELECT COUNT(*) FROM case_log), 2) AS pct_of_all_cases,
       ROUND(r.cases_reaching * 100.0 / LAG(r.cases_reaching) OVER (ORDER BY s.ord), 1) AS pct_of_previous_stage
FROM stages s
JOIN reach r ON r.activity = s.stage_activity
ORDER BY s.ord;

-- =====================================================================
-- Q2. Outcome mix (labelled by the rule in 01/02)
-- =====================================================================
SELECT outcome,
       COUNT(*) AS cases,
       ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS pct_of_cases
FROM case_log
GROUP BY outcome
ORDER BY cases DESC;

-- =====================================================================
-- Q3. Lead time by outcome (days, first -> last event of the case)
-- WARNING: this is duration-to-last-event, not duration-to-decision.
-- Q14 shows the post-decision tail is seconds-to-minutes, so the two
-- are numerically near-identical here: check before reusing elsewhere.
-- Also: 'Open' cases are right-censored (still running at log end).
-- =====================================================================
WITH ranked AS (
  SELECT outcome, duration_days,
         ROW_NUMBER() OVER (PARTITION BY outcome ORDER BY duration_days) AS rn,
         COUNT(*)     OVER (PARTITION BY outcome) AS cnt
  FROM case_log
)
SELECT outcome,
       COUNT(*) AS cases,
       ROUND(AVG(duration_days), 3) AS mean_days,
       ROUND(AVG(CASE WHEN rn IN ((cnt + 1) DIV 2, (cnt + 2) DIV 2) THEN duration_days END), 3) AS median_days,
       ROUND(AVG(CASE WHEN rn = CEIL(0.9 * cnt) THEN duration_days END), 3) AS p90_days,
       ROUND(MAX(duration_days), 2) AS max_days
FROM ranked
GROUP BY outcome
ORDER BY cases DESC;

-- =====================================================================
-- Q4. Waiting vs service time per work activity (next-event pairing)
-- Waiting: each SCHEDULE pairs with the next START in the same
-- case+activity (SCHEDULE/START) stream. Service: each START pairs
-- with the next COMPLETE in the same (START/COMPLETE) stream.
-- Do NOT pair by rank (k-th SCHEDULE with k-th START): when direct
-- STARTs interleave (45,137 of 71,376 STARTs have no SCHEDULE), ranks
-- drift and the pairing produces negative waits (2,189 of them when
-- this logic was replicated). Next-event pairing cannot go negative
-- because events are time-ordered within each stream.
-- Coverage: 26,233 of 26,318 SCHEDULEs are followed by a START in
-- their stream; 71,371 of 71,376 STARTs are followed by a COMPLETE.
-- HEADLINE: every W_ activity's measured service time is minutes,
-- while waits run to days. W_Nabellen offertes waits are bimodal
-- (55% immediate, about 40% scheduled 3-14 days out; METHODOLOGY.md).
-- =====================================================================
WITH ev_wait AS (
  SELECT case_id, activity, lifecycle, event_ts,
         LEAD(lifecycle) OVER w AS next_l,
         LEAD(event_ts)  OVER w AS next_ts
  FROM event_log
  WHERE is_work_item = 1 AND lifecycle IN ('SCHEDULE', 'START')
  WINDOW w AS (PARTITION BY case_id, activity ORDER BY event_index)
),
waits AS (
  SELECT activity,
         TIMESTAMPDIFF(SECOND, event_ts, next_ts) / 86400.0 AS wait_days
  FROM ev_wait
  WHERE lifecycle = 'SCHEDULE' AND next_l = 'START'
),
ev_svc AS (
  SELECT case_id, activity, lifecycle, event_ts,
         LEAD(lifecycle) OVER w AS next_l,
         LEAD(event_ts)  OVER w AS next_ts
  FROM event_log
  WHERE is_work_item = 1 AND lifecycle IN ('START', 'COMPLETE')
  WINDOW w AS (PARTITION BY case_id, activity ORDER BY event_index)
),
services AS (
  SELECT activity,
         TIMESTAMPDIFF(SECOND, event_ts, next_ts) / 86400.0 AS service_days
  FROM ev_svc
  WHERE lifecycle = 'START' AND next_l = 'COMPLETE'
),
wait_agg AS (
  SELECT activity, wait_days,
         ROW_NUMBER() OVER (PARTITION BY activity ORDER BY wait_days) AS rn,
         COUNT(*)     OVER (PARTITION BY activity) AS cnt
  FROM waits
),
svc_agg AS (
  SELECT activity, service_days,
         ROW_NUMBER() OVER (PARTITION BY activity ORDER BY service_days) AS rn,
         COUNT(*)     OVER (PARTITION BY activity) AS cnt
  FROM services
),
wait_stats AS (
  SELECT activity,
         COUNT(*) AS wait_n,
         ROUND(AVG(wait_days), 4) AS wait_mean_days,
         ROUND(AVG(CASE WHEN rn IN ((cnt + 1) DIV 2, (cnt + 2) DIV 2) THEN wait_days END), 4) AS wait_median_days,
         ROUND(AVG(CASE WHEN rn = CEIL(0.9 * cnt) THEN wait_days END), 4) AS wait_p90_days
  FROM wait_agg GROUP BY activity
),
svc_stats AS (
  SELECT activity,
         COUNT(*) AS service_n,
         ROUND(AVG(service_days), 4) AS service_mean_days,
         ROUND(AVG(CASE WHEN rn IN ((cnt + 1) DIV 2, (cnt + 2) DIV 2) THEN service_days END), 4) AS service_median_days,
         ROUND(AVG(CASE WHEN rn = CEIL(0.9 * cnt) THEN service_days END), 4) AS service_p90_days
  FROM svc_agg GROUP BY activity
)
SELECT w.activity,
       w.wait_n, w.wait_mean_days, w.wait_median_days, w.wait_p90_days,
       s.service_n, s.service_mean_days, s.service_median_days, s.service_p90_days
FROM wait_stats w
JOIN svc_stats s ON s.activity = w.activity
ORDER BY w.wait_mean_days DESC;

-- =====================================================================
-- Q5. Top process variants (full activity sequences, from case_log)
-- Headline: 4,366 distinct variants; top-10 cover 49.3% of cases, but
-- the most common APPROVED journey occurs only 7 times (0.3%).
-- =====================================================================
SELECT variant,
       COUNT(*) AS cases,
       ROUND(COUNT(*) * 100.0 / (SELECT COUNT(*) FROM case_log), 2) AS pct_of_cases
FROM case_log
GROUP BY variant
ORDER BY cases DESC
LIMIT 15;

-- Most common approved journey (the success path is unstructured):
SELECT variant, COUNT(*) AS cases
FROM case_log
WHERE outcome = 'Approved (activated)'
GROUP BY variant
ORDER BY cases DESC
LIMIT 1;

-- =====================================================================
-- Q6. Rework: cases where the same work activity COMPLETES more than once
-- =====================================================================
WITH completions AS (
  SELECT case_id, activity, COUNT(*) AS n_completes
  FROM event_log
  WHERE is_work_item = 1 AND lifecycle = 'COMPLETE'
  GROUP BY case_id, activity
)
SELECT activity,
       COUNT(*) AS cases_with_repeat,
       ROUND(COUNT(*) * 100.0 / (SELECT COUNT(*) FROM case_log), 2) AS pct_of_all_cases,
       MAX(n_completes) AS max_repeats_in_a_case
FROM completions
WHERE n_completes > 1
GROUP BY activity
ORDER BY cases_with_repeat DESC;

-- =====================================================================
-- Q7a. Offer-chasing loops per case (W_Nabellen offertes STARTs)
-- =====================================================================
SELECT n_nabellen_starts AS nabellen_starts_per_case,
       COUNT(*) AS cases
FROM case_log
WHERE n_nabellen_starts > 0
GROUP BY n_nabellen_starts
ORDER BY n_nabellen_starts;

-- =====================================================================
-- Q7b. Offer-stage duration by outcome (first O_SENT -> last event)
-- The offer stage is the longest stage for approved cases (median 13.8 days
-- from first O_SENT to last event). Part of this elapsed time may be
-- applicant response time, which the log cannot separate from internal delay.
-- =====================================================================
WITH first_sent AS (
  SELECT case_id, MIN(event_ts) AS sent_ts
  FROM event_log
  WHERE activity = 'O_SENT'
  GROUP BY case_id
),
offer_cases AS (
  SELECT c.outcome,
         TIMESTAMPDIFF(SECOND, f.sent_ts, c.end_ts) / 86400.0 AS offer_days
  FROM case_log c
  JOIN first_sent f ON f.case_id = c.case_id
),
ranked AS (
  SELECT outcome, offer_days,
         ROW_NUMBER() OVER (PARTITION BY outcome ORDER BY offer_days) AS rn,
         COUNT(*)     OVER (PARTITION BY outcome) AS cnt
  FROM offer_cases
)
SELECT outcome,
       COUNT(*) AS cases,
       ROUND(AVG(offer_days), 3) AS mean_days,
       ROUND(AVG(CASE WHEN rn IN ((cnt + 1) DIV 2, (cnt + 2) DIV 2) THEN offer_days END), 3) AS median_days,
       ROUND(AVG(CASE WHEN rn = CEIL(0.9 * cnt) THEN offer_days END), 3) AS p90_days
FROM ranked
GROUP BY outcome
ORDER BY cases DESC;

-- =====================================================================
-- Q8. Outcome mix by requested-amount band (non-monotonic!)
-- Approval rises from 8.8% (<=5000) to 25.3% (20000-30000), then falls.
-- The >50000 band has only 88 cases (4 approvals): report it, but do
-- not over-conclude from it.
-- =====================================================================
SELECT amount_band,
       COUNT(*) AS cases,
       ROUND(AVG(outcome = 'Approved (activated)') * 100, 1) AS pct_approved,
       ROUND(AVG(outcome = 'Declined') * 100, 1) AS pct_declined,
       ROUND(AVG(outcome = 'Cancelled') * 100, 1) AS pct_cancelled,
       ROUND(AVG(outcome = 'Open (no terminal state)') * 100, 1) AS pct_open
FROM case_log
GROUP BY amount_band
ORDER BY MIN(amount_req);

-- =====================================================================
-- Q9. How fast are declines? (duration buckets for Declined cases)
-- 61.7% within 1 hour; but 10.4% take >7 days (slow declines after work).
-- =====================================================================
SELECT CASE
         WHEN duration_days <= 1/24 THEN '<=1 hour'
         WHEN duration_days <= 1    THEN '1 hour-1 day'
         WHEN duration_days <= 7    THEN '1-7 days'
         WHEN duration_days <= 30   THEN '7-30 days'
         ELSE '>30 days'
       END AS time_to_decline,
       COUNT(*) AS declines,
       ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 1) AS pct_of_declines
FROM case_log
WHERE outcome = 'Declined'
GROUP BY time_to_decline
ORDER BY MIN(duration_days);

-- =====================================================================
-- Q10a. Resource workload (112 = system; UNKNOWN = not recorded)
-- =====================================================================
SELECT CASE WHEN resource = '112' THEN '112 (system/automated)'
            WHEN resource = 'UNKNOWN' THEN 'UNKNOWN (not recorded in log)'
            ELSE resource END AS resource_label,
       COUNT(*) AS events,
       COUNT(DISTINCT case_id) AS cases_touched,
       COUNT(DISTINCT activity) AS activities
FROM event_log
GROUP BY resource_label
ORDER BY events DESC;

-- =====================================================================
-- Q10b. How many distinct resources touch a case? (handoffs; excl. UNKNOWN)
-- =====================================================================
SELECT n_resources AS resources_per_case, COUNT(*) AS cases
FROM case_log
GROUP BY n_resources
ORDER BY n_resources;

-- =====================================================================
-- Q11. Calendar effect: submissions vs work-item events by weekday
-- Sunday: 1,153 submissions but only 202 work events: the process pauses.
-- =====================================================================
SELECT DAYNAME(event_ts) AS weekday,
       SUM(activity = 'A_SUBMITTED') AS submissions,
       SUM(is_work_item = 1 AND lifecycle IN ('START','COMPLETE')) AS work_item_events
FROM event_log
GROUP BY weekday
ORDER BY FIELD(weekday, 'Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday');

-- =====================================================================
-- Q12. Weekly trend + right-censoring check
-- Volume is stable (~500-740 starts/week). %closed falls toward the log
-- end (71% in the last week) purely because recent cases are still
-- running: do not read late-cohort durations at face value.
-- Week start = Monday of the registration week (MySQL 8 idiom).
-- =====================================================================
SELECT DATE_SUB(DATE(start_ts), INTERVAL WEEKDAY(start_ts) DAY) AS week_start,
       COUNT(*) AS started,
       ROUND(AVG(outcome <> 'Open (no terminal state)') * 100, 2) AS pct_closed,
       ROUND(AVG(duration_days), 2) AS mean_duration_days
FROM case_log
GROUP BY week_start
ORDER BY week_start;

-- =====================================================================
-- Q13. Touch time vs lead time by outcome
-- service_days_total = sum of START -> next COMPLETE times per case (Q4 method).
-- Approved cases: median lead 14.49 days vs median hands-on 0.049 days
-- (0.34%). Lead time is waiting, not working.
-- CAVEAT: START->COMPLETE values near zero suggest system click-logging
-- rather than true effort; treat touch time as a lower bound on effort.
-- =====================================================================
WITH ranked AS (
  SELECT outcome, duration_days, service_days_total,
         ROW_NUMBER() OVER (PARTITION BY outcome ORDER BY duration_days) AS rn_d,
         ROW_NUMBER() OVER (PARTITION BY outcome ORDER BY service_days_total) AS rn_s,
         COUNT(*) OVER (PARTITION BY outcome) AS cnt
  FROM case_log
)
SELECT outcome,
       COUNT(*) AS cases,
       ROUND(AVG(duration_days), 4) AS mean_lead_days,
       ROUND(AVG(CASE WHEN rn_d IN ((cnt + 1) DIV 2, (cnt + 2) DIV 2) THEN duration_days END), 4) AS median_lead_days,
       ROUND(AVG(service_days_total), 4) AS mean_service_days,
       ROUND(AVG(CASE WHEN rn_s IN ((cnt + 1) DIV 2, (cnt + 2) DIV 2) THEN service_days_total END), 4) AS median_service_days
FROM ranked
GROUP BY outcome
ORDER BY CASE outcome WHEN 'Approved (activated)' THEN 1 WHEN 'Cancelled' THEN 2
                      WHEN 'Declined' THEN 3 ELSE 4 END;

-- =====================================================================
-- Q14. Work logged AFTER the decision event, and how long the tail lasts
-- Finding: 55.1% of Declined and 76.7% of Cancelled cases log completions
-- after the A_DECLINED / A_CANCELLED event (admin closing of open items),
-- BUT the tail is seconds-to-minutes (median 0.000 days; ~0% exceed
-- 1 day). So duration-to-last-event ~= duration-to-decision here.
-- After A_ACTIVATED the trailing events are same-millisecond system
-- bursts (A_APPROVED/A_REGISTERED logged after A_ACTIVATED in 659 cases)
-- plus in-flight items completing seconds later: a logging artefact,
-- not post-approval work.
-- =====================================================================
WITH first_term AS (
  SELECT case_id, MIN(event_index) AS term_idx
  FROM event_log
  WHERE activity IN ('A_DECLINED', 'A_CANCELLED', 'A_ACTIVATED')
  GROUP BY case_id
),
term_evt AS (
  SELECT t.case_id, t.term_idx, e.activity AS term_act, e.event_ts AS term_ts
  FROM first_term t
  JOIN event_log e ON e.case_id = t.case_id AND e.event_index = t.term_idx
)
SELECT t.term_act AS terminal_activity,
       COUNT(DISTINCT t.case_id) AS cases_with_terminal_event,
       COUNT(DISTINCT CASE WHEN e.event_index > t.term_idx THEN e.case_id END) AS cases_with_events_after,
       COUNT(CASE WHEN e.event_index > t.term_idx THEN 1 END) AS events_after
FROM term_evt t
LEFT JOIN event_log e ON e.case_id = t.case_id
GROUP BY t.term_act;

-- Typical post-decision activities:
WITH first_term AS (
  SELECT case_id, MIN(event_index) AS term_idx
  FROM event_log
  WHERE activity IN ('A_DECLINED', 'A_CANCELLED', 'A_ACTIVATED')
  GROUP BY case_id
),
term_evt AS (
  SELECT t.case_id, t.term_idx, e.activity AS term_act
  FROM first_term t
  JOIN event_log e ON e.case_id = t.case_id AND e.event_index = t.term_idx
)
SELECT t.term_act AS after_terminal_activity, e.activity, COUNT(*) AS events
FROM term_evt t
JOIN event_log e ON e.case_id = t.case_id AND e.event_index > t.term_idx
GROUP BY t.term_act, e.activity
ORDER BY t.term_act, events DESC;
