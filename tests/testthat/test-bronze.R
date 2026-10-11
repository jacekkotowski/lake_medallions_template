# test-bronze.R — sources and bronze ingest: determinism, append-only batches, skip/force, contract.

bronze_rows <- function(con, cfg) {
  DBI::dbGetQuery(con, str_c("SELECT * FROM ", lake_scan(cfg, "bronze", "events", "event_date", con))) |>
    as_tibble()
}

test_that("the simulator is deterministic, and a day generated alone equals that day inside a range", {
  cfg <- sim_cfg(); con <- test_con(cfg)
  range_rows <- DBI::dbGetQuery(con, source_fetch(con, cfg, as.Date("2025-03-01"), as.Date("2025-03-20"))) |>
    as_tibble()
  again <- DBI::dbGetQuery(con, source_fetch(con, cfg, as.Date("2025-03-01"), as.Date("2025-03-20"))) |>
    as_tibble()
  one_day <- DBI::dbGetQuery(con, source_fetch(con, cfg, as.Date("2025-03-10"), as.Date("2025-03-10"))) |>
    as_tibble()

  expect_equal(arrange(again, event_id, event_ts), arrange(range_rows, event_id, event_ts))
  expect_equal(arrange(one_day, event_id, event_ts),
               range_rows |> filter(as.Date(event_ts) == as.Date("2025-03-10")) |> arrange(event_id, event_ts))
  expect_gt(nrow(one_day), 20)
  # the story is in the data: every event type, a campaign, duplicates and broken amounts
  expect_setequal(unique(range_rows$event_type),
                  c("visit", "purchase", "refund", "support", "campaign_contact", "campaign_response"))
  expect_gt(nrow(range_rows) - n_distinct(range_rows$event_id), 0)
})

test_that("ingest writes one folder per day with lineage, and a second run skips existing days", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  written <- bronze_ingest(con, cfg, as.Date("2025-01-01"), as.Date("2025-01-31"))

  expect_equal(nrow(written), 10)                     # the fixture has events on 10 different days
  expect_equal(sum(written$rows), 25)                 # 24 events + 1 duplicate delivery, kept as delivered
  rows <- bronze_rows(con, cfg)
  expect_true(all(rows$`_source` == "files"))
  expect_equal(n_distinct(rows$`_batch_id`), 1)

  again <- bronze_ingest(con, cfg, as.Date("2025-01-01"), as.Date("2025-01-31"))
  expect_equal(nrow(again), 0)
  expect_equal(nrow(bronze_rows(con, cfg)), 25)
})

test_that("force re-ingests as a second batch beside the first; nothing is overwritten", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  bronze_ingest(con, cfg, as.Date("2025-01-05"), as.Date("2025-01-05"))
  bronze_ingest(con, cfg, as.Date("2025-01-05"), as.Date("2025-01-05"), force = TRUE)

  files <- list.files(file.path(lake_dir(cfg, "bronze", "events"), "event_date=2025-01-05"))
  expect_length(files, 2)
  rows <- bronze_rows(con, cfg)
  expect_equal(nrow(rows), 6)                         # 3 rows per delivery
  expect_equal(n_distinct(rows$`_batch_id`), 2)
})

test_that("a source row that breaks the contract stops the ingest before anything is written", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  bad <- read_csv(testthat::test_path("fixtures", "events_small.csv"), show_col_types = FALSE) |>
    mutate(event_type = if_else(row_number() == 1, "teleport", event_type))
  landing <- withr::local_tempdir()
  write_csv(bad, file.path(landing, "events_small.csv"), na = "")
  cfg$paths$landing <- normalizePath(landing, winslash = "/")

  err <- expect_error(bronze_ingest(con, cfg, as.Date("2025-01-01"), as.Date("2025-01-31")),
                      class = "contract_error")
  expect_equal(err$violations$check, "allowed values")
  expect_false(dir.exists(lake_dir(cfg, "bronze", "events")))
})
