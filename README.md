# Operations & Process Analysis — Loan Application Process (BPI Challenge 2012)

![MySQL](https://img.shields.io/badge/MySQL-8-4479A1?style=flat-square&logo=mysql&logoColor=white)
![Excel](https://img.shields.io/badge/Excel-Dashboard-217346?style=flat-square&logo=microsoft-excel&logoColor=white)

A process-mining analysis of a real loan-application event log: **13,087 applications, 262,200 events, Oct 2011 – Mar 2012**, from a Dutch financial institution. The work is done in **MySQL Workbench SQL** (Q1–Q14) with a **formula-based Excel dashboard** — the same evidence is delivered three ways: SQL queries, exported result tables, and a live-formula workbook.

> **Source:** BPI Challenge 2012 event log — van Dongen, B.F. (2012), 4TU.ResearchData. DOI: [10.4121/uuid:3926db30-f712-4394-aebc-75976070e91f](https://doi.org/10.4121/uuid:3926db30-f712-4394-aebc-75976070e91f), licence: 4TU General Terms of Use. The raw file in `data/raw/` is a mirror copy of the official 4TU download (the 4TU server rate-limited the direct download); its contents were verified against the published log statistics (13,087 cases / 262,200 events / 24 activities / period). Flattened extracts used by the SQL are in `data/processed/`.

## Key discoveries (the short version)

1. **Lead time is waiting, not working.** Approved cases take a median **14.5 days** end-to-end, but a median of **0.05 days (~1 hour)** of measured hands-on time (START→COMPLETE) — **0.3%** of lead time. Staff speed is not the constraint; idle gaps between steps are.
2. **The bottleneck is the offer chase, not validation.** `W_Nabellen offertes` ("follow up offer") repeats up to **32 times in one case**. Its waits are bimodal: 55% start immediately, ~40% are scheduled **3–14 days** out (median ≈ 0 hides this). The offer stage alone has a median duration of **13.8 days** for approved cases. (If you see "~8 days service time" quoted for this activity elsewhere, that conflates SCHEDULE→COMPLETE dwell with service time; with lifecycle pairing, service is minutes.)
3. **Decline is fast and front-loaded.** **61.7%** of declines happen within 1 hour; the instant path `A_SUBMITTED → A_PARTLYSUBMITTED → A_DECLINED` alone is **26.2%** of all applications. But **10.4%** of declines take more than 7 days — work spent on files declined late.
4. **Pre-acceptance is the gate; cancellation is the silent loss after it.** All 5,720 cases that never reach `A_PREACCEPTED` are declined. Of pre-accepted cases, **38.1% are cancelled vs 26.0% declined** — only **30.5%** reach activation. Cancellations cluster in the completion and offer-chase stages (consistent with applicants dropping out while waiting, though the log records no reasons).
5. **Success is unstructured; failure is standardised.** There are **4,366 distinct process variants**. The commonest *declined* path covers 3,429 cases; the commonest *approved* journey occurs **7 times**. And **53.6%** of cases complete the same work activity more than once (rework loops).
6. **Bigger is not simply worse.** Approval rises with requested amount up to 20,000–30,000 (**8.8% → 25.3%**) then falls (**19.6%** at 30,000–50,000). The smallest requests are declined most (**73.7%**) — plausibly uneconomic to process. The >50,000 band has only 88 cases, too thin to conclude from.
7. **The process pauses on Sundays.** 1,153 applications are submitted on Sundays, but only **202 work-item events** are logged (vs ~27,000 on a weekday). Weekend submissions queue into Monday — the calendar is part of lead time.

![Lead time vs hands-on time](images/02_lead_time_vs_touch.png)

## Dataset and method

**Event log structure.** Each case is one loan application (`concept:name`), with case attributes *requested amount* and *registration date*. Each event carries an activity, a lifecycle transition, a resource and a timestamp:

| Prefix | Meaning | Examples |
|---|---|---|
| `A_` | Application states | `A_SUBMITTED`, `A_PREACCEPTED`, `A_APPROVED`, `A_DECLINED`, `A_CANCELLED`, `A_ACTIVATED` |
| `O_` | Offer states | `O_CREATED`, `O_SENT`, `O_ACCEPTED`, `O_SENT_BACK`, `O_CANCELLED` |
| `W_` | Work items (human work, with lifecycle) | `W_Valideren aanvraag` (validate application), `W_Nabellen offertes` (chase offer), `W_Completeren aanvraag` (complete application), `W_Nabellen incomplete dossiers`, `W_Afhandelen leads`, `W_Beoordelen fraude` |

**Outcome labelling** (applied identically in SQL and Excel): `Approved (activated)` if `A_ACTIVATED` occurs, else `Declined` if `A_DECLINED`, else `Cancelled` if `A_CANCELLED`, else `Open (no terminal state)`. Priority matters because successful cases log several A-states (approved → registered → activated), often in the same millisecond.

**Waiting vs service time.** For `W_` activities, *waiting* = SCHEDULE→START and *service* = START→COMPLETE, paired FIFO (k-th SCHEDULE ↔ k-th START, k-th START ↔ k-th COMPLETE) per case and activity — implemented in SQL Q4 with `ROW_NUMBER()` rank joins. Two measurement limits follow from the log itself:

- **45,137 STARTs (63%) have no SCHEDULE** (direct starts). Their queue wait is unobservable, so waiting statistics cover scheduled items only (26,318 SCHEDULEs).
- **START→COMPLETE times are minutes** for every activity, which indicates system click-logging rather than true effort. Service time is therefore a **lower bound** on hands-on effort — the "0.3% hands-on" headline should be read as "measured touch time is negligible next to elapsed time", not as a precise effort account.

**Lead time** is first→last event per case. Q14 checks the obvious objection — work logged *after* the decision event: 55.1% of declined and 76.7% of cancelled cases do log completions after `A_DECLINED`/`A_CANCELLED` (admin closing of open items, e.g. `W_Afhandelen leads` completes after decline in 2,234 cases), **but the tail is seconds-to-minutes (median 0.000 days; ~0% exceed 1 day)**. So duration-to-last-event ≈ duration-to-decision in this log. (After `A_ACTIVATED`, trailing events are same-millisecond system bursts — A_APPROVED/A_REGISTERED logged after activation in 659 cases — a logging artefact, not post-approval work.)

**Flattening.** `data/processed/event_log.csv` (262,200 rows) and `case_log.csv` (13,087 rows) are the XES log flattened to tables — events sorted by timestamp within case, original order breaking ties; the 18,010 events with no `org:resource` in the source are labelled `UNKNOWN`. `case_log` adds per-case outcome, duration, variant string, offer-chase count, repeat-work flag and summed service time. MySQL Workbench re-derives the outcome from events alone in `04_create_views.sql` as a reconciliation check (0 mismatches expected).

## Findings in detail

### 1. The funnel: most applications die at the gate, most survivors die waiting

![Funnel](images/01_funnel.png)

| Stage | Cases reaching | % of all cases |
|---|---:|---:|
| Submitted | 13,087 | 100.0 |
| Pre-accepted | 7,367 | 56.3 |
| Application accepted | 5,113 | 39.1 |
| Offer created / sent | 5,015 | 38.3 |
| Offer accepted | 2,243 | 17.1 |
| Approved & activated | 2,246 | 17.2 |

(Counts are "cases that ever reach the stage"; offer stages loop — offers can be sent back and re-issued — so stages are not perfectly nested: approved exceeds offer-accepted by 3 cases.)

Every case that never reaches pre-acceptance (5,720) is declined — screening happens at/before that gate, mostly instantly. After the gate, the losses change character: of pre-accepted cases, 30.5% are approved, 26.0% declined, **38.1% cancelled**. The last recorded activity before `A_CANCELLED` is usually `W_Completeren aanvraag` (1,120 cases), `W_Nabellen offertes` (788) or `O_CANCELLED` (767) — i.e. files vanish during completion/offer handling, not during assessment. The log cannot prove *why* (applicant withdrawal? unanswered chases expiring?), but it rules out "cancellations are mostly early screening rejects" — they are not.

Final outcomes: **Declined 7,635 (58.3%) · Cancelled 2,807 (21.4%) · Approved 2,246 (17.2%) · Open 399 (3.0%)** (SQL Q2).

### 2. Lead time is waiting, not working

| Outcome | Cases | Mean (days) | Median | P90 |
|---|---:|---:|---:|---:|
| Approved (activated) | 2,246 | 16.7 | 14.5 | 28.8 |
| Cancelled | 2,807 | 18.6 | 16.8 | 31.8 |
| Declined | 7,635 | 2.0 | 0.01 | 7.9 |

For approved cases the median summed START→COMPLETE time is **0.049 days** against a median lead time of **14.49 days (0.34%)**; for cancelled cases 0.018 vs 16.85 days (0.11%). Even allowing for click-logging undercounting effort, the elapsed time sits overwhelmingly *between* events: queues, scheduled follow-ups and applicant response gaps (Q13). Any improvement programme aimed at processing speed misses where the time actually goes.

### 3. The offer chase is the loop that eats the calendar

![Offer-chase loops](images/04_offer_chase_loops.png)

5,015 cases reach `O_SENT`; they are then chased (`W_Nabellen offertes` START) a median of ~4 times, with a long tail — hundreds of cases chased 8+ times, maximum **32**. Scheduled chases either start immediately (55.3%) or are parked **3–14 days** (18.2% at 3–7d, 21.5% at 7–14d): a deliberate chase cadence, visible only if you look past the median (≈0). The offer stage (first `O_SENT` → last event) lasts a median **13.8 days** for approved cases and **19.3 days** for cancelled ones (Q7b) — cancelled files spend *longer* in the offer stage before being cancelled, consistent with slow-burn drop-out, though again the log shows timing, not motives.

![Waiting by activity](images/03_waiting_by_activity.png)

For contrast, `W_Valideren aanvraag` (validate) has the longest *typical* queue before work starts (median wait **1.07 days**, mean 1.81, P90 4.9; Q4). Validation is a real queue, but in total case-days the repeating offer chase dominates. Note also `W_Completeren aanvraag` → itself transitions average 0.55 days over 38,004 occurrences: completing the application is itself a repeated loop (33.8% of all cases complete it more than once).

### 4. Decline is fast — except when it is slow

![Decline speed and amount bands](images/05_decline_speed_and_amount.png)

61.7% of declines land within 1 hour and 83.1% within a day (Q9) — an automated/early screen does most declining before any work item exists (the top variant, 26.2% of *all* cases, has zero work items). The tail is the operational concern: **720 declines take 7–30 days and 74 take over 30 days** after staff have worked the file. Late declines are where effort is wasted; they are few (10.4% of declines) but expensive.

### 5. Variation and rework: failure paths are standardised, success paths improvised

![Top variants](images/07_top_variants.png)

4,366 distinct variants for 13,087 cases. The top-10 cover 49.3% — almost entirely decline paths. The most frequent *approved* sequence occurs 7 times (0.3%): no two successful journeys are alike, which makes the approved path hard to train, audit or improve systematically, and means "average approved case" statistics average over genuinely different routes. Rework is structural, not exceptional: **53.6%** of cases repeat a work-item completion — `W_Completeren aanvraag` in 4,420 cases, `W_Nabellen offertes` in 4,274, `W_Valideren aanvraag` in 2,020 (Q6). Some repetition is the designed chase cadence; the completion/validation loops are not obviously designed at all.

### 6. Requested amount: approval is non-monotonic, small requests are declined most

| Amount band | Cases | Approved | Declined | Cancelled |
|---|---:|---:|---:|---:|
| ≤ 5,000 | 3,798 | 8.8% | 73.6% | 15.9% |
| 5,000–10,000 | 3,841 | 17.3% | 57.8% | 21.7% |
| 10,000–20,000 | 2,971 | 23.5% | 47.8% | 25.3% |
| 20,000–30,000 | 1,362 | 25.3% | 44.7% | 25.8% |
| 30,000–50,000 | 1,027 | 19.6% | 52.2% | 23.3% |
| > 50,000 | 88 | 4.5% | 60.2% | 33.0% |

(Q8; amounts as logged — round requested figures, mode 5,000.) Small requests are declined at the gate far more often — consistent with a minimum-economics screen — while mid-size requests clear it most. The fall at 30,000–50,000 and the tiny >50,000 band (88 cases, 4 approvals) should be read cautiously: that band cannot support a rate estimate. Cancellation share, notably, *rises* with amount up to 20,000–30,000 — bigger loans that pass screening still drop out in handling.

### 7. The calendar is part of the process

![Weekday and weekly trend](images/06_weekday_and_weekly_trend.png)

Submissions are spread across the week (Sunday: 1,153), but work-item events collapse on Sunday (**202** vs 22,687–29,864 on weekdays; Saturday 11,999, roughly half a weekday, Q11). A Friday-evening submission effectively starts on Monday. Weekly volume is otherwise stable (~500–740 starts/week, Q12); the falling "% closed" toward Feb–Mar 2012 (71% in the last week) is right-censoring — recent cases are still running — not a performance change. **399 open cases (3.0%)** sit at the log end, concentrated in those late cohorts, so any "recent cases finish faster" reading would be an artefact.

### 8. People: handovers are normal, workload is not obviously the constraint

Resource `112` is the automated system (45,687 events, 17.4% — it touches every case, including the 3,429 instant declines, which involve no human at all). Behind it are **67 identified human resources** plus `UNKNOWN` on 18,010 events (6.9%, Q10). A typical case touches a median of **3** recorded resources (mean 4.6, max 31) — handovers are built into the process for anything beyond an instant decline. The busiest humans log ~7,800 events each, but with very different case mixes (e.g. resource 10138: 7,690 events over only 1,022 cases and 20 distinct activities — a generalist; resource 11169: 7,825 events over 1,714 cases). Given finding #2 (hands-on time is minutes), raw event counts say little about effort or bottleneck-by-person; the log supports workload *distribution* statements, not performance judgements about individuals.

## Recommendations (hypotheses to test, not proven causes)

The log shows where time and cases are lost; it cannot prove why. Reasonable, testable next steps:

1. **Redesign the offer chase cadence.** Cap automatic chases (e.g. review after N attempts), vary timing by applicant responsiveness, and measure cancellation rate by chase count. The 3–14-day scheduled gaps are a policy lever, not a law of nature.
2. **Add a cancellation-save step in the offer stage.** Files cancelled after long offer stages are the largest recoverable pool (1,640 cancelled cases reached `O_SENT`); a save-contact before expiry is cheap to test.
3. **Audit slow declines.** Cases declined after >7 days of work (794 cases) — were they predictable at intake? If yes, earlier screening frees capacity; if no, the late information they needed should be collected earlier.
4. **Fix the Monday queue.** Weekend submissions wait for a Sunday-stopped process; either light weekend cover for triage or explicit next-working-day SLAs (and measure lead time in working days alongside calendar days).
5. **Instrument the approved path.** With the commonest success journey occurring 7 times, define the intended path, log deviations, then variation becomes manageable instead of invisible.
6. **Revisit small-loan screening.** 73.7% decline at ≤5,000 — check whether the screen is economics (fixed handling cost) or risk, and whether a fast-track small-loan lane changes cancellation/approval economics.

## Limitations

- **Right-censoring:** 399 cases (3.0%) are open at 14 Mar 2012, concentrated in recent cohorts (last-week cohort only 71% closed). Duration/outcome rates for late cohorts are biased downward; pooled figures are dominated by older, closed cohorts.
- **Waiting is only partially observable:** 45,137 of 71,376 STARTs have no SCHEDULE, so queue time before direct starts cannot be measured from this log. Q4 waits describe scheduled items (37% of starts).
- **Service time ≈ click-logging:** START→COMPLETE medians of ~1–12 minutes across activities suggest the timestamps record system actions, not sustained effort. Touch-time shares are lower bounds.
- **Log hygiene anomalies:** 1,040 COMPLETEs without START; 79 SCHEDULEs never started; 3 STARTs never completed; `W_Wijzigen contractgegevens` is scheduled 12 times and never executed; A_APPROVED/A_REGISTERED are sometimes logged *after* A_ACTIVATED within the same millisecond. None of these move the headline numbers, but they bound the precision of event-order claims.
- **No applicant or decision attributes beyond amount:** no income/credit data, no cancellation reasons, no granted amounts. Amount-band patterns are descriptive; causal stories (e.g. "small loans declined for economic reasons") are interpretations to verify against policy documents, which are not in the log.
- **Outcome labels are event-derived states**, not the bank's decision register. In particular "Cancelled" pools applicant withdrawal and bank-side cancellation — the log does not separate them.
- **One bank, one six-month window (2011–12).** Chase cadences, weekend staffing and screening thresholds are institution- and era-specific; transfer the *method*, not the specific numbers.

## How to reproduce

### SQL (MySQL Workbench, MySQL 8)

| File | Contents |
|---|---|
| `mysql_workbench/01_create_database_and_tables.sql` | Database `operations_process`, staging + cleaned tables |
| `mysql_workbench/02_import_and_clean_data.sql` | CSV import, cleaning (timestamps to seconds UTC, `UNKNOWN` resources), quality checks |
| `mysql_workbench/03_analysis_queries.sql` | **Q1–Q14**: funnel, outcomes, lead times, wait/service pairing, variants, rework, offer chasing, amount bands, decline speed, resources, weekday, weekly trend/censoring, touch-vs-lead, post-decision tails |
| `mysql_workbench/04_create_views.sql` | `vw_case_summary`, `vw_case_outcomes` (reconciliation vs shipped case log), `vw_funnel`, `vw_activity_performance` |

Start with `mysql_workbench/README_SETUP_GUIDE.md` (one-time `LOAD DATA LOCAL INFILE` setting + file paths). Exported result sets for every query are in `sql/results/` with matching numbers (e.g. Q4 → `04_activity_wait_service.csv`).

### Excel dashboard

`excel/Operations_Process_Dashboard.xlsx` — a **formula-based** dashboard: KPIs on `Dashboard` are live formulas over summary sheets; `Outcome_Summary`, `Funnel_Summary`, `AmountBand_Summary`, `Variant_Summary` and `Weekday_Summary` are live `COUNTIF(S)`/`AVERAGEIF`/`MEDIAN` formulas over `Data_Cleaned` (13,087 cases) and `Event_Log` (262,200 events). `ActivityTime_Summary` shows the FIFO-paired wait/service aggregates from SQL Q4 alongside live event counts. Cached values are stored in the file so numbers display immediately in any previewer; formulas recalculate on open. See the workbook's `How_to_Use` sheet for definitions.

## Repository structure

```
operations-process-analysis/
├── README.md
├── data/
│   ├── raw/BPI_Challenge_2012.xes.gz        # source event log (see Source note above)
│   └── processed/event_log.csv              # flattened events (262,200 rows) — SQL input
│   └── processed/case_log.csv               # one row per application (13,087) — SQL input
├── mysql_workbench/01–04_*.sql + setup guide
├── sql/results/*.csv                        # exported Q1–Q14 result sets
├── excel/Operations_Process_Dashboard.xlsx  # formula-based dashboard
└── images/*.png                             # charts used above
```

## Tools

MySQL 8 (Workbench) · Microsoft Excel (formula-based dashboard and charts)
