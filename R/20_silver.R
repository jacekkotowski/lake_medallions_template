# =============================================================================
# Step 20 · silver — aggregation 1: bronze events -> one row per customer per day.
# Rebuilding a day replaces exactly that day; days never influence each other here.
# Reads:   bronze events; sql/silver_customer_day.sql
# Writes:  data/lake/silver/customer_day/activity_date=YYYY-MM-DD/data_0.parquet
# Checks:  config/contracts/customer_day.yml before every write
# Config:  tiers, thresholds.high_intensity_events, thresholds.big_spend_day
# Adapt:   other event types or day counters = the per_day CTE (config-driven after the dbplyr
#          rewrite) and config/contracts/customer_day.yml
# Run:     Rscript scripts/20_silver.R [from [to]]      (or as part of run_rebuild / run_daily)
# Called by: step_silver() via the pipeline (R/00_pipeline.R); tests
# =============================================================================

#' Pipeline step "silver": rebuild customer_day for a date range
#' @param ctx pipeline context from `pipeline_context()`
#' @param date_from,date_to Date range, inclusive
#' @return tibble(date, rows) of the partitions written
step_silver <- function(ctx, date_from, date_to) {
  silver_build(ctx$con, ctx$cfg, date_from, date_to)
}

#' Build silver customer_day for a date range
#' @param con DBI connection
#' @param cfg config list
#' @param date_from,date_to Date range, inclusive
#' @return tibble(date, rows) of the partitions written
silver_build <- function(con, cfg, date_from, date_to) {
  bronze_days <- lake_dates(cfg, "bronze", "events", "event_date")
  if (!any(between(bronze_days, as.Date(date_from), as.Date(date_to)))) {
    return(tibble(date = as.Date(character()), rows = integer()))
  }
  query <- sql_render("silver_customer_day", con = con,
    bronze_scan = lake_scan(cfg, "bronze", "events", "event_date", con),
    date_from = as.Date(date_from), date_to = as.Date(date_to),
    tiers = unlist(cfg$tiers),
    high_intensity_events = cfg$thresholds$high_intensity_events,
    big_spend_day = cfg$thresholds$big_spend_day)

  staged <- db_stage(con, "silver_rows", query)
  contract_check(con, staged, contract_load("customer_day"))
  lake_write(con, cfg, staged, "silver", "customer_day", "activity_date", mode = "replace")
}
