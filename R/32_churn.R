# =============================================================================
# Step 32 · churn — supervised: who will leave? A penalised logistic regression (glmnet) on the
# gold features, with a leakage-safe split, calibrated probabilities and a random forest as the
# comparison model.
#   train | gap | calibration | gap | holdout   (R/30_model_base.R model_split())
#   1 tune glmnet (penalty x mixture) on grouped CV by entity, keep the sparsest model within one
#     standard error of the best AUC   2 refit on train   3 Platt scaling on calibration
#   4 evaluate everything on the holdout   5 cluster bootstrap of the coefficients
# Reads:   training_table (rows whose label is observed)
# Writes:  data/models/churn.rds (+ a row in data/_meta/models.csv)
# Checks:  train / calibration / holdout in time order, a label horizon apart (model_split() stops if too short)
# Config:  models.seed, models.split, models.churn.* in config/domain.yml
# Adapt:   another outcome = models.churn.label (any 0/1 label column); predictors = all gold
#          features except models.churn.exclude
# Run:     Rscript scripts/32_churn.R
# Called by: scripts/32_churn.R; R/34_scores.R (applies the saved model); tests; docs
# Ported (cleaned) from RD_churn 03_churn_model.qmd. Not ported: its recency adjustment (the lake
# scores on snapshot dates, where days_since_last_active is already a feature).
# =============================================================================

#' The modelling frame: observed rows, the split, the target, case weights and the value at stake
#' @param con DBI connection with the views registered; @param cfg config list
#' @return tibble with set, target (factor churn/retained), y (1 = churn), case_wt, features
churn_frame <- function(con, cfg) {
  c <- cfg$models$churn
  observed <- str_replace(c$label, "^churned_(\\d+)d$", "label_\\1d_observed")
  rows <- tbl(con, "training_table") |>
    filter(.data[[observed]] == 1) |>
    select(snapshot_date, all_of(cfg$entity), all_of(churn_predictors(cfg)), y = all_of(c$label)) |>
    mutate(value = !!rlang::parse_expr(c$economics$value)) |>    # the value at stake, for the economics
    collect() |>
    # DuckDB returns rows in no fixed order (it scans in parallel); CV folds depend on row order,
    # so without sorting the same seed would give a different model
    arrange(snapshot_date, .data[[cfg$entity]])
  windows <- model_split(unique(rows$snapshot_date), c$horizon_days, cfg)
  weights <- unlist(c$case_weights$weights)
  rows |>
    mutate(set = model_window(snapshot_date, windows),
           target = factor(if_else(y == 1, "churn", "retained"), levels = c("churn", "retained")),
           case_wt = hardhat::importance_weights(weights[.data[[c$case_weights$column]]]),
           across(where(is.character), as.factor)) |>
    structure(windows = windows)
}

#' The predictors: every gold feature except models.churn.exclude
#' @param cfg config list
#' @return character vector
churn_predictors <- function(cfg) model_predictors(cfg$models$churn)

#' The churn recipe (`model_recipe()`): outcome `target`, long tails from models.churn.log
#' @param train training rows (only their columns are used); @param cfg config list
#' @return unprepared recipe
churn_recipe <- function(train, cfg) {
  model_recipe(train[0, ], churn_predictors(cfg), "target", unlist(cfg$models$churn$log))
}

#' Train, calibrate, evaluate and save the churn model
#' @param con DBI connection with the views registered; @param cfg config list
#' @return the bundle (invisibly): fit, platt, best, windows, metrics, forest metrics, scored rows,
#'   coefficients, bootstrap, profit curve, threshold
churn_train <- function(con, cfg) {
  models_attach()
  withr::local_seed(cfg$models$seed)   # folds, tune's internal draws, the forest, the bootstrap
  c <- cfg$models$churn
  frame <- churn_frame(con, cfg)
  train <- filter(frame, set == "train")
  calibration <- filter(frame, set == "calibration")

  wf <- workflow(churn_recipe(train, cfg), logistic_reg(penalty = tune(), mixture = tune()) |> set_engine("glmnet")) |>
    add_case_weights(case_wt)
  tuned <- model_tune_glmnet(wf, train, cfg, c$tuning, metric_set(roc_auc, mn_log_loss), "roc_auc")
  best <- tuned$best
  fit <- finalize_workflow(wf, best) |> fit(train)

  scored <- frame |>
    filter(set != "not used") |>
    mutate(p_raw = predict(fit, pick(everything()), type = "prob")$.pred_churn)
  platt <- with(filter(scored, set == "calibration"), fit_platt(p_raw, y))
  scored <- mutate(scored, p = apply_platt(p_raw, platt))

  forest <- churn_forest(train, calibration, filter(frame, set == "holdout"), cfg)
  bundle <- list(
    fit = fit, platt = platt, best = best, windows = attr(frame, "windows"),
    predictors = churn_predictors(cfg), label = c$label, train_rate = mean(train$y),
    tuning = tuned$tuning,
    metrics = scored |> summarise(prob_metrics(p, y), .by = set),
    forest = forest,
    scored = select(scored, snapshot_date, all_of(cfg$entity), set, y, p_raw, p, value),
    coefficients = churn_coefficients(fit),
    bootstrap = churn_bootstrap(fit, train, best, cfg))
  bundle$profit <- churn_profit(filter(bundle$scored, set == "holdout"), cfg)
  # the threshold with the best expected profit; NA when no threshold makes money
  bundle$threshold <- with(bundle$profit, if (max(expected) > 0) threshold[which.max(expected)] else NA_real_)

  holdout <- filter(bundle$metrics, set == "holdout")
  model_save(cfg, "churn", bundle,
             tibble(label = c$label, train_from = bundle$windows$start[1], holdout_to = bundle$windows$end[3],
                    holdout_auc = holdout$auc, holdout_brier_skill = holdout$brier_skill,
                    forest_holdout_auc = forest$auc, penalty = best$penalty, mixture = best$mixture))
  invisible(bundle)
}

