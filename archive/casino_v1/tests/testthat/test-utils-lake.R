# Step 1 (plan §3.1, §5): connection settings, lake_write_days / lake_write_whole, lake_read, meta logs.

#' Synthetic day frame: n_players rows per day with hive keys
day_frame_sql <- function(days, n_players = 50) {
  day_list <- paste0("DATE '", format(days), "'", collapse = ", ")
  glue::glue(
    "SELECT p.i::BIGINT AS int_global_id_gosc, d.hazard_date,
            year(d.hazard_date)::INTEGER AS year, month(d.hazard_date)::INTEGER AS month,
            (p.i * 10)::DOUBLE AS bet_amt_day
     FROM range({n_players}) p(i)
     CROSS JOIN (SELECT unnest([{day_list}]) AS hazard_date) d")
}

test_that("lake_connect applies engine settings from config", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  s <- run_sql(con, "SELECT name, value FROM duckdb_settings()
                     WHERE name IN ('preserve_insertion_order', 'temp_directory', 'enable_object_cache')",
               fetch = TRUE)
  v <- setNames(s$value, s$name)
  expect_equal(v[["preserve_insertion_order"]], "false")
  expect_equal(v[["enable_object_cache"]], "true")
  expect_equal(normalizePath(v[["temp_directory"]], winslash = "/", mustWork = FALSE), lake_path(cfg, "tmp"))
  expect_true(dir.exists(lake_path(cfg, "tmp")))
})

test_that("run_sql raises rd_sql_error with the step name", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  err <- expect_error(run_sql(con, "SELECT * FROM no_such_table", step = "probe"), class = "rd_sql_error")
  expect_equal(err$step, "probe")
})

test_that("lake_write_days writes exactly one sorted file per day into year/month dirs", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  days <- as.Date(c("2025-06-30", "2025-07-01", "2025-07-02"))
  out <- lake_write_days(con, cfg, day_frame_sql(days), days, "gold_forward", run_id = "20260916000000")
  expect_equal(out$day, days)
  expect_equal(out$rows, rep(50, 3))
  expect_equal(basename(out$file), paste0("day_", format(days), "_20260916000000_0.parquet"))
  expect_true(all(grepl("year=2025/month=(6|7)/day_", out$file)))
  ids <- run_sql(con, glue::glue("SELECT int_global_id_gosc FROM read_parquet('{out$file[2]}')"), fetch = TRUE)
  expect_equal(ids$int_global_id_gosc, 0:49)
})

test_that("rewriting a day replaces only that day's file (idempotent, neighbours untouched)", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  days <- as.Date(c("2025-07-01", "2025-07-02"))
  lake_write_days(con, cfg, day_frame_sql(days), days, "gold_forward", run_id = "20260916000000")
  lake_write_days(con, cfg, day_frame_sql(days[2], n_players = 7), days[2], "gold_forward",
                  run_id = "20260916000001")
  files <- list.files(lake_path(cfg, "gold_forward"), recursive = TRUE)
  expect_setequal(files, c("year=2025/month=7/day_2025-07-01_20260916000000_0.parquet",
                           "year=2025/month=7/day_2025-07-02_20260916000001_0.parquet"))
  counts <- lake_read(cfg, "gold_forward") |>
    dplyr::count(hazard_date) |>
    dplyr::arrange(hazard_date) |>
    dplyr::collect()
  expect_equal(as.integer(counts$n), c(50L, 7L))
})

test_that("lake_write_days rejects a relation whose days or hive keys are wrong", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  days <- as.Date(c("2025-07-01", "2025-07-02"))
  expect_error(lake_write_days(con, cfg, day_frame_sql(days), days[1], "gold_forward"),
               class = "rd_lake_days_mismatch")
  expect_error(lake_write_days(con, cfg, day_frame_sql(days[1]), days, "gold_forward"),
               class = "rd_lake_days_mismatch")
  bad <- paste("SELECT * REPLACE (8 AS month) FROM (", day_frame_sql(days[1]), ")")
  expect_error(lake_write_days(con, cfg, bad, days[1], "gold_forward"), class = "rd_lake_bad_partition")
  expect_length(list.files(lake_path(cfg, "gold_forward"), recursive = TRUE), 0)
})

