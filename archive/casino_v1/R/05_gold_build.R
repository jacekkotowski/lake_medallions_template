# =============================================================================
# 05_gold_build.R — orchestrates the gold datasets (plan §3.4, §4).
#
#   full:  silver ──apply_feature_spec("full")──▶ features_backward (all days) ──▶ player_state
#   daily: silver [T−W_MAX, T] + state(T−1) ──apply_feature_spec("daily")──▶ features_backward (day T)
#          state(T−1) + features_backward(T) ──▶ player_state(T)
#
# player_state is one file; the daily run keeps the state as of T−1 in player_state_prev so that a
# re-run of T starts from the same base (plan §4.3 edge case 4) — see gold_state_base().
# =============================================================================

#' As-of date of a stored player_state file
#' @param con DuckDB connection
#' @param cfg config list
#' @param dataset "gold_state" or "gold_state_prev"
#' @return Date, NA if the file does not exist
gold_state_as_of <- function(con, cfg, dataset = "gold_state") {
  file <- lake_whole_file(cfg, dataset)
  if (!file.exists(file)) return(as.Date(NA))
  as.Date(run_sql(con, glue::glue_sql("SELECT max(_state_as_of) AS d FROM read_parquet({file})", .con = con),
                  fetch = TRUE)$d)
}

#' The player_state file holding the state as of target_day − 1, or a refusal
#'
#' * state as of T−1 → the current file (normal daily run)
#' * state as of T and a snapshot as of T−1 → the snapshot (re-run of T)
#' * state older than T−1 → refuse: days would be skipped (plan §4.3 edge case 3)
#' @param con DuckDB connection
#' @param cfg config list
#' @param target_day Date
#' @return path of the state file to read
gold_state_base <- function(con, cfg, target_day) {
  t <- as.Date(target_day)
  current <- gold_state_as_of(con, cfg, "gold_state")
  if (is.na(current)) {
    rlang::abort("no player_state yet: run a full rebuild first (Rscript scripts/run_full_rebuild.R)",
                 class = "rd_state_missing")
  }
  if (current == t - 1) return(lake_whole_file(cfg, "gold_state"))
  previous <- gold_state_as_of(con, cfg, "gold_state_prev")
  if (current == t && !is.na(previous) && previous == t - 1) return(lake_whole_file(cfg, "gold_state_prev"))
  if (current < t - 1) {
    first_missing <- current + 1
    rlang::abort(
      c(glue::glue("pipeline behind: player_state is as of {current}, target day is {t}; days cannot be skipped"),
        i = glue::glue("run the missing days in order: pipeline_daily(cfg, spec, seq(as.Date('{first_missing}'), as.Date('{t}'), by = 'day'))"),
        i = glue::glue("or: Rscript scripts/run_daily.R {first_missing} {t}")),
      class = "rd_pipeline_behind", state_as_of = current)
  }
  rlang::abort(glue::glue("player_state is as of {current}, which is not before {t}, and no snapshot as of {t - 1} ",
                          "exists: going back in time needs a full rebuild"), class = "rd_state_ahead")
}

#' Players active on a day (the 'touched' set)
#' @param con DuckDB connection
#' @param cfg config list
#' @param target_day Date
#' @return tibble(int_global_id_gosc); empty if the day has no silver file
gold_touched_players <- function(con, cfg, target_day) {
  target_day <- as.Date(target_day)
  if (!target_day %in% lake_days_present(cfg, "silver_player_day")) return(tibble::tibble(int_global_id_gosc = numeric()))
  run_sql(con, glue::glue_sql("SELECT int_global_id_gosc FROM {lake_scan(con, cfg, 'silver_player_day')}
                               WHERE hazard_date = {target_day} ORDER BY 1", .con = con), fetch = TRUE)
}

#' Check written gold backward days against the contract
#' @param con DuckDB connection
#' @param cfg config list
#' @param days Date vector
#' @return invisible report
gold_check_backward <- function(con, cfg, days) {
  contract_check(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'gold_backward')} WHERE hazard_date IN ({days*})",
                                     .con = con), "gold_features_backward")
}

#' Gold backward features, full mode: every silver day up to date_to
#'
#' With `cfg$engine$full_rebuild_player_buckets > 1` the spec runs per player hash bucket into a
#' temp table first (results are per player, so bucketing is exact), then days are written once.
#' @param con DuckDB connection
#' @param cfg config list
#' @param spec validated spec
#' @param date_to Date, last silver day included
#' @param run_id run id
#' @return tibble(day, file, rows)
gold_build_backward_full <- function(con, cfg, spec, date_to, run_id = lake_run_id()) {
  date_to <- as.Date(date_to)
  days <- lake_days_present(cfg, "silver_player_day")
  days <- days[days <= date_to]
  if (!length(days)) rlang::abort("no silver days to build gold from", class = "rd_gold_no_silver")
  n <- as.integer(cfg$engine$full_rebuild_player_buckets %||% 1L)
  relation <- if (n <= 1) {
    apply_feature_spec(spec, "full", con, cfg, date_to = date_to, run_id = run_id)
  } else {
    stage <- "_gold_backward_buckets"
    for (i in seq_len(n) - 1L) {
      filter <- glue::glue_sql("hash(int_global_id_gosc) % {n} = {i}", .con = con)
      sql <- apply_feature_spec(spec, "full", con, cfg, date_to = date_to, run_id = run_id, player_filter = filter)
      run_sql(con, if (i == 0) {
        glue::glue_sql("CREATE OR REPLACE TEMP TABLE {`stage`} AS {sql}", .con = con)
      } else {
        glue::glue_sql("INSERT INTO {`stage`} {sql}", .con = con)
      }, step = glue::glue("gold backward bucket {i + 1}/{n}"))
    }
    on.exit(run_sql(con, glue::glue_sql("DROP TABLE IF EXISTS {`stage`}", .con = con)), add = TRUE)
    glue::glue_sql("SELECT * FROM {`stage`}", .con = con)
  }
  manifest <- lake_write_days(con, cfg, relation, days, "gold_backward", run_id = run_id)
  gold_check_backward(con, cfg, days)
  cli::cli_alert_success("gold features_backward (full, ..{date_to}): {sum(manifest$rows)} rows in {nrow(manifest)} day file(s)")
  manifest
}

