# =============================================================================
# 30 · model metrics — calibration, evaluation and drift helpers shared by the 3x steps.
# y is 0/1 (1 = the event, e.g. churn), p a predicted probability.
# Called by: R/32_churn.R, R/34_scores.R; tests; docs
# Ported (cleaned: yardstick, purrr, no globals) from RD_churn R/helpers_model.R.
# =============================================================================

#' Keep probabilities away from exactly 0 and 1, so their log-odds are finite
#' @param p probabilities; @param eps smallest distance from 0 and 1
#' @return numeric
clip01 <- function(p, eps = 1e-6) pmin(pmax(p, eps), 1 - eps)

#' Platt scaling: a logistic regression of the outcome on the model's log-odds,
#' p_calibrated = plogis(a + b * logit(p_raw)); stored as two numbers, applied without a model
#' @param p_raw raw probabilities; @param y 0/1 outcomes
#' @return named numeric c(a, b)
fit_platt <- function(p_raw, y) {
  fit <- stats::glm(y ~ stats::qlogis(clip01(p_raw)), family = stats::binomial())
  set_names(stats::coef(fit), c("a", "b"))
}

#' Apply Platt scaling
#' @param p_raw raw probabilities; @param platt from `fit_platt()`
#' @return calibrated probabilities
apply_platt <- function(p_raw, platt) {
  stats::plogis(platt[["a"]] + platt[["b"]] * stats::qlogis(clip01(p_raw)))
}

#' Calibration intercept and slope: regress y on logit(p). Ideal: 0 and 1
#' @param p probabilities; @param y 0/1 outcomes
#' @return named numeric c(intercept, slope)
calibration_line <- function(p, y) {
  set_names(fit_platt(p, y), c("intercept", "slope"))
}

#' Ranking and probability quality in one row
#' @param p probabilities; @param y 0/1 outcomes
#' @return tibble: n, rate, mean_predicted, auc, brier, brier_skill (> 0 beats the base rate),
#'   log_loss, cal_intercept, cal_slope
prob_metrics <- function(p, y) {
  truth <- factor(y, levels = c(1, 0))                  # yardstick: the first level is the event
  base <- mean(y)
  cal <- calibration_line(p, y)
  tibble(n = length(y), rate = base, mean_predicted = mean(p),
         auc = yardstick::roc_auc_vec(truth, p),
         brier = mean((p - y)^2),
         brier_skill = 1 - mean((p - y)^2) / mean((base - y)^2),
         log_loss = -mean(y * log(clip01(p)) + (1 - y) * log(1 - clip01(p))),
         cal_intercept = cal[["intercept"]], cal_slope = cal[["slope"]])
}

#' Reliability: predicted against observed, in equal-sized bins of the prediction
#' @param p probabilities; @param y 0/1 outcomes; @param n_bins number of bins
#' @return tibble(bin, n, predicted, observed, se)
calibration_bins <- function(p, y, n_bins = 10) {
  tibble(p = p, y = y) |>
    mutate(bin = ntile(p, n_bins)) |>
    summarise(n = n(), predicted = mean(p), observed = mean(y), .by = bin) |>
    mutate(se = sqrt(observed * (1 - observed) / n)) |>
    arrange(bin)
}

#' Cumulative gain: share of all events caught when acting on the top x% by p
#' @param p probabilities; @param y 0/1 outcomes
#' @return tibble(population_share, captured)
gain_curve <- function(p, y) {
  tibble(p = p, y = y) |>
    arrange(desc(p)) |>
    transmute(population_share = row_number() / n(), captured = cumsum(y) / sum(y))
}

#' Contact strategies: a probability cut-off, or "the top x%"
#' @param p probabilities; @param y 0/1 outcomes
#' @param cutoffs probability thresholds; @param top_shares shares of the population
#' @return tibble: strategy, contacted, contacted_share, capture_rate, precision, lift
compare_strategies <- function(p, y, cutoffs = numeric(), top_shares = numeric()) {
  one <- \(strategy, flag) tibble(
    strategy = strategy, contacted = sum(flag), contacted_share = mean(flag),
    capture_rate = sum(flag & y == 1) / sum(y == 1),            # recall: events we reach
    precision = if (sum(flag)) sum(flag & y == 1) / sum(flag) else NA_real_,
    lift = precision / mean(y))
  bind_rows(
    map(cutoffs, \(c) one(str_c("p >= ", c), p >= c)),
    map(top_shares, \(s) one(str_c("top ", 100 * s, "%"), rank(-p, ties.method = "first") <= max(1, floor(s * length(p))))))
}

#' Population Stability Index: how far a distribution moved from a reference
#'
#' Bins come from the reference (deciles for numbers, levels for categories). Rule of thumb:
#' < 0.1 stable, 0.1-0.25 moderate shift, > 0.25 large shift.
#' @param reference,current vectors of the same variable
#' @param bins number of quantile bins for numbers
#' @return tibble(bin, ref, cur, psi)
psi_table <- function(reference, current, bins = 10) {
  if (is.numeric(reference)) {
    breaks <- unique(stats::quantile(reference, probs = seq(0, 1, length.out = bins + 1), na.rm = TRUE))
    if (length(breaks) < 3) return(tibble(bin = "single value", ref = 1, cur = 1, psi = 0))
    breaks[c(1, length(breaks))] <- c(-Inf, Inf)
    ref_bin <- cut(reference, breaks, include.lowest = TRUE)
    cur_bin <- cut(current, breaks, include.lowest = TRUE)
  } else {
    ref_bin <- factor(reference)
    cur_bin <- factor(current, levels = levels(ref_bin))
  }
  # a missing value is a bin of its own ("never happened" can drift too); without it a snapshot
  # where a feature is all NA would give 0/0
  ref_bin <- addNA(ref_bin, ifany = FALSE)
  cur_bin <- addNA(cur_bin, ifany = FALSE)
  share <- \(x) as.numeric(prop.table(table(x)))
  tibble(bin = levels(ref_bin), ref = pmax(share(ref_bin), 1e-4), cur = pmax(share(cur_bin), 1e-4)) |>
    mutate(psi = (cur - ref) * log(cur / ref))
}

#' The PSI as one number
#' @param reference,current vectors; @param bins quantile bins
#' @return numeric
psi_value <- function(reference, current, bins = 10) sum(psi_table(reference, current, bins)$psi)

#' Regression quality in one row, on the original scale (money, not log money)
#' @param pred predictions; @param actual outcomes
#' @param top share of rows ranked highest by pred, for the capture rate
#' @return tibble: n, mean_actual, mean_pred, rmse, mae, rsq (1 - SSE / SST: > 0 beats the mean),
#'   bias (total predicted / total actual - 1), spearman, capture (share of the total actual value
#'   held by the top share of rows by prediction)
reg_metrics <- function(pred, actual, top = 0.1) {
  ranked <- actual[order(pred, decreasing = TRUE)]
  tibble(n = length(actual), mean_actual = mean(actual), mean_pred = mean(pred),
         rmse = sqrt(mean((pred - actual)^2)), mae = mean(abs(pred - actual)),
         rsq = 1 - sum((pred - actual)^2) / sum((actual - mean(actual))^2),
         bias = sum(pred) / sum(actual) - 1,
         spearman = stats::cor(pred, actual, method = "spearman"),
         capture = sum(head(ranked, ceiling(top * length(ranked)))) / sum(actual))
}
