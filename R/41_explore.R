# =============================================================================
# Step 41 · explore — the Shiny app's logic. DAX-style drill-down in dplyr: measures evaluated in
# a filter context.
# A measure is a summary expression (explore.measures). The user orders some dimensions
# (explore.dimensions) into a hierarchy; the entity is always its last level. The filter context
# is the list of values picked so far along it; drill() filters by them and summarises the
# measures by the next level, explore_trend() gives a measure over the snapshots for the context
# and some of its members, and a brushed group of entity ids is one more filter
# (compare_selection()). On a dbplyr table it all runs in DuckDB; only summaries are collected.
#   data <- explore_data(con, cfg)
#   drill(filter(data, snapshot_date == S), list(), c("tier", "city"), cfg)          # by tier
#   drill(filter(data, snapshot_date == S), list(tier = "plus"), c("tier", "city"), cfg)
# Reads:     views features, tiers, and segments / scores / revenue / locations / labels when present
# Writes:    nothing
# Checks:    none; a dimension or measure whose columns the table lacks is left out
# Config:    explore in config/domain.yml (dimensions, derived, measures, scatter axes) and
#            config/config.yml (port, top_n, trend_members, max_points)
# Adapt:     a new dimension or measure = one line in config/domain.yml explore:
# Run:       Rscript scripts/41_explore.R
# Called by: apps/explore/explore.qmd; tests
# =============================================================================

#' The app's table: features, one row per entity and snapshot, with every view that adds a dimension
#' or a measure (left joins, so entities without a score or a store stay), plus the derived dimensions
#' @param con DBI connection with the views registered
#' @param cfg config list
#' @return lazy table
explore_data <- function(con, cfg) {
  key <- c("snapshot_date", cfg$entity)
  has <- \(view) DBI::dbExistsTable(con, view)
  data <- tbl(con, "features") |> left_join(tbl(con, "tiers"), by = "tier_rank")   # tier names
  if (has("labels"))   data <- left_join(data, tbl(con, "labels"), by = key)
  if (has("segments")) data <- left_join(data, select(tbl(con, "segments"), all_of(key), segment_name), by = key)
  if (has("scores"))   data <- left_join(data, select(tbl(con, "scores"), all_of(key), p_churn, contact), by = key)
  if (has("revenue"))  data <- left_join(data, tbl(con, "revenue"), by = key)
  if (has("locations")) data <- left_join(data, select(tbl(con, "locations"), store = store_id, store_name, city), by = "store")
  derived <- map(cfg$explore$derived, rlang::parse_expr)
  derived <- derived[map_lgl(derived, \(e) all(all.vars(e) %in% colnames(data)))]
  mutate(data, !!!derived)
}

#' The dimensions of explore.dimensions that the table has, in config order
#' @param data a data frame or dbplyr table
#' @param cfg config list
#' @return character
explore_dimensions <- function(data, cfg) {
  intersect(unlist(cfg$explore$dimensions), colnames(data))
}

#' The measures of explore.measures, as expressions; with `data`, only those it can compute
#' @param cfg config list
#' @param data a data frame or dbplyr table, or NULL for every measure
#' @return named list of expressions
explore_measures <- function(cfg, data = NULL) {
  m <- map(cfg$explore$measures, rlang::parse_expr)
  if (is.null(data)) return(m)
  m[map_lgl(m, \(e) all(all.vars(e) %in% colnames(data)))]
}

#' The drill path: the chosen dimensions, then the entity
#' @param dims character, the chosen dimensions in order
#' @param cfg config list
#' @return character
explore_hierarchy <- function(dims, cfg) {
  unique(c(setdiff(dims, cfg$entity), cfg$entity))
}

#' The hierarchy level below the values picked so far
#' @param picked named list, hierarchy column -> picked value, top first
#' @param hierarchy character, the drill path (`explore_hierarchy()`)
#' @return character, a column name (NA below the entity)
drill_level <- function(picked, hierarchy) {
  hierarchy[length(picked) + 1]
}

#' Keep the rows inside the filter context
#' @param data a data frame or dbplyr table
#' @param picked named list, hierarchy column -> picked value, top first
#' @return data, filtered
explore_filter <- function(data, picked) {
  reduce2(names(picked), picked, \(d, col, value) filter(d, .data[[col]] == value), .init = data)
}

#' Summarise the measures by the next level, within the picked values
#' @param data a data frame or dbplyr table (one snapshot)
#' @param picked named list, hierarchy column -> picked value, top first
#' @param hierarchy character, the drill path
#' @param cfg config list
#' @return tibble: the level column plus one column per measure
drill <- function(data, picked, hierarchy, cfg) {
  level <- drill_level(picked, hierarchy)
  explore_filter(data, picked) |>
    group_by(across(all_of(level))) |>
    summarise(!!!explore_measures(cfg, data), .groups = "drop") |>
    collect()
}

#' One measure over the snapshots: for the whole context and for some members of the next level
#' @param data a data frame or dbplyr table (every snapshot)
#' @param picked named list, hierarchy column -> picked value, top first
#' @param hierarchy character, the drill path
#' @param measure name of a measure in explore.measures
#' @param members values of the next level to draw a line for
#' @param cfg config list
#' @return tibble(snapshot_date, member, value); member "All" for the context, else character
explore_trend <- function(data, picked, hierarchy, measure, members, cfg) {
  level <- drill_level(picked, hierarchy)
  m <- explore_measures(cfg)[measure]
  names(m) <- "value"
  context <- explore_filter(data, picked)
  total <- context |> group_by(snapshot_date) |> summarise(!!!m, .groups = "drop") |>
    collect() |> mutate(member = "All")
  parts <- context |> filter(.data[[level]] %in% !!members) |>
    group_by(snapshot_date, member = .data[[level]]) |> summarise(!!!m, .groups = "drop") |>
    collect() |> mutate(member = as.character(member))
  bind_rows(total, parts) |> mutate(value = as.numeric(value)) |> arrange(member, snapshot_date)
}

#' The scatter points: one row per id in the filter context, the largest by y_axis first
#' @param data a data frame or dbplyr table (one snapshot)
#' @param picked named list, hierarchy column -> picked value, top first
#' @param hierarchy character, the drill path
#' @param cfg config list
#' @return tibble: id, the next level, scatter x_axis and y_axis; at most explore.scatter.max_points rows
explore_points <- function(data, picked, hierarchy, cfg) {
  s <- cfg$explore$scatter
  explore_filter(data, picked) |>
    select(all_of(unique(c(cfg$entity, drill_level(picked, hierarchy), s$x_axis, s$y_axis)))) |>
    slice_max(.data[[s$y_axis]], n = s$max_points, with_ties = FALSE) |>
    collect()
}

#' The measures for a brushed group of ids and for the rest of the filter context
#' @param data a data frame or dbplyr table (one snapshot)
#' @param picked named list, hierarchy column -> picked value, top first
#' @param selected the brushed ids, same type as the id column
#' @param cfg config list
#' @return tibble: group ("selected", "rest") plus one column per measure
compare_selection <- function(data, picked, selected, cfg) {
  id <- cfg$entity
  explore_filter(data, picked) |>
    mutate(group = if_else(.data[[id]] %in% !!selected, "selected", "rest")) |>
    group_by(group) |>
    summarise(!!!explore_measures(cfg, data), .groups = "drop") |>
    collect() |>
    arrange(desc(group))
}
