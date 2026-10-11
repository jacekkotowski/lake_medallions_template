# =============================================================================
# views.R — register the semantic layer (sql/views.sql) on a connection.
# After views_register(con, cfg) every dataset has a plain name — events, customer_day, features,
# labels, training_table, calendar, feature_catalog, runs — for SQL or dbplyr:
#   tbl(con, "training_table") |> filter(label_30d_observed == 1) |> count(churned_30d)
# Inputs:    the lake (bronze, silver, gold must exist), data/_meta, config/calendar.csv
# Outputs:   views on `con`
# Called by: tests, docs, dashboards, ad-hoc analysis
# =============================================================================

#' Register every view of sql/views.sql on a connection
#' @param con DBI connection
#' @param cfg config list
#' @return invisible character vector of view names
views_register <- function(con, cfg) {
  missing <- tribble(~layer, ~dataset, ~by,
                     "bronze", "events", "event_date",
                     "silver", "customer_day", "activity_date",
                     "gold", "features", "snapshot_date") |>
    filter(map_int(pmap(list(layer, dataset, by), \(l, d, b) lake_dates(cfg, l, d, b)), length) == 0)
  if (nrow(missing) > 0) {
    cli::cli_abort(c("No data yet for {str_flatten(missing$dataset, ', ')}.",
                     i = "Build the lake first: {.code Rscript scripts/run_rebuild.R}"))
  }
  horizons <- as.integer(unlist(cfg$labels$horizons_days))
  label_lines <- horizons |>
    map_chr(\(h) sql_render("labels_horizon", h = DBI::SQL(h), con = con)) |>
    str_flatten() |>
    DBI::SQL()

  views_sql <- sql_render("views", con = con,
    events_scan = lake_scan(cfg, "bronze", "events", "event_date", con),
    customer_day_scan = lake_scan(cfg, "silver", "customer_day", "activity_date", con),
    features_scan = lake_scan(cfg, "gold", "features", "snapshot_date", con),
    calendar_file = cfg$calendar_file,
    catalog_file = file.path(cfg$paths$meta, "feature_catalog.csv"),
    runs_source = run_log_source(con, cfg),
    h_max = max(horizons),
    label_lines = label_lines)
  DBI::dbExecute(con, views_sql)
  invisible(c("events", "customer_day", "features", "calendar", "feature_catalog", "runs", "labels", "training_table"))
}
