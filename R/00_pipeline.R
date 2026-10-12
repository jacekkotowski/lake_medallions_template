# =============================================================================
# 00 · pipeline — infrastructure: the steps, and the ways to run them.
#
# A step is a function step_<name>(ctx, date_from, date_to) in its numbered R/ file. It does one
# job for a date range and returns tibble(date, rows) of what it wrote (or NULL: nothing to do).
# config pipeline.steps lists the steps in the order they run. To add a step: write the function,
# add its name to the list. To run without one: take it out of the list.
#
#   run_rebuild()  wipe the lake, then every step over the whole period
#   run_daily()    every step, one day at a time, for the days not loaded yet (or the given ones)
#   run_steps()    some steps over a range, without wiping: scripts/NN_<step>.R
# Every step is timed and logged (R/00_run_log.R), also when it fails.
# Reads:   cfg, the compiled spec
# Writes:  the lake (through the steps); data/_meta/runs.csv
# Called by: scripts/run_rebuild.R, scripts/run_daily.R, scripts/NN_<step>.R; tests; docs
# =============================================================================

#' What every step receives: the connection, the config and the compiled feature spec
#' @param con DBI connection; @param cfg config list; @param spec compiled spec from `spec_load()`
#' @return list(con, cfg, spec)
pipeline_context <- function(con, cfg, spec) list(con = con, cfg = cfg, spec = spec)

#' The steps of config pipeline.steps, as functions, in order
#' @param cfg config list
#' @param steps step names (default: all of config pipeline.steps)
#' @return named list of step functions
pipeline_steps <- function(cfg, steps = unlist(cfg$pipeline$steps)) {
  steps |>
    set_names() |>
    map(\(name) get0(str_c("step_", name), mode = "function") %||%
          cli::cli_abort("Step {.val {name}} in config pipeline.steps has no step_{name}() in R/."))
}

#' Run steps over a date range, each one logged
#' @param ctx pipeline context; @param log run log; @param steps named list from `pipeline_steps()`
#' @param date_from,date_to Date range, inclusive
#' @return invisible NULL
pipeline_run <- function(ctx, log, steps, date_from, date_to) {
  # a for loop, not purrr::iwalk(): purrr would wrap a step's error in its own "In index: i" error
  for (name in names(steps)) {
    run_step(log, name, \() steps[[name]](ctx, date_from, date_to), date_from, date_to)
  }
}

#' Rebuild the whole lake for a period: wipe, then every step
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
  pipeline_run(pipeline_context(con, cfg, spec), log, pipeline_steps(cfg), date_from, date_to)
  invisible(run_log_rows(log))
}

#' Run every step one day at a time, in order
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

  ctx <- pipeline_context(con, cfg, spec)
  steps <- pipeline_steps(cfg)
  for (day in as.list(sort(as.Date(days)))) pipeline_run(ctx, log, steps, day, day)
  invisible(run_log_rows(log))
}

#' Run some steps over a range, without wiping anything (one step at a time, for learning or repair)
#' @param cfg config list
#' @param spec compiled spec from `spec_load()`
#' @param steps step names from config pipeline.steps
#' @param date_from,date_to Date range (defaults: cfg$period)
#' @return invisible run log tibble
run_steps <- function(cfg, spec, steps, date_from = cfg$period$start, date_to = cfg$period$end) {
  con <- db_connect(cfg)
  on.exit(DBI::dbDisconnect(con), add = TRUE)
  log <- run_log_new("step", date_from, date_to)
  on.exit(run_log_save(log, cfg), add = TRUE, after = FALSE)

  pipeline_run(pipeline_context(con, cfg, spec), log, pipeline_steps(cfg, steps), date_from, date_to)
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

#' Command-line dates for the runner scripts: none, one day, or a from-to range
#' @param args `commandArgs(trailingOnly = TRUE)`
#' @return Date vector of length 0, 1 or 2; quits with status 2 on anything else
script_dates <- function(args) {
  dates <- as.Date(args, optional = TRUE)   # NA for anything that is not a date
  if (length(dates) > 2 || anyNA(dates)) {
    cli::cli_alert_danger("usage: [from [to]]   (dates as YYYY-MM-DD)")
    quit(status = 2)
  }
  dates
}

#' Body of scripts/NN_<step>.R: run one step over the given dates (default: the config period),
#' print what it wrote, exit non-zero on failure
#' @param step step name from config pipeline.steps
#' @return invisible run log tibble (only when it succeeds; failures quit with status 1)
script_step <- function(step) {
  dates <- script_dates(commandArgs(trailingOnly = TRUE))
  from <- if (length(dates) >= 1) dates[[1]] else cfg$period$start
  to <- if (length(dates) == 2) dates[[2]] else if (length(dates) == 1) from else cfg$period$end
  tryCatch({
    rows <- run_steps(cfg, spec, step, from, to)
    cli::cli_alert_success("{step}: {from} .. {to}, {rows$status}, {coalesce(rows$rows, 0L)} rows in {rows$seconds} s.")
    invisible(rows)
  }, error = \(e) {
    message(rlang::cnd_message(e))   # the message and its causes, without a backtrace
    quit(status = 1)
  })
}
