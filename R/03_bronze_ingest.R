# =============================================================================
# 03_bronze_ingest.R — append-only bronze (plan §3.2).
#
#   source_fetch_hourly()  ->  bronze_write_batch()  ->  one new file per day  +  batch-log rows
#
# A batch is one hazard day from one run: batch_id = bronze_<date>_<runid>. A full rebuild
# fetches a month at a time but still writes and logs one batch per day, so the daily and the
# full path leave bronze in the same shape.
# =============================================================================

BRONZE_TECH_COLUMNS <- c("_ingest_ts", "_batch_id", "_source", "year", "month")

#' Days that already have a successful batch in the batch log
#' @param con DuckDB connection
#' @param cfg config list
#' @return Date vector
bronze_days_done <- function(con, cfg) {
  log <- meta_log_read(con, cfg, "batches")
  sort(unique(as.Date(log$hazard_date[log$status == "ok"])))
}

#' Write fetched source rows to bronze as one appended file per day (no log append)
#'
#' The fetch is registered on `con`, cast to the bronze contract types, given the technical
#' columns (`sql/bronze_batch.sql`) and written with `lake_write_days(replace = FALSE)`.
#' Days without any source rows are logged with `rows = 0` and get no file.
#' @param con DuckDB connection
#' @param cfg config list
#' @param facts tibble from source_fetch_hourly()
#' @param days Date vector being ingested (rows for other days are ignored)
#' @param run_id run id shared by all files of this call
#' @param ingest_ts POSIXct stored as `_ingest_ts` (silver keeps the latest per player-hour)
#' @param forced logical recorded in the batch log
#' @return tibble of batch-log rows (contract meta_batches), one per day
bronze_write_batch <- function(con, cfg, facts, days, run_id = lake_run_id(), ingest_ts = Sys.time(),
                               forced = FALSE) {
  days <- sort(unique(as.Date(days)))
  contract <- contract_load("bronze_fact_hourly")
  view <- "_bronze_fetch"
  duckdb::duckdb_register(con, view, as.data.frame(facts), overwrite = TRUE)
  on.exit(duckdb::duckdb_unregister(con, view), add = TRUE)

  relation <- sql_template(
    "bronze_batch.sql", con,
    source_select = contract_select(con, contract, from = view,
                                    columns = setdiff(names(contract$columns), BRONZE_TECH_COLUMNS)),
    days = days, run_id = run_id, source_kind = cfg$source$kind,
    ingest_ts = format(ingest_ts, "%Y-%m-%d %H:%M:%OS6", tz = "UTC"))

  fetched_days <- as.Date(facts$doba_hazardowa)
  with_rows <- days[days %in% fetched_days]
  if (length(with_rows)) {
    lake_write_days(con, cfg, relation, with_rows, "bronze", run_id = run_id,
                    sort_by = c("int_global_id_gosc", "hazard_ts"),
                    date_col = "doba_hazardowa", replace = FALSE)
  }
  tibble::tibble(
    batch_id    = paste0("bronze_", format(days), "_", run_id),
    hazard_date = days,
    source      = cfg$source$kind,
    rows        = as.numeric(purrr::map_int(days, ~ sum(fetched_days == .x))),
    status      = "ok",
    forced      = forced,
    ingest_ts   = ingest_ts,
    message     = NA_character_
  )
}

#' Batch-log rows marking days as failed
#' @param cfg config list
#' @param days Date vector
#' @param run_id run id
#' @param forced logical
#' @param message error message
#' @return tibble (contract meta_batches)
bronze_failed_rows <- function(cfg, days, run_id, forced, message) {
  tibble::tibble(batch_id = paste0("bronze_", format(days), "_", run_id), hazard_date = days,
                 source = cfg$source$kind, rows = NA_real_, status = "failed", forced = forced,
                 ingest_ts = Sys.time(), message = message)
}

