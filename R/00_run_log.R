# =============================================================================
# 00 · run log — infrastructure: every step of every run is timed and appended to
# data/_meta/runs.csv, also when it fails, so "what ran, when, how many rows, why it broke" is one
# file (and the `runs` view).
# Reads:   nothing
# Writes:  data/_meta/runs.csv
# Called by: R/00_pipeline.R; R/22_views.R (run_log_source for the `runs` view); tests
# =============================================================================

#' Start a run log
#' @param mode "rebuild", "daily" or "step"
#' @param date_from,date_to the run's period
#' @return environment collecting one row per step
run_log_new <- function(mode, date_from, date_to) {
  log <- new.env()
  log$run_id <- format(Sys.time(), "%Y%m%dT%H%M%OS3") |> str_remove_all("[^0-9T]")
  log$mode <- mode
  log$period <- c(as.Date(date_from), as.Date(date_to))
  log$rows <- list()
  log
}

#' Run one step: time it, log it, and on error log "failed" and re-raise with the step name
#'
#' A step that returns NULL had nothing to do (e.g. gold on a day that is not a snapshot date) and
#' is logged as "skipped".
#' @param log run log from `run_log_new()`
#' @param step step name
#' @param fn function without arguments doing the work
#' @param date_from,date_to the days this step covers
#' @return the step's result
run_step <- function(log, step, fn, date_from, date_to) {
  started <- Sys.time()
  add <- \(status, rows, message) {
    log$rows[[length(log$rows) + 1]] <- tibble(
      run_id = log$run_id, mode = log$mode, step = step,
      date_from = as.Date(date_from), date_to = as.Date(date_to), status = status,
      rows = as.integer(rows), seconds = round(as.numeric(difftime(Sys.time(), started, units = "secs")), 2),
      started_at = format(started, "%Y-%m-%d %H:%M:%S"), message = message)
  }
  result <- tryCatch(fn(), error = \(e) {
    add("failed", NA, conditionMessage(e) |> str_squish() |> str_trunc(300))
    cli::cli_abort("Step {.val {step}} failed for {date_from} .. {date_to}.",
                   parent = e, class = "pipeline_error", step = step)
  })
  if (is.null(result)) {
    add("skipped", NA, NA_character_)
  } else {
    add("ok", if (is.data.frame(result) && "rows" %in% names(result)) sum(result$rows) else NA, NA_character_)
  }
  result
}

#' The steps logged so far
#' @param log run log
#' @return tibble
run_log_rows <- function(log) list_rbind(log$rows)

#' Append a run's steps to data/_meta/runs.csv
#' @param log run log; @param cfg config list
#' @return invisible path
run_log_save <- function(log, cfg) {
  path <- file.path(cfg$paths$meta, "runs.csv")
  rows <- run_log_rows(log)
  if (is.null(rows) || nrow(rows) == 0) return(invisible(path))
  dir.create(cfg$paths$meta, recursive = TRUE, showWarnings = FALSE)
  write_csv(rows, path, append = file.exists(path), na = "")
  invisible(path)
}

#' SQL source for the `runs` view: the log file, or an empty table with the same columns
#' @param con DBI connection; @param cfg config list
#' @param path function applied to the file path before it is quoted (see `lake_scan()`); the
#'   file's existence is always checked on this machine
#' @return `DBI::SQL`
run_log_source <- function(con, cfg, path = identity) {
  file <- file.path(cfg$paths$meta, "runs.csv")
  if (file.exists(file)) {
    return(glue_sql("read_csv({path(file)}, header = true, types = {{'run_id': 'VARCHAR', 'date_from': 'DATE',
                     'date_to': 'DATE', 'rows': 'INTEGER', 'seconds': 'DOUBLE', 'message': 'VARCHAR'}})", .con = con))
  }
  DBI::SQL("(SELECT NULL::VARCHAR AS run_id, NULL::VARCHAR AS mode, NULL::VARCHAR AS step,
             NULL::DATE AS date_from, NULL::DATE AS date_to, NULL::VARCHAR AS status, NULL::INTEGER AS rows,
             NULL::DOUBLE AS seconds, NULL::VARCHAR AS started_at, NULL::VARCHAR AS message WHERE false)")
}
