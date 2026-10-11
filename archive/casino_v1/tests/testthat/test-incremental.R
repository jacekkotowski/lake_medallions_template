# Step 7 (plan §4.3, §9): the daily run — five edge cases, and full rebuild == full + daily runs.

#' Gold, state, SCD2 (and forward, when built) of a lake in comparable form
lake_snapshot <- function(con, cfg) {
  forward <- if (length(lake_days_present(cfg, "gold_forward"))) fixture_read(con, cfg, "gold_forward")
  list(backward = fixture_read(con, cfg, "gold_backward"),
       state = fixture_read(con, cfg, "gold_state", "int_global_id_gosc"),
       scd2 = fixture_read(con, cfg, "silver_vip_scd2", c("int_global_id_gosc", "valid_from")),
       silver = fixture_read(con, cfg, "silver_player_day"),
       forward = forward)
}

#' Build gold for hand rows: silver for all days, full gold up to full_to, then daily up to daily_to
crafted_lake <- function(rows, full_to, daily_to = NULL, env = parent.frame()) {
  cfg <- fixture_cfg(env)
  con <- fixture_con(cfg, env)
  spec <- fixture_spec(cfg)
  fixture_silver(con, cfg, rows)
  suppressMessages({
    silver_build_vip_scd2(con, cfg, "full", full_to)
    gold_build_backward_full(con, cfg, spec, full_to)
    gold_build_state(con, cfg, spec, "full", full_to)
    if (!is.null(daily_to)) for (t in as.list(seq(full_to + 1, daily_to, by = "day"))) {
      silver_build_vip_scd2(con, cfg, "daily", t)
      gold_build_backward_daily(con, cfg, spec, t)
      gold_build_state(con, cfg, spec, "daily", t)
    }
  })
  list(cfg = cfg, con = con, spec = spec)
}

d0 <- as.Date("2025-03-01")

test_that("edge case 1: a player returning after more than W_MAX days gets exact features", {
  w_max <- attr(spec_load(cfg), "w_max")
  back <- d0 + w_max + 30
  rows <- dplyr::bind_rows(
    fixture_source_rows(int_global_id_gosc = 1, doba_hazardowa = d0 + 0:2, bet_amt = c(100, 200, 300), pierwszy_holding = c(1L, 0L, 0L)),
    fixture_source_rows(int_global_id_gosc = 1, doba_hazardowa = back, bet_amt = 50))
  incremental <- crafted_lake(rows, full_to = back - 1, daily_to = back)
  full <- crafted_lake(rows, full_to = back)
  a <- lake_snapshot(incremental$con, incremental$cfg)
  b <- lake_snapshot(full$con, full$cfg)
  expect_equal(fixture_diff_columns(a$backward, b$backward), character())
  last <- a$backward[a$backward$hazard_date == back, ]
  expect_equal(last$bet_30d_before, 0)                   # empty window
  expect_true(is.na(last$bet_amt_day_ma7) || last$bet_amt_day_ma7 == 0)
  expect_equal(last$ltv_bet_before, 600)                 # history from state
  expect_equal(last$visit_seq_period, 4)
  expect_equal(last$days_since_prev_visit, as.numeric(back - (d0 + 2)))
})

test_that("edge case 2: a new player on T gets a state row, with and without the first-visit flag", {
  t <- d0 + 6
  rows <- dplyr::bind_rows(
    fixture_source_rows(int_global_id_gosc = 1, doba_hazardowa = d0 + 0:5, pierwszy_holding = c(1L, rep(0L, 5))),
    fixture_source_rows(int_global_id_gosc = 2, doba_hazardowa = t, pierwszy_holding = 1L),
    fixture_source_rows(int_global_id_gosc = 3, doba_hazardowa = t, pierwszy_holding = 0L))   # fallback
  incremental <- crafted_lake(rows, full_to = t - 1, daily_to = t)
  full <- crafted_lake(rows, full_to = t)
  a <- lake_snapshot(incremental$con, incremental$cfg)
  b <- lake_snapshot(full$con, full$cfg)
  expect_equal(a$state, b$state)
  expect_equal(fixture_diff_columns(a$backward, b$backward), character())
  new <- a$state[a$state$int_global_id_gosc %in% c(2, 3), ]
  expect_equal(new$first_active_date, c(t, t))
  expect_equal(new$first_event_date__pierwszy_holding_eod, c(t, NA))    # NA = first visit date from fallback
  expect_equal(a$backward$days_since_first_visit[a$backward$int_global_id_gosc %in% c(2, 3)], c(0, 0))
})

