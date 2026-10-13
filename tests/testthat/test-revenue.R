# test-revenue.R — step 33: the revenue regression on a small simulated lake (model_cfg()).

test_that("the revenue model trains on separated windows, lands on the right total and is applied by its step", {
  cfg <- model_cfg(); con <- test_con(cfg)
  steps <- run_rebuild(cfg, spec)
  expect_equal(steps$status[steps$step == "revenue"], "skipped")         # no model yet
  views_register(con, cfg)
  bundle <- revenue_train(con, cfg)

  w <- bundle$windows
  expect_gte(as.numeric(w$start[3] - w$end[2]), cfg$models$revenue$horizon_days)
  expect_setequal(bundle$metrics$model, c("glmnet", "forest", "baseline"))
  calib <- filter(bundle$metrics, set == "calibration", model == "glmnet")
  expect_equal(calib$bias, 0, tolerance = 1e-9)                         # smearing fits this window's total
  holdout <- filter(bundle$metrics, set == "holdout")
  expect_gt(holdout$spearman[holdout$model == "glmnet"], 0.3)            # ranks spenders
  expect_lt(file.size(file.path(cfg$paths$models, "revenue.rds")), 2e6)  # no forest, no training data

  run_steps(cfg, spec, "revenue")
  views_register(con, cfg)
  predicted <- tbl(con, "revenue") |> collect()
  expect_equal(nrow(predicted), tbl(con, "features") |> count() |> pull(n))
  expect_true(all(predicted$predicted_revenue >= 0))
  same <- inner_join(bundle$holdout, predicted, by = c("snapshot_date", cfg$entity))
  expect_equal(same$predicted_revenue, same$glmnet, tolerance = 1e-9)   # saved model = trained model
})

test_that("the regression metrics agree with hand-made cases", {
  m <- reg_metrics(pred = c(10, 0, 5, 5), actual = c(10, 0, 0, 10))
  expect_equal(m$rmse, sqrt(50 / 4))
  expect_equal(m$mae, 2.5)
  expect_equal(m$bias, 0)
  expect_equal(m$rsq, 1 - 50 / 100)                                      # SST: 4 x 5^2
  expect_equal(m$capture, 0.5)                                           # top row (pred 10) holds 10 of 20
})
