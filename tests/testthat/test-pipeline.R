# test-pipeline.R — run modes: a rebuild equals a shorter rebuild plus daily runs; reruns change
# nothing; failures are logged and name their step.

read_layer <- function(con, cfg, layer, dataset, by) {
  DBI::dbGetQuery(con, str_c("SELECT * FROM ", lake_scan(cfg, layer, dataset, by, con))) |>
    as_tibble() |>
    arrange(across(everything()))
}

layers <- tribble(~layer, ~dataset, ~by,
                  "silver", "customer_day", "activity_date",
                  "gold", "features", "snapshot_date")

test_that("rebuild up to day N, then daily runs to day M, equals one rebuild up to day M", {
  full <- sim_cfg(); con <- test_con(full)
  run_rebuild(full, spec)

  stepped <- sim_cfg()
  run_rebuild(stepped, spec, date_to = as.Date("2025-04-20"))
  run_daily(stepped, spec)                                    # catches up 04-21 .. 04-30 (Sunday 04-27 is a snapshot)
  expect_equal(max(lake_dates(stepped, "silver", "customer_day", "activity_date")), as.Date("2025-04-30"))

  for (i in seq_len(nrow(layers))) {
    expect_equal(do.call(read_layer, c(list(con, stepped), as.list(layers[i, ]))),
                 do.call(read_layer, c(list(con, full), as.list(layers[i, ]))),
                 label = layers$dataset[i])
  }
})

test_that("re-running a day changes nothing, and a caught-up lake has nothing to do", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  run_rebuild(cfg, spec)
  before <- map(seq_len(nrow(layers)), \(i) do.call(read_layer, c(list(con, cfg), as.list(layers[i, ]))))

  run_daily(cfg, spec, days = as.Date(c("2025-01-19", "2025-01-26")))   # two snapshot days, again
  after <- map(seq_len(nrow(layers)), \(i) do.call(read_layer, c(list(con, cfg), as.list(layers[i, ]))))
  expect_equal(after, before)
  expect_message(run_daily(cfg, spec), "Nothing to load")
})

test_that("every step is logged to runs.csv, and a failure names its step and is logged too", {
  cfg <- fixture_cfg()
  run_rebuild(cfg, spec)
  runs <- read_csv(file.path(cfg$paths$meta, "runs.csv"), show_col_types = FALSE)
  expect_equal(runs$step, c("wipe", unlist(cfg$pipeline$steps)))
  model_steps <- c("segments", "revenue", "scores")
  expect_true(all(runs$status[!runs$step %in% model_steps] == "ok"))
  expect_equal(runs$status[runs$step %in% model_steps], c("skipped", "skipped", "skipped"))   # no model trained in this lake
  expect_equal(runs$rows[runs$step == "silver"], 12)

  broken <- spec |> mutate(code = if_else(name == "tenure_days", "no_such_column", code))
  err <- expect_error(run_daily(cfg, broken, days = as.Date("2025-01-26")), class = "pipeline_error")
  expect_equal(err$step, "gold")
  runs <- read_csv(file.path(cfg$paths$meta, "runs.csv"), show_col_types = FALSE)
  expect_equal(tail(runs$status, 1), "failed")
  expect_match(tail(runs$message, 1), "tenure_days")
})

test_that("config pipeline.steps decides which steps run, in which order", {
  cfg <- fixture_cfg()
  cfg$pipeline$steps <- list("bronze", "silver")            # no gold
  steps <- run_rebuild(cfg, spec)
  expect_equal(steps$step, c("wipe", "bronze", "silver"))
  expect_false(dir.exists(lake_dir(cfg, "gold", "features")))

  cfg$pipeline$steps <- list("bronze", "platinum")
  expect_error(run_rebuild(cfg, spec), "no step_platinum")
})

test_that("a day that is not a snapshot date logs gold as skipped", {
  cfg <- fixture_cfg()
  run_rebuild(cfg, spec, date_to = as.Date("2025-01-19"))
  steps <- run_daily(cfg, spec, days = as.Date("2025-01-20"))   # a Monday with events
  expect_equal(steps$step, unlist(cfg$pipeline$steps))
  expect_equal(steps$status, if_else(steps$step %in% c("gold", "segments", "revenue", "scores"), "skipped", "ok"))
})

test_that("a new kind of source is one function source_from_<kind>(), found by name", {
  cfg <- fixture_cfg()
  # a toy "system": the fixture file, read through a function that config can name
  assign("source_from_toy", \(con, cfg, date_from, date_to) {
    cfg$source$kind <- "files"
    source_from_files(con, cfg, date_from, date_to)
  }, envir = globalenv())
  withr::defer(rm("source_from_toy", envir = globalenv()))
  cfg$source$kind <- "toy"
  expect_true("toy" %in% source_kinds())
  steps <- run_rebuild(cfg, spec)
  expect_equal(steps$rows[steps$step == "silver"], 12)          # the same lake as from "files"

  cfg$source$kind <- "nowhere"
  expect_error(run_rebuild(cfg, spec), "R/10_source_nowhere.R")
})

test_that("lake_wipe refuses to delete a folder outside the project and the temp directory", {
  cfg2 <- cfg
  # beside the project, so outside it on any OS; a folder that does not exist, so a bug deletes nothing
  cfg2$paths$lake <- file.path(dirname(here::here()), "lake_wipe_must_refuse_this")
  expect_error(lake_wipe(cfg2), "Refusing")
})