#' Ingest one closed hazard day into bronze. Idempotent unless force = TRUE.
#'
#' Skips the source entirely if the batch log already has an `ok` batch for the day.
#' On failure the day is logged as `failed` and the error is re-raised.
#' @param con DuckDB connection
#' @param cfg config list
#' @param day Date
#' @param force TRUE = fetch and append a new batch even if the day is done
#' @return tibble(batch_id, hazard_date, source, rows, status, forced, ingest_ts, message);
#'   status "skipped" when nothing was done
bronze_ingest_day <- function(con, cfg, day, force = FALSE) {
  day <- as.Date(day)
  if (!force && day %in% bronze_days_done(con, cfg)) {
    cli::cli_alert_info("bronze {day}: already ingested, skipped")
    return(tibble::tibble(batch_id = NA_character_, hazard_date = day, source = cfg$source$kind,
                          rows = NA_real_, status = "skipped", forced = FALSE,
                          ingest_ts = as.POSIXct(NA), message = NA_character_))
  }
  run_id <- lake_run_id()
  row <- tryCatch({
    facts <- source_fetch_hourly(day, day, cfg)
    bronze_write_batch(con, cfg, facts, day, run_id = run_id, forced = force)
  }, error = function(e) {
    meta_log_append(con, cfg, "batches", bronze_failed_rows(cfg, day, run_id, force, conditionMessage(e)))
    rlang::abort(glue::glue("bronze ingest failed for {day}"), parent = e, class = "rd_bronze_error")
  })
  meta_log_append(con, cfg, "batches", row)
  cli::cli_alert_success("bronze {day}: {row$rows} rows")
  row
}

#' Ingest the given days of one month with one source fetch; for furrr workers (own connection)
#'
#' Does NOT append to the batch log (workers must not write it): returns the rows for the caller.
#' Errors are caught and returned as `failed` rows.
#' @param cfg config list
#' @param days Date vector, all in one month
#' @param force logical recorded in the log
#' @param run_id run id
#' @return tibble of batch-log rows
bronze_ingest_month <- function(cfg, days, force = FALSE, run_id = lake_run_id()) {
  con <- lake_connect(cfg)
  on.exit(lake_disconnect(con), add = TRUE)
  tryCatch({
    facts <- source_fetch_hourly(min(days), max(days), cfg)
    bronze_write_batch(con, cfg, facts, days, run_id = run_id, forced = force)
  }, error = function(e) bronze_failed_rows(cfg, days, run_id, force, conditionMessage(e)))
}

#' Ingest a date range month by month (full rebuild), optionally in parallel
#'
#' Days with an `ok` batch are skipped unless `force`. With `workers > 1` each month runs in a
#' `future` multisession worker that sources `R/00_setup.R` and opens its own DuckDB connection
#' (plan §6); the main process appends all returned log rows once.
#' @param con DuckDB connection (main process; used for the batch log)
#' @param cfg config list
#' @param date_from,date_to Date
#' @param force logical
#' @param workers number of parallel workers (default cfg$parallel$ingest_workers)
#' @return tibble of batch-log rows written; aborts with class "rd_bronze_error" if any day failed
bronze_ingest_range <- function(con, cfg, date_from, date_to, force = FALSE,
                                workers = cfg$parallel$ingest_workers) {
  days <- seq(as.Date(date_from), as.Date(date_to), by = "day")
  if (!force) days <- days[!days %in% bronze_days_done(con, cfg)]
  if (!length(days)) {
    cli::cli_alert_info("bronze {date_from}..{date_to}: nothing to ingest")
    return(meta_log_read(con, cfg, "batches")[0, ])
  }
  months <- split(days, format(days, "%Y-%m"))
  run_id <- lake_run_id()

  rows <- if (workers <= 1) {
    purrr::map(months, ~ bronze_ingest_month(cfg, .x, force, run_id))
  } else {
    root <- here::here()
    old_plan <- future::plan(future::multisession, workers = min(workers, length(months)))
    on.exit(future::plan(old_plan), add = TRUE)
    furrr::future_map(months, function(month_days, cfg, force, run_id, root) {
      # 00_setup.R defines the pipeline functions in the worker's global env; its own `cfg`
      # lands in a throw-away env so it cannot shadow the cfg passed in (e.g. a test lake).
      source(file.path(root, "R", "00_setup.R"), local = new.env())
      get("bronze_ingest_month", envir = globalenv())(cfg, month_days, force, run_id)
    }, cfg = cfg, force = force, run_id = run_id, root = root,
    .options = furrr::furrr_options(seed = NULL, globals = FALSE))
  }
  log_rows <- purrr::list_rbind(unname(rows))
  meta_log_append(con, cfg, "batches", log_rows)

  failed <- log_rows[log_rows$status == "failed", ]
  if (nrow(failed)) {
    rlang::abort(c(glue::glue("bronze ingest failed for {nrow(failed)} day(s)"),
                   x = unique(failed$message)), class = "rd_bronze_error")
  }
  cli::cli_alert_success("bronze {date_from}..{date_to}: {sum(log_rows$rows)} rows in {nrow(log_rows)} day batch(es)")
  log_rows
}
