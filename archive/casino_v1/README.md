# RD_lake_medallions

A local medallion data lake (Bronze → Silver → Gold) for behavioural feature engineering on casino
gameplay facts. R + DuckDB + Parquet, no cloud, no package — a plain RStudio project meant to be
audited, copied and adapted as a template.

It turns hourly gameplay rows into a modelling table: one row per player per day, with backward
features (lags, rolling sums and averages, lifetime totals, days since events, VIP flags), forward
features and right-censored churn labels. A full rebuild and a one-day incremental run produce
**identical** results — that equality is the property the test suite exists to defend.

## New here?

* **Just want to run it:** `docs/index.qmd` ("Start here") — five commands, what each one does, and
  where to look when something breaks.
* **What happens next:** `ROADMAP.md` — going live on real data, modelling, operations, known debts.
* **Deciding whether to copy the approach, or adapting it to another business:**
  `docs/08_adapting.qmd` — what problem it solves, which design decisions carry the weight, a table
  of "you want to change X → edit Y", and where the approach stops.

## Quick start

```r
Rscript scripts/run_full_rebuild.R    # simulator data by default: ~8 months, 5000 players
Rscript scripts/run_daily.R           # every morning: processes yesterday
Rscript scripts/run_reconcile.R       # monthly: full path vs incremental on a 5 % sample
Rscript scripts/run_tests.R           # 319 expectations (~17 min)
quarto render docs/                   # the documentation website
```

Nothing needs a database server: `source.kind: simulator` generates deterministic synthetic data.
Point it at SQL Server by filling `source.mssql` in the config (see the runbook).

## What is where

| | |
|---|---|
| `config/pipeline_config.yml` | paths, period, source, thresholds, VIP order, label horizons, engine settings |
| `config/feature_spec.csv` | **one row per feature** — adding a feature means adding a row |
| `config/contracts/*.yml` | the shape of every dataset (columns, types, ranges, keys) |
| `R/` | pipeline functions, sourced by `R/00_setup.R` (no package) |
| `sql/` | every non-trivial query, with named CTEs and comments; `sql/families/` = one file per feature family |
| `scripts/` | `run_full_rebuild.R`, `run_daily.R`, `run_reconcile.R`, `run_tests.R` |
| `tests/testthat/` | the suite, including full-rebuild == incremental over a simulated year |
| `docs/` | the Quarto site — start at `index.qmd`; `00_architecture_plan.qmd` is the original design |
| `data/` (git-ignored) | the lake: `lake/{bronze,silver,gold}`, `_meta/` (batch log, run log, reconcile diffs, feature catalog) |
| `.claude/skills/` | task guides: add a feature, add a silver column, onboard a source, operate, implement a step |
| `progress.md` | what was built when, and **every deviation from the plan with its reason** |

## The three gold datasets

| dataset | row | rewritten | holds |
|---|---|---|---|
| `features_backward` | player × visit day | once, on its day | everything knowable up to that day |
| `features_forward` | player × visit day | daily, for the last 90 days | next visit, forward sums, churn labels (NULL until observed) |
| `player_state` | player | daily, fully | running totals that let the daily run extend history features by one day |

`gold_register_views(con, cfg)` registers `gold_player_day_features`, the two feature datasets
joined — the modelling table.

## Extending it

* **A new feature**: add a row to `config/feature_spec.csv` (see `docs/04_feature_spec_pattern.qmd`).
* **A new day-level measure**: add it to a CTE of `sql/silver_player_day.sql` and to the silver contract.
* **A different source**: implement `source_fetch_hourly()` for it; the bronze contract is the interface.

After any of these, run the tests, and run a full rebuild when the change affects history
(`docs/07_runbook.qmd` lists exactly when).

## Status

Phase 2 complete: steps 1–12 of the plan. 319 tests green (13 files, ≈ 17 min) and the documentation
site renders (10 pages). The SQL Server connector is tested statically and over real ODBC (through the
DuckDB ODBC driver); it has not yet run against a live SQL Server — the runbook has that smoke test.
`progress.md` records every deviation from the plan and why.
