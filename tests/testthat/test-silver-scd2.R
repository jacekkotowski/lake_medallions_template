# Step 4 (plan §3.3 step 5): VIP status SCD2 intervals — full and daily mode.

scd2 <- function(con, cfg) fixture_read(con, cfg, "silver_vip_scd2", c("int_global_id_gosc", "valid_from"))

#' One bronze hour per (player, day, raw status)
status_rows <- function(player, days, status) {
  fixture_source_rows(int_global_id_gosc = player, doba_hazardowa = as.Date(days), status_vip = as.integer(status))
}

test_that("full mode builds one interval per run of equal status, closed the day before the next", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  d0 <- as.Date("2025-06-28")
  rows <- dplyr::bind_rows(
    status_rows(1, d0 + c(0, 1, 5, 9, 20), c(0, 0, 1, 1, 0)),   # 0,0 | 1,1 | 0
    status_rows(2, d0 + c(3, 4), c(2, 2)))                       # one open interval
  fixture_silver(con, cfg, rows)
  silver_build_vip_scd2(con, cfg, "full")
  s <- scd2(con, cfg)
  expect_equal(s$int_global_id_gosc, c(1, 1, 1, 2))
  expect_equal(s$status_vip_eod, c(0L, 1L, 0L, 2L))
  expect_equal(s$valid_from, d0 + c(0, 5, 20, 3))
  expect_equal(s$valid_to, c(d0 + 4, d0 + 19, NA, NA))
})

test_that("a status change in raw code order but not in rank order still starts an interval", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  d0 <- as.Date("2025-07-01")
  fixture_silver(con, cfg, status_rows(1, d0 + 0:2, c(1, 5, 5)))     # 1 -> 5 (Klubowy)
  silver_build_vip_scd2(con, cfg, "full")
  expect_equal(scd2(con, cfg)$status_vip_eod, c(1L, 5L))
})

test_that("daily mode, replayed day by day, equals full mode and is idempotent", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  d0 <- as.Date("2025-06-28")
  rows <- dplyr::bind_rows(
    status_rows(1, d0 + c(0, 1, 5, 9, 20), c(0, 0, 1, 1, 0)),
    status_rows(2, d0 + c(3, 4, 9), c(2, 2, 3)),
    status_rows(3, d0 + 20, 4))                                   # new player on the last day
  days <- fixture_silver(con, cfg, rows)
  silver_build_vip_scd2(con, cfg, "full")
  full <- scd2(con, cfg)

  file.remove(lake_whole_file(cfg, "silver_vip_scd2"))
  for (i in seq_along(days)) {
    silver_build_vip_scd2(con, cfg, "daily", days[i])
    if (i %in% c(2, length(days))) silver_build_vip_scd2(con, cfg, "daily", days[i])   # re-run a day
  }
  expect_equal(scd2(con, cfg), full)

  # full rebuild as of a middle day, then daily for the rest
  silver_build_vip_scd2(con, cfg, "full", days[3])
  for (d in as.list(days[-(1:3)])) silver_build_vip_scd2(con, cfg, "daily", d)
  expect_equal(scd2(con, cfg), full)
})

test_that("on the simulator lake: intervals = status changes + 1, one open interval, no overlaps", {
  cfg <- fixture_lake(c("bronze", "silver"))
  con <- fixture_con(cfg)
  sql <- silver_vip_scd2_sql(con, cfg, "full", Sys.Date() - 1)
  checks <- run_sql(con, glue::glue_sql(
    "WITH s AS ({sql}),
     changes AS (
       SELECT int_global_id_gosc,
              -- LAG: previous active day's status of the same player
              count(*) FILTER (WHERE prev_day IS NULL OR status_vip_eod IS DISTINCT FROM prev) AS n_starts
       FROM (SELECT int_global_id_gosc, status_vip_eod,
                    lag(hazard_date) OVER w AS prev_day,
                    lag(status_vip_eod) OVER w AS prev
             FROM {lake_scan(con, cfg, 'silver_player_day')}
             WINDOW w AS (PARTITION BY int_global_id_gosc ORDER BY hazard_date))
       GROUP BY ALL),
     per_player AS (
       SELECT int_global_id_gosc, count(*) AS n_intervals,
              count(*) FILTER (WHERE valid_to IS NULL) AS n_open
       FROM s GROUP BY ALL),
     contiguity AS (
       SELECT count(*) AS n
       FROM (SELECT valid_to, lead(valid_from) OVER (PARTITION BY int_global_id_gosc ORDER BY valid_from) AS next_from
             FROM s)
       WHERE next_from IS NOT NULL AND valid_to <> CAST(next_from - INTERVAL 1 DAY AS DATE))
     SELECT
       (SELECT count(*) FROM per_player p JOIN changes c USING (int_global_id_gosc)
        WHERE p.n_intervals <> c.n_starts) AS wrong_counts,
       (SELECT count(*) FROM per_player WHERE n_open <> 1) AS wrong_open,
       (SELECT n FROM contiguity) AS gaps_or_overlaps,
       (SELECT count(*) FROM per_player) AS players,
       (SELECT count(*) FROM s) AS intervals",
    .con = con), fetch = TRUE)
  expect_equal(c(checks$wrong_counts, checks$wrong_open, checks$gaps_or_overlaps), c(0, 0, 0))
  expect_gt(checks$intervals, checks$players)          # some players changed status
})
