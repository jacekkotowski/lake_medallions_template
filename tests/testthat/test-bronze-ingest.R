# Step 2 (plan §3.2, §8): simulator, bronze ingest, batch log, idempotency.

test_that("simulator returns the bronze source shape and is deterministic per day", {
  cfg <- fixture_cfg()
  day <- Sys.Date() - 30
  whole <- source_fetch_hourly(day - 5, day + 5, cfg)
  alone <- source_fetch_hourly(day, day, cfg)
  source_cols <- setdiff(names(contract_load("bronze_fact_hourly")$columns), BRONZE_TECH_COLUMNS)
  expect_setequal(names(alone), source_cols)
  expect_gt(nrow(alone), 0)
  sort_rows <- function(x) dplyr::arrange(x, int_global_id_gosc, hazard_ts)
  expect_equal(sort_rows(whole[whole$doba_hazardowa == day, ]), sort_rows(alone), ignore_attr = TRUE)
  expect_equal(alone$hazard_ts,
               as.POSIXct(alone$doba_hazardowa, tz = "UTC") + alone$godzina24 * 3600, ignore_attr = TRUE)
})

test_that("the simulated history contains the behaviours later tests rely on", {
  cfg <- fixture_lake("bronze")
  con <- fixture_con(cfg)
  facts <- run_sql(con, glue::glue_sql(
    "WITH days AS (
       SELECT int_global_id_gosc, doba_hazardowa,
              max(pierwszy_holding) AS first_flag, max(status_vip) AS vip
       FROM {lake_scan(con, cfg, 'bronze')} GROUP BY ALL),
     gaps AS (
       SELECT int_global_id_gosc,
              -- LAG gives the previous active day of the same player
              date_diff('day', lag(doba_hazardowa) OVER (PARTITION BY int_global_id_gosc ORDER BY doba_hazardowa),
                        doba_hazardowa) AS gap
       FROM days)
     SELECT
       (SELECT max(gap) FROM gaps) AS max_gap,
       (SELECT count(DISTINCT int_global_id_gosc) FROM days WHERE first_flag = 1) AS players_with_flag,
       (SELECT count(DISTINCT int_global_id_gosc) FROM days) AS players,
       (SELECT count(DISTINCT vip) FROM days) AS vip_codes,
       (SELECT count(*) FROM {lake_scan(con, cfg, 'bronze')} WHERE godzina24 >= 22 OR godzina24 <= 5) AS night_hours,
       (SELECT count(*) FROM {lake_scan(con, cfg, 'bronze')} WHERE net_result_amt IS NULL) AS null_net",
    .con = con), fetch = TRUE)
  expect_gt(facts$max_gap, cfg$w_max %||% 90)                # a returner comes back after > W_MAX days
  expect_lt(facts$players_with_flag, facts$players)          # some players never get pierwszy_holding
  expect_gt(facts$players_with_flag, 0)
  expect_gte(facts$vip_codes, 4)
  expect_gt(facts$night_hours, 0)
  expect_gt(facts$null_net, 0)
})

test_that("ingesting a day twice without force touches neither source nor lake", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  day <- Sys.Date() - 3
  first <- bronze_ingest_day(con, cfg, day)
  second <- bronze_ingest_day(con, cfg, day)
  expect_equal(first$status, "ok")
  expect_equal(second$status, "skipped")
  expect_length(lake_day_files(cfg, "bronze", day), 1)
  log <- meta_log_read(con, cfg, "batches")
  expect_equal(nrow(log), 1)
  expect_equal(log$rows, first$rows)
})

test_that("force appends a second batch next to the first", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  day <- Sys.Date() - 3
  bronze_ingest_day(con, cfg, day)
  Sys.sleep(1.1)                                   # run ids have 1-second resolution
  bronze_ingest_day(con, cfg, day, force = TRUE)
  expect_length(lake_day_files(cfg, "bronze", day), 2)
  log <- meta_log_read(con, cfg, "batches")
  expect_equal(log$status, c("ok", "ok"))
  expect_equal(log$forced, c(FALSE, TRUE))
  n <- run_sql(con, glue::glue_sql("SELECT count(DISTINCT _batch_id) AS b, count(*) AS n
                                    FROM {lake_scan(con, cfg, 'bronze')}", .con = con), fetch = TRUE)
  expect_equal(n$b, 2)
  expect_equal(n$n, 2 * log$rows[1])
})

test_that("an append-only write refuses to overwrite a file of the same run", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  rows <- fixture_source_rows()
  bronze_write_batch(con, cfg, rows, rows$doba_hazardowa, run_id = "20260101000000")
  expect_error(bronze_write_batch(con, cfg, rows, rows$doba_hazardowa, run_id = "20260101000000"),
               class = "rd_lake_file_exists")
})

test_that("range ingest logs every day, including days without rows, and skips done days", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  cfg$source$simulator$n_players <- 3            # tiny: some days have no visitors
  from <- Sys.Date() - 40
  to <- Sys.Date() - 25
  log <- bronze_ingest_range(con, cfg, from, to, workers = 1)
  expect_equal(log$hazard_date, seq(from, to, by = "day"))
  expect_true(any(log$rows == 0))
  expect_equal(lake_days_present(cfg, "bronze"), log$hazard_date[log$rows > 0])
  again <- bronze_ingest_range(con, cfg, from, to, workers = 1)
  expect_equal(nrow(again), 0)
  expect_equal(nrow(meta_log_read(con, cfg, "batches")), length(seq(from, to, by = "day")))
})

test_that("parallel month ingest gives the same bronze as sequential ingest", {
  seq_cfg <- fixture_cfg()
  seq_con <- fixture_con(seq_cfg)
  par_cfg <- fixture_cfg()
  par_con <- fixture_con(par_cfg)
  from <- as.Date(format(Sys.Date() - 70, "%Y-%m-01"))
  to <- from + 45                                   # spans two months
  bronze_ingest_range(seq_con, seq_cfg, from, to, workers = 1)
  bronze_ingest_range(par_con, par_cfg, from, to, workers = 2)
  totals <- function(con, cfg) run_sql(con, glue::glue_sql(
    "SELECT count(*) AS n, round(sum(bet_amt), 2) AS bet FROM {lake_scan(con, cfg, 'bronze')}", .con = con),
    fetch = TRUE)
  expect_equal(totals(par_con, par_cfg), totals(seq_con, seq_cfg))
  # the log is ordered by ingest time; parallel months finish in any order
  expect_equal(sort(meta_log_read(par_con, par_cfg, "batches")$hazard_date), seq(from, to, by = "day"))
})

test_that("a failing source logs the day as failed and raises rd_bronze_error", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  cfg$source$kind <- "no_such_source"
  expect_error(bronze_ingest_day(con, cfg, Sys.Date() - 2), class = "rd_bronze_error")
  log <- meta_log_read(con, cfg, "batches")
  expect_equal(log$status, "failed")
  expect_match(log$message, "unknown source.kind")
})
