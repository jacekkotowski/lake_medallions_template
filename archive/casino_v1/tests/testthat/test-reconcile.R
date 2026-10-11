# Step 9 (plan §4.4, §9): sample reconciliation — full path vs incremental lake, drift detection.

.reconcile_template <- new.env()

#' A small incremental lake (full rebuild up to 5 days ago, then 5 daily runs), built once per session
#' and copied for each test so tests can tamper with it independently
reconcile_lake <- function(env = parent.frame()) {
  if (is.null(.reconcile_template$cfg)) {
    template <- fixture_cfg(testthat::teardown_env())
    template$source$simulator$n_players <- 80
    template$period$start <- Sys.Date() - 130
    template$reconcile$sample_modulus <- 1     # every player, so any injected drift is in the sample
    spec <- fixture_spec(template)
    end_day <- Sys.Date() - 1
    suppressMessages({
      pipeline_full_rebuild(template, spec, end_day = end_day - 5, workers = 1)
      pipeline_daily(template, spec, seq(end_day - 4, end_day, by = "day"))
    })
    .reconcile_template$cfg <- template
    .reconcile_template$spec <- spec
  }
  template <- .reconcile_template$cfg
  cfg <- fixture_cfg(env)
  cfg[c("source", "period", "reconcile")] <- template[c("source", "period", "reconcile")]
  for (dataset in c("lake_root", "meta")) {
    to <- lake_path(cfg, dataset)
    dir.create(dirname(to), recursive = TRUE, showWarnings = FALSE)
    file.copy(lake_path(template, dataset), dirname(to), recursive = TRUE)
  }
  list(cfg = cfg, spec = .reconcile_template$spec, con = fixture_con(cfg, env))
}

#' Rewrite one whole dataset file with a SQL expression replacing one column
tamper_whole <- function(con, cfg, dataset, column, new_value_sql) {
  file <- lake_whole_file(cfg, dataset)
  lake_write_whole(con, cfg, glue::glue_sql("SELECT * REPLACE ({DBI::SQL(new_value_sql)} AS {`column`})
                                             FROM read_parquet({file})", .con = con), dataset)
}

test_that("an incremental lake reconciles without differences and the result is written", {
  lk <- reconcile_lake()
  res <- suppressMessages(reconcile_sample(lk$con, lk$cfg, lk$spec, run_number = 0))
  expect_equal(res$status, "OK")
  expect_equal(nrow(res$diff), 0)
  expect_equal(res$as_of, Sys.Date() - 1)
  expect_gt(res$sample_players, 20)
  expect_true(file.exists(res$file))
  written <- run_sql(lk$con, glue::glue_sql("SELECT * FROM read_parquet({res$file})", .con = lk$con), fetch = TRUE)
  expect_equal(nrow(written), 0)
  expect_setequal(names(written), c("dataset", "int_global_id_gosc", "hazard_date", "column_name", "expected", "actual",
                                    "as_of", "run_number", "reconcile_run_id"))
})

test_that("an edited player_state row is reported as DRIFT naming the player and column", {
  lk <- reconcile_lake()
  victim <- run_sql(lk$con, glue::glue_sql("SELECT min(int_global_id_gosc) AS p FROM {lake_scan(lk$con, lk$cfg, 'gold_state')}",
                                           .con = lk$con), fetch = TRUE)$p
  suppressMessages(tamper_whole(lk$con, lk$cfg, "gold_state", "sum_incl__bet_amt_day",
                                glue::glue("CASE WHEN int_global_id_gosc = {victim} THEN sum_incl__bet_amt_day + 1
                                            ELSE sum_incl__bet_amt_day END")))
  res <- suppressMessages(reconcile_sample(lk$con, lk$cfg, lk$spec, run_number = 0))
  expect_equal(res$status, "DRIFT")
  expect_equal(res$diff$dataset, "player_state")
  expect_equal(res$diff$int_global_id_gosc, victim)
  expect_equal(res$diff$column_name, "sum_incl__bet_amt_day")
  expect_equal(as.numeric(res$diff$actual) - as.numeric(res$diff$expected), 1)
})

test_that("an edited gold value and a missing gold row are both reported", {
  lk <- reconcile_lake()
  day <- Sys.Date() - 3
  file <- lake_day_files(lk$cfg, "gold_backward", day)
  stopifnot(length(file) == 1)
  rows <- run_sql(lk$con, glue::glue_sql("SELECT int_global_id_gosc FROM read_parquet({file}) ORDER BY 1 LIMIT 2",
                                         .con = lk$con), fetch = TRUE)$int_global_id_gosc
  # player rows[1]: ltv_bet_before off by 0.5; player rows[2]: row deleted
  suppressMessages(lake_write_days(lk$con, lk$cfg, glue::glue_sql(
    "SELECT * REPLACE (CASE WHEN int_global_id_gosc = {rows[1]} THEN ltv_bet_before + 0.5 ELSE ltv_bet_before END
                       AS ltv_bet_before)
     FROM {lake_scan(lk$con, lk$cfg, 'gold_backward')}
     WHERE hazard_date = {day} AND int_global_id_gosc <> {rows[2]}", .con = lk$con), day, "gold_backward"))
  res <- suppressMessages(reconcile_sample(lk$con, lk$cfg, lk$spec, run_number = 0))
  expect_equal(res$status, "DRIFT")
  backward <- res$diff[res$diff$dataset == "features_backward", ]
  expect_equal(nrow(backward), 2)
  expect_equal(backward$column_name[backward$int_global_id_gosc == rows[1]], "ltv_bet_before")
  missing <- backward[backward$int_global_id_gosc == rows[2], ]
  expect_equal(c(missing$column_name, missing$expected, missing$actual), c("(row)", "present", "absent"))
  expect_true(all(backward$hazard_date == day))
})

test_that("open forward rows are not compared; doubles within tolerance are equal", {
  lk <- reconcile_lake()
  day <- Sys.Date() - 2                                              # open: labels still censored
  suppressMessages(lake_write_days(lk$con, lk$cfg, glue::glue_sql(
    "SELECT * REPLACE (1 - COALESCE(churn_30d, 0) AS churn_30d)
     FROM {lake_scan(lk$con, lk$cfg, 'gold_forward')} WHERE hazard_date = {day}", .con = lk$con), day, "gold_forward"))
  tiny <- as.numeric(lk$cfg$reconcile$tolerance) / 10
  suppressMessages(tamper_whole(lk$con, lk$cfg, "gold_state", "sum_incl__bet_amt_day",
                                glue::glue("sum_incl__bet_amt_day * (1 + {tiny})")))
  res <- suppressMessages(reconcile_sample(lk$con, lk$cfg, lk$spec, run_number = 0))
  expect_equal(res$status, "OK")
})

test_that("the sample rotates: 20 run numbers cover every player exactly once", {
  cfg <- fixture_lake()
  con <- fixture_con(cfg)
  counts <- purrr::map_dbl(0:19, function(r) {
    run_sql(con, glue::glue_sql("SELECT count(*) AS n FROM {lake_scan(con, cfg, 'gold_state')}
                                 WHERE {reconcile_sample_filter(con, cfg, r)}", .con = con), fetch = TRUE)$n
  })
  total <- run_sql(con, glue::glue_sql("SELECT count(*) AS n FROM {lake_scan(con, cfg, 'gold_state')}", .con = con),
                   fetch = TRUE)$n
  expect_equal(sum(counts), total)
  expect_true(all(counts < total))                                  # each run is a proper sample
  expect_equal(reconcile_sample_filter(con, cfg, 3), reconcile_sample_filter(con, cfg, 23))
})
