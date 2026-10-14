# =============================================================================
# Step 10 · source: simulator — synthetic, deterministic events for learning and testing.
# Reads:   config simulator.*, tiers, calendar_file, locations_file; sql/simulator_events.sql
# Writes:  nothing; returns SQL producing the source columns of config/contracts/events.yml
# Config:  source.kind: simulator; simulator.* (customers, profiles, shares of dirty data)
# Adapt:   new behaviour to simulate = sql/simulator_events.sql (the one SQL file that stays SQL:
#          DuckDB's hash() makes every draw reproducible, CLAUDE.md rule 7)
# Called by: source_fetch() in R/10_source.R
# =============================================================================

#' Simulated events
#'
#' Registers the profile table and the draw() macro the SQL uses, then renders the query.
#' draw(a, b, label) maps hash(a, b, label) to [0, 1): a reproducible stand-in for random().
#' @inheritParams source_fetch
#' @return `DBI::SQL`
source_from_simulator <- function(con, cfg, date_from, date_to) {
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
    calendar_file = cfg$calendar_file, locations_file = cfg$locations_file, away_share = sim$away_share)
}
