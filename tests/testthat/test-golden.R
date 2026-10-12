# test-golden.R — the rewritten layers must reproduce the pre-rewrite outputs exactly.
# Golden files: fixtures/golden/, written by tests/make_golden.R (see helper-golden.R).

test_that("silver, gold and labels match the golden outputs on both test lakes", {
  iwalk(golden_lakes(), \(make_cfg, lake) {
    env <- environment()
    c <- make_cfg(env)
    run_rebuild(c, spec)
    con <- test_con(c, env)
    views_register(con, c)
    iwalk(golden_tables(con), \(rows, table) {
      golden <- tbl(con, sql(glue_sql("SELECT * FROM read_parquet({golden_path(lake, table)})", .con = con))) |>
        collect()
      expect_equal(rows, golden, label = str_c(lake, "_", table))
    })
  })
})
