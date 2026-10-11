# =============================================================================
# 07_labels_forward.R — class C: forward sums + right-censored churn labels (plan §4.3 C, D5).
# Deliberately outside the backward engine: a different rewrite cadence and one readable SQL file
# (sql/gold_forward.sql).
#
#   full:  silver [first day, end_day]  ─▶ features_forward for every visit day
#   daily: silver [T − H_MAX, T]        ─▶ features_forward rewritten for the still-open days only
#
# H_MAX = attr(spec, "h_max") = the largest label horizon (cfg labels.horizons_days) or class C horizon.
# =============================================================================

#' Days whose forward rows are still 'open' on a daily run for target_day: [T − H_MAX, T]
#' @param target_day Date
#' @param h_max integer, attr(spec, "h_max")
#' @return Date vector
forward_open_days <- function(target_day, h_max) {
  seq(as.Date(target_day) - h_max, as.Date(target_day), by = "day")
}

#' Output columns of features_forward in order, and their SQL expressions
#' @param con DuckDB connection
#' @param cfg config list (cfg$labels$horizons_days)
#' @param spec validated spec (class C rows)
#' @param obs_end Date
#' @return list(columns = fragments "<expr> AS <name>", names = output names, sources = silver columns read)
forward_columns <- function(con, cfg, spec, obs_end) {
  obs_end <- as.Date(obs_end)
  c_rows <- spec[spec$class == "C", ]
  sums <- purrr::map(seq_len(nrow(c_rows)), function(i) {
    r <- c_rows[i, ]
    rlang::set_names(purrr::map(spec_horizons(r), ~ sql_fragment(con, "rolling_sum__after.sql",
                                                                src = r$source_column, h = .x, obs_end = obs_end)),
                     spec_expand_names(r))
  }) |> purrr::list_flatten()
  labels <- purrr::map(as.integer(unlist(cfg$labels$horizons_days)), function(h) {
    rlang::set_names(list(sql_fragment(con, "label_observed.sql", h = h, obs_end = obs_end),
                          sql_fragment(con, "churn_label.sql", h = h, obs_end = obs_end)),
                     c(paste0("label_", h, "d_observed"), paste0("churn_", h, "d")))
  }) |> purrr::list_flatten()
  exprs <- c(sums, labels)
  list(columns = purrr::imap(exprs, ~ glue::glue_sql("{.x} AS {`.y`}", .con = con)) |> unname(),
       names = c("int_global_id_gosc", "hazard_date", "next_visit_date", "days_to_next_visit",
                 names(exprs), "label_final_flag"),
       sources = unique(c_rows$source_column))
}

#' Fill sql/gold_forward.sql (no execution)
#' @param con DuckDB connection
#' @param cfg config list
#' @param spec validated spec
#' @param date_from,date_to Date: output days
#' @param obs_end Date: last closed day known to the run
#' @param run_id run id
#' @return DBI::SQL SELECT
gold_forward_sql <- function(con, cfg, spec, date_from, date_to, obs_end, run_id = lake_run_id()) {
  cols <- forward_columns(con, cfg, spec, obs_end)
  sql_template("gold_forward.sql", con,
               silver_scan = lake_scan(con, cfg, "silver_player_day"),
               date_from = as.Date(date_from), date_to = as.Date(date_to), obs_end = as.Date(obs_end),
               h_max = attr(spec, "h_max"),
               after_sources = if (length(cols$sources)) cols$sources else "hazard_date",
               forward_columns = cols$columns, output_columns = cols$names, run_id = run_id)
}

#' Forward features + churn labels: everything (full) or the open days [T − H_MAX, T] (daily)
#'
#' Both modes run the same SQL with obs_end = the run's day, so a daily rewrite gives exactly the rows
#' a full rebuild would. Rows older than T − H_MAX are final and are not touched.
#' @param con DuckDB connection
#' @param cfg config list
#' @param spec validated spec
#' @param mode "full" or "daily"
#' @param day Date: end day (full) or target day (daily)
#' @param run_id run id
#' @return tibble(day, file, rows)
gold_build_forward <- function(con, cfg, spec, mode = c("full", "daily"), day, run_id = lake_run_id()) {
  mode <- rlang::arg_match(mode)
  day <- as.Date(day)
  silver_days <- lake_days_present(cfg, "silver_player_day")
  from <- if (mode == "full") min(silver_days) else day - attr(spec, "h_max")
  days <- silver_days[silver_days >= from & silver_days <= day]
  if (!length(days)) {
    cli::cli_alert_info("gold features_forward ({mode}, {day}): no visit days to write")
    return(tibble::tibble(day = as.Date(character()), file = character(), rows = numeric()))
  }
  manifest <- lake_write_days(con, cfg, gold_forward_sql(con, cfg, spec, min(days), day, day, run_id),
                              days, "gold_forward", run_id = run_id)
  contract_check(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'gold_forward')} WHERE hazard_date IN ({days*})",
                                     .con = con), "gold_features_forward")
  cli::cli_alert_success("gold features_forward ({mode}, {min(days)}..{day}): {sum(manifest$rows)} rows in {nrow(manifest)} day file(s)")
  manifest
}

#' Register the consumer view gold_player_day_features (backward LEFT JOIN forward) on a connection
#' @param con DuckDB connection
#' @param cfg config list
#' @return invisible view name
gold_register_views <- function(con, cfg) {
  run_sql(con, sql_template("gold_views.sql", con,
                            backward_scan = lake_scan(con, cfg, "gold_backward"),
                            forward_scan = lake_scan(con, cfg, "gold_forward")))
  invisible("gold_player_day_features")
}
