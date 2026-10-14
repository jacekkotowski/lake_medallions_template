# =============================================================================
# Step 22 · views — the semantic layer: a plain name for every dataset, plus the labels and
# training_table. Views are never materialised, so this step writes nothing to the lake; labels
# are recomputed from silver on every read and can never go stale.
# After views_register(con, cfg) every dataset has a plain name — events, customer_day, features,
# labels, training_table, calendar, tiers, feature_catalog, runs (and quality, when it exists) —
# for dbplyr or SQL:
#   tbl(con, "training_table") |> filter(label_30d_observed == 1) |> count(churned_30d)
# Reads:   the lake (bronze, silver, gold must exist), data/_meta, config/calendar.csv, cfg$tiers
# Writes:  views on a connection (each view's SQL comes from a dbplyr pipeline)
# Checks:  none; a label stays NULL (with label_{h}d_observed = 0) until its horizon has passed
# Config:  labels.horizons_days, tiers
# Adapt:   another outcome = one more label in views_labels(); another dataset = one row in
#          views_lake()
# Run:     Rscript scripts/22_views.R   (registers them and prints each view's size)
# Called by: tests, docs, dashboards, apps, ad-hoc analysis
# =============================================================================

#' Stop with a clear message if a layer has no data yet
#' @param cfg config list
#' @return invisible TRUE
views_check_lake <- function(cfg) {
  missing <- views_lake() |>
    filter(required, map_int(pmap(list(layer, dataset, by), \(l, d, b) lake_dates(cfg, l, d, b)), length) == 0)
  if (nrow(missing) > 0) {
    cli::cli_abort(c("No data yet for {str_flatten(missing$dataset, ', ')}.",
                     i = "Build the lake first: {.code Rscript scripts/run_rebuild.R}"))
  }
  invisible(TRUE)
}

#' Lake datasets that get a view; optional ones only when their step has run
#' @return tibble(view, layer, dataset, by, required)
views_lake <- function() {
  tribble(~view, ~layer, ~dataset, ~by, ~required,
          "events", "bronze", "events", "event_date", TRUE,
          "customer_day", "silver", "customer_day", "activity_date", TRUE,
          "features", "gold", "features", "snapshot_date", TRUE,
          "quality", "meta", "quality", "event_date", FALSE,
          "segments", "gold", "segments", "snapshot_date", FALSE,
          "revenue", "gold", "revenue", "snapshot_date", FALSE,
          "scores", "gold", "scores", "snapshot_date", FALSE)
}

#' Register every view on a connection
#' @param con DBI connection
#' @param cfg config list
#' @return invisible character vector of view names
views_register <- function(con, cfg) {
  views_check_lake(cfg)
  lake <- views_lake() |> filter(map_int(pmap(list(layer, dataset, by), \(l, d, b) lake_dates(cfg, l, d, b)), length) > 0)
  pwalk(lake, \(view, layer, dataset, by, ...) view_create(con, view, lake_tbl(con, cfg, layer, dataset, by)))

  tiers <- unlist(cfg$tiers)
  view_create(con, "calendar", gold_calendar(con, cfg))
  view_create(con, "tiers", copy_inline(con, tibble(tier_rank = seq_along(tiers), tier = tiers)))   # rank -> name
  if (!is.null(cfg$locations_file)) view_create(con, "locations", tbl(con, sql(glue_sql(   # stores (step 36)
    "SELECT * FROM read_csv({cfg$locations_file}, header = true)", .con = con))))
  view_create(con, "feature_catalog", tbl(con, sql(glue_sql(
    "SELECT * FROM read_csv({file.path(cfg$paths$meta, 'feature_catalog.csv')}, header = true)", .con = con))))
  view_create(con, "runs", tbl(con, sql(str_c("SELECT * FROM ", run_log_source(con, cfg)))))
  view_create(con, "labels", views_labels(con, cfg))
  view_create(con, "training_table",   # what was known on S, next to what happened afterwards
              inner_join(tbl(con, "features"), tbl(con, "labels"), by = c("snapshot_date", cfg$entity)))
  invisible(c(lake$view, "calendar", "tiers", if (!is.null(cfg$locations_file)) "locations", "feature_catalog", "runs", "labels", "training_table"))
}

#' Create or replace a view from a lazy table
#' @param con DBI connection; @param name view name; @param lazy dbplyr lazy table
#' @return invisible name
view_create <- function(con, name, lazy) {
  DBI::dbExecute(con, glue_sql("CREATE OR REPLACE VIEW {`name`} AS {DBI::SQL(dbplyr::sql_render(lazy))}", .con = con))
  invisible(name)
}

#' The labels: what happened after each snapshot date, for every horizon h in labels.horizons_days
#'
#' A label is "observed" only when the whole window (S, S + h] has been loaded. Until then it is
#' NULL, never 0, because "has not come back yet" is not "churned" (right-censoring).
#' @param con DBI connection with the features and customer_day views; @param cfg config list
#' @return lazy table: snapshot_date, the entity id, then label_{h}d_observed, churned_{h}d,
#'   revenue_next_{h}d per horizon
views_labels <- function(con, cfg) {
  horizons <- as.integer(unlist(cfg$labels$horizons_days))
  labels <- horizons |>
    map(\(h) {
      seen <- rlang::expr(snapshot_date + !!h <= last_day)   # the whole window is loaded
      in_window <- rlang::expr(activity_date <= snapshot_date + !!h)
      list(
        rlang::expr(as.integer(!!seen)),
        rlang::expr(if_else(!!seen, as.integer(sum(if_else(is_active == 1 & !!in_window, 1L, 0L, missing = 0L), na.rm = TRUE) == 0L), NA)),
        rlang::expr(if_else(!!seen, coalesce(sum(if_else(!!in_window, revenue, NA), na.rm = TRUE), 0L), NA))) |>
        set_names(str_c(c("label_", "churned_", "revenue_next_"), h, c("d_observed", "d", "d")))
    }) |>
    list_flatten()

  last_loaded <- tbl(con, "customer_day") |> summarise(last_day = max(activity_date, na.rm = TRUE))   # nothing after it is known
  entity <- rlang::sym(cfg$entity)
  future_days <- tbl(con, "customer_day") |> select(!!entity, activity_date, is_active, revenue)
  tbl(con, "features") |>
    select(snapshot_date, !!entity) |>
    mutate(window_end = snapshot_date + !!max(horizons)) |>
    # each entity's days after S, up to the longest horizon (none: it left)
    left_join(future_days, by = join_by(!!entity, snapshot_date < activity_date, window_end >= activity_date)) |>
    cross_join(last_loaded) |>
    group_by(snapshot_date, !!entity, last_day) |>
    summarise(!!!labels, .groups = "drop") |>
    select(-last_day)
}

#' Rows and columns of every registered view: what the lake holds right now
#' @param con DBI connection with the views registered
#' @return tibble(view, rows, columns)
views_summary <- function(con) {
  views <- c(views_lake()$view, "calendar", "tiers", "locations", "feature_catalog", "runs", "labels", "training_table")
  tibble(view = intersect(views, DBI::dbListTables(con))) |>
    mutate(rows = map_dbl(view, \(v) tbl(con, v) |> count() |> pull(n)),
           columns = map_int(view, \(v) length(colnames(tbl(con, v)))))
}
