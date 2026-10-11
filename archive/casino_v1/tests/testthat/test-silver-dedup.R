# Step 3 (plan §3.3): silver player_day — dedup, cleaning, conformance from config, idempotent rebuild.

#' Silver rows of the given days, technical columns dropped, sorted
silver_rows <- function(con, cfg, days) {
  run_sql(con, glue::glue_sql(
    "SELECT * EXCLUDE (_silver_run_id, _silver_ts) FROM {lake_scan(con, cfg, 'silver_player_day')}
     WHERE hazard_date IN ({days*}) ORDER BY int_global_id_gosc, hazard_date", .con = con), fetch = TRUE)
}

test_that("ingesting the same day twice gives identical silver (dedup across batches)", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  day <- Sys.Date() - 4
  bronze_ingest_day(con, cfg, day)
  silver_build_player_day(con, cfg, day)
  once <- silver_rows(con, cfg, day)

  Sys.sleep(1.1)
  bronze_ingest_day(con, cfg, day, force = TRUE)
  silver_build_player_day(con, cfg, day)
  twice <- silver_rows(con, cfg, day)

  expect_equal(twice, once)
  expect_length(lake_day_files(cfg, "silver_player_day", day), 1)     # rebuilt, not appended
  counts <- run_sql(con, glue::glue_sql(
    "SELECT count(*) AS bronze_rows, count(DISTINCT int_global_id_gosc) AS players
     FROM {lake_scan(con, cfg, 'bronze')} WHERE doba_hazardowa = {day}", .con = con), fetch = TRUE)
  expect_equal(nrow(twice), counts$players)
  expect_lt(nrow(twice), counts$bronze_rows)
})

test_that("the latest batch wins for a player-hour", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  day <- as.Date("2025-07-01")
  old <- fixture_source_rows(godzina24 = c(10L, 11L), bet_amt = c(100, 100))
  new <- fixture_source_rows(godzina24 = 10L, bet_amt = 300)                 # correction of hour 10 only
  bronze_write_batch(con, cfg, old, day, run_id = "20260101000000", ingest_ts = as.POSIXct("2026-01-01", tz = "UTC"))
  bronze_write_batch(con, cfg, new, day, run_id = "20260102000000", ingest_ts = as.POSIXct("2026-01-02", tz = "UTC"))
  silver_build_player_day(con, cfg, day)
  s <- silver_rows(con, cfg, day)
  expect_equal(s$bet_amt_day, 400)                                            # 300 (new hour 10) + 100 (hour 11)
  expect_equal(s$hours_active, 2L)
})

test_that("cleaning: negative counts become NULL, missing net is win - bet, 0/0 ratios are 0", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  day <- as.Date("2025-07-01")
  rows <- fixture_source_rows(
    int_global_id_gosc = c(1, 1, 2),
    godzina24          = c(10L, 11L, 10L),
    bet_cnt            = c(-3L, 4L, 0L),
    win_cnt            = c(1L, 1L, 0L),
    bet_amt            = c(100, 50, 0),
    win_amt            = c(30, 60, 0),
    drop_amt           = c(10, 10, 0),
    net_result_amt     = c(NA, 10, 0))
  bronze_write_batch(con, cfg, rows, day, run_id = "20260101000000")
  silver_build_player_day(con, cfg, day)
  s <- silver_rows(con, cfg, day)

  p1 <- s[s$int_global_id_gosc == 1, ]
  expect_equal(p1$bet_cnt_day, 4)                     # -3 dropped, not subtracted
  expect_equal(p1$net_day, (30 - 100) + 10)           # NULL net recomputed as win - bet
  expect_equal(p1$avg_bet_size_day, 150 / 4)

  p2 <- s[s$int_global_id_gosc == 2, ]                # a row with no activity at all
  expect_equal(p2$flag_any_activity_day, 0L)
  expect_equal(p2$hours_active, 0L)
  expect_equal(c(p2$high_intensity_ratio, p2$avg_bet_size_day, p2$net_to_bet_ratio_day), c(0, 0, 0))
})

test_that("end-of-day VIP status follows the configured sort order, not the raw code", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  day <- as.Date("2025-07-01")
  # raw 5 = Klubowy ranks below raw 2 = Srebrny; raw 1 ranks below raw 5
  rows <- fixture_source_rows(int_global_id_gosc = c(1, 1, 2, 2), godzina24 = c(10L, 11L, 10L, 11L),
                              status_vip = c(5L, 2L, 1L, 5L))
  bronze_write_batch(con, cfg, rows, day, run_id = "20260101000000")
  silver_build_player_day(con, cfg, day)
  s <- silver_rows(con, cfg, day)
  expect_equal(s$status_vip_eod, c(2L, 5L))
  expect_equal(s$status_vip_sorter_eod, c(3L, 2L))

  cfg$vip_sort_order <- list(`0` = 0L, `1` = 1L, `2` = 2L, `3` = 3L, `4` = 4L, `5` = 5L)   # plain code order
  silver_build_player_day(con, cfg, day)
  expect_equal(silver_rows(con, cfg, day)$status_vip_eod, c(5L, 5L))
})

test_that("thresholds come from config", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  day <- as.Date("2025-07-01")
  rows <- fixture_source_rows(godzina24 = 0:4, bet_cnt = 12L, bet_amt = 10, win_amt = 0, net_result_amt = -10)
  bronze_write_batch(con, cfg, rows, day, run_id = "20260101000000")
  silver_build_player_day(con, cfg, day)
  s <- silver_rows(con, cfg, day)
  expect_equal(c(s$hours_night, s$hours_high_intensity, s$long_session), c(5L, 5L, 1L))

  cfg$thresholds$night_hour_end <- 1
  cfg$thresholds$high_intensity_bet_cnt <- 100
  cfg$thresholds$long_session_min_hours <- 6
  silver_build_player_day(con, cfg, day)
  s <- silver_rows(con, cfg, day)
  expect_equal(c(s$hours_night, s$hours_high_intensity, s$long_session), c(2L, 0L, 0L))
})

test_that("building silver for a day without bronze fails clearly", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  expect_error(silver_build_player_day(con, cfg, as.Date("2025-07-01")), class = "rd_silver_missing_bronze")
})
