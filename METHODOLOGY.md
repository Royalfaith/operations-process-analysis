# Methodology and detailed results

This file holds the method notes, definitions, limitations and detailed result tables behind the short summary in [README.md](README.md). All figures are produced by the SQL in `mysql_workbench/` (Q1-Q14); exported result sets are in `sql/results/`.

## Data

Source: BPI Challenge 2012 event log (van Dongen, 2012), 4TU.ResearchData, DOI 10.4121/uuid:3926db30-f712-4394-aebc-75976070e91f, licence 4TU General Terms of Use. The raw file in `data/raw/` is a mirror copy of the official 4TU download (the 4TU server rate-limited the direct download). Its contents were checked against the published log statistics: 13,087 cases, 262,200 events, 24 activities, 1 Oct 2011 to 14 Mar 2012. All events, all cases.

Each case is one loan application. Case attributes in the log: requested amount (`AMOUNT_REQ`) and registration date. Each event has an activity, a lifecycle transition, a resource and a timestamp.

| Prefix | Meaning | Examples |
|---|---|---|
| `A_` | Application states | `A_SUBMITTED`, `A_PREACCEPTED`, `A_APPROVED`, `A_DECLINED`, `A_CANCELLED`, `A_ACTIVATED` |
| `O_` | Offer states | `O_CREATED`, `O_SENT`, `O_ACCEPTED`, `O_SENT_BACK`, `O_CANCELLED` |
| `W_` | Work items with a lifecycle | `W_Valideren aanvraag` (validate application), `W_Nabellen offertes` (chase offer), `W_Completeren aanvraag` (complete application), `W_Nabellen incomplete dossiers` (follow up incomplete files), `W_Afhandelen leads` (handle leads), `W_Beoordelen fraude` (assess fraud), `W_Wijzigen contractgegevens` (change contract details; scheduled 12 times, never started) |

Resources: `112` is the automated system (45,687 events, 17.4%; it touches every case). There are 67 identified human resources. 18,010 events (6.9%) have no resource in the source log; these are labelled `UNKNOWN` in the flattened files. The published count of 68 resources matches the 67 humans plus the system.

## Flattening the XES log

`data/processed/event_log.csv` is the XES log flattened to one row per event: case id, requested amount, registration date, event order within case, activity, lifecycle, resource, timestamp. Events are sorted by timestamp within each case, with the original log order breaking ties. `event_index` is that order.

Timestamps in the CSVs are UTC ISO 8601 with fractional seconds. The MySQL import (`02`) truncates them to whole seconds for `DATETIME` storage. All downstream durations in SQL are therefore computed at second precision, and the shipped `case_log.csv` was produced the same way, so the SQL build and the CSV agree to rounding (checked in `02`, section 4).

## Outcome labelling

One outcome per case, by priority: `Approved (activated)` if `A_ACTIVATED` occurs, else `Declined` if `A_DECLINED` occurs, else `Cancelled` if `A_CANCELLED` occurs, else `Open (no terminal state)`. Priority matters because successful cases log several A-states (approved, registered, activated), often in the same millisecond, and a case can log a decline-type state and later states. These labels are derived from events; they are not the bank's decision register. In particular, `Cancelled` mixes applicant withdrawal and bank-side cancellation, which the log does not separate.

## How `case_log` is prepared

`case_log` (one row per application) is **built in SQL** by `02_import_and_clean_data.sql` from the cleaned `event_log` table:

- outcome by the priority rule above, from the case's events
- `duration_days`: last event minus first event, in days
- `variant`: the full activity sequence ordered by `event_index`, joined with ` > ` (`GROUP_CONCAT`)
- `n_events`, `n_resources` (distinct recorded resources, excluding `UNKNOWN`, including system `112`)
- `n_nabellen_starts`: count of `W_Nabellen offertes` START events
- `service_days_total`: sum of paired START to next COMPLETE durations (next-event pairing, below)
- `has_repeat_w`: 1 if any `W_` activity has more than one COMPLETE in the case
- `amount_band`: requested amount in right-closed bands (<=5000, 5000-10000, 10000-20000, 20000-30000, 30000-50000, >50000)

The shipped `data/processed/case_log.csv` is this same table exported. It is loaded into `case_log_staging` in `02` purely as a reference copy, and `02`/`04` reconcile the SQL-built table against it (outcome, variant and event-count mismatches must be 0; duration differences stay below 0.001 days from second truncation and rounding). The Excel workbook's `Data_Cleaned` sheet is this table.

## Waiting time and service time: next-event pairing

For `W_` work items with a lifecycle SCHEDULE, START, COMPLETE:

- **Waiting time** = START minus SCHEDULE, where each SCHEDULE is paired with the **next START** in the same case and activity, looking only at the SCHEDULE/START stream.
- **Service time** = COMPLETE minus START, where each START is paired with the **next COMPLETE** in the same case and activity, looking only at the START/COMPLETE stream.

This is implemented in SQL Q4 with `LEAD()` over each stream. Coverage: 26,233 of 26,318 SCHEDULEs are followed by a START in their stream. 71,371 of 71,376 STARTs are followed by a COMPLETE in their stream. The unpaired remainder has no measurable wait or service time of that type.

**Why not pair by rank?** An earlier version of Q4 paired the k-th SCHEDULE with the k-th START (and k-th START with k-th COMPLETE) per case and activity. That is wrong here. 45,137 of 71,376 STARTs are direct starts with no SCHEDULE. When direct STARTs interleave with scheduled ones, the ranks drift apart, and a SCHEDULE can be matched to a START that happened before it. Replicating the rank logic gives 2,189 negative waits out of 26,249 and a mean wait of -1.1 days for `W_Nabellen incomplete dossiers`. Next-event pairing cannot produce negatives because events are time-ordered within each stream. The exported `04_activity_wait_service.csv` comes from the next-event method. (On this log its averages agree with a queue/FIFO replication to within 0.0001 days, with counts differing by a few rows for two activities, because overlapping instances of the same work item in one case are rare.)

Two limits stay regardless of pairing method:

- Direct STARTs (63% of STARTs) have no SCHEDULE, so the queue time before them is unobservable. Waiting statistics describe scheduled items only.
- Measured service times are minutes for every activity (medians between 0.0001 and 0.0084 days). That pattern fits system click-logging better than sustained human effort. Service time is a lower bound on hands-on effort, and "hands-on share of lead time" figures should be read that way.

## Percentile note

P90 values in `sql/results/` use the nearest-rank method (`CEIL(0.9 * n)` in Q3/Q4/Q7b). The Excel workbook uses its own `PERCENTILE` function (linear interpolation) for the P90 columns on `Outcome_Summary`, so workbook P90s can differ from the CSVs by up to about 0.02 days. Means and medians agree.

## Lead time and the post-decision tail

Lead time is first event to last event per case. A natural objection is that cases may log admin work after the decision event, inflating duration. Q14 checks this: 55.1% of declined cases and 76.7% of cancelled cases have events after `A_DECLINED` / `A_CANCELLED` (for example `W_Afhandelen leads` completes after the decline in 2,234 cases), but the median tail is 0.000 days and about 0% of tails exceed 1 day. Duration to last event and duration to decision are therefore near-identical on this log. After `A_ACTIVATED`, trailing events are mostly same-millisecond system bursts (A_APPROVED and A_REGISTERED are logged after A_ACTIVATED in 659 cases) plus in-flight items completing seconds later.

## Censoring

399 cases (3.0%) have no terminal state at the log end (14 Mar 2012). They concentrate in the most recent registration weeks: by registration week, the share already closed falls from 100% (Oct-Jan cohorts) to 87.6%, 80.6% and 71.4% in the last three weeks (Q12). Late-cohort durations and outcome rates are biased downward. Pooled figures mostly reflect closed older cohorts. Weekly application volume is otherwise stable at roughly 500-740 starts per week.

## Limitations

- Right-censoring as above. Do not compare recent cohorts with older ones on raw durations.
- Waits observable only for scheduled items (26,233 of 71,376 STARTs have a preceding SCHEDULE in-stream). Queue time before direct starts is missing data, not zero.
- Service times look like click-logging. Effort is understated by an unknown amount.
- Log hygiene anomalies: 1,040 COMPLETEs are not preceded by a START in-stream in the old counting sense; 79 SCHEDULEs are never followed by a START in-stream; 3 STARTs have no following COMPLETE in-stream (71,376 STARTs, 71,371 paired); `W_Wijzigen contractgegevens` has 12 SCHEDULEs and no START or COMPLETE; approval/registration states are sometimes logged after activation within the same millisecond. These bound event-order precision but do not move headline figures.
- No applicant, income or credit attributes; no cancellation reasons; no granted amounts. Amounts are requested amounts as logged (round numbers; the mode is 5,000). Patterns by amount band are descriptive. Explanations such as "small loans are declined because fixed handling costs make them uneconomic" are hypotheses to check against policy, not findings from this log.
- The offer stage mixes bank-side handling with applicant response time. The log does not separate the two, so statements about internal delay in that stage are not supported. Chase cadence changes should be treated as experiments.
- One institution, six months (2011-2012). Cadences, staffing and screening thresholds are specific to that setting.

