# =============================================================================
# 10_pipeline.R — the run modes as functions (plan §4.1, §4.2, §4.4, §4.6).
# scripts/run_full_rebuild.R, run_daily.R and run_reconcile.R are thin wrappers around these, so tests
# run exactly the production code on a temporary lake.
#
# Every step runs through pipeline_step(): it is timed, its row count and status are recorded, and a
# failing step stops the run with its original error (plus the step name). The collected rows are
# appended to data/_meta/runs.parquet once at the end of the run — also when the run failed.
# =============================================================================

#' A new, empty run log for one run
#' @param run_id run id
#' @param mode "full", "daily" or "reconcile"
#' @param target_day Date the run is for
#' @return environment collecting log rows
pipeline_log_new <- function(run_id, mode, target_day) {
  log <- new.env()
  log$run_id <- run_id
  log$mode <- mode
  log$target_day <- as.Date(target_day)
  log$rows <- list()
  log
}

#' Number of rows a step produced, read from its return value
#' @param x step result: a manifest / log tibble with `rows`, another data frame, a number, or NULL
#' @return numeric(1) or NA
pipeline_rows <- function(x) {
  if (is.data.frame(x) && "rows" %in% names(x)) return(sum(as.numeric(x$rows), na.rm = TRUE))
  if (is.data.frame(x)) return(as.numeric(nrow(x)))
  if (is.numeric(x) && length(x) == 1) return(as.numeric(x))
  NA_real_
}

#' Record one step in a run log
#' @param log run log from pipeline_log_new()
#' @param step step name
#' @param status "ok", "failed", "skipped" or "DRIFT"
#' @param rows numeric
#' @param started_at POSIXct
#' @param message character or NA
#' @return invisible log
pipeline_log_add <- function(log, step, status, rows = NA_real_, started_at = Sys.time(), message = NA_character_) {
  log$rows[[length(log$rows) + 1]] <- tibble::tibble(
    run_id = log$run_id, mode = log$mode, target_day = log$target_day, step = step, status = status,
    rows = as.numeric(rows), seconds = as.numeric(difftime(Sys.time(), started_at, units = "secs")),
    started_at = started_at, message = as.character(message))
  invisible(log)
}

#' Run one pipeline step: time it, log it, stop the run on error
#'
#' A result whose `status` is "skipped" (e.g. bronze already ingested) is logged as skipped.
#' On error the step is logged as failed and the ORIGINAL condition is re-raised with `$step` set,
#' so callers can still catch its class (rd_pipeline_behind, rd_contract_error, …).
#' @param log run log
#' @param step step name
#' @param fn function without arguments doing the work
#' @return the step's result
pipeline_step <- function(log, step, fn) {
  started_at <- Sys.time()
  result <- tryCatch(fn(), error = function(e) {
    pipeline_log_add(log, step, "failed", NA_real_, started_at, conditionMessage(e))
    e$step <- step
    stop(e)
  })
  skipped <- is.data.frame(result) && "status" %in% names(result) && identical(unique(result$status), "skipped")
  status <- if (skipped) "skipped" else "ok"
  pipeline_log_add(log, step, status, pipeline_rows(result), started_at)
  result
}

#' Append a run log to data/_meta/runs.parquet (never masks the run's own error)
#' @param con DuckDB connection
#' @param cfg config list
#' @param log run log
#' @return invisible NULL
pipeline_log_flush <- function(con, cfg, log) {
  if (!length(log$rows)) return(invisible(NULL))
  tryCatch(meta_log_append(con, cfg, "runs", purrr::list_rbind(log$rows)),
           error = function(e) cli::cli_alert_warning("could not write the run log: {conditionMessage(e)}"))
  invisible(NULL)
}

#' Delete the derived layers (and optionally bronze) of the lake in cfg
#' @param cfg config list
#' @param wipe_bronze TRUE also deletes bronze files and the batch log
#' @return invisible character vector of deleted directories
pipeline_wipe <- function(cfg, wipe_bronze = FALSE) {
  datasets <- c("silver_player_day", "silver_vip_scd2", "gold_backward", "gold_forward", "gold_state", "gold_state_prev",
                if (wipe_bronze) "bronze")
  root <- normalizePath(lake_path(cfg, "lake_root"), winslash = "/", mustWork = FALSE)
  dirs <- purrr::map_chr(datasets, ~ lake_path(cfg, .x))
  if (!all(startsWith(dirs, paste0(root, "/")))) rlang::abort("refusing to wipe paths outside the lake root")
  unlink(dirs, recursive = TRUE)
  if (wipe_bronze) unlink(meta_log_file(cfg, "batches"))
  invisible(dirs)
}

