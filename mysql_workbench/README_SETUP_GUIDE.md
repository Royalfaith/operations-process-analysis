# MySQL Workbench setup guide

All analysis in this project is written in **MySQL 8 SQL** (no other tooling needed to reproduce it). Result sets exported from these queries are in [`../sql/results/`](../sql/results/).

## Run order

| Step | File | What it does |
|---|---|---|
| 1 | `01_create_database_and_tables.sql` | Creates database `operations_process`, staging tables, and typed `event_log` / `case_log` tables |
| 2 | `02_import_and_clean_data.sql` | Imports the flattened CSVs, builds the cleaned tables, runs data-quality checks |
| 3 | `03_analysis_queries.sql` | Q1–Q14: funnel, outcomes, lead/wait/service times, variants, rework, offer chasing, amount bands, decline speed, resources, calendar, weekly trend, touch-vs-lead, post-decision tails |
| 4 | `04_create_views.sql` | Reusable views + a reconciliation check that the shipped `case_log.csv` outcome matches the outcome re-derived from events (expected: 0 mismatches) |

## Before step 2 — one-time settings

1. **Allow local file imports.** In MySQL Workbench: *Server → Options →* enable **Allow LOAD DATA LOCAL INFILE**. (Or start the server with `--local-infile=1`.)
2. **Fix the file paths** at the top of `02_import_and_clean_data.sql` to point at this repo's `data/processed/` folder.
3. Run the files in order, selecting the whole file and executing (`Ctrl+Shift+Enter`).

## Notes

- **Timestamps** in the CSVs are UTC ISO-8601 (`2011-10-01 00:38:44.546+00:00`). The import truncates them to whole seconds for `DATETIME` storage. All times are consistently UTC afterwards; sub-second precision is irrelevant for waits measured in days.
- **Expected row counts:** 262,200 events and 13,087 cases, covering 2011-10-01 to 2012-03-14 — the published BPI Challenge 2012 log statistics. The checks in `02` verify this.
- **Long variant strings:** Q5 groups by the full `variant` text from `case_log`, so no `GROUP_CONCAT` limit applies. If you rebuild variants from `event_log` with `GROUP_CONCAT`, first run `SET SESSION group_concat_max_len = 1000000;` (long approved-case sequences exceed the 1,024 default).
- **Medians/P90 in MySQL:** there is no `MEDIAN()` in MySQL, so Q3/Q4/Q7b/Q13 use a `ROW_NUMBER()` ranking CTE and pick the middle / 90th-percentile row(s) per group. This is exact, not an approximation.
- **FIFO pairing (Q4):** the k-th SCHEDULE pairs with the k-th START (waiting time) and the k-th START with the k-th COMPLETE (service time), per case and activity. 45,137 STARTs have no SCHEDULE (direct starts) — their queue wait cannot be measured from this log and they are excluded from waiting-time statistics.
