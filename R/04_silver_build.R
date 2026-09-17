# =============================================================================
# 04_silver_build.R — silver player_day (six responsibilities, plan §3.3) + SCD2.
#
#   bronze day files ──sql/silver_player_day.sql──▶ one silver file per day ──▶ contract_check
#
# Responsibilities 1–4 are CTEs of the SQL file; 6 (incremental refresh) is lake_write_days():
# rebuilding a day replaces exactly that day's file. 5 (SCD2) is step 4.
# =============================================================================

#' Fill sql/silver_player_day.sql for a set of days (no execution)
#'
#' Separate from the build so docs and debugging can inspect any CTE with `sql_preview_cte()`.
#' @param con DuckDB connection
#' @param cfg config list; uses cfg$thresholds and cfg$vip_sort_order
#' @param days Date vector
#' @param run_id silver run id stored in `_silver_run_id`
#' @param silver_ts POSIXct stored in `_silver_ts`
#' @return DBI::SQL SELECT producing silver player_day rows for `days`
silver_player_day_sql <- function(con, cfg, days, run_id = lake_run_id(), silver_ts = Sys.time()) {
  days <- sort(unique(as.Date(days)))
  vip <- cfg$vip_sort_order
  th <- cfg$thresholds
  ym <- function(d) as.integer(format(d, "%Y")) * 100L + as.integer(format(d, "%m"))
  sql_template(
    "silver_player_day.sql", con,
    bronze_scan = lake_scan(con, cfg, "bronze"),
    days = days, date_from = min(days), date_to = max(days),
    ym_from = ym(min(days)), ym_to = ym(max(days)),
    vip_to_sorter = sql_case_map(con, "status_vip", from = as.integer(names(vip)), to = unlist(vip)),
    sorter_to_vip = sql_case_map(con, "status_vip_sorter_eod", from = unlist(vip), to = as.integer(names(vip))),
    high_intensity_bet_cnt = th$high_intensity_bet_cnt, high_intensity_bet_amt = th$high_intensity_bet_amt,
    big_loss_threshold = th$big_loss_threshold,
    night_hour_start = th$night_hour_start, night_hour_end = th$night_hour_end,
    long_session_min_hours = th$long_session_min_hours,
    run_id = run_id, silver_ts = format(silver_ts, "%Y-%m-%d %H:%M:%OS6", tz = "UTC"))
}

#' Build silver player_day for a set of days (cleaning → conformance → dedup → aggregation)
#'
#' Every requested day must have bronze files; the day files are replaced (idempotent) and the
#' written days are checked against `config/contracts/silver_player_day.yml`.
#' @param con DuckDB connection
#' @param cfg config list
#' @param days Date vector; full rebuild passes a whole month, daily passes one day
#' @param run_id run id for file names and `_silver_run_id`
#' @return tibble(day, file, rows) from lake_write_days()
silver_build_player_day <- function(con, cfg, days, run_id = lake_run_id()) {
  days <- sort(unique(as.Date(days)))
  missing <- days[!days %in% lake_days_present(cfg, "bronze")]
  if (length(missing)) {
    rlang::abort(glue::glue("no bronze files for {toString(format(missing))}"), class = "rd_silver_missing_bronze")
  }
  manifest <- lake_write_days(con, cfg, silver_player_day_sql(con, cfg, days, run_id), days,
                              "silver_player_day", run_id = run_id)
  contract_check(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'silver_player_day')}
                                      WHERE hazard_date IN ({days*})", .con = con),
                 "silver_player_day")
  cli::cli_alert_success("silver player_day {min(days)}..{max(days)}: {sum(manifest$rows)} rows in {nrow(manifest)} day file(s)")
  manifest
}

#' Build silver for every bronze day in a range, one month per call (full rebuild)
#'
#' Months run sequentially: DuckDB already uses all cores inside each call (plan §6).
#' Days without bronze files (no activity) are skipped.
#' @param con DuckDB connection
#' @param cfg config list
#' @param date_from,date_to Date
#' @param run_id run id shared by all files
#' @return tibble(day, file, rows)
silver_build_range <- function(con, cfg, date_from, date_to, run_id = lake_run_id()) {
  days <- lake_days_present(cfg, "bronze")
  days <- days[days >= as.Date(date_from) & days <= as.Date(date_to)]
  if (!length(days)) rlang::abort("no bronze days in range", class = "rd_silver_missing_bronze")
  split(days, format(days, "%Y-%m")) |>
    purrr::map(~ silver_build_player_day(con, cfg, .x, run_id)) |>
    purrr::list_rbind()
}

#' Fill the SCD2 template for a mode (no execution)
#' @param con DuckDB connection
#' @param cfg config list
#' @param mode "full" (intervals from all silver days up to `day`) or "daily" (stored intervals + `day`)
#' @param day Date: as-of day (full) or target day (daily)
#' @param run_id run id stored in `_scd2_run_id`
#' @return DBI::SQL SELECT producing the complete interval table
silver_vip_scd2_sql <- function(con, cfg, mode = c("full", "daily"), day, run_id = lake_run_id()) {
  mode <- rlang::arg_match(mode)
  silver_scan <- lake_scan(con, cfg, "silver_player_day")
  if (mode == "full") {
    return(sql_template("silver_vip_scd2.sql", con, silver_scan = silver_scan,
                        as_of_date = as.Date(day), run_id = run_id))
  }
  contract <- contract_load("silver_vip_scd2")
  cols <- setdiff(names(contract$columns), "_scd2_run_id")
  file <- lake_whole_file(cfg, "silver_vip_scd2")
  previous_select <- if (file.exists(file)) {
    glue::glue_sql("SELECT {`cols`*} FROM read_parquet({file})", .con = con)
  } else {
    contract_select(con, contract, columns = cols)          # first day of a new lake: no intervals yet
  }
  sql_template("silver_vip_scd2_daily.sql", con, previous_select = previous_select,
               silver_scan = silver_scan, target_day = as.Date(day), run_id = run_id)
}

#' Rebuild VIP status SCD2 intervals (full rewrite of a small table)
#'
#' Full mode derives all intervals from silver days `<= day`. Daily mode extends the stored
#' intervals by one day; it is idempotent (re-running a day first undoes that day) and gives the
#' same table as full mode with the same `day`. Days must be processed in order.
#' @param con DuckDB connection
#' @param cfg config list
#' @param mode "full" or "daily"
#' @param day Date: as-of day (full, default = last silver day) or target day (daily, required)
#' @param run_id run id
#' @return tibble(file, rows)
silver_build_vip_scd2 <- function(con, cfg, mode = c("full", "daily"), day = NULL, run_id = lake_run_id()) {
  mode <- rlang::arg_match(mode)
  if (is.null(day)) {
    if (mode == "daily") rlang::abort("daily SCD2 needs the target day")
    day <- max(lake_days_present(cfg, "silver_player_day"))
  }
  out <- lake_write_whole(con, cfg, silver_vip_scd2_sql(con, cfg, mode, day, run_id), "silver_vip_scd2",
                          sort_by = c("int_global_id_gosc", "valid_from"))
  contract_check(con, glue::glue_sql("SELECT * FROM read_parquet({out$file})", .con = con), "silver_vip_scd2")
  cli::cli_alert_success("silver vip_status_scd2 ({mode}, {day}): {out$rows} intervals")
  out
}