#' The comparison model: a random forest on the same recipe, calibrated the same way
#' @param train,calibration,holdout rows of each window; @param cfg config list
#' @return one-row tibble of holdout metrics (prob_metrics) for the forest
churn_forest <- function(train, calibration, holdout, cfg) {
  f <- cfg$models$churn$forest
  fit <- workflow(churn_recipe(train, cfg), rand_forest(trees = f$trees, min_n = f$min_n) |>
                    set_engine("ranger") |> set_mode("classification")) |>
    add_case_weights(case_wt) |>
    fit(train)
  p <- \(rows) predict(fit, rows, type = "prob")$.pred_churn
  platt <- fit_platt(p(calibration), calibration$y)
  prob_metrics(apply_platt(p(holdout), platt), holdout$y)
}

#' The glmnet coefficients, oriented so that positive raises churn
#'
#' glmnet models the probability of the second factor level ("retained"), so its raw
#' coefficients point the other way; they are negated here.
#' @param fit fitted workflow
#' @return tibble(term, beta)
churn_coefficients <- function(fit) {
  extract_fit_parsnip(fit) |> broom::tidy() |> transmute(term, beta = -estimate)
}

#' Cluster bootstrap: refit the chosen model on resampled *entities* (an entity's snapshots are
#' not independent rows) and see which drivers keep their sign
#' @param fit fitted workflow; @param train training rows; @param best chosen penalty, mixture
#' @param cfg config list
#' @return tibble(term, selected, median, lower, upper, same_sign)
churn_bootstrap <- function(fit, train, best, cfg) {
  X <- extract_recipe(fit) |> bake(train, all_predictors()) |> as.matrix()
  w <- as.numeric(train$case_wt)
  rows_by_entity <- split(seq_len(nrow(train)), train[[cfg$entity]])
  lambdas <- 10^seq(0, log10(best$penalty), length.out = 50)
  map(seq_len(cfg$models$churn$bootstrap_reps), \(b) {
    idx <- unlist(rows_by_entity[sample(length(rows_by_entity), replace = TRUE)], use.names = FALSE)
    m <- glmnet::glmnet(X[idx, ], train$y[idx], family = "binomial", alpha = best$mixture,
                        lambda = lambdas, weights = w[idx])   # y = 1 is churn: positive raises churn
    coefs <- as.matrix(stats::coef(m, s = best$penalty))
    tibble(term = rownames(coefs), beta = coefs[, 1])
  }) |>
    list_rbind() |>
    filter(term != "(Intercept)") |>
    summarise(selected = mean(beta != 0), median = median(beta),
              lower = quantile(beta, 0.025), upper = quantile(beta, 0.975),
              same_sign = max(mean(beta > 0), mean(beta < 0)), .by = term) |>
    arrange(desc(abs(median)))
}

#' Campaign profit by contact threshold on the last holdout snapshot (the decision date)
#' @param holdout scored holdout rows (p, y, value); @param cfg config list
#' @return tibble(threshold, contacted, expected, realised)
churn_profit <- function(holdout, cfg) {
  e <- cfg$models$churn$economics
  decision <- filter(holdout, snapshot_date == max(snapshot_date)) |> mutate(value = pmax(value, 0))
  tibble(threshold = seq(0.02, 0.98, by = 0.01)) |>
    mutate(profit = map(threshold, \(t) decision |>
      filter(p >= t) |>
      summarise(contacted = n(),
                expected = sum(p * e$uplift * value) - e$cost_per_contact * n(),    # from the probabilities
                realised = sum(y * e$uplift * value) - e$cost_per_contact * n()))) |> # from what happened
    unnest(profit)
}
