# test-churn.R — step 32: the churn model on a small simulated lake (fast settings, model_cfg()).
# One lake and one training serve the whole file (built on first use).

churn <- local({
  cache <- NULL
  \() {
    if (is.null(cache)) {
      env <- new.env()                              # owns the temp lake for the rest of the file
      cfg <- model_cfg(env = env)
      con <- db_connect(cfg)
      run_rebuild(cfg, spec)
      views_register(con, cfg)
      cache <<- list(cfg = cfg, con = con, env = env, bundle = churn_train(con, cfg))
    }
    cache
  }
})

test_that("the churn model trains on separated windows, ranks better than chance and calibrates", {
  l <- churn(); bundle <- l$bundle
  w <- bundle$windows
  expect_gte(as.numeric(w$start[2] - w$end[1]), l$cfg$models$churn$horizon_days)
  expect_gte(as.numeric(w$start[3] - w$end[2]), l$cfg$models$churn$horizon_days)
  expect_setequal(as.character(bundle$metrics$set), c("train", "calibration", "holdout"))

  holdout <- filter(bundle$metrics, set == "holdout")
  expect_gt(holdout$auc, 0.7)                                   # recency alone separates churners here
  calib <- filter(bundle$metrics, set == "calibration")
  expect_equal(calib$mean_predicted, calib$rate, tolerance = 0.02)   # Platt fits this window
  expect_true(all(between(bundle$scored$p, 0, 1)))
  expect_true(file.exists(file.path(l$cfg$paths$models, "churn.rds")))
  expect_true(is.na(bundle$threshold) || between(bundle$threshold, 0, 1))
  expect_equal(read_csv(file.path(l$cfg$paths$meta, "models.csv"), show_col_types = FALSE)$name, "churn")
})

test_that("a saved (trimmed) model predicts exactly like the trained one, and training is reproducible", {
  l <- churn(); bundle <- l$bundle
  saved <- model_load(l$cfg, "churn")
  rows <- churn_frame(l$con, l$cfg) |> filter(set == "holdout")
  expect_equal(predict(saved$fit, rows, type = "prob"), predict(bundle$fit, rows, type = "prob"))
  expect_lt(file.size(file.path(l$cfg$paths$models, "churn.rds")), 2e6)   # no training data inside

  again <- churn_train(l$con, l$cfg)
  expect_equal(again$coefficients, bundle$coefficients)
  expect_equal(again$metrics, bundle$metrics)
})

test_that("the evaluation helpers agree with hand-made cases", {
  y <- c(1, 1, 0, 1, 0, 0)                                       # overlapping, so glm() can fit
  p <- c(0.9, 0.7, 0.6, 0.4, 0.3, 0.1)
  expect_equal(prob_metrics(p, y)$auc, 8 / 9)                    # 8 of the 9 (event, non-event) pairs in order
  expect_equal(prob_metrics(1 - p, y)$auc, 1 / 9)
  expect_true(fit_platt(p, y)[["b"]] > 0)                        # higher raw score, higher probability
  y <- c(1, 1, 0, 0)
  expect_equal(psi_value(1:1000, 1:1000), 0)
  expect_gt(psi_value(1:1000, 500:1500), 0.25)                   # a large shift
  s <- compare_strategies(c(0.9, 0.8, 0.2, 0.1), y, cutoffs = 0.5, top_shares = 0.25)
  expect_equal(s$capture_rate, c(1, 0.5))
  expect_equal(s$precision, c(1, 1))
})