test_that("edge case 3: a run that would skip days is refused with the catch-up instruction", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  spec <- fixture_spec(cfg)
  fixture_silver(con, cfg, fixture_source_rows(int_global_id_gosc = 1, doba_hazardowa = d0))
  suppressMessages({
    gold_build_backward_full(con, cfg, spec, d0)
    gold_build_state(con, cfg, spec, "full", d0)
  })
  err <- expect_error(pipeline_daily_day(con, cfg, spec, d0 + 3), class = "rd_pipeline_behind")
  expect_equal(err$state_as_of, d0)
  expect_match(conditionMessage(err), "Rscript scripts/run_daily.R 2025-03-02 2025-03-04", fixed = TRUE)
  expect_false(file.exists(lake_whole_file(cfg, "gold_state_prev")))    # nothing was written
})

test_that("edge case 4: re-running a successful day replaces its files with identical content", {
  rows <- fixture_source_rows(int_global_id_gosc = c(1, 1, 1, 2), doba_hazardowa = d0 + c(0, 1, 2, 2),
                              bet_amt = c(10, 20, 30, 40), status_vip = c(0L, 1L, 1L, 2L))
  lk <- crafted_lake(rows, full_to = d0 + 1, daily_to = d0 + 2)
  once <- lake_snapshot(lk$con, lk$cfg)
  Sys.sleep(1.1)
  suppressMessages({
    silver_build_vip_scd2(lk$con, lk$cfg, "daily", d0 + 2)
    gold_build_backward_daily(lk$con, lk$cfg, lk$spec, d0 + 2)
    gold_build_state(lk$con, lk$cfg, lk$spec, "daily", d0 + 2)
  })
  twice <- lake_snapshot(lk$con, lk$cfg)
  expect_equal(twice, once)                                             # no double-added totals
  expect_length(lake_day_files(lk$cfg, "gold_backward", d0 + 2), 1)
})

test_that("edge case 5: re-running after a failure between gold backward and state gives the same result", {
  rows <- fixture_source_rows(int_global_id_gosc = c(1, 1, 2), doba_hazardowa = d0 + c(0, 1, 1), bet_amt = c(5, 6, 7))
  reference <- crafted_lake(rows, full_to = d0, daily_to = d0 + 1)
  lk <- crafted_lake(rows, full_to = d0)
  suppressMessages({
    silver_build_vip_scd2(lk$con, lk$cfg, "daily", d0 + 1)
    gold_build_backward_daily(lk$con, lk$cfg, lk$spec, d0 + 1)            # ... and the run dies here
    silver_build_vip_scd2(lk$con, lk$cfg, "daily", d0 + 1)                # re-run of the whole day
    gold_build_backward_daily(lk$con, lk$cfg, lk$spec, d0 + 1)
    gold_build_state(lk$con, lk$cfg, lk$spec, "daily", d0 + 1)
  })
  expect_equal(lake_snapshot(lk$con, lk$cfg), lake_snapshot(reference$con, reference$cfg))
})

test_that("full rebuild over [S, E] == full rebuild over [S, E-10] + 10 daily runs (all columns)", {
  full_cfg <- fixture_lake()
  full_con <- fixture_con(full_cfg)
  spec <- fixture_spec(full_cfg)
  inc_cfg <- fixture_cfg()
  end_day <- Sys.Date() - 1
  suppressMessages({
    pipeline_full_rebuild(inc_cfg, spec, end_day = end_day - 10, workers = 1)
    pipeline_daily(inc_cfg, spec, seq(end_day - 9, end_day, by = "day"))
  })
  inc_con <- fixture_con(inc_cfg)
  a <- lake_snapshot(inc_con, inc_cfg)
  b <- lake_snapshot(full_con, full_cfg)
  expect_gt(nrow(b$backward), 1000)
  expect_equal(fixture_diff_columns(a$silver, b$silver), character())
  expect_equal(fixture_diff_columns(a$backward, b$backward), character())
  expect_equal(fixture_diff_columns(a$state, b$state), character())
  expect_equal(a$scd2, b$scd2)
  expect_gt(nrow(b$forward), 1000)
  expect_equal(fixture_diff_columns(a$forward, b$forward), character())   # step 8: open-window rewrite == full
  expect_setequal(lake_days_present(inc_cfg, "gold_backward"), lake_days_present(full_cfg, "gold_backward"))
})
