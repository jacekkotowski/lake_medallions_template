---
name: rd-operate
description: Run and troubleshoot the RD_lake_medallions pipeline — daily runs, catch-up after missed days, full rebuilds, reconciliation DRIFT, reading data/_meta/runs.parquet and batches.parquet, failed steps and sanity-check failures. Use when the user asks why a run failed, what to run, or whether the lake is healthy.
---

# Operating the pipeline

## When
"The daily run failed", "we missed some days", "reconcile says DRIFT", "is the lake up to date?",
"what do I need to run after changing X?".

## Inputs
- `docs/07_runbook.qmd` (the human version of this skill), `R/10_pipeline.R` (runners + logging),
  `R/08_quality_checks.R::run_sanity_checks()`, `R/09_reconcile.R`.
- Logs: `data/_meta/runs.parquet` (one row per run step), `data/_meta/batches.parquet` (bronze batches),
  `data/_meta/reconcile_<date>.parquet` (diff cells).

## Commands (project root)
| goal | command | exit |
|---|---|---|
| daily (yesterday) | `Rscript scripts/run_daily.R` | 0 / 1 |
| catch up | `Rscript scripts/run_daily.R FROM TO` | 0 / 1 |
| full rebuild | `Rscript scripts/run_full_rebuild.R [--wipe-bronze] [--end YYYY-MM-DD]` | 0 / 1 |
| reconcile | `Rscript scripts/run_reconcile.R [--run-number N]` | 0 OK / 3 DRIFT / 1 error |
| tests | `Rscript scripts/run_tests.R` (≈ 12 min) | 0 / 1 |

## Steps — diagnose a run
1. Lake status:
   `source("R/00_setup.R"); con <- lake_connect(cfg); gold_state_as_of(con, cfg)` — the last completed day.
2. Last runs: `runs <- meta_log_read(con, cfg, "runs"); tail(runs[, c("mode","target_day","step","status","rows","message")], 20)`.
3. The `failed` row names the step; its message is the original error. Map step → code:
   bronze_ingest → `R/03_bronze_ingest.R` (+ source), silver_* → `R/04_silver_build.R`,
   gold_backward / gold_state → `R/05_gold_build.R` + `R/06_feature_spec_engine.R`,
   gold_forward → `R/07_labels_forward.R`, sanity_checks → `R/08_quality_checks.R`,
   check_state_base → missed days (see below).
4. After fixing the cause, re-run the same command. Days are idempotent (delete-then-write; state is
   rebuilt from the `player_state_prev` snapshot). Never delete lake files by hand to "reset" a day.

## Steps — specific situations
- **`rd_pipeline_behind`** (check_state_base failed): run `Rscript scripts/run_daily.R <state_as_of+1> <yesterday>`.
- **`rd_state_ahead`**: the lake is newer than the requested day → only a full rebuild with `--end` goes back.
- **`rd_sanity_error`**: `err$checks` lists every check; a failing `* days == silver days` means a day file is
  missing/extra in that layer — re-run the affected day(s) or rebuild.
- **`rd_contract_error`**: new source data violates a contract (`err$violations`); decide whether the
  data or the contract is wrong (`rd-onboard-source` / `rd-add-silver-column`).
- **DRIFT**: read the reconcile file, `dplyr::count(d, dataset, column_name)`; state-only drift = fold bug,
  recent-days backward drift = spec/silver change without rebuild, `(row)` = missing/extra day file.
  Fix the cause, then full rebuild.
- **Source corrected a day**: `bronze_ingest_day(con, cfg, day, force = TRUE)`, then full rebuild.

## Verify
- `gold_state_as_of(con, cfg) == Sys.Date() - 1` after the morning run.
- Last run rows all `ok` (bronze may be `skipped` on a re-run).
- `run_sanity_checks(con, cfg, spec, "daily", Sys.Date() - 1)` passes.

## Traps
- A full rebuild is required after: new player_state column (new cumulative source / counter trigger /
  event-flag source), W_MAX or H_MAX growth, threshold / vip_sort_order / label changes, silver SQL or
  family template changes, bronze corrections, DRIFT.
- The run log is appended at the END of a run; a killed process (not an R error) leaves no rows.
- `runs.parquet` is rewritten on each append — do not open it for writing from another process while a
  run is active.
- Reconciliation samples 5 % of players per run (rotating); OK is evidence, not proof.