#' Gold backward features, daily mode: day T for the players active on T
#' @param con DuckDB connection
#' @param cfg config list
#' @param spec validated spec
#' @param target_day Date
#' @param run_id run id
#' @return tibble(day, file, rows); 0 rows when nobody played on T
gold_build_backward_daily <- function(con, cfg, spec, target_day, run_id = lake_run_id()) {
  target_day <- as.Date(target_day)
  state_file <- gold_state_base(con, cfg, target_day)
  if (!target_day %in% lake_days_present(cfg, "silver_player_day")) {
    cli::cli_alert_info("gold features_backward {target_day}: no visits, nothing to write")
    return(tibble::tibble(day = as.Date(character()), file = character(), rows = numeric()))
  }
  sql <- apply_feature_spec(spec, "daily", con, cfg, target_day = target_day, state_file = state_file, run_id = run_id)
  manifest <- lake_write_days(con, cfg, sql, target_day, "gold_backward", run_id = run_id)
  gold_check_backward(con, cfg, target_day)
  cli::cli_alert_success("gold features_backward (daily, {target_day}): {sum(manifest$rows)} rows")
  manifest
}

#' Fill the player_state template for a mode (no execution)
#' @param con DuckDB connection
#' @param cfg config list
#' @param spec validated spec
#' @param mode "full" or "daily"
#' @param day Date: as-of day (full) or target day (daily)
#' @param previous_file state file as of day − 1 (daily)
#' @param backward_scan relation to read feature rows from (reconciliation passes a recomputed table)
#' @param run_id run id
#' @return DBI::SQL SELECT
gold_state_sql <- function(con, cfg, spec, mode = c("full", "daily"), day, previous_file = NULL, run_id = lake_run_id(),
                           backward_scan = lake_scan(con, cfg, "gold_backward")) {
  mode <- rlang::arg_match(mode)
  cols <- spec_state_columns(spec, con)
  if (mode == "full") {
    return(sql_template("gold_state_from_backward.sql", con, backward_scan = backward_scan, as_of_date = as.Date(day),
                        state_aggregates = purrr::map2(cols$aggregate, cols$column,
                                                       ~ glue::glue_sql("{DBI::SQL(.x)} AS {`.y`}", .con = con)),
                        run_id = run_id))
  }
  sql_template("gold_state_daily.sql", con,
               previous_select = glue::glue_sql("SELECT * FROM read_parquet({previous_file})", .con = con),
               backward_scan = backward_scan, target_day = as.Date(day),
               state_folds = purrr::map2(cols$fold, cols$column, ~ glue::glue_sql("{DBI::SQL(.x)} AS {`.y`}", .con = con)),
               run_id = run_id)
}

#' Player state: derived FROM the written backward rows (never incremented in place)
#'
#' Full mode folds all gold backward rows up to `day` and removes any stale snapshot. Daily mode
#' first saves the state as of T−1 as `player_state_prev` (unless this is a re-run and the snapshot
#' already exists), then writes state(T) = fold(state(T−1), gold backward rows of T).
#' @param con DuckDB connection
#' @param cfg config list
#' @param spec validated spec
#' @param mode "full" or "daily"
#' @param day Date: as-of day (full) or target day (daily)
#' @param run_id run id
#' @return tibble(file, rows)
gold_build_state <- function(con, cfg, spec, mode = c("full", "daily"), day, run_id = lake_run_id()) {
  mode <- rlang::arg_match(mode)
  day <- as.Date(day)
  current_file <- lake_whole_file(cfg, "gold_state")
  prev_file <- lake_whole_file(cfg, "gold_state_prev")
  if (mode == "full") {
    out <- lake_write_whole(con, cfg, gold_state_sql(con, cfg, spec, "full", day, run_id = run_id), "gold_state")
    if (file.exists(prev_file)) file.remove(prev_file)       # a snapshot from before the rebuild is stale
  } else {
    base <- gold_state_base(con, cfg, day)
    if (base == current_file) {                               # first run of this day: keep yesterday's state
      dir.create(dirname(prev_file), recursive = TRUE, showWarnings = FALSE)
      if (!file.copy(current_file, prev_file, overwrite = TRUE)) rlang::abort("could not snapshot player_state")
    }
    out <- lake_write_whole(con, cfg, gold_state_sql(con, cfg, spec, "daily", day, prev_file, run_id), "gold_state")
  }
  contract_check(con, glue::glue_sql("SELECT * FROM read_parquet({out$file})", .con = con), "gold_player_state")
  cli::cli_alert_success("gold player_state ({mode}, as of {day}): {out$rows} players")
  out
}
