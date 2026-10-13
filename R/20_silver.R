# =============================================================================
# Step 20 · silver — aggregation 1: bronze events -> one row per customer per day.
# Rebuilding a day replaces exactly that day; days never influence each other here.
# Four small stages, each a dplyr function on a lazy table, so each can be looked at alone:
#   silver_clean()  ->  silver_deduplicate()  ->  silver_per_day()  ->  silver_flags()
# dbplyr turns the chain into one SQL query that DuckDB runs; data/_meta/silver_compiled.sql
# shows it.
# Reads:   bronze events
# Writes:  data/lake/silver/customer_day/activity_date=YYYY-MM-DD/data_0.parquet;
#          data/_meta/silver_compiled.sql
# Checks:  config/contracts/customer_day.yml before every write
# Config:  silver.* (what counts, what is money, the flags), tiers
# Adapt:   other event types or day measures = lines in config silver.counts / sums / distinct /
#          last / flags, plus the same columns in config/contracts/customer_day.yml
# Run:     Rscript scripts/20_silver.R [from [to]]      (or as part of run_rebuild / run_daily)
# Called by: step_silver() via the pipeline (R/00_pipeline.R); tests; docs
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
  # the range goes into a view, so the SQL text depends only on the config (rendered once: sql_once)
  db_temp_view(con, "silver_input", glue_sql(
    "SELECT * FROM {lake_scan(cfg, 'bronze', 'events', 'event_date', con)}
     WHERE event_date BETWEEN {as.Date(date_from)} AND {as.Date(date_to)}", .con = con))
  query <- sql_once(list("silver", cfg$entity, cfg$silver, cfg$tiers), \() silver_stages(tbl(con, "silver_input"), cfg))
  meta_write_sql(cfg, "silver_compiled.sql", query, "R/20_silver.R from config silver")

  staged <- db_stage(con, "silver_rows", query)
  contract_check(con, staged, contract_load("customer_day"))
  lake_write(con, cfg, staged, "silver", "customer_day", "activity_date", mode = "replace")
}

#' The whole silver chain for a date range, as one lazy query
#' @param events bronze events (a dbplyr table)
#' @param cfg config list
#' @param date_from,date_to Date range, inclusive
#' @return lazy table, one row per customer per day
silver_customer_day <- function(events, cfg, date_from, date_to) {
  events |>
    filter(between(event_date, !!date_from, !!date_to)) |>   # partition filter: other days' folders are skipped
    silver_stages(cfg)
}

#' The four stages, in order
#' @param events bronze events (lazy); @param cfg config list
#' @return lazy table, one row per customer per day
silver_stages <- function(events, cfg) {
  events |>
    silver_clean(cfg) |>
    silver_deduplicate() |>
    silver_per_day(cfg) |>
    silver_flags(cfg)
}

#' Stage 1 · clean: normalise text; keep money only where it is money
#'
#' A negative amount is a data error and becomes NULL ("unknown"), not 0: the purchase still
#' counts, but adds no revenue.
#' @param events bronze events; @param cfg config list
#' @return lazy table, same rows
silver_clean <- function(events, cfg) {
  money <- unlist(cfg$silver$money_events)
  events |>
    mutate(across(all_of(unlist(cfg$silver$lowercase)), \(x) str_to_lower(str_trim(x))),
           amount = if_else(event_type %in% !!money & amount >= 0, amount, NA))
}

#' Stage 2 · deduplicate: an event delivered twice counts once; its latest delivery wins
#' @param events cleaned events
#' @return lazy table, one row per event_id
silver_deduplicate <- function(events) {
  events |>
    group_by(event_id) |>
    # newest delivery first; _batch_id breaks a tie between deliveries ingested together.
    # dbplyr writes this as ROW_NUMBER() OVER (PARTITION BY event_id ORDER BY ...) in a subquery
    window_order(desc(`_ingest_ts`), desc(`_batch_id`)) |>
    filter(row_number() == 1L) |>
    ungroup()
}

#' Stage 3 · per day: the aggregation, one summary per config silver measure
#' @param events deduplicated events; @param cfg config list
#' @return lazy table, one row per entity per day
silver_per_day <- function(events, cfg) {
  s <- cfg$silver
  cond <- \(text) rlang::parse_expr(text)
  counts <- map(s$counts, \(where)
    # as.integer64(): BIGINT, as the contract says (DuckDB sums integers into a wider type)
    rlang::expr(as.integer64(sum(if_else(!!cond(where), 1L, 0L, missing = 0L), na.rm = TRUE))))
  sums <- map(s$sums, \(m)
    rlang::expr(coalesce(sum(if_else(!!cond(m$where), !!rlang::sym(m$column), NA), na.rm = TRUE), 0)))
  # na.rm = TRUE matters: without it dbplyr counts DISTINCT row(x), and row(NULL) is not NULL,
  # so a day with no matching event would count one channel (the golden test caught this)
  distinct <- map(s$distinct, \(m)
    rlang::expr(n_distinct(if_else(!!cond(m$where), !!rlang::sym(m$column), NA), na.rm = TRUE)))
  # arg_max(x, y): DuckDB's "x of the row with the largest y", passed through by dbplyr as is
  last <- map(s$last, \(column) rlang::expr(arg_max(!!rlang::sym(column), event_ts)))

  events |>
    group_by(!!rlang::sym(cfg$entity), activity_date = event_date) |>   # entity: config/domain.yml
    summarise(!!!counts, !!!sums, !!!distinct, !!!last, .groups = "drop")
}

#' Stage 4 · flags: the rank of the ranked category, and 0/1 flags on the day's totals
#' @param days per-day rows; @param cfg config list
#' @return lazy table, same rows plus the rank and flag columns
silver_flags <- function(days, cfg) {
  tiers <- unlist(cfg$tiers)
  ranks <- map(cfg$silver$ranks, \(column)   # CASE WHEN tier_eod = 'basic' THEN 1 WHEN ... END
    rlang::expr(case_when(!!!map2(tiers, seq_along(tiers), \(tier, i) rlang::expr(!!rlang::sym(column) == !!tier ~ !!i)))))
  flags <- map(cfg$silver$flags, \(text) rlang::expr(as.integer(!!rlang::parse_expr(text))))
  days |> mutate(!!!ranks, !!!flags)
}
