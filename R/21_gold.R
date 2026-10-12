# =============================================================================
# Step 21 · gold — aggregation 2: customer x day -> customer x snapshot date (behavioural features).
# A snapshot is a pure function of silver up to its date: building it twice gives the same rows,
# and building it later (when more days exist) gives the same rows too. That is why there is no
# state table and no separate "daily" code path.
# Reads:   silver customer_day; the compiled spec (R/21_features_spec.R); sql/gold_features.sql
# Writes:  data/lake/gold/features/snapshot_date=YYYY-MM-DD/data_0.parquet,
#          data/_meta/features_compiled.sql, data/_meta/feature_catalog.csv
# Checks:  the assembled query binds (names the broken feature); config/contracts/features.yml
# Config:  snapshots.cadence, snapshots.max_days_inactive; config/features.csv; config/calendar.csv
# Adapt:   a new feature = one row in config/features.csv (skill add-feature)
# Run:     Rscript scripts/21_gold.R [from [to]]        (or as part of run_rebuild / run_daily)
# Called by: step_gold() via the pipeline (R/00_pipeline.R); tests
# =============================================================================

#' Pipeline step "gold": rebuild the snapshots that fall in a date range
#' @param ctx pipeline context from `pipeline_context()`
#' @param date_from,date_to Date range, inclusive
#' @return tibble(date, rows) of the partitions written, or NULL when no snapshot date falls in
#'   the range (the run log records the step as skipped)
step_gold <- function(ctx, date_from, date_to) {
  snapshots <- snapshot_dates(ctx$cfg, date_from, date_to)
  if (length(snapshots) == 0) return(NULL)
  gold_build(ctx$con, ctx$cfg, ctx$spec, snapshots)
}

#' Snapshot dates in a range, by config snapshots.cadence
#' @param cfg config list
#' @param date_from,date_to Date range, inclusive
#' @return Date vector: Sundays (week), month ends (month) or every day (day)
snapshot_dates <- function(cfg, date_from, date_to) {
  days <- seq(as.Date(date_from), as.Date(date_to), by = "day")
  keep <- switch(cfg$snapshots$cadence,
    week  = format(days, "%u") == "7",             # ISO weekday 7 = Sunday
    month = format(days + 1, "%d") == "01",        # the next day starts a month
    day   = rep(TRUE, length(days)),
    cli::cli_abort("snapshots.cadence must be week, month or day, not {.val {cfg$snapshots$cadence}}."))
  days[keep]
}

#' Assemble the gold query for some snapshots
#' @param con DBI connection
#' @param cfg config list
#' @param spec compiled spec from `spec_load()`
#' @param snapshots Date vector
#' @return `DBI::SQL`
gold_sql <- function(con, cfg, spec, snapshots) {
  lines <- \(kind, lead) {
    rows <- spec |> filter(kind == !!kind)
    if (nrow(rows) == 0) return(DBI::SQL(""))
    DBI::SQL(str_c(lead, rows$sql, " AS ", DBI::dbQuoteIdentifier(con, rows$name), collapse = ""))
  }
  sql_render("gold_features", con = con,
    snapshot_dates = snapshots,
    calendar_file = cfg$calendar_file,
    silver_scan = lake_scan(cfg, "silver", "customer_day", "activity_date", con),
    max_days_inactive = cfg$snapshots$max_days_inactive,
    moment_lines = lines("moment", ",\n           "),
    aggregate_lines = lines("aggregate", ",\n           "),
    derived_lines = lines("derived", ",\n           "),
    feature_columns = DBI::SQL(str_flatten(DBI::dbQuoteIdentifier(con, spec$name), ", ")))
}

#' Check that the gold query binds; if not, name the feature that breaks it
#'
#' EXPLAIN binds every column and function without running anything. On failure each feature is
#' tried alone (with every non-derived feature present, so derived ones can resolve their inputs).
#' @inheritParams gold_sql
#' @return invisible TRUE, or aborts with class "spec_error"
gold_check_sql <- function(con, cfg, spec, snapshots) {
  binds <- \(s) tryCatch({ DBI::dbGetQuery(con, str_c("EXPLAIN ", gold_sql(con, cfg, s, snapshots[1]))); TRUE },
                         error = \(e) conditionMessage(e))
  if (isTRUE(binds(spec))) return(invisible(TRUE))
  base <- spec |> filter(kind != "derived")
  problems <- spec |>
    mutate(result = map(name, \(n) binds(if (n %in% base$name) filter(spec, name == n) else bind_rows(base, filter(spec, name == n))))) |>
    filter(!map_lgl(result, isTRUE)) |>
    mutate(problem = str_c(name, ": ", map_chr(result, \(r) str_squish(str_extract(r, "^[^\n]*\n?[^\n]*"))))) |>
    pull(problem)
  spec_abort(if (length(problems)) problems else "the assembled query does not bind; see data/_meta/features_compiled.sql")
}

#' Build gold features for some snapshot dates
#' @param con DBI connection
#' @param cfg config list
#' @param spec compiled spec from `spec_load()`
#' @param snapshots Date vector of snapshot dates to (re)build
#' @return tibble(date, rows) of the partitions written
gold_build <- function(con, cfg, spec, snapshots) {
  snapshots <- as.Date(snapshots)
  if (length(snapshots) == 0 || length(lake_dates(cfg, "silver", "customer_day", "activity_date")) == 0) {
    return(tibble(date = as.Date(character()), rows = integer()))
  }
  query <- gold_sql(con, cfg, spec, snapshots)
  gold_write_catalog(cfg, spec, query)
  gold_check_sql(con, cfg, spec, snapshots)

  staged <- db_stage(con, "gold_rows", query)
  contract_check(con, staged, contract_load("features"), more_columns = spec$name)
  lake_write(con, cfg, staged, "gold", "features", "snapshot_date", mode = "replace")
}

#' Write the compiled query and the expanded feature catalog next to the lake
#' @param cfg config list; @param spec compiled spec; @param query the assembled gold SQL
#' @return invisible paths
gold_write_catalog <- function(cfg, spec, query) {
  dir.create(cfg$paths$meta, recursive = TRUE, showWarnings = FALSE)
  sql_path <- file.path(cfg$paths$meta, "features_compiled.sql")
  csv_path <- file.path(cfg$paths$meta, "feature_catalog.csv")
  write_file(str_c("-- Generated by R/21_gold.R from config/features.csv — do not edit; edit the spec.\n", query, "\n"), sql_path)
  spec |>
    mutate(group = factor(group, levels = names(cfg$features$groups)),
           question = unlist(cfg$features$groups)[as.character(group)], .after = group) |>
    write_csv(csv_path, na = "")
  invisible(c(sql_path, csv_path))
}
