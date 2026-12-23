# Operations & Process Analysis: Loan Applications (BPI Challenge 2012)

![MySQL](https://img.shields.io/badge/MySQL-8-4479A1?style=flat-square&logo=mysql&logoColor=white)
![Excel](https://img.shields.io/badge/Excel-Dashboard-217346?style=flat-square&logo=microsoft-excel&logoColor=white)

Source: BPI Challenge 2012 event log (van Dongen, 2012), 4TU.ResearchData, DOI [10.4121/uuid:3926db30-f712-4394-aebc-75976070e91f](https://doi.org/10.4121/uuid:3926db30-f712-4394-aebc-75976070e91f), licence 4TU General Terms of Use. 13,087 loan applications and 262,200 events, October 2011 to March 2012, from a Dutch financial institution. The raw file in `data/raw/` is a mirror copy of the official download, checked against the published log statistics (see [METHODOLOGY.md](METHODOLOGY.md)).

## The problem

Where does a loan application spend its time, and where are applications lost? This project mines the event log to answer both: how long cases wait at each step compared with hands-on time, where the funnel leaks, and which stages account for the elapsed days.

## Three findings

**1. Lead time is mostly waiting.** Approved cases take a median of 14.5 days from first to last event. Their median summed hands-on time (START to COMPLETE, paired within case and activity) is 0.05 days, about 0.3% of lead time. Measured service times are minutes for every work activity, which suggests the timestamps record system actions rather than sustained effort, so treat hands-on time as a lower bound. Even with that caveat, the elapsed time sits between events, not inside them. Speeding up processing steps would barely move lead time. Reducing idle gaps would.

![Lead time vs hands-on time](images/02_lead_time_vs_touch.png)

**2. The offer stage is the longest stage, and repeated chasing happens within it.** After an offer is sent, staff chase the applicant (`W_Nabellen offertes`) a median of 3 times per case, and up to 32 times in the worst case. Scheduled chases either start immediately (55%) or are parked for 3-14 days, so the median wait of 0.00 days describes almost no actual chases. The offer stage lasts a median 13.8 days for approved cases and 19.3 days for cases later cancelled. An honest caveat: part of this time is the bank waiting for the applicant to respond. The log cannot separate applicant response time from internal delay, so I call this the longest stage rather than a proven internal bottleneck, and changing the chase cadence is an experiment to run, not a fix the data has already justified.

![Offer-chase loops](images/04_offer_chase_loops.png)

**3. Most applications are declined at the gate. After the gate, cancellation is the bigger loss.** Every case that never reaches pre-acceptance (5,720 cases) is declined, and 61.7% of all declines happen within an hour. Of the cases that do pass pre-acceptance, 38.1% are cancelled and 26.0% declined; only 30.5% are approved and activated. Cancellations cluster in the completion and offer stages. The log does not record why cases are cancelled, so applicant drop-out during waits is a plausible reading, not an established cause. Overall outcomes: declined 58.3%, cancelled 21.4%, approved 17.2%, still open at log end 3.0% (399 cases, mostly recent registrations).

![Funnel](images/01_funnel.png)

## Recommendations

Treat these as experiments suggested by the timings, not conclusions:

- Test a shorter, capped chase cadence in the offer stage, and measure approval and cancellation rates by chase count. Stop chasing automatically after a set number of attempts and review the file instead.
- Put a save/contact step before offers expire. Cases cancelled after reaching the offer stage are the largest recoverable group.
- Audit the slow declines. 720 declines took 7-30 days and 74 took over 30 days. If those files were predictable at intake, earlier screening frees capacity.
- Account for the calendar. Work nearly stops on Sundays (202 work events against roughly 27,000 on a weekday) while submissions continue, so weekend cases start their real processing on Monday.

## Reproduce

- **SQL:** `mysql_workbench/01` to `04` build the tables from the flattened event log, including building the case table from the events, then run queries Q1-Q14 (funnel, outcomes, lead/wait/service times, variants, rework, offer chasing, amount bands, decline speed, resources, weekday and weekly patterns, post-decision checks). See `mysql_workbench/README_SETUP_GUIDE.md`. Exported results are in `sql/results/`.
- **Excel:** `excel/Operations_Process_Dashboard.xlsx` is a formula-based dashboard over the same tables, with live formulas and cached values.
- **Method and detail:** [METHODOLOGY.md](METHODOLOGY.md) covers the log structure, outcome labelling, the next-event pairing used for wait and service times (and why rank pairing is wrong on this log), censoring, limitations, and the detailed result tables.

## Tools

MySQL 8 (Workbench), Microsoft Excel.
