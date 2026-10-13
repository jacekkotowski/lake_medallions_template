---
name: adapt-to-new-domain
description: Point the template at a different business or real data - another entity (subscriber, patient, account, device), other event types, a CSV/Parquet export or a database source, another ranked category than tier, other marketing moments. Use when the question is "how do I use this for my data", "the source changed", or a contract_error appears at ingest.
---

# Adapt the template to a new domain or source

Work from the outside in. Each layer has one contract file, and everything downstream follows it.

## 1. The source (bronze)
- **Files:** export events with the columns of `config/contracts/events.yml` (minus `_*` lineage
  and `event_date`). Drop them in `data/landing/` and set `source.kind: files` and `files_glob`.
- **A database or API:** add one file `R/10_source_<kind>.R` defining
  `source_from_<kind>(con, cfg, date_from, date_to)`. It returns SQL with the same columns for a
  date range; `source_fetch()` finds it by name once `source.kind: <kind>` is set. The archived
  ODBC source (`archive/casino_v1/R/01_source_mssql.R`) shows one way.
- Changing names or values means editing `events.yml`: types, `allowed` values. `contract_check()`
  then lists every mismatch at once.

## 2. The day (silver)
- Start in `config/domain.yml`: `entity:` (what is analysed), `tiers:`, `silver:`, `features:`.
- `silver:` decides what an event *means*, one dplyr condition per line:
  - which types are customer actions (`counts.n_events`), which are ours (`counts.n_contacts`);
  - what is money (`money_events`) and what counts as revenue (`sums.revenue`);
  - which state is carried (`last.tier_eod`) and what makes a day special (`flags`).
- Add or rename measures there **and** in `config/contracts/customer_day.yml`. The code
  (`R/20_silver.R`, four dplyr stages) does not change.
- The ranked category is `tiers:` in `config/domain.yml` (low → high). Any ordered state works: plan, VIP level,
  risk band.

## 3. Moments and features (gold)
- Marketing moments go in `config/calendar.csv` (campaign / holiday / season).
- Features go in `config/features.csv` (skill `add-feature`). Remove the rows that make no sense
  for the domain.
- Entity rename (customer → subscriber): set `entity:` in `config/domain.yml` and rename the
  column in the contracts and the source; the R stages read `cfg$entity` (a test guards that they
  never spell it). The simulator and the test fixture produce `customer_id`; rename them too or
  keep the simulator for learning only. Then run the tests.

## 4. Verify
1. `Rscript scripts/run_tests.R`. The fixture tests use `tests/testthat/fixtures/events_small.csv`.
   Rename its columns too, or the tests will not reach your code.
2. `Rscript scripts/run_rebuild.R` on a small `period` first. Check `data/_meta/runs.csv` and the
   row counts per layer.
3. Look at real rows: `views_register(con, cfg)`, then
   `tbl(con, "training_table") |> head() |> collect()`.
