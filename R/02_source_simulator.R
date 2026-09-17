# =============================================================================
# 02_source_simulator.R — synthetic MSSQL-shaped source (plan §8).
# Five behaviour profiles from cfg$source$simulator; the generator is sql/simulator_hourly.sql.
# Determinism: every draw = f(hash(player_id, day, hour, draw_name)); no random().
# =============================================================================

#' Profile parameter table for the simulator, one row per profile (index = player index mod n)
#' @param cfg config list
#' @return tibble(profile_idx, profile, p_day, p_weekend, bet_scale, start_rank)
sim_profiles <- function(cfg) {
  profiles <- cfg$source$simulator$profiles
  tibble::tibble(
    profile_idx = seq_along(profiles) - 1L,
    profile     = names(profiles),
    p_day       = purrr::map_dbl(profiles, "p_day"),
    p_weekend   = purrr::map_dbl(profiles, ~ .x$p_weekend %||% NA_real_),
    bet_scale   = purrr::map_dbl(profiles, "bet_scale"),
    start_rank  = purrr::map_int(profiles, ~ as.integer(.x$start_rank))
  )
}

#' Generate hourly facts for a closed date range, MSSQL shape
#'
#' Runs on a private in-memory DuckDB connection: the simulator plays the role of the external
#' SQL Server, so it does not share the lake connection.
#' @param date_from,date_to Date
#' @param cfg config; uses cfg$source$simulator, cfg$period$start (anchor), cfg$vip_sort_order
#' @return tibble in bronze contract shape (no technical columns)
source_fetch_hourly_simulator <- function(date_from, date_to, cfg) {
  sim <- cfg$source$simulator
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  profiles <- sim_profiles(cfg)
  duckdb::duckdb_register(con, "_sim_profiles", profiles)

  vip <- cfg$vip_sort_order
  sql <- sql_template(
    "simulator_hourly.sql", con,
    profiles = "_sim_profiles", n_profiles = nrow(profiles),
    n_players = as.integer(sim$n_players), player_id_offset = as.integer(sim$player_id_offset),
    anchor_date = as.Date(cfg$period$start), join_window_days = as.integer(sim$join_window_days),
    date_from = as.Date(date_from), date_to = as.Date(date_to),
    churn_lo = as.integer(sim$churner_lifetime_days[1]), churn_hi = as.integer(sim$churner_lifetime_days[2]),
    returner_days_before_gap = as.integer(sim$returner_days_before_gap),
    returner_gap_days = as.integer(sim$returner_gap_days),
    no_flag_share = sim$no_first_visit_flag_share, null_net_share = sim$null_net_share,
    p_promo = sim$vip_promotion_p, p_demo = sim$vip_demotion_p,
    # rank (0..5) -> raw status_vip code: the inverse of cfg$vip_sort_order
    rank_to_code = sql_case_map(con, "vip_rank", from = unlist(vip), to = as.integer(names(vip))))
  run_sql(con, sql, fetch = TRUE)
}

#' Dispatcher — the only function bronze ingest calls
#' @param date_from,date_to Date
#' @param cfg config list; cfg$source$kind selects the implementation
#' @return tibble in bronze contract shape (no technical columns)
source_fetch_hourly <- function(date_from, date_to, cfg) {
  switch(cfg$source$kind,
         simulator = source_fetch_hourly_simulator(date_from, date_to, cfg),
         mssql     = source_fetch_hourly_mssql(date_from, date_to, cfg),
         rlang::abort(glue::glue("unknown source.kind: {cfg$source$kind}")))
}
