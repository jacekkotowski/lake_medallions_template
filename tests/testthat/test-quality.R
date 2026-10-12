# test-quality.R — step 12: metrics computed per day, judged against limits and the usual weekday.

test_that("quality_judge applies fixed limits and the same-weekday baseline", {
  qcfg <- list(quality = list(baseline_weeks = 2, checks = list(
    events = list(metric = "n()", max_factor = 2),
    duplicate_share = list(metric = "x", max = 0.02))))
  days <- as.Date("2025-03-03") + c(0, 7, 14, 21, 28)        # five Mondays
  metrics <- bind_rows(
    tibble(event_date = days, check = "events", value = c(100, 110, 90, 201, 49)),
    tibble(event_date = days, check = "duplicate_share", value = c(0, 0.01, 0.05, 0.01, 0)))
  judged <- quality_judge(metrics, qcfg, days[2], days[5])

  ev <- judged |> filter(check == "events")
  expect_equal(ev$status, c("no_baseline", "ok", "warn", "warn"))  # 1 week of history, then 2
  expect_equal(ev$usual, c(100, 105, 100, 145.5))                  # median of the 2 previous Mondays
  expect_equal(ev$change[3], 1.01)                                 # 201 vs 100: more than double
  expect_lt(ev$value[4], ev$usual[4] / 2)                          # 49 vs 145.5: less than half
  expect_equal(judged |> filter(check == "duplicate_share") |> pull(status), c("ok", "warn", "ok", "ok"))
  expect_equal(unique(ev$rule), "within a factor 2 of usual")
})

test_that("the quality step writes one row per day and check, and registers the view", {
  cfg <- sim_cfg(); con <- test_con(cfg)
  steps <- run_rebuild(cfg, spec)
  expect_equal(steps$step, c("wipe", "bronze", "quality", "silver", "gold"))
  views_register(con, cfg)
  q <- tbl(con, "quality") |> collect()
  n_days <- tbl(con, "events") |> distinct(event_date) |> count() |> pull(n)
  expect_equal(nrow(q), n_days * length(cfg$quality$checks))
  expect_setequal(unique(q$check), names(cfg$quality$checks))
  # the simulator injects ~1% duplicates: measured, and judged by the 2% limit
  dup <- q |> filter(check == "duplicate_share")
  expect_gt(mean(dup$value), 0.003)
  expect_equal(dup$status, if_else(dup$value > 0.02, "warn", "ok"))
})

test_that("a new check is one line of config, and a pipeline without the step has no quality view", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  cfg$quality$checks <- list(visits = list(where = "event_type == 'visit'", metric = "n()", min = 1))
  run_rebuild(cfg, spec)
  views_register(con, cfg)
  expect_equal(tbl(con, "quality") |> distinct(check) |> pull(check), "visits")

  cfg2 <- fixture_cfg(); con2 <- test_con(cfg2)
  cfg2$pipeline$steps <- list("bronze", "silver", "gold")
  run_rebuild(cfg2, spec)
  views_register(con2, cfg2)
  expect_false("quality" %in% DBI::dbListTables(con2))
})
