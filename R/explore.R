# =============================================================================
# explore.R — DAX-style drill-down in dplyr: measures evaluated in a filter context.
# A measure is a summary expression (config explore.measures). The filter context is the list of
# values picked so far along config explore.hierarchy; drill() filters by them and summarises the
# measures by the next level. On a dbplyr table it all runs in DuckDB; only the summary is collected.
#   drill(tbl(con, "training_table"), list(), cfg)                  # by tier
#   drill(tbl(con, "training_table"), list(tier = "plus"), cfg)     # by segment within "plus"
# Inputs:    a table with the hierarchy and measure columns; cfg$explore
# Outputs:   a tibble, one row per member of the next level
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

#' Summarise the measures by the next level, within the picked values
#' @param data a data frame or dbplyr table
#' @param picked named list, hierarchy column -> picked value, top first
#' @param cfg config list
#' @return tibble: the level column plus one column per measure
drill <- function(data, picked, cfg) {
  level <- drill_level(picked, cfg)
  reduce2(names(picked), picked, \(d, col, value) filter(d, .data[[col]] == value), .init = data) |>
    group_by(across(all_of(level))) |>
    summarise(!!!explore_measures(cfg), .groups = "drop") |>
    collect()
}
