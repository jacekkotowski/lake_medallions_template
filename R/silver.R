# =============================================================================
# silver.R — aggregation 1: build silver customer_day from bronze, one day folder at a time.
# Rebuilding a day replaces exactly that day; days never influence each other here.
# Inputs:    bronze events; sql/silver_customer_day.sql; config/contracts/customer_day.yml
# Outputs:   data/lake/silver/customer_day/activity_date=YYYY-MM-DD/data_0.parquet
# Called by: pipeline.R; tests
# =============================================================================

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
