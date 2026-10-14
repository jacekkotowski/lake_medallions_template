# =============================================================================
# 30 · model base — what every data-science step shares: the packages, the modelling frame from
# training_table, the leakage-safe split, and saving / loading trained models.
# Reads:   the lake's training_table / features (through views or lake_tbl)
# Writes:  data/models/<name>.rds (a trained model and what it needs to be applied);
#          data/_meta/models.csv (one row per training: name, when, windows, main metric)
# Checks:  model_write() checks the dataset's contract before every write to the lake
# Config:  models.* in config/domain.yml; paths.models
# Adapt:   another model = a new numbered file using these functions (R/31_segments.R is the
#          smallest example)
# Called by: R/31_segments.R and later 3x steps; tests; docs
# Ported (cleaned) from RD_churn/customer_analytics_template (R/config.R, R/helpers_data.R).
# =============================================================================

#' Attach the modelling packages (kept out of R/setup.R, so the lake loads fast without them)
#' @return invisible NULL
models_attach <- function() {
  # Attached BEHIND the core packages (pos = the end of the search path): recipes::fixed() and
  # scales::discard() would otherwise mask stringr::fixed() and purrr::discard(), which the lake's
  # code uses, in the middle of a run (test-segments.R guards this).
  # One library() per package, spelled out: renv finds dependencies by reading these calls.
  at <- \() length(search())
  suppressPackageStartupMessages({
    library(scales, pos = at()); library(rsample, pos = at()); library(recipes, pos = at())
    library(parsnip, pos = at()); library(workflows, pos = at()); library(tune, pos = at())
    library(dials, pos = at()); library(yardstick, pos = at()); library(tidyclust, pos = at())
    # parsnip attaches an engine when it first predicts; attached here first, behind the core,
    # glmnet's Matrix cannot mask tidyr::expand(), pack() and unpack()
    library(Matrix, pos = at()); library(glmnet, pos = at()); library(ranger, pos = at())
  })
}

#' The modelling windows, counted back from the last snapshot whose label is observed
#'
#' holdout = the last holdout_weeks snapshots; calibration = calibration_weeks snapshots ending one
#' label horizon before the holdout starts; train = everything ending one horizon before the
#' calibration starts. A training row's label (S, S + h] can therefore never reach calibration or
#' holdout days. (RD_churn's make_split(), counted backwards so it fits any period.)
#' @param snapshots Date vector of snapshot dates whose label is observed
#' @param horizon label horizon in days
#' @param cfg config list (models.split)
#' @return tibble(set, start, end), sets "train", "calibration", "holdout"
model_split <- function(snapshots, horizon, cfg) {
  s <- cfg$models$split
  snapshots <- sort(unique(as.Date(snapshots)))
  holdout <- tail(snapshots, s$holdout_weeks)
  calibration <- snapshots[snapshots <= min(holdout) - horizon] |> tail(s$calibration_weeks)
  train <- if (length(calibration)) snapshots[snapshots <= min(calibration) - horizon] else as.Date(character())
  if (length(train) == 0) {
    cli::cli_abort(c("Too few observed snapshots for train + calibration + holdout with {horizon}-day gaps.",
                     i = "Load a longer period, or shorten models.split in config/domain.yml."))
  }
  tibble(set = c("train", "calibration", "holdout"),
         start = c(min(train), min(calibration), min(holdout)),
         end = c(max(train), max(calibration), max(holdout)))
}

#' Which window a snapshot date belongs to
#' @param dates Date vector; @param windows tibble from `model_split()`
#' @return character: "train", "calibration", "holdout" or "not used" (the gaps)
model_window <- function(dates, windows) {
  w <- \(set) windows[windows$set == set, ]
  case_when(between(dates, w("train")$start, w("train")$end) ~ "train",
            between(dates, w("calibration")$start, w("calibration")$end) ~ "calibration",
            between(dates, w("holdout")$start, w("holdout")$end) ~ "holdout",
            .default = "not used")
}

#' Feature rows for some snapshot dates, collected: the entity, the date and chosen features
#' @param con DBI connection; @param cfg config list
#' @param snapshots Date vector (NULL = all)
#' @param features feature names
#' @return tibble; text features become factors (recipes dummy-encode them)
model_features <- function(con, cfg, snapshots, features) {
  rows <- lake_tbl(con, cfg, "gold", "features", "snapshot_date")
  if (!is.null(snapshots)) rows <- filter(rows, snapshot_date %in% !!as.Date(snapshots))
  rows |>
    select(snapshot_date, all_of(cfg$entity), all_of(features)) |>
    collect() |>
    arrange(snapshot_date, .data[[cfg$entity]]) |>   # DuckDB's row order is not fixed; models need it to be
    mutate(across(where(is.character), as.factor))
}

#' The preprocessing recipe of the supervised models, learned on the training rows and applied
#' unchanged to any new rows
#'
#' The steps keep a reference to this function's environment, which is saved with the model; so
#' only a zero-row template of the data may live here (else the model file carries the data).
#' @param train training rows (only their columns are used)
#' @param predictors feature names; @param outcome outcome column; @param log columns to log(1 + x)
#' @return unprepared recipe
model_recipe <- function(train, predictors, outcome, log) {
  template <- train[0, ]
  rm(train)
  recipe(template) |>
    update_role(all_of(predictors), new_role = "predictor") |>
    update_role(all_of(outcome), new_role = "outcome") |>
    update_role_requirements("NA", bake = FALSE) |>     # new rows to score carry only the features
    step_indicate_na(all_numeric_predictors()) |>      # "never happened" (NA) gets its own 0/1 column
    step_impute_median(all_numeric_predictors()) |>    # ... and the value itself a neutral filler
    # long tails: log(1 + x). The names go in as symbols: tune re-reads step arguments outside a
    # selection context, where all_of() is deprecated. Before step_zv: in a small CV fold a named
    # column can be constant, and step_zv would have dropped it
    step_log(!!!rlang::syms(log), offset = 1) |>
    step_zv(all_predictors()) |>                       # drop columns without variation (most NA flags)
    step_normalize(all_numeric_predictors()) |>        # coefficients per standard deviation
    step_dummy(all_nominal_predictors())               # categories vs their first level
}

