# =============================================================================
# 09_reconcile.R — monthly sample reconciliation, full path vs incremental (plan §4.4).
#
#   sample of players (hash bucket) ─ full-rebuild SQL over their whole history ─▶ expected
#                                    ─ stored lake (built by daily runs)          ─▶ actual
#   compare features_backward, player_state and FINAL features_forward rows over the last
#   lookback_days ─▶ data/_meta/reconcile_<date>.parquet; any difference = DRIFT
#
# A daily run can only drift through a bug, a bronze correction or a spec change (plan §4.3); none of
# these are caught by re-running the same code path, so reconciliation runs the OTHER path.
# =============================================================================

#' SQL condition selecting the reconciliation sample: hash(player) % modulus = run_number % modulus
#' @param con DuckDB connection
#' @param cfg config list (cfg$reconcile$sample_modulus)
#' @param run_number integer; successive runs rotate through all buckets
#' @return DBI::SQL condition on int_global_id_gosc
reconcile_sample_filter <- function(con, cfg, run_number) {
  m <- as.integer(cfg$reconcile$sample_modulus)
  glue::glue_sql("hash(int_global_id_gosc) % {m} = {as.integer(run_number) %% m}", .con = con)
}

#' Default run number: how many reconciliations this lake has already written
#' @param cfg config list
#' @return integer
reconcile_next_run_number <- function(cfg) {
  length(Sys.glob(file.path(lake_path(cfg, "meta"), "reconcile_*.parquet")))
}

