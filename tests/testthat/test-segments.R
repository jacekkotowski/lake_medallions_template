# test-segments.R — step 31: k-means segments trained, saved, applied to every snapshot, reproducible.

small_segments <- function(cfg) {
  cfg$models$segments$reference_weeks <- 4
  cfg$models$segments$k_range <- list(2, 3)
  cfg$models$segments$silhouette_sample <- 500
  cfg
}

test_that("the segments step is skipped until a model is trained, then assigns every snapshot", {
  cfg <- small_segments(sim_cfg()); con <- test_con(cfg)
  steps <- run_rebuild(cfg, spec)
  expect_equal(steps$status[steps$step == "segments"], "skipped")      # no model yet

  model <- segments_train(con, cfg)
  expect_true(model$k %in% 2:3)
  expect_equal(nrow(model$profile), model$k)
  expect_true(all(str_detect(model$profile$segment_name, "^(high|low) ")))
  expect_true(file.exists(file.path(cfg$paths$models, "segments.rds")))
  expect_equal(read_csv(file.path(cfg$paths$meta, "models.csv"), show_col_types = FALSE)$name, "segments")

  run_steps(cfg, spec, "segments")
  views_register(con, cfg)
  n_features <- tbl(con, "features") |> count() |> pull(n)
  segs <- tbl(con, "segments") |> collect()
  expect_equal(nrow(segs), n_features)                                  # every entity-snapshot
  expect_setequal(unique(segs$segment), seq_len(model$k))
  expect_equal(segs |> distinct(segment, segment_name) |> nrow(), model$k)
})

test_that("training twice gives the same segments (seeded)", {
  cfg <- small_segments(sim_cfg()); con <- test_con(cfg)
  run_rebuild(cfg, spec)
  a <- segments_train(con, cfg)
  b <- segments_train(con, cfg)
  expect_equal(a$profile, b$profile)
  rows <- model_features(con, cfg, NULL, a$features)
  expect_equal(predict(a$fit, rows), predict(b$fit, rows))
})

test_that("attaching the modelling packages never masks a function the lake uses", {
  models_attach()
  core <- c(fixed = "stringr", discard = "purrr", col_factor = "readr", all_of = "tidyselect",
            expand = "tidyr", pack = "tidyr")
  first <- imap_chr(core, \(pkg, fn) environmentName(environment(get(fn, envir = globalenv()))))
  expect_equal(unname(first), unname(core))
})

test_that("the split keeps one label horizon between train, calibration and holdout", {
  snapshots <- seq(as.Date("2025-01-05"), by = "week", length.out = 40)
  w <- model_split(snapshots, horizon = 30, cfg)
  expect_equal(w$set, c("train", "calibration", "holdout"))
  expect_equal(w$end[w$set == "holdout"], max(snapshots))
  expect_gte(as.numeric(w$start[2] - w$end[1]), 30)                     # train labels end before calibration
  expect_gte(as.numeric(w$start[3] - w$end[2]), 30)
  expect_equal(sum(model_window(snapshots, w) == "holdout"), cfg$models$split$holdout_weeks)
  expect_error(model_split(head(snapshots, 8), 30, cfg), "Too few observed snapshots")
})
