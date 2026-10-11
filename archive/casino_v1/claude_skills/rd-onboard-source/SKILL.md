---
name: rd-onboard-source
description: Point RD_lake_medallions at new source data — connect the SQL Server extract, a changed source schema or table, a new code value, or new simulator behaviour for tests. Use when the question is "how do I load X into bronze", "the source changed", or the MSSQL connector fails.
---

# Onboarding a source into bronze

## When
- Switching from the simulator to SQL Server, or to another table/server.
- The source adds/renames a column, changes a type, or a new code value appears (e.g. a VIP level).
- The connector fails (driver, credentials, parameters, wrong columns).
- Tests need a behaviour the simulator does not produce yet.

## Inputs
- `config/contracts/bronze_fact_hourly.yml` — **the interface**: whatever the source is,
  `source_fetch_hourly()` returns these columns minus `_ingest_ts, _batch_id, _source, year, month`.
- `config/pipeline_config.yml` → `source` (kind; mssql: driver, server, database, schema, table,
  trusted_connection, encrypt, trust_server_certificate, query_file; simulator parameters), `vip_sort_order`.
- `R/01_source_mssql.R`, `sql/source_fact_hourly.sql` (T-SQL, `{table}` + two `?`), `sql/simulator_hourly.sql`.
- Tests: `tests/testthat/test-source-mssql.R` (+ `fixtures/source_fact_hourly_duckdb.sql`), `test-bronze-ingest.R`.
- Docs: `docs/01_bronze.qmd` (connector + simulator), `docs/07_runbook.qmd` § Connecting to SQL Server.

## Steps — connect SQL Server
1. `odbc::odbcListDrivers()$name` must contain `source.mssql.driver` (default "ODBC Driver 18 for SQL Server";
   the dev machine had only legacy "SQL Server"). `mssql_connect()` says which drivers exist if not.
2. Fill `server`, `database`, `schema`, `table`. Auth: `trusted_connection: true`, or false + env vars
   `RD_MSSQL_UID` / `RD_MSSQL_PWD` for the scheduler account. Never put credentials in config.
3. Inspect the query: `cat(source_query_sql(cfg))` (ANSI quotes offline; brackets on a live connection).
4. Smoke test one closed day (runbook §3): `source_fetch_hourly(day, day, cfg)` with `cfg$source$kind <- "mssql"`.
   It aborts `rd_source_error` if the returned columns differ from the contract.
5. `source.kind: mssql`, then `Rscript scripts/run_full_rebuild.R --wipe-bronze`.

## Steps — new or changed source columns
1. Contract: add the column (`type` DuckDB name, `nullable`, `min`/`max`/`allowed`).
2. T-SQL: add it to `sql/source_fact_hourly.sql` with the contract name as output name; keep `{table}`,
   the two `?` (date_from, date_to), `DATEADD(hour, godzina24, …) AS hazard_ts`. No `?` characters in code
   other than the two parameters (comments are ignored by the check).
3. Test twin: add the same column to `tests/testthat/fixtures/source_fact_hourly_duckdb.sql` (DuckDB dialect).
4. Simulator: add a draw in `sql/simulator_hourly.sql` — `(hash(int_global_id_gosc, doba_hazardowa,
   godzina24, 'new_name') % 1000000) / 1000000.0`; never `random()`; rates/scales in `source.simulator`.
5. Bronze needs no code change (casts by contract). For silver use, continue with `rd-add-silver-column`.

## Steps — a new behaviour profile for tests
1. Add under `source.simulator.profiles` (`p_day`, optional `p_weekend`, `bet_scale`, `start_rank`).
   Profile = player index mod number of profiles → adding one reshuffles who is who; check tests that
   depend on profiles ("behaviours later tests rely on" in `test-bronze-ingest.R`).
2. Special timing rules (like churner, returner) are CASE branches in CTE `activity`; assert the new
   behaviour in that same test so it cannot vanish silently.

## Verify
- `Rscript scripts/run_tests.R` exit 0. `test-source-mssql.R` runs the ODBC round trip only when the DuckDB ODBC
  driver loads; otherwise that one test is skipped with the reason — say so in progress.md.
- After a real ingest: `contract_check(con, "SELECT * FROM <lake_scan bronze>", "bronze_fact_hourly")` all zeros.
- Re-ingesting a day without `force` is `skipped`; with `force` a second file appears.

## Traps
- Bronze is append-only: never delete bronze files to "fix" a day; ingest with `force = TRUE`, then full rebuild.
- A new `status_vip` code must be added to `vip_sort_order` **and** the contract's `allowed` list, else EOD status is NULL.
- Switching simulator → mssql without `--wipe-bronze` mixes simulated and real batches.
- odbc returns BIGINT as numeric (`bigint = "numeric"`) and datetime2 in UTC (`timezone = "UTC"`); bronze casts to
  the contract anyway, but compare in UTC when debugging.
- Simulator determinism: every draw keyed by (player, day[, hour], name). Drawing on anything that depends on
  the fetched range breaks the idempotency tests.
- The T-SQL is only statically tested; a real server smoke test is the only proof it runs.
