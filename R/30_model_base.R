# =============================================================================
# 30 · model base — what every data-science step shares: the packages, the modelling frame from
# training_table, the leakage-safe split, and saving / loading trained models.
# Reads:   the lake's training_table / features (through views or lake_tbl)
# Writes:  data/models/<name>.rds (a trained model and what it needs to be applied);
#          data/_meta/models.csv (one row per training: name, when, windows, main metric)
# Config:  models.* in config/domain.yml; paths.models
# Adapt:   another model = a new numbered file using these functions (R/31_segments.R is the
#          smallest example)
# Called by: R/31_segments.R and later 3x steps; tests; docs
# Ported (cleaned) from RD_churn/customer_analytics_template (R/config.R, R/helpers_data.R).
# =============================================================================

#' Attach the modelling packages (kept out of R/setup.R, so the lake loads fast without them)
#' @return invisible NULL
models_attach <- function() {
  # one library() per package, spelled out: renv finds dependencies by reading these calls
  suppressPackageStartupMessages({
    library(rsample); library(recipes); library(parsnip); library(workflows)
    library(tune); library(dials); library(yardstick); library(tidyclust)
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
    mutate(across(where(is.character), as.factor))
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
