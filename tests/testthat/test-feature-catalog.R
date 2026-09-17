# Step 12 (plan §3.1): the feature catalog describes every generated gold column.

test_that("the catalog covers exactly the generated gold columns of both datasets", {
  cfg <- fixture_lake()
  con <- fixture_con(cfg)
  spec <- fixture_spec(cfg)
  catalog <- feature_catalog(con, cfg, spec)

  gold_columns <- function(dataset) {
    names(run_sql(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, dataset)} LIMIT 0", .con = con), fetch = TRUE))
  }
  silver_columns <- spec_silver_columns()
  backward <- setdiff(gold_columns("gold_backward"), c(silver_columns, "year", "month", "_backward_run_id"))
  forward <- setdiff(gold_columns("gold_forward"), c("int_global_id_gosc", "hazard_date", "year", "month",
                                                     "_forward_run_id"))
  expect_setequal(catalog$feature_name[catalog$dataset == "gold_features_backward"], backward)
  expect_setequal(catalog$feature_name[catalog$dataset == "gold_features_forward"], forward)
  expect_false(anyDuplicated(catalog$feature_name) > 0)
})

test_that("every spec feature carries its SQL, and class B differs between full and daily mode", {
  cfg <- fixture_lake()
  con <- fixture_con(cfg)
  spec <- fixture_spec(cfg)
  catalog <- feature_catalog(con, cfg, spec)
  from_spec <- catalog[!is.na(catalog$spec_name), ]
  expect_true(all(nzchar(from_spec$sql_full)))
  # the stateful families read player_state in daily mode; frequency_ratio is class B but a
  # current-row ratio, so its expression is the same in both modes
  b <- from_spec[from_spec$family %in% c("cumulative", "counter_since_event", "recency_prev_visit", "event_flag"), ]
  expect_true(all(b$sql_full != b$sql_daily))
  expect_match(b$sql_daily[b$feature_name == "ltv_bet_before"], "state__sum_incl__bet_amt_day", fixed = TRUE)
  a <- from_spec[from_spec$class == "A", ]
  expect_equal(a$sql_full, a$sql_daily)                       # windowed features: one expression, both modes
  expect_equal(sort(catalog$horizon[catalog$feature_name %in% c("bet_amt_day_ma7", "bet_amt_day_ma30")]), c(7, 30))
  expect_true(all(c("churn_90d", "label_final_flag", "next_visit_date") %in%
                    catalog$feature_name[catalog$family %in% c("label", "forward_fixed")]))
})

test_that("both runners write the catalog file next to the lake", {
  cfg <- fixture_lake()
  con <- fixture_con(cfg)
  file <- file.path(lake_path(cfg, "meta"), "feature_catalog.parquet")
  expect_true(file.exists(file))
  written <- run_sql(con, glue::glue_sql("SELECT * FROM read_parquet({file})", .con = con), fetch = TRUE)
  expect_equal(nrow(written), nrow(feature_catalog(con, cfg, fixture_spec(cfg))))
  expect_true("_catalog_run_id" %in% names(written))
  runs <- meta_log_read(con, cfg, "runs")
  expect_true("feature_catalog" %in% runs$step[runs$mode == "full"])
})
