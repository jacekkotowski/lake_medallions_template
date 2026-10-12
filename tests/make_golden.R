#!/usr/bin/env Rscript
# make_golden.R — write the golden outputs that test-golden.R compares against.
# Run ONLY when a change to silver/gold/labels is intended to change numbers, and say why in
# DECISIONS.md. Inputs: the two test lakes of helper-golden.R. Outputs: tests/testthat/fixtures/golden/
# Usage: Rscript tests/make_golden.R
source(here::here("tests", "testthat", "helper.R"))
source(here::here("tests", "testthat", "helper-fixture.R"))
source(here::here("tests", "testthat", "helper-golden.R"))

dir.create(here::here("tests", "testthat", "fixtures", "golden"), showWarnings = FALSE)
iwalk(golden_lakes(), \(make_cfg, lake) {
  env <- environment()
  c <- make_cfg(env)
  run_rebuild(c, spec)
  con <- test_con(c, env)
  views_register(con, c)
  iwalk(golden_tables(con), \(rows, table) {
    duckdb::duckdb_register(con, "golden_rows", rows)
    DBI::dbExecute(con, glue_sql("COPY golden_rows TO {golden_path(lake, table)} (FORMAT parquet)", .con = con))
    duckdb::duckdb_unregister(con, "golden_rows")
    cli::cli_alert_success("{lake}_{table}: {nrow(rows)} rows")
  })
})
