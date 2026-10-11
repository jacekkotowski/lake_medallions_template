# Plan §9: every layer matches its YAML contract. Layers are added as their steps land.

test_that("bronze matches its contract", {
  cfg <- fixture_lake("bronze")
  con <- fixture_con(cfg)
  report <- contract_check(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'bronze')}", .con = con),
                           "bronze_fact_hourly")
  expect_true(all(report$n == 0))
  expect_true("key__duplicates" %in% report$rule)
})

test_that("silver player_day matches its contract, covers every bronze day, and has player bloom filters", {
  cfg <- fixture_lake(c("bronze", "silver"))
  con <- fixture_con(cfg)
  report <- contract_check(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'silver_player_day')}",
                                               .con = con), "silver_player_day")
  expect_true(all(report$n == 0))
  expect_equal(lake_days_present(cfg, "silver_player_day"), lake_days_present(cfg, "bronze"))
  sanity <- run_sql(con, glue::glue_sql(
    "SELECT (SELECT count(*) FROM {lake_scan(con, cfg, 'silver_player_day')}) AS silver_rows,
            (SELECT count(*) FROM {lake_scan(con, cfg, 'bronze')}) AS bronze_rows", .con = con), fetch = TRUE)
  expect_lte(sanity$silver_rows, sanity$bronze_rows)                  # plan §9 row-count sanity
  one_file <- Sys.glob(lake_glob(cfg, "silver_player_day"))[1]
  bloom <- run_sql(con, glue::glue_sql(
    "SELECT bool_and(bloom_filter_offset IS NOT NULL) AS b FROM parquet_metadata({one_file})
     WHERE path_in_schema = 'int_global_id_gosc'", .con = con), fetch = TRUE)
  expect_true(bloom$b)
})

test_that("gold features_backward, features_forward, player_state and SCD2 match their contracts", {
  cfg <- fixture_lake()
  con <- fixture_con(cfg)
  spec <- fixture_spec(cfg)
  backward <- contract_check(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'gold_backward')}", .con = con),
                             "gold_features_backward")
  expect_true(all(backward$n == 0))
  expect_equal(lake_days_present(cfg, "gold_backward"), lake_days_present(cfg, "silver_player_day"))
  cols <- names(run_sql(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'gold_backward')} LIMIT 0", .con = con),
                        fetch = TRUE))
  backward_spec <- spec[spec$class != "C", ]
  expected_features <- unlist(purrr::map(seq_len(nrow(backward_spec)), ~ spec_expand_names(backward_spec[.x, ])))
  expect_true(all(expected_features %in% cols))
  state <- contract_check(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'gold_state')}", .con = con),
                          "gold_player_state")
  expect_true(all(state$n == 0))
  expect_true(all(spec_state_columns(spec, con)$column %in%
                    names(run_sql(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'gold_state')} LIMIT 0",
                                                      .con = con), fetch = TRUE))))
  forward <- contract_check(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'gold_forward')}", .con = con),
                            "gold_features_forward")
  expect_true(all(forward$n == 0))
  expect_equal(lake_days_present(cfg, "gold_forward"), lake_days_present(cfg, "gold_backward"))
  scd2 <- contract_check(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'silver_vip_scd2')}", .con = con),
                         "silver_vip_scd2")
  expect_true(all(scd2$n == 0))
})

test_that("contract_check reports every kind of violation at once", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  bad <- "
    SELECT * FROM (VALUES
      (1::BIGINT, 24::SMALLINT, NULL::VARCHAR, 'x'),
      (1::BIGINT, 24::SMALLINT, 'mssql',       'y')
    ) AS t(int_global_id_gosc, godzina24, _source, extra)"
  err <- expect_error(contract_check(con, bad, "bronze_fact_hourly"), class = "rd_contract_error")
  v <- err$violations
  expect_true(any(grepl("^missing column hazard_ts$", v)))
  expect_true(any(grepl("^unexpected column extra$", v)))
  expect_true(any(grepl("^godzina24__above_max: 2 rows$", v)))
  expect_true(any(grepl("^_source__null: 1 rows$", v)))
  expect_false(any(grepl("key", v)))                  # key columns missing -> key check skipped

  wrong_type <- "SELECT 1::INTEGER AS int_global_id_gosc"
  err <- expect_error(contract_check(con, wrong_type, "bronze_fact_hourly"), class = "rd_contract_error")
  expect_true(any(grepl("int_global_id_gosc has type INTEGER, contract says BIGINT", err$violations)))
})

test_that("contract_check finds duplicate keys and values outside allowed sets", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  rows <- fixture_source_rows(int_global_id_gosc = c(1, 1), status_vip = c(0L, 9L))
  bronze_write_batch(con, cfg, rows, rows$doba_hazardowa[1], run_id = "20260101000000")
  err <- expect_error(contract_check(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'bronze')}",
                                                         .con = con), "bronze_fact_hourly"),
                      class = "rd_contract_error")
  expect_true(any(grepl("status_vip__not_allowed: 1 rows", err$violations)))
  expect_true(any(grepl("key \\(int_global_id_gosc, hazard_ts, _batch_id\\) duplicated 1 times", err$violations)))
})

test_that("a missing contract file is refused", {
  expect_error(contract_load("no_such_contract"), class = "rd_contract_missing")
})
