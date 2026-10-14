# CLAUDE.md — working rules for this repository

A lean medallion lake template: events → **bronze** → **silver** `customer_day` → **gold**
behavioural features per customer × snapshot date → label views → Quarto dashboards and docs.
R + DuckDB + Parquet, a plain RStudio project (not a package). `PLAN.md` is the specification.
`DECISIONS.md` logs every decision and deviation.

## Steps: one number, three places
Every processing step has one number, used in `R/NN_<step>.R` (the code), `scripts/NN_<step>.R`
(run it alone) and `docs/NN_<step>.qmd` (explain it). Tens are stages: **0x** infrastructure
(`00_db`, `00_lake`, `00_contracts`, `00_run_log`, `00_pipeline`), **1x** ingestion and quality
(`10_source` + `10_source_<kind>`, `11_bronze`, `12_quality`), **2x** lake layers (`20_silver`, `21_gold`,
`22_views`), **3x** data science (`30_model_base`, `31_segments`, …; trained by
`scripts/3x_*.R`, applied to new snapshots by pipeline steps that are skipped until a model exists,
saved in `data/models/`), **4x** presentation (`40_dashboard`, `41_explore`, `42_report`), **90** adapt.
A lake step is `step_<name>(ctx, date_from, date_to)` returning tibble(date, rows) or NULL
(skipped); `config: pipeline.steps` lists which run, in order. A new source kind is one file
`R/10_source_<kind>.R` defining `source_from_<kind>()`.

## Where things live (one place each)
| what | where |
|---|---|
| every path, date, threshold, setting (the machinery) | `config/config.yml` (loaded into `cfg` by `R/setup.R`) |
| what is analysed: entity, tiers, what events mean (`silver:`), the feature spec | `config/domain.yml` (merged into `cfg`; code reads `cfg$entity`, never `customer_id`) |
| which steps run, in which order | `config: pipeline.steps` (`R/00_pipeline.R`) |
| behavioural features (one row each, in 10 groups) | `config/features.csv` |
| marketing moments (campaigns, holidays, seasons) | `config/calendar.csv` |
| stores and their coordinates (step 36, the map) | `config/locations.csv` |
| dataset shapes + column meanings (hard checks: a violation stops the run) | `config/contracts/*.yml` |
| data-quality checks per day (soft: they warn) | `config: quality.checks` (step 12, view `quality`) |
| the one SQL file left: the simulator (rule 7) | `sql/simulator_events.sql` |
| the semantic layer (views used by everything downstream) | `R/22_views.R` (labels, `training_table`) |
| the SQL each step ran (generated) + the expanded feature catalog | `data/_meta/silver_compiled.sql`, `features_compiled.sql`, `feature_catalog.csv` |
| model settings; the explorer's dimensions and measures | `models:` and `explore:` in `config/domain.yml` |
| trained models; what the 3x scripts report | `data/models/*.rds`; `data/_meta/{models,monitoring,campaign_effects,locations}.csv` |
| the static models report (step 42) | `dashboards/reports/models.qmd`, checked by `scripts/42_report.R` |
| run log | `data/_meta/runs.csv` |
| package versions (renv) | `renv.lock`, restored by `scripts/00_install.R` |
| archived: Shaper in Docker (self-contained, not loaded by `R/setup.R`) | `archive/shaper/` (its `README.md`) |

