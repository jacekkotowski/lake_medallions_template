# =============================================================================
# Step 10 · source — where events come from. One interface, one file per kind of source.
# Reads:   whatever config source.kind names: R/10_source_<kind>.R defines source_from_<kind>()
# Writes:  nothing; returns SQL producing the source columns of config/contracts/events.yml
# Checks:  none here; bronze checks the contract on every delivery
# Config:  source.kind (simulator | files), source.*
# Adapt:   a new system (database, API export, another file layout) = a new file
#          R/10_source_<kind>.R with source_from_<kind>(con, cfg, date_from, date_to) returning
#          the contract's source columns; then set source.kind: <kind>. Nothing else changes.
# Called by: R/11_bronze.R; tests
# =============================================================================

#' SQL for the source events of a date range, from the source named in config source.kind
#' @param con DBI connection
#' @param cfg config list
#' @param date_from,date_to Date range, inclusive
#' @return `DBI::SQL` query with the source columns of config/contracts/events.yml
source_fetch <- function(con, cfg, date_from, date_to) {
  kind <- cfg$source$kind
  fetch <- get0(str_c("source_from_", kind), mode = "function")
  if (is.null(fetch)) {
    cli::cli_abort(c("No source_from_{kind}() for source.kind {.val {kind}}.",
                     i = "Add R/10_source_{kind}.R defining it, or use one of: {source_kinds()}."))
  }
  fetch(con, cfg, date_from, date_to)
}

#' The kinds of source this project can read: every source_from_<kind>() defined in R/
#' @return character vector
source_kinds <- function() {
  ls(globalenv(), pattern = "^source_from_") |> str_remove("^source_from_")
}

#' The bronze contract's source columns (everything except lineage and the partition)
#' @return tibble(column, type, ...) from `contract_columns()`
source_columns <- function() {
  contract_load("events") |>
    contract_columns() |>
    filter(!str_starts(column, "_"), column != "event_date")
}
