# =============================================================================
# Step 22 · views — the semantic layer (sql/views.sql): names for every dataset, plus the label
# views and training_table. Views are never materialised, so this step writes nothing to the lake.
# Run: Rscript scripts/22_views.R   (registers them and prints each view's size)
# After views_register(con, cfg) every dataset has a plain name — events, customer_day, features,
# labels, training_table, calendar, tiers, feature_catalog, runs — for SQL or dbplyr:
#   tbl(con, "training_table") |> filter(label_30d_observed == 1) |> count(churned_30d)
# Inputs:    the lake (bronze, silver, gold must exist), data/_meta, config/calendar.csv, cfg$tiers
# Outputs:   views on `con`; or the rendered SQL (views_sql)
# Called by: tests, docs, dashboards, ad-hoc analysis
# =============================================================================

#' Stop with a clear message if a layer has no data yet
#' @param cfg config list
#' @return invisible TRUE
views_check_lake <- function(cfg) {
  missing <- tribble(~layer, ~dataset, ~by,
                     "bronze", "events", "event_date",
                     "silver", "customer_day", "activity_date",
                     "gold", "features", "snapshot_date") |>
    filter(map_int(pmap(list(layer, dataset, by), \(l, d, b) lake_dates(cfg, l, d, b)), length) == 0)
  if (nrow(missing) > 0) {
    cli::cli_abort(c("No data yet for {str_flatten(missing$dataset, ', ')}.",
                     i = "Build the lake first: {.code Rscript scripts/run_rebuild.R}"))
  }
  invisible(TRUE)
}

#' Render sql/views.sql
#'
#' Every file path in the views goes through `path`, so the same semantic layer can be rendered for
#' this machine (the default) or for another tool that mounts the lake elsewhere.
#' @param cfg config list
#' @param con DBI connection, for quoting
#' @param path function from a path on this machine to the path the SQL will be run against
#' @return `DBI::SQL`, several statements
views_sql <- function(cfg, con, path = identity) {
  horizons <- as.integer(unlist(cfg$labels$horizons_days))
  label_lines <- horizons |>
    map_chr(\(h) sql_render("labels_horizon", h = DBI::SQL(h), con = con)) |>
    str_flatten() |>
    DBI::SQL()
  tiers <- unlist(cfg$tiers)
  tier_rows <- glue_sql("({seq_along(tiers)}, {tiers})", .con = con) |> str_flatten(", ") |> DBI::SQL()

  sql_render("views", con = con,
    events_scan = lake_scan(cfg, "bronze", "events", "event_date", con, path),
    customer_day_scan = lake_scan(cfg, "silver", "customer_day", "activity_date", con, path),
    features_scan = lake_scan(cfg, "gold", "features", "snapshot_date", con, path),
    calendar_file = path(cfg$calendar_file),
    tier_rows = tier_rows,
    catalog_file = path(file.path(cfg$paths$meta, "feature_catalog.csv")),
    runs_source = run_log_source(con, cfg, path),
    h_max = max(horizons),
    label_lines = label_lines)
}

#' Register every view of sql/views.sql on a connection
#' @param con DBI connection
#' @param cfg config list
#' @return invisible character vector of view names
views_register <- function(con, cfg) {
  views_check_lake(cfg)
  DBI::dbExecute(con, views_sql(cfg, con))
  # optional datasets: a view only when their step is in config pipeline.steps and has run
  optional <- views_optional() |> filter(map_int(pmap(list(layer, dataset, by), \(l, d, b) lake_dates(cfg, l, d, b)), length) > 0)
  pwalk(optional, \(view, layer, dataset, by) DBI::dbExecute(con, glue_sql(
    "CREATE OR REPLACE VIEW {`view`} AS SELECT * FROM {lake_scan(cfg, layer, dataset, by, con)}", .con = con)))
  invisible(c(views_register_names(), optional$view))
}

#' Lake datasets that get a view only when they exist (their step is optional)
#' @return tibble(view, layer, dataset, by)
views_optional <- function() {
  tribble(~view, ~layer, ~dataset, ~by,
          "quality", "meta", "quality", "event_date")
}

#' Rows and columns of every registered view: what the lake holds right now
#' @param con DBI connection with the views registered
#' @return tibble(view, rows, columns)
views_summary <- function(con) {
  tibble(view = intersect(c(views_register_names(), views_optional()$view), DBI::dbListTables(con))) |>
    mutate(rows = map_dbl(view, \(v) tbl(con, v) |> count() |> pull(n)),
           columns = map_int(view, \(v) length(colnames(tbl(con, v)))))
}

#' The names of the views of sql/views.sql
#' @return character vector
views_register_names <- function() {
  c("events", "customer_day", "features", "calendar", "tiers", "feature_catalog", "runs",
    "labels", "training_table")
}