## Rules
0. **Style: tidyverse.** Use dplyr, tidyr, purrr, tibble, readr, stringr, glue and the native pipe
   `|>`. Avoid base `lapply`/`sapply`/`data.frame`/`read.csv`. Query the lake from R with dplyr +
   dbplyr (`tbl(con, "customer_day")`), and use `show_query()` to see the SQL. Layer
   transformations are dbplyr pipelines of small named stages, with their business rules in
   config as dplyr strings (silver: `silver:` in `config/domain.yml`; quality: `quality.checks`; gold:
   `config/features.csv`). Only the simulator stays SQL (rule 7). Each run writes the SQL dbplyr
   generated to `data/_meta/*_compiled.sql`. A step hands its dates to the query through a temp
   view or table, so `sql_once()` renders each query once per session.
   dbplyr traps met so far: **every aggregate gets `na.rm = TRUE`** (SQL skips NULLs anyway; without
   it dbplyr's warning check made rendering ~30x slower, and `n_distinct()` counted `row(NULL)`);
   wrap `sql_render()` in `DBI::SQL()` before `glue_sql()`; read config lists with `[["x"]]`, not
   `$x` (partial matching); a dbplyr inequality join prints as `LHS.x >= RHS.y`.
1. Load with `source("R/setup.R")` from the project root. The pipeline's `library()` calls live
   there only. `docs/_common.R` and `dashboards/dashboard.qmd` load their own extras on top.
2. Never hard-code a path, date, threshold or column list in `R/` or `sql/`. It belongs in config.
3. Every file starts with a header comment. A step file uses: `Step NN · name — purpose`, then
   `Reads · Writes · Checks · Config · Adapt · Run · Called by`; others: purpose · inputs ·
   outputs · called by. Every function
   has a roxygen `@param` / `@return`. Keep files under ~200 lines (the simulator SQL is the
   exception).
4. SQL (the simulator, and SQL fragments in R): one CTE per responsibility. Comment every use of `QUALIFY`, `FILTER (WHERE)`, `TRY_CAST`,
   `LAG/LEAD`, `arg_max`, and hive partitioning. Pass values with `glue::glue_sql()`; never paste
   user values into SQL.
5. Writes to the lake go through `R/00_lake.R` only (DuckDB `COPY … PARTITION_BY`). One folder per
   partition date; rewriting a date replaces only that folder.
6. Features may only use silver rows with `activity_date <= snapshot_date`. The no-leakage test
   guards this. Labels are views and are never materialised.
7. Determinism: the simulator uses `hash(...)`, never `random()`. Models draw with
   `withr::with_seed(cfg$models$seed, ...)` (folds, k-means starts, bootstrap), so a retrain gives
   the same model; elsewhere `withr::with_seed` is for tests only.
8. Scripts (`scripts/run_*.R`, `scripts/NN_*.R`) run via `Rscript` from the project root and exit
   non-zero on failure. Pipeline loops are `for` loops, not purrr: purrr wraps a step's error in
   "In index: i" and hides which step failed.
9. Dependencies:
   - pipeline: DBI, duckdb, dplyr, dbplyr, tidyr, purrr, tibble, readr, stringr, glue, yaml, here,
     cli;
   - tests and docs: testthat, withr, quarto, ggplot2 and knitr (docs charts and tables);
   - dashboards only: ggplot2, crosstalk, plotly, reactable, reactablefmtr, htmltools; plus
     rvest/jsonlite/rmarkdown for its render check.
   - apps only: shiny and plotly (`apps/explore/`);
   - data science (steps 3x, attached by `models_attach()`, not by setup.R): rsample, recipes,
     parsnip, workflows, tune, dials, yardstick, tidyclust, cluster, withr (seeds), and the engines
     glmnet and ranger; sf and leaflet for the map (step 36);
   - project library: renv (versions pinned in `renv.lock`).

   Anything else needs a `DECISIONS.md` entry first.
10. `archive/` is read-only reference: the v1 casino project and the Shaper experiment
    (`archive/shaper/`). Don't edit it, source it, or copy code from it without a `DECISIONS.md`
    entry. Changing the core doesn't require keeping the archive working.
11. Work on a branch; never push or merge into `main` without the user.

## Verify
- `Rscript scripts/00_install.R`: once per machine; renv restores the exact versions of `renv.lock`.
  After adding a package: `renv::snapshot()` and commit `renv.lock`.
- `Rscript scripts/run_tests.R`: the whole suite, about five minutes. `tests/testthat/fixtures/golden/`
  holds the silver/gold/label outputs a rewrite must reproduce; regenerate with
  `Rscript tests/make_golden.R` only for an intended change, with a `DECISIONS.md` entry.
- `Rscript scripts/run_rebuild.R`: a full simulator lake into `data/lake`. Rebuild after changing
  features, SQL or config. One step alone: `Rscript scripts/20_silver.R [from [to]]`, and
  `Rscript scripts/22_views.R` prints what the lake holds.
- After changing `config/features.csv`, read `data/_meta/feature_catalog.csv` (each feature's
  compiled dplyr code) and `data/_meta/features_compiled.sql` (the SQL that runs).
- `Rscript scripts/40_dashboard.R`: done only when every check prints PASS. Dashboard rules
  and gotchas are in `dashboards/CLAUDE.md`. `Rscript scripts/42_report.R`: the models report,
  done when every check passes.
- The explorer: `Rscript scripts/41_explore.R`, then open `http://127.0.0.1:4321` (not `localhost`).
  Its server code can be driven headless with `shiny::testServer` on the .qmd's setup + server chunks.
- `quarto render docs/`: the teaching site. `freeze: auto` re-runs only pages whose own source
  changed, so a page that reads config or `R/` can be stale after you change those: render it alone
  (`quarto render docs/90_adapt.qmd`) or delete `docs/_freeze/` first.

## Skills
`add-feature`, `adapt-to-new-domain` and `run-and-debug` are for the lake.
`linked-widget-pair` and `productionize-dashboard` are copied from RD_Quarto_Example and cover the
dashboard.