test_that("bloom datasets get a player-id bloom filter; other datasets do not", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  day <- as.Date("2025-07-01")
  sql <- day_frame_sql(day, n_players = 20000)
  bloom <- lake_write_days(con, cfg, sql, day, "silver_player_day")
  plain <- lake_write_days(con, cfg, sql, day, "gold_forward")
  has_bloom <- function(f) run_sql(con, glue::glue(
    "SELECT bool_and(bloom_filter_offset IS NOT NULL) AS b FROM parquet_metadata('{f}')
     WHERE path_in_schema = 'int_global_id_gosc'"), fetch = TRUE)$b
  expect_true(has_bloom(bloom$file))
  expect_false(has_bloom(plain$file))
  probe <- run_sql(con, glue::glue(
    "SELECT bool_and(bloom_filter_excludes) AS excl
     FROM parquet_bloom_probe('{bloom$file}', 'int_global_id_gosc', 99999999::BIGINT)"), fetch = TRUE)
  expect_true(probe$excl)
})

test_that("lake_read is stingy, casts hive keys to integer and errors on an empty dataset", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  expect_error(lake_read(cfg, "silver_player_day"), class = "rd_lake_empty")
  expect_error(lake_read(cfg, "nope"), class = "rd_lake_unknown_dataset")
  days <- as.Date(c("2025-06-30", "2025-07-01"))
  lake_write_days(con, cfg, day_frame_sql(days), days, "silver_player_day")
  rel <- lake_read(cfg, "silver_player_day")
  expect_error(nrow(rel))                       # materialization is disabled
  one <- rel |> dplyr::filter(month == 7L) |> dplyr::collect()
  expect_type(one$year, "integer")
  expect_equal(unique(one$hazard_date), days[2])
})

test_that("lake_write_whole rewrites a single file and may read the file it replaces", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  first <- lake_write_whole(con, cfg, "SELECT i::BIGINT AS int_global_id_gosc, 1 AS visits FROM range(5) t(i)",
                            "gold_state")
  expect_equal(first$rows, 5)
  f <- lake_whole_file(cfg, "gold_state")
  expect_equal(basename(f), "player_state.parquet")
  lake_write_whole(con, cfg, glue::glue(
    "SELECT int_global_id_gosc, visits + 1 AS visits FROM read_parquet('{f}')"), "gold_state")
  state <- lake_read(cfg, "gold_state") |> dplyr::collect()
  expect_equal(as.numeric(state$visits), rep(2, 5))
  expect_equal(list.files(dirname(f)), "player_state.parquet")
  expect_error(lake_write_days(con, cfg, "SELECT 1", Sys.Date(), "gold_state"))
})

test_that("meta logs start empty with contract columns and append rows", {
  cfg <- fixture_cfg()
  con <- fixture_con(cfg)
  empty <- meta_log_read(con, cfg, "batches")
  expect_equal(nrow(empty), 0)
  expect_equal(names(empty), names(meta_log_contract("batches")$columns))
  row <- function(d, status) tibble::tibble(
    batch_id = paste0("bronze_", d, "_x"), hazard_date = as.Date(d), source = "simulator",
    rows = 10, status = status, forced = FALSE, ingest_ts = Sys.time(), message = NA_character_)
  meta_log_append(con, cfg, "batches", row("2025-07-01", "ok"))
  Sys.sleep(0.01)
  meta_log_append(con, cfg, "batches", row("2025-07-02", "failed"))
  log <- meta_log_read(con, cfg, "batches")
  expect_equal(log$status, c("ok", "failed"))
  expect_equal(log$hazard_date, as.Date(c("2025-07-01", "2025-07-02")))
  expect_error(meta_log_append(con, cfg, "batches", tibble::tibble(batch_id = "x")),
               class = "rd_meta_log_contract")
  expect_setequal(list.files(lake_path(cfg, "meta")), c("batches.parquet", "tmp"))
})
