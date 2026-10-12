---
name: run-and-debug
description: Run and troubleshoot the lake - full rebuilds, daily runs and catch-up, reading data/_meta/runs.csv, contract_error / spec_error / pipeline_error, empty or surprising features, the dashboard render check. Use when a run failed, numbers look wrong, or someone asks what to run.
---

# Run and debug

## What to run
| situation | command |
|---|---|
| first time, after a spec/config/SQL change, or anything suspicious | `Rscript scripts/run_rebuild.R` |
| every morning (catches up missed days by itself) | `Rscript scripts/run_daily.R` |
| reload specific days | `Rscript scripts/run_daily.R 2025-06-01 [2025-06-07]` |
| one step alone (to learn, or repair a range) | `Rscript scripts/20_silver.R [from [to]]` (also `11_bronze`, `21_gold`) |
| what the lake holds now | `Rscript scripts/22_views.R` |
| refresh the dashboard | `Rscript scripts/40_dashboard.R` |
| tests | `Rscript scripts/run_tests.R [file-filter]` |

Which steps run, in which order: `config: pipeline.steps` (each name is `step_<name>()` in a
numbered `R/` file). A step with nothing to do (gold on a non-snapshot day) is logged `skipped`.

Exit codes: 0 ok, 1 failure (message and cause printed, no backtrace), 2 bad usage.

## Where to look
- `data/_meta/runs.csv` (also the `runs` view): one row per step with its covered dates, rows,
  seconds, status and message. Progress ("loaded through") comes from here, not from the data
  folders.
- `data/_meta/features_compiled.sql`: exactly what gold ran.
- Interactive: `source("R/setup.R"); con <- db_connect(cfg); views_register(con, cfg)`, then dbplyr
  on `events`, `customer_day`, `features`, `labels`, `training_table`.

## Errors by class
- **`contract_error`**: rows break a contract; `err$violations` lists column · check · bad rows. At
  bronze it is the source's shape; at silver or gold it is a SQL change.
- **`spec_error`**: `config/features.csv`; `err$problems` names each feature. A binder error inside a
  `where` or `expression` is reported with the feature's name too.
- **`pipeline_error`**: wraps the above with `err$step` and the date range. The step is also in
  runs.csv as `failed`.
- **Dashboard:** `40_dashboard.R` fails on any FAIL of `dashboards/check_render.R` or the size
  budget; see `dashboards/CLAUDE.md`.

## Usual suspects
- A new feature is missing from gold or the dashboard: the lake predates it, so rebuild.
- Recent labels are NULL: that is censoring, not a bug (`label_{h}d_observed = 0`).
- A day without events has no folder: normal. runs.csv still records it as loaded.
