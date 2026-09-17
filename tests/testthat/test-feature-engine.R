# Steps 5–7 (plan §7, §9): the feature engine against a hand-computed 3-player fixture, and
# full mode == daily mode feature by feature.
#
# Fixture (one hour per visit; d0 = 2025-06-28, so visits cross the June/July and July/August boundaries):
#   player 1: d0 bet 100 (first-visit flag, VIP code 0) · d0+1 bet 200 (code 1) · d0+3 bet 50 (code 5 = rank 2)
#             · d0+10 bet 400 (code 1)
#   player 2: d0 bet 10 · d0+40 bet 20 (VIP code 2 both days, no first-visit flag -> fallback)
#   player 3: d0+5 bet 70 (first-visit flag)

d0 <- as.Date("2025-06-28")

hand_rows <- function() {
  dplyr::bind_rows(
    fixture_source_rows(int_global_id_gosc = 1, doba_hazardowa = d0 + c(0, 1, 3, 10), bet_amt = c(100, 200, 50, 400),
                        status_vip = c(0L, 1L, 5L, 1L), pierwszy_holding = c(1L, 0L, 0L, 0L)),
    fixture_source_rows(int_global_id_gosc = 2, doba_hazardowa = d0 + c(0, 40), bet_amt = c(10, 20), status_vip = c(2L, 2L)),
    fixture_source_rows(int_global_id_gosc = 3, doba_hazardowa = d0 + 5, bet_amt = 70, pierwszy_holding = 1L))
}

#' Build the hand fixture lake: silver for all days, gold full up to `full_to`
hand_lake <- function(env = parent.frame(), full_to = d0 + 40) {
  cfg <- fixture_cfg(env)
  con <- fixture_con(cfg, env)
  spec <- fixture_spec(cfg)
  days <- fixture_silver(con, cfg, hand_rows())
  suppressMessages({
    gold_build_backward_full(con, cfg, spec, full_to)
    gold_build_state(con, cfg, spec, "full", full_to)
  })
  list(cfg = cfg, con = con, spec = spec, days = days)
}

test_that("class A features (lags, rolling sums/counts/averages) match hand-computed values", {
  lk <- hand_lake()
  g <- fixture_read(lk$con, lk$cfg, "gold_backward")
  expect_equal(g$int_global_id_gosc, c(1, 1, 1, 1, 2, 2, 3))
  expect_equal(g$hazard_date, d0 + c(0, 1, 3, 10, 0, 40, 5))
  expect_equal(g$bet_amt_day_lag1, c(0, 100, 0, 0, 0, 0, 0))            # day before; 0 when no visit
  expect_equal(g$bet_amt_day_lag3, c(0, 0, 100, 0, 0, 0, 0))
  expect_equal(g$bet_amt_day_lag7, c(0, 0, 0, 50, 0, 0, 0))
  expect_equal(g$bet_30d_before, c(0, 100, 300, 350, 0, 0, 0))          # 30 days before, today excluded
  expect_equal(g$visits_30d_before, c(0, 1, 2, 3, 0, 0, 0))
  # ma7 = sum of 7 days before / LEAST(7, days since first visit); NULL on the first visit
  expect_equal(g$bet_amt_day_ma7, c(NA, 100, 100, 50 / 7, NA, 0, NA))
  expect_equal(g$bet_amt_day_ma30, c(NA, 100, 100, 350 / 10, NA, 0, NA))
})

test_that("class B features (history folds) match hand-computed values", {
  lk <- hand_lake()
  g <- fixture_read(lk$con, lk$cfg, "gold_backward")
  expect_equal(g$days_since_first_visit, c(0, 1, 3, 10, 0, 40, 0))       # player 2: fallback to first visit
  expect_equal(g$ltv_bet_before, c(0, 100, 300, 350, 0, 10, 0))
  expect_equal(g$visit_seq_period, c(1, 2, 3, 4, 1, 2, 1))
  expect_equal(g$days_since_prev_visit, c(0, 1, 2, 7, 0, 40, 0))
  expect_equal(g$gap_sum_incl, c(0, 1, 3, 10, 0, 40, 0))
  expect_equal(g$avg_days_between_visits, c(0, 0.5, 1, 2.5, 0, 20, 0))
  expect_equal(g$freq_active_days_per_day, c(1, 1, 0.75, 4 / 11, 1, 2 / 41, 1))
  # VIP ranks of player 1: 0, 1, 2, 1 (code 5 ranks between 1 and 2)
  expect_equal(g$vip_upgrade_day, c(0L, 1L, 1L, 0L, 0L, 0L, 0L))
  expect_equal(g$vip_downgrade_day, c(0L, 0L, 0L, 1L, 0L, 0L, 0L))
  expect_equal(g$vip_status_change_day, c(0L, 1L, 1L, 1L, 0L, 0L, 0L))
  expect_equal(g$days_since_last_vip_upgrade, c(NA, 0, 0, 7, NA, NA, NA))
})

test_that("player_state holds the running totals the daily run needs", {
  lk <- hand_lake()
  s <- fixture_read(lk$con, lk$cfg, "gold_state", "int_global_id_gosc")
  expect_equal(s$first_active_date, d0 + c(0, 0, 5))
  expect_equal(s$last_active_date, d0 + c(10, 40, 5))
  expect_equal(s$sum_incl__bet_amt_day, c(750, 30, 70))
  expect_equal(s$first_event_date__pierwszy_holding_eod, c(d0, NA, d0 + 5))
  expect_equal(s$last_event_date__vip_upgrade_day, c(d0 + 3, NA, NA))
  expect_equal(s$last_value__status_vip_sorter_eod, c(1L, 3L, 0L))
  expect_equal(unique(s$`_state_as_of`), d0 + 40)
})

test_that("daily mode equals full mode for every feature, replayed day by day", {
  lk <- hand_lake(full_to = d0 + 3)                                     # state as of d0+3
  full_lake <- hand_lake()
  expected <- fixture_read(full_lake$con, full_lake$cfg, "gold_backward")
  suppressMessages(for (t in as.list(seq(d0 + 4, d0 + 40, by = "day"))) {
    gold_build_backward_daily(lk$con, lk$cfg, lk$spec, t)
    gold_build_state(lk$con, lk$cfg, lk$spec, "daily", t)
  })
  actual <- fixture_read(lk$con, lk$cfg, "gold_backward")
  expect_equal(fixture_diff_columns(actual, expected), character())
  expect_equal(fixture_read(lk$con, lk$cfg, "gold_state", "int_global_id_gosc"),
               fixture_read(full_lake$con, full_lake$cfg, "gold_state", "int_global_id_gosc"))
})

test_that("the generated SQL is inspectable: one CTE per dependency level", {
  lk <- hand_lake()
  sql <- apply_feature_spec(lk$spec, "full", lk$con, lk$cfg, date_to = d0 + 40)
  levels <- sort(unique(lk$spec$level[lk$spec$class != "C"]))
  expect_true(all(purrr::map_lgl(levels, ~ grepl(paste0("\\bl", .x, " AS \\("), sql))))
  l1 <- sql_preview_cte(lk$con, sql, "l1", n = 100)
  expect_true(all(c("is_active", "days_since_first_visit", "bet_30d_before") %in% names(l1)))
  expect_false("avg_days_between_visits" %in% names(l1))              # level 3, not yet computed
})