## Detailed results

Lead time by outcome, days first to last event (Q3):

| Outcome | Cases | Mean | Median | P90 |
|---|---:|---:|---:|---:|
| Approved (activated) | 2,246 | 16.7 | 14.5 | 28.8 |
| Cancelled | 2,807 | 18.6 | 16.8 | 31.8 |
| Declined | 7,635 | 2.0 | 0.01 | 7.9 |
| Open (no terminal state) | 399 | 18.6 | 16.1 | 29.9 |

Hands-on share (Q13): for approved cases, median summed service time is 0.049 days against median lead time 14.49 days (0.34%). For cancelled cases, 0.018 against 16.85 days (0.11%). Read with the click-logging caveat above.

Waiting and service time by work activity, next-event pairing (Q4):

| Activity | Wait n | Wait mean | Wait median | Wait P90 | Service mean |
|---|---:|---:|---:|---:|---:|
| W_Nabellen offertes (chase offer) | 6,619 | 2.82 | 0.00 | 7.72 | 0.0065 |
| W_Valideren aanvraag (validate) | 4,972 | 1.81 | 1.07 | 4.92 | 0.0145 |
| W_Beoordelen fraude (assess fraud) | 124 | 0.91 | 0.43 | 2.85 | 0.0064 |
| W_Completeren aanvraag (complete application) | 7,368 | 0.24 | 0.07 | 0.72 | 0.0071 |
| W_Afhandelen leads (handle leads) | 4,771 | 0.21 | 0.03 | 0.62 | 0.0118 |
| W_Nabellen incomplete dossiers (follow up incomplete files) | 2,379 | 0.07 | 0.03 | 0.16 | 0.0088 |

The `W_Nabellen offertes` wait distribution is bimodal: about 55% of scheduled chases start within 15 minutes, and about 40% wait 3-14 days (18% at 3-7 days, 21% at 7-14 days). The median (0.00) therefore describes almost no actual chases.

Offer stage: first `O_SENT` to last event (Q7b). Approved: median 13.8 days (n=2,246). Cancelled after an offer: median 19.3 days (n=1,640). Declined after an offer: median 13.1 days (n=802). Chase counts per case (Q7a): 5,015 cases chased at least once, median 3 chases, maximum 32.

Decline speed (Q9): 61.7% of declines within 1 hour (4,710 cases), 21.4% within 1 hour to 1 day (1,636; cumulative 83.1% within a day), 6.5% at 1-7 days (495), 9.4% at 7-30 days (720), 1.0% over 30 days (74).

Requested amount bands (Q8):

| Band | Cases | Approved | Declined | Cancelled |
|---|---:|---:|---:|---:|
| <=5000 | 3,798 | 8.8% | 73.6% | 15.9% |
| 5000-10000 | 3,841 | 17.3% | 57.8% | 21.7% |
| 10000-20000 | 2,971 | 23.5% | 47.8% | 25.3% |
| 20000-30000 | 1,362 | 25.3% | 44.7% | 25.8% |
| 30000-50000 | 1,027 | 19.6% | 52.2% | 23.3% |
| >50000 | 88 | 4.5% | 60.2% | 33.0% |

The >50000 band has 88 cases and 4 approvals. Rates from it are not reliable.

Rework: cases where the same work activity completes more than once (Q6). `W_Completeren aanvraag` 4,420 cases (33.8%), `W_Nabellen offertes` 4,274 (32.7%), `W_Valideren aanvraag` 2,020 (15.4%), `W_Nabellen incomplete dossiers` 1,474 (11.3%), `W_Afhandelen leads` 772 (5.9%), `W_Beoordelen fraude` 81 (0.6%). Overall 7,019 cases (53.6%) repeat at least one work activity.

Variants (Q5): 4,366 distinct activity sequences. The most common is the instant decline `A_SUBMITTED > A_PARTLYSUBMITTED > A_DECLINED` with 3,429 cases (26.2%). The top 10 variants cover 49.3% of cases, almost all decline paths. The most common approved sequence occurs 7 times.

Weekday pattern (Q11): submissions Mon-Fri 1,731-2,399 per weekday, Sat 1,161, Sun 1,153. Work-item START+COMPLETE events: weekdays 22,687-29,864, Sat 11,999, Sun 202.

Resources per case (Q10b): median 3 distinct recorded resources (including system `112`, excluding `UNKNOWN`), mean 4.3, maximum 30. The 3,429 cases touched by one resource are the instant-decline cases, handled by the system alone.
