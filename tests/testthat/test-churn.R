# test-churn.R — steps 32 and 34: the churn model, its scores and monitoring, on a small simulated
# lake (fast settings, model_cfg()).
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

test_that("step 34 scores every snapshot, with reasons that rebuild the model's score", {
  l <- churn(); cfg <- l$cfg; model <- model_load(cfg, "churn")
  steps <- run_steps(cfg, spec, "scores")
  views_register(l$con, cfg)
  scores <- tbl(l$con, "scores") |> collect()
  expect_equal(nrow(scores), tbl(l$con, "features") |> count() |> pull(n))   # every entity-snapshot
  expect_true(all(between(scores$p_churn, 0, 1)))
  expect_identical(scores$contact, !is.na(model$threshold) & scores$p_churn >= model$threshold)

  # the stored scores are the bundle's calibrated holdout scores
  holdout <- filter(model$scored, set == "holdout") |>
    inner_join(scores, by = c("snapshot_date", cfg$entity))
  expect_equal(holdout$p_churn, holdout$p, tolerance = 1e-9)

  # reasons are features, and each one does raise the risk
  rows <- model_features(l$con, cfg, max(scores$snapshot_date), spec$name)
  x <- scores_explain(model$fit, rows)                          # aborts unless it equals predict()
  r <- scores_reasons(x$contrib, model$predictors, 3)
  expect_named(r, str_c("reason_", 1:3))
  expect_true(all(na.omit(unlist(r)) %in% model$predictors))
  expect_equal(scores_term_feature(c("tier_Gold", "na_ind_days_since_last_purchase", "revenue_30d"),
                                   c("tier", "days_since_last_purchase", "revenue_30d", "revenue_30")),
               c("tier", "days_since_last_purchase", "revenue_30d"))
})

test_that("monitoring reports drift and calibration per snapshot", {
  l <- churn(); cfg <- l$cfg
  run_steps(cfg, spec, "scores")
  views_register(l$con, cfg)
  m <- scores_monitor(l$con, cfg, model_load(cfg, "churn"))
  expect_equal(nrow(m), length(lake_dates(cfg, "gold", "scores", "snapshot_date")))
  expect_true(all(m$score_psi >= 0) && all(m$feature_psi >= 0))
  expect_true(all(m$status %in% c("stable", "watch", "act")))
  expect_true(all(is.na(m$rate[m$snapshot_date > max(m$snapshot_date) - 30])))  # labels not yet observed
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
  expect_gt(psi_value(c(1:1000, NA), rep(NA_real_, 50)), 0.25)    # all missing now: drift, not NaN
  s <- compare_strategies(c(0.9, 0.8, 0.2, 0.1), y, cutoffs = 0.5, top_shares = 0.25)
  expect_equal(s$capture_rate, c(1, 0.5))
  expect_equal(s$precision, c(1, 1))
})
