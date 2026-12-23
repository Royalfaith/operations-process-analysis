# MySQL Workbench setup guide

All analysis in this project is written in **MySQL 8 SQL** (no other tooling needed to reproduce it). Result sets exported from these queries are in [`../sql/results/`](../sql/results/).

## Run order

| Step | File | What it does |
|---|---|---|
| 1 | `01_create_database_and_tables.sql` | Creates database `operations_process`, staging tables, and typed `event_log` / `case_log` tables |
| 2 | `02_import_and_clean_data.sql` | Imports the flattened CSVs, builds `event_log`, then **builds `case_log` from the events in SQL** and reconciles it against the shipped reference CSV |
| 3 | `03_analysis_queries.sql` | Q1–Q14: funnel, outcomes, lead/wait/service times, variants, rework, offer chasing, amount bands, decline speed, resources, calendar, weekly trend, touch-vs-lead, post-decision tails |
| 4 | `04_create_views.sql` | Reusable views + a reconciliation check that the shipped `case_log.csv` outcome matches the outcome re-derived from events (expected: 0 mismatches) |

## Before step 2: one-time settings

1. **Allow local file imports.** In MySQL Workbench: *Server → Options →* enable **Allow LOAD DATA LOCAL INFILE**. (Or start the server with `--local-infile=1`.)
2. **Fix the file paths** at the top of `02_import_and_clean_data.sql` to point at this repo's `data/processed/` folder.
3. Run the files in order, selecting the whole file and executing (`Ctrl+Shift+Enter`).

## Notes

- **Timestamps** in the CSVs are UTC ISO-8601 (`2011-10-01 00:38:44.546+00:00`). The import truncates them to whole seconds for `DATETIME` storage. All times are consistently UTC afterwards; sub-second precision is irrelevant for waits measured in days.
- **Expected row counts:** 262,200 events and 13,087 cases, covering 2011-10-01 to 2012-03-14: the published BPI Challenge 2012 log statistics. The checks in `02` verify this.
- **Long variant strings:** `02` builds the `variant` column with `GROUP_CONCAT` and sets `SET SESSION group_concat_max_len = 1000000;` first (long approved-case sequences exceed the 1,024 default). Q5 then groups by that finished text.
- **Medians/P90 in MySQL:** there is no `MEDIAN()` in MySQL, so Q3/Q4/Q7b/Q13 use a `ROW_NUMBER()` ranking CTE and pick the middle / 90th-percentile row(s) per group. This is exact, not an approximation.
- **Next-event pairing (Q4):** within each case and work activity, a SCHEDULE pairs with the next START in the (SCHEDULE, START) stream (waiting time), and a START pairs with the next COMPLETE in the (START, COMPLETE) stream (service time). Do not pair by rank (k-th SCHEDULE with k-th START): 45,137 STARTs are direct starts with no SCHEDULE, and rank pairing then drifts and produces negative waits. 26,233 of 26,318 SCHEDULEs are followed by a START; the rest have no measurable wait in this log.
