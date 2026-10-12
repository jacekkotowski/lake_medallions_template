# test-silver.R — silver customer_day on the hand-written fixture: every value checked by hand.

silver_rows <- function(con, cfg) {
  DBI::dbGetQuery(con, str_c("SELECT * FROM ", lake_scan(cfg, "silver", "customer_day", "activity_date", con))) |>
    as_tibble() |>
    arrange(customer_id, activity_date)
}

build_fixture_silver <- function(cfg, con) {
  bronze_ingest(con, cfg, cfg$period$start, cfg$period$end)
  silver_build(con, cfg, cfg$period$start, cfg$period$end)
}

# Worked out by hand from tests/testthat/fixtures/events_small.csv
expected <- tribble(
  ~customer_id, ~activity_date, ~n_events, ~n_visits, ~n_purchases, ~n_support, ~n_contacts, ~n_responses, ~revenue, ~refund_amount, ~n_channels, ~tier_eod, ~tier_rank_eod, ~is_active, ~is_high_intensity_day, ~is_big_spend_day, ~is_weekend,
  101, "2025-01-02", 3, 2, 1, 0, 0, 0,  50,  0, 1, "basic",   1, 1, 0, 0, 0,
  101, "2025-01-05", 2, 1, 1, 0, 0, 0,  30,  0, 1, "basic",   1, 1, 0, 0, 1,  # duplicate delivery counted once
  101, "2025-01-15", 0, 0, 0, 0, 1, 0,   0,  0, 0, "basic",   1, 0, 0, 0, 0,  # contact only: not active
  101, "2025-01-18", 3, 1, 1, 0, 0, 1,  80,  0, 1, "plus",    2, 1, 0, 0, 1,  # upgraded mid-day: last event's tier
  101, "2025-01-20", 2, 1, 0, 0, 0, 0,   0, 20, 1, "plus",    2, 1, 0, 0, 0,
  101, "2025-01-26", 1, 1, 0, 0, 0, 0,   0,  0, 1, "plus",    2, 1, 0, 0, 1,
  102, "2025-01-03", 4, 3, 1, 0, 0, 0, 300,  0, 1, "premium", 3, 1, 1, 1, 0,  # high intensity + big spend
  102, "2025-01-08", 2, 1, 0, 1, 0, 0,   0,  0, 1, "premium", 3, 1, 0, 0, 0,
  102, "2025-01-15", 2, 1, 1, 0, 0, 0,   0,  0, 1, "plus",    2, 1, 0, 0, 0,  # negative amount -> no revenue
  102, "2025-01-25", 2, 1, 1, 0, 0, 0,   0,  0, 1, "plus",    2, 1, 0, 0, 1,  # missing amount -> no revenue
  103, "2025-01-04", 1, 1, 0, 0, 0, 0,   0,  0, 1, "basic",   1, 1, 0, 0, 1,
  103, "2025-01-15", 0, 0, 0, 0, 1, 0,   0,  0, 0, "basic",   1, 0, 0, 0, 0
) |>
  mutate(activity_date = as.Date(activity_date))

test_that("customer_day matches the hand-computed table, column by column", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  build_fixture_silver(cfg, con)
  actual <- silver_rows(con, cfg) |>
    select(all_of(names(expected))) |>
    mutate(across(where(is.numeric), as.numeric))
  expect_equal(actual, expected |> mutate(across(where(is.numeric), as.numeric)))
})

test_that("a re-delivered batch changes nothing in silver: each event still counts once", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  build_fixture_silver(cfg, con)
  before <- silver_rows(con, cfg)

  bronze_ingest(con, cfg, cfg$period$start, cfg$period$end, force = TRUE)   # second delivery of everything
  silver_build(con, cfg, cfg$period$start, cfg$period$end)
  expect_equal(silver_rows(con, cfg), before)
})

test_that("a new day measure is one line of config silver (the four stages read it)", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  bronze_ingest(con, cfg, cfg$period$start, cfg$period$end)
  cfg$silver$counts$n_refunds <- "event_type == 'refund'"
  cfg$silver$flags$is_refund_day <- "n_refunds > 0"
  days <- lake_tbl(con, cfg, "bronze", "events", "event_date") |>
    silver_customer_day(cfg, cfg$period$start, cfg$period$end) |>
    filter(n_refunds > 0) |>
    collect()
  expect_equal(days$customer_id, 101)                  # the one refund: 101 on 2025-01-20
  expect_equal(days$activity_date, as.Date("2025-01-20"))
  expect_equal(days$is_refund_day, 1L)
})

test_that("rebuilding one day replaces that day only", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  build_fixture_silver(cfg, con)
  other_day <- file.path(lake_dir(cfg, "silver", "customer_day"), "activity_date=2025-01-02") |>
    list.files(full.names = TRUE)
  stamp <- file.mtime(other_day)

  written <- silver_build(con, cfg, as.Date("2025-01-15"), as.Date("2025-01-15"))
  expect_equal(written$rows, 3L)                       # 101 (contact), 102, 103 (contact) on 2025-01-15
  expect_equal(file.mtime(other_day), stamp)
  expect_equal(nrow(silver_rows(con, cfg)), nrow(expected))
})
