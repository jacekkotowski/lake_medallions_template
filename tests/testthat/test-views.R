# test-views.R — the semantic layer and the label views: right-censoring checked by hand.

# The fixture with short horizons, so that some labels are observed inside January
labelled_fixture <- function(env = parent.frame()) {
  cfg <- fixture_cfg(env = env)
  cfg$labels$horizons_days <- list(7, 14)
  con <- test_con(cfg, env = env)
  run_rebuild(cfg, spec)
  views_register(con, cfg)
  list(cfg = cfg, con = con)
}

test_that("views_register gives every dataset a name, and each view matches its contract", {
  f <- labelled_fixture()
  expect_setequal(intersect(DBI::dbListTables(f$con), c("events", "customer_day", "features", "calendar",
                                                        "feature_catalog", "runs", "labels", "training_table")),
                  c("events", "customer_day", "features", "calendar", "feature_catalog", "runs", "labels", "training_table"))
  expect_silent(contract_check(f$con, DBI::SQL("SELECT * FROM events"), contract_load("events")))
  expect_silent(contract_check(f$con, DBI::SQL("SELECT * FROM customer_day"), contract_load("customer_day")))
  expect_silent(contract_check(f$con, DBI::SQL("SELECT * FROM features"), contract_load("features"), more_columns = spec$name))
  expect_equal(tbl(f$con, "feature_catalog") |> count() |> pull(n), nrow(spec))
})

test_that("labels are NULL until the whole horizon has been loaded, then match the hand count", {
  f <- labelled_fixture()
  labels <- tbl(f$con, "labels") |> arrange(snapshot_date, customer_id) |> collect()
  # last loaded day = 2025-01-26. 7-day window observed for snapshots 01-05, 01-12, 01-19; 14-day for 01-05, 01-12
  expected <- tribble(
    ~snapshot_date, ~customer_id, ~label_7d_observed, ~churned_7d, ~revenue_next_7d, ~label_14d_observed, ~churned_14d, ~revenue_next_14d,
    "2025-01-05", 101, 1,  1,  0, 1,  0, 80,     # nothing until 01-15 (a contact, not activity); 01-18 within 14 days
    "2025-01-05", 102, 1,  0,  0, 1,  0,  0,     # active 01-08
    "2025-01-05", 103, 1,  1,  0, 1,  1,  0,     # never active again
    "2025-01-12", 101, 1,  0, 80, 1,  0, 80,
    "2025-01-12", 102, 1,  0,  0, 1,  0,  0,     # the 01-15 purchase had no usable amount
    "2025-01-12", 103, 1,  1,  0, 1,  1,  0,
    "2025-01-19", 101, 1,  0,  0, 0, NA, NA,
    "2025-01-19", 102, 1,  0,  0, 0, NA, NA,
    "2025-01-19", 103, 1,  1,  0, 0, NA, NA,
    "2025-01-26", 101, 0, NA, NA, 0, NA, NA,     # nothing after 01-26 is known: censored, not churned
    "2025-01-26", 102, 0, NA, NA, 0, NA, NA,
    "2025-01-26", 103, 0, NA, NA, 0, NA, NA) |>
    mutate(snapshot_date = as.Date(snapshot_date))
  expect_equal(labels |> mutate(across(where(is.numeric), as.numeric)),
               expected |> mutate(across(where(is.numeric), as.numeric)))
})

test_that("training_table is features joined with labels, one row per customer and snapshot", {
  f <- labelled_fixture()
  training <- tbl(f$con, "training_table")
  expect_equal(training |> count() |> pull(n), tbl(f$con, "features") |> count() |> pull(n))
  expect_true(all(c(spec$name, "churned_7d", "label_14d_observed") %in% colnames(training)))
  observed <- training |> filter(label_7d_observed == 1) |> count(churned_7d) |> arrange(churned_7d) |> collect()
  expect_equal(observed$n, c(5, 4))                       # 5 stayed, 4 churned within 7 days
})

test_that("views_register explains what to do when the lake is empty", {
  cfg <- test_cfg(); con <- test_con(cfg)
  expect_error(views_register(con, cfg), "run_rebuild")
})
