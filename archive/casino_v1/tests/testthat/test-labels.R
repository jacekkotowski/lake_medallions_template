# Step 8 (plan §4.3 C, §9): forward features and right-censored churn labels.
#
# Fixture: player 1 visits d0, d0+10, d0+50, d0+200 (bets 1, 2, 3, 4); player 2 visits d0 only (bet 9).

d0 <- as.Date("2025-01-01")

label_rows <- function() {
  dplyr::bind_rows(
    fixture_source_rows(int_global_id_gosc = 1, doba_hazardowa = d0 + c(0, 10, 50, 200), bet_amt = c(1, 2, 3, 4)),
    fixture_source_rows(int_global_id_gosc = 2, doba_hazardowa = d0, bet_amt = 9))
}

#' Silver for the fixture, then forward labels as of obs_end
label_lake <- function(obs_end, env = parent.frame()) {
  cfg <- fixture_cfg(env)
  con <- fixture_con(cfg, env)
  spec <- fixture_spec(cfg)
  fixture_silver(con, cfg, label_rows())
  suppressMessages(gold_build_forward(con, cfg, spec, "full", obs_end))
  list(cfg = cfg, con = con, spec = spec, rows = fixture_read(con, cfg, "gold_forward"))
}

test_that("labels, next visit and forward sums match hand-computed values", {
  f <- label_lake(d0 + 100)$rows
  expect_equal(f$hazard_date, d0 + c(0, 10, 50, 0))                  # d0+200 is after obs_end: no row
  expect_equal(f$next_visit_date, c(d0 + 10, d0 + 50, NA, NA))
  expect_equal(f$days_to_next_visit, c(10, 40, NA, NA))
  expect_equal(f$churn_30d, c(0L, 1L, 1L, 1L))
  expect_equal(f$churn_60d, c(0L, 0L, NA, 1L))
  expect_equal(f$churn_90d, c(0L, 0L, NA, 1L))
  expect_equal(f$bet_30d_after, c(2, 0, 0, 0))
  expect_equal(f$visits_30d_after, c(1, 0, 0, 0))
})

test_that("right-censoring: rows within h days of the last closed day have NA labels and sums", {
  obs_end <- d0 + 100
  f <- label_lake(obs_end)$rows
  for (h in c(30L, 60L, 90L)) {
    censored <- f$hazard_date + h > obs_end
    expect_true(all(is.na(f[[paste0("churn_", h, "d")]][censored])))
    expect_false(anyNA(f[[paste0("churn_", h, "d")]][!censored]))
    expect_equal(f[[paste0("label_", h, "d_observed")]], as.integer(!censored))
  }
  censored_30 <- f$hazard_date + 30 > obs_end
  expect_true(all(is.na(f$bet_30d_after[censored_30])))
})

test_that("a label becomes final exactly when its horizon has elapsed", {
  row_day <- d0 + 50
  flags <- purrr::map_dfr(c(89, 90, 140, 141), function(k) {
    f <- label_lake(row_day + k)$rows
    r <- f[f$int_global_id_gosc == 1 & f$hazard_date == row_day, ]
    tibble::tibble(k = k, observed_90 = r$label_90d_observed, final = r$label_final_flag, churn_90 = r$churn_90d,
                   next_visit = r$next_visit_date)
  })
  expect_equal(flags$final, c(0L, 1L, 1L, 1L))
  expect_equal(flags$observed_90, c(0L, 1L, 1L, 1L))
  expect_equal(flags$churn_90, c(NA, 1L, 1L, 1L))
  # the visit at d0+200 is 150 days later: once final, the row never shows it (it is beyond h_max)
  expect_true(all(is.na(flags$next_visit)))
})

test_that("the daily rewrite touches only open days and leaves final rows unchanged", {
  lk <- label_lake(d0 + 150)
  before <- lk$rows
  files_before <- Sys.glob(lake_glob(lk$cfg, "gold_forward"))
  Sys.sleep(1.1)
  suppressMessages(gold_build_forward(lk$con, lk$cfg, lk$spec, "daily", d0 + 151))
  after <- fixture_read(lk$con, lk$cfg, "gold_forward")
  final_before <- before[before$label_final_flag == 1, ]
  expect_equal(after[after$label_final_flag == 1 & after$hazard_date %in% final_before$hazard_date &
                       paste(after$int_global_id_gosc, after$hazard_date) %in%
                       paste(final_before$int_global_id_gosc, final_before$hazard_date), ], final_before)
  # files of days before T − H_MAX were not rewritten
  h_max <- attr(lk$spec, "h_max")
  old <- files_before[as.Date(sub("^day_(\\d{4}-\\d{2}-\\d{2})_.*$", "\\1", basename(files_before))) < d0 + 151 - h_max]
  expect_true(length(old) > 0 && all(file.exists(old)))
  # and the result equals a full rebuild as of the same day
  expect_equal(after, label_lake(d0 + 151)$rows)
})

test_that("the consumer view joins backward and forward one-to-one", {
  cfg <- fixture_lake()
  con <- fixture_con(cfg)
  gold_register_views(con, cfg)
  counts <- run_sql(con, glue::glue_sql(
    "SELECT (SELECT count(*) FROM gold_player_day_features) AS view_rows,
            (SELECT count(*) FROM {lake_scan(con, cfg, 'gold_backward')}) AS backward_rows,
            (SELECT count(*) FROM gold_player_day_features WHERE label_final_flag IS NULL) AS unmatched",
    .con = con), fetch = TRUE)
  expect_equal(counts$view_rows, counts$backward_rows)
  expect_equal(counts$unmatched, 0)
  cols <- names(run_sql(con, "SELECT * FROM gold_player_day_features LIMIT 0", fetch = TRUE))
  expect_true(all(c("bet_30d_before", "ltv_bet_before", "churn_90d", "bet_30d_after") %in% cols))
})