#' Full rebuild from cfg$period$start to end_day (plan §4.1)
#' @param cfg config list
#' @param spec validated spec
#' @param end_day Date, last closed day (default yesterday)
#' @param wipe_bronze TRUE re-ingests bronze from the source
#' @param workers parallel month workers for bronze ingest
#' @return invisible list of step outputs, plus `log` (tibble of the run-log rows)
pipeline_full_rebuild <- function(cfg, spec, end_day = Sys.Date() - 1, wipe_bronze = FALSE,
                                  workers = cfg$parallel$ingest_workers) {
  end_day <- as.Date(end_day)
  run_id <- lake_run_id()
  con <- lake_connect(cfg)
  on.exit(lake_disconnect(con), add = TRUE)
  log <- pipeline_log_new(run_id, "full", end_day)
  on.exit(pipeline_log_flush(con, cfg, log), add = TRUE, after = FALSE)
  step <- function(name, fn) pipeline_step(log, name, fn)

  cli::cli_h1("Full rebuild {cfg$period$start}..{end_day}")
  out <- list()
  step("wipe", function() pipeline_wipe(cfg, wipe_bronze))
  out$bronze <- step("bronze_ingest", function() bronze_ingest_range(con, cfg, cfg$period$start, end_day, workers = workers))
  out$silver <- step("silver_player_day", function() silver_build_range(con, cfg, cfg$period$start, end_day, run_id))
  out$scd2 <- step("silver_vip_scd2", function() silver_build_vip_scd2(con, cfg, "full", end_day, run_id))
  out$gold_backward <- step("gold_backward", function() gold_build_backward_full(con, cfg, spec, end_day, run_id))
  out$gold_state <- step("gold_state", function() gold_build_state(con, cfg, spec, "full", end_day, run_id))
  out$gold_forward <- step("gold_forward", function() gold_build_forward(con, cfg, spec, "full", end_day, run_id))
  out$catalog <- step("feature_catalog", function() feature_catalog_write(spec, cfg, con, run_id))
  out$sanity <- step("sanity_checks", function() run_sanity_checks(con, cfg, spec, "full", end_day))
  out$log <- purrr::list_rbind(log$rows)
  invisible(out)
}

#' Daily incremental run for one or more target days, in date order (plan §4.2)
#' @param cfg config list
#' @param spec validated spec
#' @param target_days Date vector (default yesterday)
#' @return invisible list (one element per day) of step outputs
pipeline_daily <- function(cfg, spec, target_days = Sys.Date() - 1) {
  con <- lake_connect(cfg)
  on.exit(lake_disconnect(con), add = TRUE)
  days <- sort(unique(as.Date(target_days)))
  out <- list()
  # a plain loop, not purrr::map(): map() would wrap a step error and hide its class and $step
  for (i in seq_along(days)) out[[format(days[i])]] <- pipeline_daily_day(con, cfg, spec, days[i])
  invisible(out)
}

#' The daily steps for one target day (plan §4.2 table), each logged
#'
#' The state check runs first, so a run that would skip days is refused before anything is written.
#' @param con DuckDB connection
#' @param cfg config list
#' @param spec validated spec
#' @param target_day Date
#' @return list of step outputs, plus `log` (tibble of the run-log rows)
pipeline_daily_day <- function(con, cfg, spec, target_day) {
  t <- as.Date(target_day)
  run_id <- lake_run_id()
  log <- pipeline_log_new(run_id, "daily", t)
  on.exit(pipeline_log_flush(con, cfg, log), add = TRUE)
  step <- function(name, fn) pipeline_step(log, name, fn)

  cli::cli_h2("Daily run {t}")
  out <- list()
  step("check_state_base", function() gold_state_base(con, cfg, t))                     # 0. refuse to skip days
  out$bronze <- step("bronze_ingest", function() bronze_ingest_day(con, cfg, t))         # 1.
  if (t %in% lake_days_present(cfg, "bronze")) {
    out$silver <- step("silver_player_day", function() silver_build_player_day(con, cfg, t, run_id))   # 2.
    out$scd2 <- step("silver_vip_scd2", function() silver_build_vip_scd2(con, cfg, "daily", t, run_id)) # 4.
  } else {
    pipeline_log_add(log, "silver_player_day", "skipped", 0, message = "no bronze rows for the day")
  }
  out$touched <- step("touched_players", function() nrow(gold_touched_players(con, cfg, t)))           # 3.
  out$gold_backward <- step("gold_backward", function() gold_build_backward_daily(con, cfg, spec, t, run_id))   # 5.
  out$gold_state <- step("gold_state", function() gold_build_state(con, cfg, spec, "daily", t, run_id))         # 6.
  out$gold_forward <- step("gold_forward", function() gold_build_forward(con, cfg, spec, "daily", t, run_id))   # 7.
  out$catalog <- step("feature_catalog", function() feature_catalog_write(spec, cfg, con, run_id))              # 8.
  out$sanity <- step("sanity_checks", function() run_sanity_checks(con, cfg, spec, "daily", t))                 # 9.
  out$log <- purrr::list_rbind(log$rows)
  out
}

#' Monthly sample reconciliation as a logged run (plan §4.4)
#' @param cfg config list
#' @param spec validated spec
#' @param run_number sample rotation number (default: reconciliations already written)
#' @return reconcile_sample() result plus `log`; status "DRIFT" is logged as a DRIFT step, not an error
pipeline_reconcile <- function(cfg, spec, run_number = reconcile_next_run_number(cfg)) {
  con <- lake_connect(cfg)
  on.exit(lake_disconnect(con), add = TRUE)
  log <- pipeline_log_new(lake_run_id(), "reconcile", gold_state_as_of(con, cfg, "gold_state"))
  on.exit(pipeline_log_flush(con, cfg, log), add = TRUE, after = FALSE)
  result <- pipeline_step(log, "reconcile", function() {
    r <- reconcile_sample(con, cfg, spec, run_number)
    r$diff
  })
  log$rows[[length(log$rows)]]$status <- if (nrow(result)) "DRIFT" else "ok"
  if (nrow(result)) log$rows[[length(log$rows)]]$message <- glue::glue("{nrow(result)} differing cell(s); see data/_meta/reconcile_{format(Sys.Date())}.parquet")
  list(status = if (nrow(result)) "DRIFT" else "OK", diff = result, log = purrr::list_rbind(log$rows))
}