#' The predictors of a supervised model: every gold feature except its `exclude` list
#' @param settings the model's config (e.g. cfg$models$churn)
#' @return character vector
model_predictors <- function(settings) setdiff(spec$name, unlist(settings$exclude))

#' Grouped CV folds, a penalty x mixture grid, and the one-standard-error choice for glmnet
#' @param wf workflow with tune() placeholders; @param train training rows; @param cfg config list
#' @param tuning settings (folds, penalty_log10, n_penalty, mixture)
#' @param metrics yardstick metric set; @param metric the metric to choose by
#' @return list(best = chosen parameters, tuning = CV metrics)
model_tune_glmnet <- function(wf, train, cfg, tuning, metrics, metric) {
  # grouped folds: all snapshots of an entity in the same fold, or CV would test on a customer's
  # Tuesday after training on their Monday and look better than it is
  folds <- group_vfold_cv(train, group = !!rlang::sym(cfg$entity), v = tuning$folds)
  grid <- tidyr::crossing(penalty = 10^seq(tuning$penalty_log10[[1]], tuning$penalty_log10[[2]], length.out = tuning$n_penalty),
                          mixture = unlist(tuning$mixture))
  tuned <- tune_grid(wf, folds, grid = grid, metrics = metrics)
  # the one-standard-error rule: the sparsest model (largest penalty) within one standard error
  # of the best; usually far fewer features at no real cost
  list(best = select_by_one_std_err(tuned, metric = metric, desc(penalty), desc(mixture)),
       tuning = collect_metrics(tuned))
}

#' Drop the training data a fitted workflow carries along (prediction does not need it)
#'
#' A workflow keeps its baked training rows (the "mold"), the recipe's template data, and the case
#' weights formula `~case_wt` with the whole environment it was written in (every data frame of
#' the training function): 16-40 MB for the churn model, against 0.2 MB that prediction uses (the
#' prepped recipe and the engine fit). The tests check that predictions are identical after.
#' @param fit fitted workflow
#' @return the same workflow, without the data copies
model_trim <- function(fit) {
  zero <- \(x) if (is.data.frame(x)) x[0, , drop = FALSE] else x
  fit$pre$mold$predictors <- zero(fit$pre$mold$predictors)
  fit$pre$mold$outcomes <- zero(fit$pre$mold$outcomes)
  fit$pre$mold$extras$roles <- map(fit$pre$mold$extras$roles, zero)
  fit$pre$case_weights <- NULL
  if (!is.null(fit$pre$actions$case_weights)) {   # prediction needs no weights: drop the environment
    attr(fit$pre$actions$case_weights$col, ".Environment") <- globalenv()
  }
  if (!is.null(fit$pre$actions$recipe$recipe)) {
    fit$pre$actions$recipe$recipe$template <- zero(fit$pre$actions$recipe$recipe$template)
  }
  fit
}

#' Save a trained model and register it in data/_meta/models.csv
#' @param cfg config list; @param name model name, e.g. "segments"
#' @param model list holding everything needed to apply it
#' @param summary one-row tibble of facts to register (windows, main metric, ...)
#' @return invisible path
model_save <- function(cfg, name, model, summary = tibble()) {
  dir.create(cfg$paths$models, recursive = TRUE, showWarnings = FALSE)
  path <- file.path(cfg$paths$models, str_c(name, ".rds"))
  model$name <- name
  model$trained_at <- format(Sys.time(), "%Y-%m-%d %H:%M:%S")
  if (inherits(model$fit, "workflow")) model$fit <- model_trim(model$fit)
  saveRDS(model, path)
  registry <- file.path(cfg$paths$meta, "models.csv")
  dir.create(cfg$paths$meta, recursive = TRUE, showWarnings = FALSE)
  tibble(name = name, trained_at = model$trained_at) |>
    bind_cols(mutate(summary, across(everything(), as.character))) |>
    write_csv(registry, append = file.exists(registry), na = "")
  invisible(path)
}

#' A trained model, or NULL when it has not been trained yet
#' @param cfg config list; @param name model name
#' @return list, or NULL
model_load <- function(cfg, name) {
  path <- file.path(cfg$paths$models, str_c(name, ".rds"))
  if (file.exists(path)) readRDS(path) else NULL
}

#' Write per-snapshot model output (segments, scores) to the lake, checked by its contract
#' @param con DBI connection; @param cfg config list
#' @param rows tibble with a snapshot_date column; @param dataset gold dataset name
#' @return tibble(date, rows) of the partitions written
model_write <- function(con, cfg, rows, dataset) {
  DBI::dbWriteTable(con, "model_rows", rows, temporary = TRUE, overwrite = TRUE)
  # R has no BIGINT: cast every column back to the type its contract declares
  cols <- contract_columns(contract_load(dataset))
  casts <- glue_sql("CAST({`cols$column`} AS {DBI::SQL(cols$type)}) AS {`cols$column`}", .con = con)
  staged <- glue_sql("SELECT {casts*} FROM model_rows", .con = con)
  contract_check(con, staged, contract_load(dataset))
  lake_write(con, cfg, staged, "gold", dataset, "snapshot_date", mode = "replace")
}
