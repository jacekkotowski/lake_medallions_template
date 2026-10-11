# =============================================================================
# source.R — where events come from. One interface, two implementations (cfg$source$kind):
#   simulator — synthetic, deterministic events (sql/simulator_events.sql)
#   files     — CSV or Parquet exports dropped in cfg$paths$landing (any system that can export)
# Inputs:    cfg, a closed date range
# Outputs:   SQL producing the source columns of the bronze contract (no lineage columns)
# Called by: bronze.R
# Add a source: write source_<kind>(con, cfg, date_from, date_to) returning the same columns.
# =============================================================================

#' SQL for the source events of a date range
#' @param con DBI connection
#' @param cfg config list
#' @param date_from,date_to Date range, inclusive
#' @return `DBI::SQL` query with the source columns of config/contracts/events.yml
source_fetch <- function(con, cfg, date_from, date_to) {
  fetch <- switch(cfg$source$kind,
    simulator = source_simulator,
    files = source_files,
    cli::cli_abort("Unknown source.kind {.val {cfg$source$kind}}: use simulator or files."))
  fetch(con, cfg, date_from, date_to)
}

#' The bronze contract's source columns (everything except lineage and the partition)
#' @return tibble(column, type, ...) from `contract_columns()`
source_columns <- function() {
  contract_load("events") |>
    contract_columns() |>
    filter(!str_starts(column, "_"), column != "event_date")
}

#' Simulated events
#'
#' Registers the profile table and the draw() macro the SQL uses, then renders the query.
#' draw(a, b, label) maps hash(a, b, label) to [0, 1): a reproducible stand-in for random().
#' @inheritParams source_fetch
#' @return `DBI::SQL`
source_simulator <- function(con, cfg, date_from, date_to) {
  sim <- cfg$simulator
  profiles <- sim$profiles |>
    imap(\(p, name) as_tibble(p) |> mutate(profile = name, .before = 1)) |>
    list_rbind() |>
    mutate(profile_no = row_number() - 1L, .before = 1)
  DBI::dbWriteTable(con, "sim_profiles", profiles, temporary = TRUE, overwrite = TRUE)
  DBI::dbExecute(con, "CREATE OR REPLACE TEMP MACRO draw(a, b, label) AS (hash(a, b, label) % 1000003) / 1000003.0")

  sql_render("simulator_events", con = con,
    date_from = date_from, date_to = date_to, period_start = cfg$period$start,
    n_customers = sim$n_customers, n_profiles = nrow(profiles), first_customer_id = sim$first_customer_id,
    join_window_days = sim$join_window_days,
    churn_min = sim$churner_lifetime_days[[1]], churn_max = sim$churner_lifetime_days[[2]],
    tier_change_share = sim$tier_change_share, tiers = unlist(cfg$tiers),
    contact_share = sim$contact_share, response_boost = sim$response_boost,
    holiday_effect = sim$moment_effect$holiday, season_effect = sim$moment_effect$season,
    refund_share = sim$refund_share, support_share = sim$support_share,
    duplicate_share = sim$duplicate_share, dirty_amount_share = sim$dirty_amount_share,
    web_share = sim$channels$web, app_share = sim$channels$app,
    calendar_file = cfg$calendar_file)
}

#' Events from files in the landing folder
#'
#' Column types come from the bronze contract, so a file with a wrong or missing column fails here
#' or at the contract check, not weeks later in a feature.
#' @inheritParams source_fetch
#' @return `DBI::SQL`
source_files <- function(con, cfg, date_from, date_to) {
  glob <- file.path(cfg$paths$landing, cfg$source$files_glob)
  cols <- source_columns()
  reader <- if (str_detect(glob, "(?i)\\.parquet$")) {
    glue_sql("read_parquet({glob})", .con = con)
  } else {
    # types = {'customer_id': 'BIGINT', ...}: read every column with the contract's type
    types <- glue_sql("{cols$column}: {cols$type}", .con = con) |> glue_sql_collapse(", ")
    glue_sql("read_csv({glob}, header = true, types = {{{types}}})", .con = con)
  }
  glue_sql("SELECT {`cols$column`*} FROM {reader}
            WHERE CAST(event_ts AS DATE) BETWEEN {date_from} AND {date_to}", .con = con)
}
