# =============================================================================
# Step 41 · explore — the Shiny app's logic. DAX-style drill-down in dplyr: measures evaluated in
# a filter context.
# A measure is a summary expression (config explore.measures). The filter context is the list of
# values picked so far along config explore.hierarchy; drill() filters by them and summarises the
# measures by the next level. A brushed group of ids (explore.id) is one more filter:
# compare_selection() gives the measures for the group and for the rest of the context.
# On a dbplyr table it all runs in DuckDB; only the summaries and the scatter points are collected.
#   drill(tbl(con, "training_table"), list(), cfg)                  # by tier
#   drill(tbl(con, "training_table"), list(tier = "plus"), cfg)     # by segment within "plus"
# Inputs:    a table with the hierarchy, id, scatter and measure columns; cfg$explore
# Outputs:   tibbles: one row per member of the next level / per group / per scatter point
# Called by: apps/explore/explore.qmd; tests
# =============================================================================

#' The measures of config explore.measures, as expressions
#' @param cfg config list
#' @return named list of expressions
explore_measures <- function(cfg) {
  map(cfg$explore$measures, rlang::parse_expr)
}

#' The hierarchy level below the values picked so far
#' @param picked named list, hierarchy column -> picked value, top first
#' @param cfg config list
#' @return character, a column name
drill_level <- function(picked, cfg) {
  unlist(cfg$explore$hierarchy)[length(picked) + 1]
}

#' Keep the rows inside the filter context
#' @param data a data frame or dbplyr table
#' @param picked named list, hierarchy column -> picked value, top first
#' @return data, filtered
explore_filter <- function(data, picked) {
  reduce2(names(picked), picked, \(d, col, value) filter(d, .data[[col]] == value), .init = data)
}

#' Summarise the measures by the next level, within the picked values
#' @param data a data frame or dbplyr table
#' @param picked named list, hierarchy column -> picked value, top first
#' @param cfg config list
#' @return tibble: the level column plus one column per measure
drill <- function(data, picked, cfg) {
  level <- drill_level(picked, cfg)
  explore_filter(data, picked) |>
    group_by(across(all_of(level))) |>
    summarise(!!!explore_measures(cfg), .groups = "drop") |>
    collect()
}

#' The scatter points: one row per id in the filter context, the largest by y_axis first
#' @param data a data frame or dbplyr table
#' @param picked named list, hierarchy column -> picked value, top first
#' @param cfg config list
#' @return tibble: id, the next level, scatter x_axis and y_axis; at most explore.scatter.max_points rows
explore_points <- function(data, picked, cfg) {
  s <- cfg$explore$scatter
  explore_filter(data, picked) |>
    select(all_of(unique(c(cfg$explore$id, drill_level(picked, cfg), s$x_axis, s$y_axis)))) |>
    slice_max(.data[[s$y_axis]], n = s$max_points, with_ties = FALSE) |>
    collect()
}

#' The measures for a brushed group of ids and for the rest of the filter context
#' @param data a data frame or dbplyr table
#' @param picked named list, hierarchy column -> picked value, top first
#' @param selected the brushed ids, same type as the id column
#' @param cfg config list
#' @return tibble: group ("selected", "rest") plus one column per measure
compare_selection <- function(data, picked, selected, cfg) {
  id <- cfg$explore$id
  explore_filter(data, picked) |>
    mutate(group = if_else(.data[[id]] %in% !!selected, "selected", "rest")) |>
    group_by(group) |>
    summarise(!!!explore_measures(cfg), .groups = "drop") |>
    collect() |>
    arrange(desc(group))
}
