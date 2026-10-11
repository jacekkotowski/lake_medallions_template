# CLAUDE.md — rules for the implementing model (Phase 2)

You are implementing `docs/00_architecture_plan.qmd`. Read it fully before touching any file.
The plan is authoritative. You do not redesign; you implement and report.

## Working rules
1. Follow the implementation order in plan §11. One step at a time. Tests green before the next step.
2. Record every deviation, blocker, or API discovery in `progress.md` under "Decisions & findings" — never silently work around a plan instruction.
3. Plain project, not a package: functions live in `R/*.R`, loaded by `source("R/00_setup.R")`. No `library()` calls inside function files; all in `00_setup.R`.
4. Style: tidyverse idioms, named constants from `config/pipeline_config.yml` (never hard-code thresholds/paths/dates), roxygen-style headers on every function (`@param`, `@return`), surgical edits over rewrites.
5. SQL: every non-trivial query is a file in `sql/` with named CTEs, one CTE per responsibility, comments explaining any of: `QUALIFY`, `FILTER (WHERE)`, `TRY_CAST`, `RANGE BETWEEN INTERVAL`, `LAG/LEAD`. Parameters via `glue::glue_sql` or `DBI::dbBind` — never string-paste user values.
6. Engine boundary: duckplyr for scans/filters/aggregates with `prudence = "stingy"` through `lake_read()`; raw SQL for window frames with intervals, QUALIFY, ASOF, SCD2. All Parquet writes through `lake_write_days()` (DuckDB COPY TO). Never `arrow::write_dataset` in pipeline code.
7. Determinism: no `random()` inside DuckDB queries that involve joins; use `hash()` of row keys. In R use `withr::with_seed` only in tests.
8. Every runner script (`scripts/run_*.R`) must be runnable via `Rscript` from the project root and exit non-zero on failure.
9. Do not add dependencies beyond: DBI, duckdb, duckplyr, dplyr, dbplyr, arrow, glue, yaml, here, lubridate, purrr, tibble, rlang, cli, future, furrr, odbc, testthat, withr, quarto. If you believe another is needed, write it in `progress.md` and stop that step.
10. When a plan instruction cannot be executed as written (API missing, version mismatch), implement the fallback named in plan §13 if one exists; otherwise stop and record.

## Definition of done per step
- Code + tests for the step exist and pass with `Rscript scripts/run_tests.R`.
- `progress.md` checkbox ticked with date.
- Any new function appears in the relevant `docs/0X_*.qmd` with a one-paragraph explanation and an inspectable example (small `collect()` on the simulator data).