#' Cell-by-cell diff SQL between an expected and an actual relation (sql/reconcile_diff.sql)
#'
#' Doubles are equal when |e − a| <= tolerance × max(1, |e|, |a|) (sums computed in a different
#' order differ in the last bits); every other type must be identical, NULL = NULL.
#' @param con DuckDB connection
#' @param expected_sql,actual_sql SELECTs with the same columns
#' @param dataset label written to the diff
#' @param key key columns (int_global_id_gosc [, hazard_date])
#' @param tolerance relative tolerance for DOUBLE columns
#' @param ignore columns not compared (run ids)
#' @return DBI::SQL SELECT(dataset, int_global_id_gosc, hazard_date, column_name, expected, actual)
reconcile_diff_sql <- function(con, expected_sql, actual_sql, dataset, key, tolerance,
                               ignore = c("_backward_run_id", "_forward_run_id", "_state_run_id")) {
  types <- run_sql(con, glue::glue_sql("DESCRIBE SELECT * FROM ({expected_sql}) AS x", .con = con), fetch = TRUE)
  columns <- setdiff(types$column_name, c(key, ignore))
  hazard_date <- if ("hazard_date" %in% key) DBI::SQL("COALESCE(e.hazard_date, a.hazard_date)") else DBI::SQL("CAST(NULL AS DATE)")
  checks <- purrr::map(columns, function(col) {
    type <- types$column_type[types$column_name == col]
    e <- glue::glue_sql("e.{`col`}", .con = con)
    a <- glue::glue_sql("a.{`col`}", .con = con)
    differs <- if (type %in% c("DOUBLE", "FLOAT")) {
      glue::glue_sql("CASE WHEN {e} IS NULL OR {a} IS NULL THEN {e} IS DISTINCT FROM {a}
                           ELSE abs({e} - {a}) > {tolerance} * greatest(1, abs({e}), abs({a})) END", .con = con)
    } else {
      glue::glue_sql("{e} IS DISTINCT FROM {a}", .con = con)
    }
    sql_fragment(con, "column_diff.sql", dataset = dataset, hazard_date = hazard_date, column = col,
                 differs = differs, dir = "reconcile")
  })
  checks <- c(checks, list(sql_fragment(con, "row_diff.sql", dataset = dataset, hazard_date = hazard_date, dir = "reconcile")))
  join_condition <- DBI::SQL(paste(glue::glue_sql("e.{`key`} = a.{`key`}", .con = con), collapse = " AND "))
  sql_template("reconcile_diff.sql", con, expected_sql = expected_sql, actual_sql = actual_sql,
               join_condition = join_condition, checks = DBI::SQL(paste(checks, collapse = "\nUNION ALL\n")))
}

#' Recompute a rotating player sample with the FULL code path and diff against the stored lake
#'
#' The sample's features are recomputed over its whole history (class B features need it), then
#' compared over the last `cfg$reconcile$lookback_days` days up to the lake's as-of day. Forward rows
#' are compared only when final (open labels are expected to change). player_state is compared too:
#' a corrupted running total shows up there before it reaches any gold row.
#' @param con DuckDB connection
#' @param cfg config list (cfg$reconcile)
#' @param spec validated spec
#' @param run_number sample rotation number (default: reconciliations already written)
#' @param write TRUE writes data/_meta/reconcile_<date>.parquet
#' @return list(status = "OK"/"DRIFT", as_of, window_from, run_number, sample_players, diff tibble, file)
reconcile_sample <- function(con, cfg, spec, run_number = reconcile_next_run_number(cfg), write = TRUE) {
  as_of <- gold_state_as_of(con, cfg, "gold_state")
  if (is.na(as_of)) rlang::abort("nothing to reconcile: no player_state yet", class = "rd_state_missing")
  window_from <- as_of - as.integer(cfg$reconcile$lookback_days) + 1
  tolerance <- as.numeric(cfg$reconcile$tolerance)
  in_sample <- reconcile_sample_filter(con, cfg, run_number)
  run_id <- lake_run_id()
  tables <- c(backward = "_reconcile_backward", state = "_reconcile_state", forward = "_reconcile_forward")
  on.exit(purrr::walk(tables, ~ run_sql(con, glue::glue_sql("DROP TABLE IF EXISTS {`.x`}", .con = con))), add = TRUE)

  # expected: the full-rebuild code path, restricted to the sample
  run_sql(con, glue::glue_sql("CREATE OR REPLACE TEMP TABLE {`tables[['backward']]`} AS {sql}", .con = con,
                              sql = apply_feature_spec(spec, "full", con, cfg, date_to = as_of, run_id = run_id,
                                                       player_filter = in_sample)),
          step = "reconcile: recompute features_backward (full path)")
  run_sql(con, glue::glue_sql("CREATE OR REPLACE TEMP TABLE {`tables[['state']]`} AS {sql}", .con = con,
                              sql = gold_state_sql(con, cfg, spec, "full", as_of, run_id = run_id,
                                                   backward_scan = DBI::dbQuoteIdentifier(con, tables[["backward"]]))),
          step = "reconcile: recompute player_state (full path)")
  run_sql(con, glue::glue_sql("CREATE OR REPLACE TEMP TABLE {`tables[['forward']]`} AS
                               SELECT * FROM ({sql}
                               ) AS f WHERE {in_sample} AND label_final_flag = 1", .con = con,
                              sql = gold_forward_sql(con, cfg, spec, window_from, as_of, as_of, run_id)),
          step = "reconcile: recompute final features_forward (full path)")

  window <- glue::glue_sql("hazard_date BETWEEN {window_from} AND {as_of}", .con = con)
  diffs <- list(
    reconcile_diff_sql(con,
      glue::glue_sql("SELECT * FROM {`tables[['backward']]`} WHERE {window}", .con = con),
      glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'gold_backward')} WHERE {in_sample} AND {window}", .con = con),
      "features_backward", c("int_global_id_gosc", "hazard_date"), tolerance),
    reconcile_diff_sql(con,
      glue::glue_sql("SELECT * FROM {`tables[['state']]`}", .con = con),
      glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'gold_state')} WHERE {in_sample}", .con = con),
      "player_state", "int_global_id_gosc", tolerance),
    reconcile_diff_sql(con,
      glue::glue_sql("SELECT * FROM {`tables[['forward']]`}", .con = con),
      glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'gold_forward')}
                      WHERE {in_sample} AND {window} AND label_final_flag = 1", .con = con),
      "features_forward", c("int_global_id_gosc", "hazard_date"), tolerance))
  diff_sql <- glue::glue_sql(
    "SELECT d.*, {as_of} AS as_of, {as.integer(run_number)} AS run_number, {run_id} AS reconcile_run_id
     FROM ({DBI::SQL(paste(paste0('(', diffs, ')'), collapse = '\nUNION ALL\n'))}) AS d", .con = con)

  stage <- "_reconcile_diff"
  lake_stage(con, diff_sql, stage)
  on.exit(run_sql(con, glue::glue_sql("DROP TABLE IF EXISTS {`stage`}", .con = con)), add = TRUE)
  diff <- run_sql(con, glue::glue_sql("SELECT * FROM {`stage`} ORDER BY dataset, int_global_id_gosc, hazard_date, column_name",
                                      .con = con), fetch = TRUE)
  file <- NA_character_
  if (write) {
    file <- file.path(lake_path(cfg, "meta"), paste0("reconcile_", format(Sys.Date()), ".parquet"))
    lake_copy_whole(con, cfg, stage, file, c("dataset", "int_global_id_gosc", "column_name"))
  }
  sample_players <- run_sql(con, glue::glue_sql("SELECT count(*) AS n FROM {`tables[['state']]`}", .con = con),
                            fetch = TRUE)$n
  status <- if (nrow(diff)) "DRIFT" else "OK"
  if (status == "OK") {
    cli::cli_alert_success("reconcile (as of {as_of}, sample {run_number %% cfg$reconcile$sample_modulus}): {sample_players} players, no differences")
  } else {
    cli::cli_alert_danger("reconcile DRIFT (as of {as_of}): {nrow(diff)} differing cell(s) in {toString(unique(diff$dataset))}")
  }
  list(status = status, as_of = as_of, window_from = window_from, run_number = as.integer(run_number),
       sample_players = sample_players, diff = diff, file = file)
}
