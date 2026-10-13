# =============================================================================
# Step 34 · scores — apply the trained churn model to every snapshot: a calibrated probability,
# whether contacting pays, and the reasons behind each score. Plus monitoring: is the model still
# fit for use (score and feature drift against its training window, calibration over time)?
#   features on S -> recipe -> glmnet -> Platt -> p_churn
#                            \-> beta x baked value per feature -> the top reasons
# Reads:   gold features; data/models/churn.rds (scripts/32_churn.R)
# Writes:  data/lake/gold/scores/snapshot_date=.../ (step); data/_meta/monitoring.csv (script)
# Checks:  config/contracts/scores.yml before every write; every rebuilt score must equal predict()
# Config:  models.scores.* (reasons, drift thresholds), models.churn.economics in config/domain.yml
# Adapt:   another linear model = the same functions on its bundle (fit, platt, predictors)
# Run:     Rscript scripts/34_scores.R   (scores every snapshot, then prints the monitoring); the
#          pipeline step "scores" scores each new snapshot (skipped while no churn model exists)
# Called by: step_scores() via the pipeline; scripts/34_scores.R; tests; docs; apps
# Ported (cleaned) from RD_churn 04_churn_diagnostics (drift) and 05_churn_scoring_xai (reasons).
# =============================================================================

#' Pipeline step "scores": score the snapshots of a range with the trained churn model
#' @param ctx pipeline context; @param date_from,date_to Date range, inclusive
#' @return tibble(date, rows), or NULL when there is no model or no snapshot in the range
step_scores <- function(ctx, date_from, date_to) {
  model <- model_load(ctx$cfg, "churn")
  snapshots <- snapshot_dates(ctx$cfg, date_from, date_to)
  if (is.null(model) || length(snapshots) == 0) return(NULL)
  scores_write(ctx$con, ctx$cfg, model, snapshots)
}

#' Score snapshots and write them to the lake
#' @param con DBI connection; @param cfg config list; @param model churn bundle (`churn_train()`)
#' @param snapshots Date vector
#' @return tibble(date, rows) of the partitions written
scores_write <- function(con, cfg, model, snapshots) {
  rows <- model_features(con, cfg, snapshots, spec$name)
  if (nrow(rows) == 0) return(tibble(date = as.Date(character()), rows = integer()))
  model_write(con, cfg, scores_compute(rows, model, cfg), "scores")
}

#' Calibrated probability, contact decision and top reasons for feature rows
#' @param rows feature rows (`model_features()`); @param model churn bundle; @param cfg config list
#' @return tibble(snapshot_date, <entity>, p_churn, expected_gain, contact, reason_1..n)
scores_compute <- function(rows, model, cfg) {
  models_attach()
  e <- cfg$models$churn$economics
  x <- scores_explain(model$fit, rows)
  reasons <- scores_reasons(x$contrib, model$predictors, cfg$models$scores$reasons)
  rows |>
    select(snapshot_date, all_of(cfg$entity)) |>
    mutate(p_churn = apply_platt(x$p, model$platt),
           value = pmax(rlang::eval_tidy(rlang::parse_expr(e$value), rows), 0),
           expected_gain = p_churn * e$uplift * value - e$cost_per_contact,   # of contacting today
           contact = !is.na(model$threshold) & p_churn >= model$threshold) |>
    select(-value) |>
    bind_cols(reasons)
}

#' Exact per-feature contributions of a glmnet logistic model (on the log-odds scale)
#'
#' The linear predictor is intercept + sum(beta x baked value); the baked values are z-scores, so a
#' contribution is the push away from an average training row. The rebuilt probability must equal
#' predict() (glmnet models "retained", the second level, so the coefficients are negated by
#' `churn_coefficients()`; this check proves the sign).
#' @param fit fitted workflow; @param rows new rows
#' @param tol largest allowed difference to predict()
#' @return list(intercept, contrib = matrix rows x terms, p = raw probability)
scores_explain <- function(fit, rows, tol = 1e-6) {
  coefs <- churn_coefficients(fit)
  beta <- filter(coefs, term != "(Intercept)", beta != 0)
  X <- extract_recipe(fit) |> bake(rows, all_of(beta$term)) |> as.matrix()
  contrib <- sweep(X, 2, beta$beta, `*`)
  intercept <- coefs$beta[coefs$term == "(Intercept)"]
  p <- stats::plogis(intercept + rowSums(contrib))
  gap <- max(abs(p - predict(fit, rows, type = "prob")$.pred_churn))
  if (gap > tol) cli::cli_abort("Rebuilt churn scores differ from predict() by {signif(gap, 3)}: the explanation is wrong.")
  list(intercept = intercept, contrib = contrib, p = p)
}

