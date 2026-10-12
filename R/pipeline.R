# =============================================================================
# pipeline.R — the run modes as functions. scripts/run_*.R are thin wrappers, so tests run exactly
# the production code on a temporary lake.
#   run_rebuild()  everything from cfg$period$start: wipe the lake, then bronze -> silver -> gold
#   run_daily()    the next missing days (or the given ones), one day at a time, in order
# Every step is timed and logged; the log is appended to data/_meta/runs.csv even when a step fails.
# Inputs:    cfg, the compiled spec
# Outputs:   the lake; data/_meta/runs.csv
# Called by: scripts/run_rebuild.R, scripts/run_daily.R; tests
# =============================================================================

#' Rebuild the whole lake for a period
#' @param cfg config list
#' @param spec compiled spec from `spec_load()`
#' @param date_from,date_to period to build (defaults: cfg$period)
#' @return invisible run log tibble
run_rebuild <- function(cfg, spec, date_from = cfg$period$start, date_to = cfg$period$end) {
  con <- db_connect(cfg)
  on.exit(DBI::dbDisconnect(con), add = TRUE)
  log <- run_log_new("rebuild", date_from, date_to)
  on.exit(run_log_save(log, cfg), add = TRUE, after = FALSE)

  run_step(log, "wipe", \() lake_wipe(cfg), date_from, date_to)
  run_step(log, "bronze", \() bronze_ingest(con, cfg, date_from, date_to), date_from, date_to)
  run_step(log, "silver", \() silver_build(con, cfg, date_from, date_to), date_from, date_to)
  run_step(log, "gold", \() gold_build(con, cfg, spec, snapshot_dates(cfg, date_from, date_to)), date_from, date_to)
  invisible(run_log_rows(log))
}

#' Load days one at a time: bronze, silver, and gold when the day is a snapshot date
#'
#' Without `days`, it continues from the day after `run_loaded_through()` up to cfg$period$end, so
#' a missed morning is caught up automatically. Re-running a day is harmless: bronze skips it,
#' silver and gold rewrite exactly that day.
#' @param cfg config list
#' @param spec compiled spec from `spec_load()`
#' @param days Date vector, or NULL for "everything not loaded yet"
#' @return invisible run log tibble
run_daily <- function(cfg, spec, days = NULL) {
  if (is.null(days)) {
    first <- coalesce(run_loaded_through(cfg) + 1, cfg$period$start)
    days <- if (first <= cfg$period$end) seq(first, cfg$period$end, by = "day") else as.Date(character())
  }
  if (length(days) == 0) {
    cli::cli_alert_info("Nothing to load: silver is complete up to {cfg$period$end}.")
    return(invisible(tibble()))
  }
  con <- db_connect(cfg)
  on.exit(DBI::dbDisconnect(con), add = TRUE)
  log <- run_log_new("daily", min(days), max(days))
  on.exit(run_log_save(log, cfg), add = TRUE, after = FALSE)

  for (day in as.list(sort(as.Date(days)))) {
    run_step(log, "bronze", \() bronze_ingest(con, cfg, day, day), day, day)
    run_step(log, "silver", \() silver_build(con, cfg, day, day), day, day)
    if (length(snapshot_dates(cfg, day, day)) == 1) run_step(log, "gold", \() gold_build(con, cfg, spec, day), day, day)
  }
  invisible(run_log_rows(log))
}

#' The last day loaded into silver, according to the run log
#'
#' Progress comes from the log, not from the data: a day without any events leaves no folder but
#' has still been processed. Only runs since the latest rebuild count (a rebuild wipes the lake).
#' @param cfg config list
#' @return Date, or NA when nothing has been loaded
run_loaded_through <- function(cfg) {
  path <- file.path(cfg$paths$meta, "runs.csv")
  if (!file.exists(path)) return(as.Date(NA))
  runs <- read_csv(path, col_types = cols(.default = col_character()))
  last_rebuild <- runs |> filter(step == "wipe", status == "ok") |> pull(run_id)
  loaded <- runs |>
    filter(run_id >= max(c(last_rebuild, "")), step == "silver", status == "ok") |>
    pull(date_to)
  if (length(loaded) == 0) as.Date(NA) else max(as.Date(loaded))
}

#' Delete the lake folder (only if it lies inside the project or the temp directory)
#' @param cfg config list
#' @return invisible path
lake_wipe <- function(cfg) {
  lake <- normalizePath(cfg$paths$lake, winslash = "/", mustWork = FALSE)
  allowed <- normalizePath(c(here::here(), tempdir()), winslash = "/")
  if (!any(str_starts(lake, str_c(allowed, "/")))) {
    cli::cli_abort("Refusing to delete {.path {lake}}: paths.lake must be inside the project or the temp directory.")
  }
  unlink(lake, recursive = TRUE)
  invisible(lake)
}

# ---- run log ---------------------------------------------------------------------------------

#' Start a run log
#' @param mode "rebuild" or "daily"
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
  add("ok", if (is.data.frame(result) && "rows" %in% names(result)) sum(result$rows) else NA, NA_character_)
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
