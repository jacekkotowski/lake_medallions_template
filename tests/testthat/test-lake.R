# test-lake.R — lake_write(): one folder per date, replace rewrites only its dates, append keeps all.

two_days <- "SELECT * FROM (VALUES (DATE '2025-01-01', 1, 'a'), (DATE '2025-01-01', 2, 'b'),
                                   (DATE '2025-01-02', 3, 'c')) v(event_date, id, x)"

read_back <- function(con, cfg) {
  DBI::dbGetQuery(con, str_c("SELECT * FROM ", lake_scan(cfg, "bronze", "t", "event_date", con), " ORDER BY id")) |>
    as_tibble()
}

test_that("replace mode writes one folder per date and reads back with a Date partition column", {
  cfg <- test_cfg(); con <- test_con(cfg)
  written <- lake_write(con, cfg, DBI::SQL(two_days), "bronze", "t", "event_date")

  expect_equal(written, tibble(date = as.Date(c("2025-01-01", "2025-01-02")), rows = c(2L, 1L)))
  expect_equal(lake_dates(cfg, "bronze", "t", "event_date"), as.Date(c("2025-01-01", "2025-01-02")))
  back <- read_back(con, cfg)
  expect_equal(back$id, 1:3)
  expect_s3_class(back$event_date, "Date")
})

test_that("rewriting one date replaces only that date's folder", {
  cfg <- test_cfg(); con <- test_con(cfg)
  lake_write(con, cfg, DBI::SQL(two_days), "bronze", "t", "event_date")
  day1_file <- list.files(file.path(lake_dir(cfg, "bronze", "t"), "event_date=2025-01-01"), full.names = TRUE)
  day1_before <- unname(tools::md5sum(day1_file))

  lake_write(con, cfg, DBI::SQL("SELECT DATE '2025-01-02' AS event_date, 9 AS id, 'z' AS x"),
             "bronze", "t", "event_date")

  expect_equal(unname(tools::md5sum(day1_file)), day1_before)        # day 1 untouched
  expect_equal(read_back(con, cfg)$id, c(1L, 2L, 9L))                 # day 2 replaced (3 is gone)
})

test_that("append mode adds files beside existing ones and never overwrites", {
  cfg <- test_cfg(); con <- test_con(cfg)
  lake_write(con, cfg, DBI::SQL(two_days), "bronze", "t", "event_date", mode = "append", prefix = "b1")
  lake_write(con, cfg, DBI::SQL("SELECT DATE '2025-01-02' AS event_date, 9 AS id, 'z' AS x"),
             "bronze", "t", "event_date", mode = "append", prefix = "b2")

  files <- list.files(lake_dir(cfg, "bronze", "t"), recursive = TRUE)
  expect_setequal(files, c("event_date=2025-01-01/b1_0.parquet", "event_date=2025-01-02/b1_0.parquet",
                           "event_date=2025-01-02/b2_0.parquet"))
  expect_equal(read_back(con, cfg)$id, c(1L, 2L, 3L, 9L))
})

test_that("an empty query writes nothing", {
  cfg <- test_cfg(); con <- test_con(cfg)
  written <- lake_write(con, cfg, DBI::SQL(str_c(two_days, " WHERE id > 100")), "bronze", "t", "event_date")
  expect_equal(nrow(written), 0)
  expect_false(dir.exists(lake_dir(cfg, "bronze", "t")))
})
