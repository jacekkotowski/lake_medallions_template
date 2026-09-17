# Step 10 (plan §4.6, §9): run log in every runner, run-time sanity checks.

.runlog_template <- new.env()

#' A small lake built by the runners (full rebuild up to 3 days ago + 3 daily runs), copied per test
runlog_lake <- function(env = parent.frame()) {
  if (is.null(.runlog_template$cfg)) {
    template <- fixture_cfg(testthat::teardown_env())
    template$source$simulator$n_players <- 60
    template$period$start <- Sys.Date() - 120
    template$reconcile$sample_modulus <- 1
    spec <- fixture_spec(template)
    end_day <- Sys.Date() - 1
    suppressMessages({
      pipeline_full_rebuild(template, spec, end_day = end_day - 3, workers = 1)
      pipeline_daily(template, spec, seq(end_day - 2, end_day, by = "day"))
    })
    .runlog_template$cfg <- template
    .runlog_template$spec <- spec
  }
  template <- .runlog_template$cfg
  cfg <- fixture_cfg(env)
  cfg[c("source", "period", "reconcile")] <- template[c("source", "period", "reconcile")]
  for (dataset in c("lake_root", "meta")) {
    to <- lake_path(cfg, dataset)
    dir.create(dirname(to), recursive = TRUE, showWarnings = FALSE)
    file.copy(lake_path(template, dataset), dirname(to), recursive = TRUE)
  }
  list(cfg = cfg, spec = .runlog_template$spec, con = fixture_con(cfg, env))
}

test_that("full rebuild and daily runs write one ok row per step to the run log", {
  lk <- runlog_lake()
  runs <- meta_log_read(lk$con, lk$cfg, "runs")
  full <- runs[runs$mode == "full", ]
  expect_equal(full$step, c("wipe", "bronze_ingest", "silver_player_day", "silver_vip_scd2", "gold_backward",
                            "gold_state", "gold_forward", "feature_catalog", "sanity_checks"))
  expect_true(all(full$status == "ok"))
  expect_equal(unique(full$target_day), Sys.Date() - 4)
  expect_gt(full$rows[full$step == "gold_backward"], 0)
  expect_true(all(full$seconds >= 0))
  daily <- runs[runs$mode == "daily", ]
  expect_equal(sort(unique(daily$target_day)), seq(Sys.Date() - 3, Sys.Date() - 1, by = "day"))
  expect_equal(unique(table(daily$target_day)), 10L)                  # 10 steps per day
  expect_true(all(daily$status == "ok"))
  expect_equal(nrow(runs), dplyr::n_distinct(runs$run_id, runs$target_day, runs$step))   # contract key
})

test_that("a re-run of a day logs the bronze step as skipped", {
  lk <- runlog_lake()
  suppressMessages(pipeline_daily(lk$cfg, lk$spec, Sys.Date() - 1))
  runs <- meta_log_read(lk$con, lk$cfg, "runs")
  last <- runs[runs$run_id == max(runs$run_id[runs$mode == "daily"]), ]
  expect_equal(last$status[last$step == "bronze_ingest"], "skipped")
  expect_true(all(last$status[last$step != "bronze_ingest"] == "ok"))
})

test_that("a failing step is logged as failed, stops the run and keeps its error class", {
  lk <- runlog_lake()
  err <- expect_error(suppressMessages(pipeline_daily(lk$cfg, lk$spec, Sys.Date() + 2)), class = "rd_pipeline_behind")
  expect_equal(err$step, "check_state_base")
  runs <- meta_log_read(lk$con, lk$cfg, "runs")
  failed <- runs[runs$target_day == Sys.Date() + 2, ]
  expect_equal(failed$step, "check_state_base")
  expect_equal(failed$status, "failed")
  expect_match(failed$message, "pipeline behind")
})

test_that("sanity checks pass on a consistent lake and name each broken invariant", {
  lk <- runlog_lake()
  t <- Sys.Date() - 1
  ok <- suppressMessages(run_sanity_checks(lk$con, lk$cfg, lk$spec, "daily", t))
  expect_true(all(ok$ok))
  expect_gte(nrow(ok), 9)

  # a missing gold backward day, and a state that is not as of the run day
  file.remove(lake_day_files(lk$cfg, "gold_backward", t - 1))
  err <- expect_error(suppressMessages(run_sanity_checks(lk$con, lk$cfg, lk$spec, "daily", t + 1)),
                      class = "rd_sanity_error")
  failed <- err$checks$check[!err$checks$ok]
  expect_true("gold_backward days == silver days" %in% failed)
  expect_true("gold_backward rows == silver rows" %in% failed)
  expect_true("player_state as of the run day" %in% failed)
  expect_false("gold_forward days == silver days" %in% failed)
})

test_that("a reconciliation is logged as ok, or as DRIFT with a message", {
  lk <- runlog_lake()
  res <- suppressMessages(pipeline_reconcile(lk$cfg, lk$spec, run_number = 0))
  expect_equal(res$status, "OK")
  state_file <- lake_whole_file(lk$cfg, "gold_state")
  suppressMessages(lake_write_whole(lk$con, lk$cfg, glue::glue_sql(
    "SELECT * REPLACE (last_active_date + 1 AS last_active_date) FROM read_parquet({state_file})", .con = lk$con),
    "gold_state"))
  drift <- suppressMessages(pipeline_reconcile(lk$cfg, lk$spec, run_number = 0))
  expect_equal(drift$status, "DRIFT")
  runs <- meta_log_read(lk$con, lk$cfg, "runs")
  rec <- runs[runs$mode == "reconcile", ]
  expect_equal(rec$status, c("ok", "DRIFT"))
  expect_match(rec$message[2], "differing cell")
})
