# =============================================================================
# Step 11 · bronze — land source events in the lake exactly as delivered, plus lineage columns.
# Bronze is append-only: each delivery (batch) is its own file per day and is never edited.
# A day already in bronze is skipped, unless force = TRUE (a re-delivery: a second batch is added
# and silver keeps the latest copy of every event).
# Reads:   source_fetch() (R/10_source*.R)
# Writes:  data/lake/bronze/events/event_date=YYYY-MM-DD/<batch_id>_0.parquet
# Checks:  config/contracts/events.yml on every delivery (a violation stops the run)
# Config:  source.kind
# Adapt:   other event columns = config/contracts/events.yml; bronze itself never changes
# Run:     Rscript scripts/11_bronze.R [from [to]]      (or as part of run_rebuild / run_daily)
# Called by: step_bronze() via the pipeline (R/00_pipeline.R); tests
# =============================================================================

#' Pipeline step "bronze": ingest a date range
#' @param ctx pipeline context from `pipeline_context()`
#' @param date_from,date_to Date range, inclusive
#' @return tibble(date, rows) of the partitions written
step_bronze <- function(ctx, date_from, date_to) {
  bronze_ingest(ctx$con, ctx$cfg, date_from, date_to)
}

#' Ingest the source events of a date range into bronze
#'
#' A day without events gets no folder, so asking for it again simply returns nothing again.
#' @param con DBI connection
#' @param cfg config list
#' @param date_from,date_to Date range, inclusive
#' @param force re-ingest days that are already in bronze (adds a new batch)
#' @return tibble(date, rows) of the partitions written; empty when there was nothing new
bronze_ingest <- function(con, cfg, date_from, date_to, force = FALSE) {
  nothing <- tibble(date = as.Date(character()), rows = integer())
  days <- seq(as.Date(date_from), as.Date(date_to), by = "day")
  if (!force) days <- days[!days %in% lake_dates(cfg, "bronze", "events", "event_date")]
  if (length(days) == 0) return(nothing)

  now <- Sys.time()
  batch_id <- str_c(format(now, "%Y%m%dT%H%M%OS6") |> str_remove_all("[^0-9T]"), "_", cfg$source$kind)
  delivery <- glue_sql("
    SELECT src.*,
           {batch_id}                                  AS _batch_id,
           {format(now, '%Y-%m-%d %H:%M:%OS6')}::TIMESTAMP AS _ingest_ts,
           {cfg$source$kind}                           AS _source,
           CAST(src.event_ts AS DATE)                  AS event_date   -- partition: one folder per day
    FROM ({source_fetch(con, cfg, min(days), max(days))}) src
    WHERE CAST(src.event_ts AS DATE) IN ({days*})", .con = con)

  staged <- db_stage(con, "bronze_delivery", delivery)
  if (DBI::dbGetQuery(con, "SELECT count(*) AS n FROM bronze_delivery")$n == 0) return(nothing)
  contract_check(con, staged, contract_load("events"))
  lake_write(con, cfg, staged, "bronze", "events", "event_date", mode = "append", prefix = batch_id)
}
