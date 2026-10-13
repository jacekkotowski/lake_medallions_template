# =============================================================================
# Step 33 · revenue — supervised regression: how much will each entity spend in the next h days?
# A penalised linear regression (glmnet) on log(1 + revenue), with a random forest and the naive
# "the next h days repeat the last h days" as the models to beat.
#   train | gap | calibration | gap | holdout   (R/30_model_base.R model_split(), as step 32)
#   1 tune glmnet on grouped CV (one-SE rule)   2 refit on train   3 back to money: expm1() and a
#   smearing factor from the calibration window (a log model predicts the median, not the mean)
#   4 evaluate glmnet, forest and baseline on the holdout
# Reads:   training_table (rows whose label is observed)
# Writes:  data/models/revenue.rds (training); data/lake/gold/revenue/snapshot_date=.../ (step)
# Checks:  config/contracts/revenue.yml before every write
# Config:  models.seed, models.split, models.revenue.* in config/domain.yml
# Adapt:   another amount to forecast = models.revenue.label (any numeric label column) and
#          .baseline (the feature that naively predicts it)
# Run:     Rscript scripts/33_revenue.R   (train, then predict every snapshot); afterwards the
#          pipeline step "revenue" predicts each new snapshot (skipped while no model exists)
# Called by: step_revenue() via the pipeline; scripts/33_revenue.R; tests; docs
# New here (RD_churn had no regression); the recipe and tuning are shared with step 32.
# =============================================================================

#' Pipeline step "revenue": predict the snapshots of a range with the trained model
#' @param ctx pipeline context; @param date_from,date_to Date range, inclusive
#' @return tibble(date, rows), or NULL when there is no model or no snapshot in the range
step_revenue <- function(ctx, date_from, date_to) {
  model <- model_load(ctx$cfg, "revenue")
  snapshots <- snapshot_dates(ctx$cfg, date_from, date_to)
  if (is.null(model) || length(snapshots) == 0) return(NULL)
  rows <- model_features(ctx$con, ctx$cfg, snapshots, model$predictors)
  if (nrow(rows) == 0) return(NULL)
  predicted <- rows |>
    select(snapshot_date, all_of(ctx$cfg$entity)) |>
    mutate(predicted_revenue = revenue_predict(model, rows))
  model_write(ctx$con, ctx$cfg, predicted, "revenue")
}

#' The modelling frame: observed rows, the split, the outcome in money and on the log scale
#' @param con DBI connection with the views registered; @param cfg config list
#' @return tibble with set, y (money), target (log(1 + y)), baseline, the predictors
revenue_frame <- function(con, cfg) {
  r <- cfg$models$revenue
  observed <- str_replace(r$label, "^revenue_next_(\\d+)d$", "label_\\1d_observed")
  rows <- tbl(con, "training_table") |>
    filter(.data[[observed]] == 1) |>
    mutate(baseline = !!rlang::sym(r$baseline)) |>      # a copy: the baseline is a predictor too
    select(snapshot_date, all_of(cfg$entity), all_of(model_predictors(r)), y = all_of(r$label), baseline) |>
    collect() |>
    arrange(snapshot_date, .data[[cfg$entity]])          # a fixed row order for the CV folds
  windows <- model_split(unique(rows$snapshot_date), r$horizon_days, cfg)
  rows |>
    mutate(set = model_window(snapshot_date, windows),
           y = coalesce(y, 0), baseline = coalesce(baseline, 0),
           target = log1p(pmax(y, 0)),                   # long-tailed money: model log(1 + y)
           across(where(is.character), as.factor)) |>
    structure(windows = windows)
}

#' Train, evaluate and save the revenue model
#' @param con DBI connection with the views registered; @param cfg config list
#' @return the bundle (invisibly): fit, smearing, best, windows, metrics (model x set),
#'   coefficients, holdout predictions
revenue_train <- function(con, cfg) {
  models_attach()
  withr::local_seed(cfg$models$seed)
  r <- cfg$models$revenue
  frame <- revenue_frame(con, cfg)
  train <- filter(frame, set == "train")
  rec <- \() model_recipe(train[0, ], model_predictors(r), "target", unlist(r$log))

  wf <- workflow(rec(), linear_reg(penalty = tune(), mixture = tune()) |> set_engine("glmnet"))
  tuned <- model_tune_glmnet(wf, train, cfg, r$tuning, metric_set(rmse), "rmse")
  fit <- finalize_workflow(wf, tuned$best) |> fit(train)
  forest <- workflow(rec(), rand_forest(trees = r$forest$trees, min_n = r$forest$min_n) |>
                       set_engine("ranger") |> set_mode("regression")) |>
    fit(train)

  used <- filter(frame, set != "not used")
  calibration <- filter(used, set == "calibration")
  bundle <- list(fit = fit, best = tuned$best, tuning = tuned$tuning,
                 windows = attr(frame, "windows"), predictors = model_predictors(r), label = r$label,
                 smearing = revenue_smearing(fit, calibration))
  # the forest only competes: it is not saved (hundreds of trees on every training row)
  as_money <- \(f, rows) pmax(expm1(predict(f, rows)$.pred), 0) * revenue_smearing(f, calibration)
  predictions <- used |>
    transmute(snapshot_date, !!rlang::sym(cfg$entity), set, actual = y,
              glmnet = revenue_predict(bundle, used),
              forest = as_money(forest, used),
              baseline = baseline)
  bundle$metrics <- predictions |>
    pivot_longer(c(glmnet, forest, baseline), names_to = "model", values_to = "pred") |>
    summarise(reg_metrics(pred, actual), .by = c(model, set))
  bundle$holdout <- filter(predictions, set == "holdout")
  bundle$coefficients <- extract_fit_parsnip(fit) |> broom::tidy() |> select(term, beta = estimate)

  holdout <- filter(bundle$metrics, set == "holdout")
  m <- \(model, metric) holdout[[metric]][holdout$model == model]
  model_save(cfg, "revenue", bundle,
             tibble(label = r$label, train_from = bundle$windows$start[1], holdout_to = bundle$windows$end[3],
                    holdout_rmse = m("glmnet", "rmse"), holdout_rsq = m("glmnet", "rsq"),
                    forest_holdout_rmse = m("forest", "rmse"), baseline_holdout_rmse = m("baseline", "rmse"),
                    penalty = tuned$best$penalty, mixture = tuned$best$mixture))
  invisible(bundle)
}

#' The smearing factor: a model of log(1 + y) predicts a typical value, below the mean of a long
#' tail; the factor rescales the back-transformed predictions so their total matches the
#' calibration window (Duan's smearing, estimated out of sample)
#' @param fit fitted workflow; @param calibration calibration rows
#' @return numeric
revenue_smearing <- function(fit, calibration) {
  back <- pmax(expm1(predict(fit, calibration)$.pred), 0)
  sum(calibration$y) / sum(back)
}

#' Predicted revenue in money for new rows
#' @param model revenue bundle; @param rows feature rows
#' @return numeric vector
revenue_predict <- function(model, rows) {
  pmax(expm1(predict(model$fit, rows)$.pred), 0) * model$smearing
}