#' The features that raise each row's risk most, from the model terms back to feature names
#'
#' A feature can become several terms (tier -> tier_Gold, tier_Silver; a missing value ->
#' na_ind_<feature>); their contributions are summed. Only features that raise the risk count.
#' @param contrib matrix from `scores_explain()`; @param features predictor names; @param n reasons per row
#' @return tibble(reason_1, ..., reason_n), one row per row of contrib (NA when fewer apply)
scores_reasons <- function(contrib, features, n) {
  terms <- tibble(term = colnames(contrib), feature = scores_term_feature(colnames(contrib), features))
  top <- as_tibble(contrib) |>
    mutate(.row = row_number()) |>
    pivot_longer(-.row, names_to = "term", values_to = "c") |>
    inner_join(terms, by = "term") |>
    summarise(c = sum(c), .by = c(.row, feature)) |>
    filter(c > 0) |>
    arrange(.row, desc(c)) |>
    mutate(rank = row_number(), .by = .row) |>
    filter(rank <= n) |>
    mutate(rank = factor(rank, levels = seq_len(n)))    # every reason_i column, even when unused
  wide <- pivot_wider(top, id_cols = .row, names_from = rank, names_prefix = "reason_",
                      values_from = feature, names_expand = TRUE)
  tibble(.row = seq_len(nrow(contrib))) |>
    left_join(wide, by = ".row") |>
    select(-.row)
}

#' The feature a model term comes from (the longest feature name the term starts with)
#' @param terms baked column names; @param features predictor names
#' @return character, same length as terms
scores_term_feature <- function(terms, features) {
  bare <- str_remove(terms, "^na_ind_")
  map_chr(bare, \(t) {
    hits <- features[t == features | str_starts(t, fixed(str_c(features, "_")))]
    if (length(hits) == 0) t else hits[which.max(str_length(hits))]
  })
}

#' Monitoring: per scored snapshot, score drift and the largest feature drift against the training
#' window, and calibration where the label is already observed
#' @param con DBI connection with the views registered; @param cfg config list
#' @param model churn bundle
#' @return tibble(snapshot_date, n, mean_p, rate, auc, score_psi, feature, feature_psi, status)
scores_monitor <- function(con, cfg, model) {
  m <- cfg$models$scores$drift
  observed <- str_replace(model$label, "^churned_(\\d+)d$", "label_\\1d_observed")
  train_days <- lake_dates(cfg, "gold", "features", "snapshot_date") |>
    keep(\(d) between(d, model$windows$start[1], model$windows$end[1]))
  reference <- model_features(con, cfg, train_days, model$predictors)
  ref_p <- filter(model$scored, set == "train")$p
  scored <- tbl(con, "scores") |>
    left_join(select(tbl(con, "labels"), snapshot_date, all_of(cfg$entity), y = all_of(model$label), obs = all_of(observed)),
              by = c("snapshot_date", cfg$entity)) |>
    select(snapshot_date, all_of(cfg$entity), p_churn, y, obs) |>
    collect()
  current <- model_features(con, cfg, unique(scored$snapshot_date), model$predictors)
  calendar <- spec$name[spec$group %in% unlist(m$skip) | spec$name %in% unlist(m$skip)]   # moved by the calendar
  numeric <- keep(setdiff(model$predictors, calendar), \(f) is.numeric(reference[[f]]))
  scored |>
    nest(.by = snapshot_date) |>
    arrange(snapshot_date) |>
    mutate(drift = map2(data, snapshot_date, \(d, s) {
      now <- filter(current, snapshot_date == s)
      psi <- map_dbl(numeric, \(f) psi_value(reference[[f]], now[[f]]))
      seen <- filter(d, obs == 1)
      tibble(n = nrow(d), mean_p = mean(d$p_churn),
             rate = if (nrow(seen)) mean(seen$y) else NA_real_,
             auc = if (n_distinct(seen$y) == 2) yardstick::roc_auc_vec(factor(seen$y, c(1, 0)), seen$p_churn) else NA_real_,
             score_psi = psi_value(ref_p, d$p_churn),
             feature = numeric[which.max(psi)], feature_psi = max(psi))
    })) |>
    select(-data) |>
    unnest(drift) |>
    # the status follows the scores: a feature can drift for good reasons (a closed cohort ages,
    # so tenure_days always does) without moving the risk; the feature column says where to look
    mutate(status = case_when(score_psi > m$act ~ "act", score_psi > m$watch ~ "watch", .default = "stable"))
}
