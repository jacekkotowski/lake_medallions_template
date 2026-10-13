# =============================================================================
# Step 21 · gold: the feature spec — config/features.csv -> one validated row per feature, each
# compiled to one dplyr expression (as text, in column `code`) that R/21_gold.R evaluates.
# Inputs:    config/features.csv (name, group, family, column, windows, where, expression, description)
#            `where` and `expression` are dplyr code: is_active == 1, na_if(x, 0), case_when(...)
# Outputs:   a tibble, one row per feature, with its `code`
# Called by: setup.R (spec_load at startup, so a bad spec fails fast), 21_gold.R, tests, docs
#
# Inside an aggregate the rows are the customer's silver days up to the snapshot date; `cond` is
# the window (activity_date > snapshot_date - w) and/or the `where` filter.
# =============================================================================

#' How each family is computed: a dplyr code template, and the kind of step that evaluates it
#'
#' In a template, {only(x)} means "x on the days matching the condition, NULL on the others" (all
#' days when there is no condition): an aggregate over it ignores the other days.
#' Every aggregate says na.rm = TRUE. SQL skips NULLs anyway, so the result is the same, but without
#' it dbplyr runs a warning check per aggregate that made rendering the gold query ~30x slower.
#' @return tibble(family, kind, template, meaning)
feature_families <- function() {
  tribble(
    ~family,             ~kind,       ~template,                                                  ~meaning,
    "sum",               "aggregate", "coalesce(sum({only(column)}, na.rm = TRUE), 0L)",           "sum of a column over the matching days (0 if none)",
    "count_days",        "aggregate", "{count(cond)}",                                             "number of matching days",
    "max",               "aggregate", "coalesce(max({only(column)}, na.rm = TRUE), 0L)",           "largest value of a column on the matching days (0 if none)",
    "last_value",        "aggregate", "arg_max({column}, {only('activity_date')})",               "the column on the last matching day (state)",
    "days_since_last",   "aggregate", "snapshot_date - max({only('activity_date')}, na.rm = TRUE)", "days since the last matching day (NULL = never)",
    "days_since_first",  "aggregate", "snapshot_date - min({only('activity_date')}, na.rm = TRUE)", "days since the first matching day (NULL = never)",
    "count_since_last",  "aggregate", "{count('is_active == 1')} - arg_max(active_days_so_far, {only('activity_date')})",
                                                                                                 "active days after the last matching day (NULL = never)",
    "moment_active",     "moment",    "as.integer({count(str_c('(', where, ') & between(snapshot_date, start_date, end_date)'))} > 0L)",
                                                                                                 "1 when a matching calendar moment runs on the snapshot date",
    "days_since_moment", "moment",    "snapshot_date - max(if_else(({where}) & start_date <= snapshot_date, start_date, NA), na.rm = TRUE)",
                                                                                                 "days since the latest matching moment started",
    "days_to_moment",    "moment",    "min(if_else(({where}) & start_date > snapshot_date, start_date, NA), na.rm = TRUE) - snapshot_date",
                                                                                                 "days until the next matching moment starts (planned dates are known)",
    "derived",           "derived",   "{expression}",                                             "a dplyr expression over features defined earlier")
}

# Columns R/21_gold.R adds to silver before aggregating (change events, running counter)
daily_extra_columns <- c("tier_changed", "tier_up", "tier_down", "active_days_so_far")

#' Read, expand, validate and compile the feature spec
#' @param cfg config list
#' @return tibble: name, group, family, kind, column, window, where, expression, description, code
spec_load <- function(cfg) {
  raw <- read_csv(cfg$features$spec_file, col_types = cols(.default = col_character()), na = "")
  spec_validate_raw(raw, cfg)
  spec <- spec_expand(raw)
  spec_validate(spec, cfg)
  spec_compile(spec)
}

#' One row per feature: `{w}` in the name expands over the `;`-separated windows
#' @param raw spec as read from the CSV
#' @return tibble with an integer `window` (NA = whole history)
spec_expand <- function(raw) {
  kinds <- feature_families() |> select(family, kind)
  raw |>
    mutate(window = str_split(coalesce(windows, ""), ";")) |>
    unnest_longer(window) |>
    mutate(window = as.integer(na_if(str_trim(window), "")),
           name = str_replace_all(name, fixed("{w}"), coalesce(as.character(window), ""))) |>
    left_join(kinds, by = "family") |>
    relocate(kind, .after = family) |>
    select(-windows)
}

#' Problems that must be caught before expanding (windows must be numbers)
#' @param raw spec as read; @param cfg config list
#' @return invisible TRUE, or aborts with class "spec_error"
spec_validate_raw <- function(raw, cfg) {
  needed <- c("name", "group", "family", "column", "windows", "where", "expression", "description")
  problems <- c(
    str_c("missing spec column ", setdiff(needed, names(raw))),
    raw |> filter(!is.na(windows), !str_detect(windows, "^\\d+(;\\d+)*$")) |>
      str_glue_data("{name}: windows must be whole numbers separated by ';', not '{windows}'"))
  spec_abort(problems)
}

#' Check every feature; report all problems at once
#' @param spec expanded spec; @param cfg config list
#' @return invisible TRUE, or aborts with class "spec_error"
spec_validate <- function(spec, cfg) {
  families <- feature_families()
  daily_columns <- c(contract_columns(contract_load("customer_day"))$column, daily_extra_columns)
  calendar_columns <- names(read_csv(cfg$calendar_file, n_max = 0, show_col_types = FALSE))
  needs_column <- c("sum", "max", "last_value")
  windowed <- c("sum", "count_days", "max")
  # the names each feature may use: silver days, calendar rows, or features computed before it
  # (derived features are computed last, so they see every aggregate and calendar feature, and the
  # derived features to their left)
  allowed <- \(kind, i) switch(kind, aggregate = daily_columns, moment = c(calendar_columns, "snapshot_date"),
                               derived = c(spec$name[spec$kind != "derived"], spec$name[seq_len(i - 1)]),
                               character())
  code_problems <- if (all(spec$family %in% families$family)) spec |>
    mutate(i = row_number()) |>
    pmap(\(name, kind, where, expression, i, ...) {
      map(c(where = where, expression = expression) |> discard(is.na), \(text) {
        code <- tryCatch(rlang::parse_expr(text), error = \(e) NULL)
        if (is.null(code)) return(str_glue("{name}: cannot read `{text}` as R code"))
        if ("=" %in% all.names(code)) return(str_glue("{name}: `{text}` uses `=`; compare with `==` (dplyr, not SQL)"))
        unknown <- setdiff(all.vars(code), allowed(kind, i))
        if (length(unknown)) str_glue("{name}: unknown name{if (length(unknown) > 1) 's' else ''} {str_flatten(unknown, ', ')} in `{text}`")
      }) |> compact() |> unlist()
    }) |>
    unlist()
  problems <- c(
    spec |> filter(!family %in% families$family) |>
      str_glue_data("{name}: unknown family '{family}' (use {str_flatten(families$family, ', ')})"),
    spec |> filter(!group %in% names(cfg$features$groups)) |>
      str_glue_data("{name}: unknown group '{group}' (groups are listed in config features.groups)"),
    spec |> filter(family %in% needs_column, is.na(column)) |> str_glue_data("{name}: family {family} needs a column"),
    spec |> filter(!is.na(column), !column %in% daily_columns) |>
      str_glue_data("{name}: unknown column '{column}' (silver customer_day or {str_flatten(daily_extra_columns, ', ')})"),
    spec |> filter(!is.na(window), !family %in% windowed) |> str_glue_data("{name}: family {family} takes no window"),
    spec |> filter(family == "derived", is.na(expression)) |> str_glue_data("{name}: a derived feature needs an expression"),
    spec |> filter(family != "derived", !is.na(expression)) |> str_glue_data("{name}: only derived features take an expression"),
    spec |> filter(kind == "moment", is.na(where)) |> str_glue_data("{name}: a calendar feature needs a where on calendar rows"),
    spec |> filter(!str_detect(name, "^[a-z][a-z0-9_]*$")) |> str_glue_data("{name}: names are lower_snake_case"),
    spec |> count(name) |> filter(n > 1) |> str_glue_data("{name}: defined {n} times"),
    code_problems)
  spec_abort(problems)
}

#' Abort with every problem listed, or return invisibly
#' @param problems character vector (empty = fine)
#' @return invisible TRUE
spec_abort <- function(problems) {
  if (length(problems) == 0) return(invisible(TRUE))
  cli::cli_abort(c("config/features.csv: {length(problems)} problem{?s}",
                   set_names(str_replace_all(problems, c("\\{" = "{{", "\\}" = "}}")), "x")),
                 class = "spec_error", problems = problems)
}

#' Compile every feature to its dplyr expression
#' @param spec validated, expanded spec
#' @return spec with a `code` column, e.g.
#'   coalesce(sum(if_else(activity_date > snapshot_date - 30L, revenue, NA)), 0L)
spec_compile <- function(spec) {
  templates <- deframe(select(feature_families(), family, template))
  spec |>
    mutate(code = pmap_chr(list(family, column, window, where, expression), \(family, column, window, where, expression) {
      cond <- c(if (!is.na(window)) str_c("activity_date > snapshot_date - ", window, "L"),
                if (!is.na(where) && family %in% c("sum", "count_days", "max", "last_value", "days_since_last",
                                                   "days_since_first", "count_since_last")) str_c("(", where, ")")) |>
        str_flatten(" & ")
      # x on the matching days only: an aggregate over it ignores the other days
      only <- \(x) if (cond == "") x else str_c("if_else(", cond, ", ", x, ", NA)")
      # number of days matching a condition (all days: n())
      count <- \(condition) if (condition == "") "n()" else str_c("as.integer64(sum(if_else(", condition, ", 1L, 0L, missing = 0L), na.rm = TRUE))")
      as.character(glue(templates[[family]]))
    }))
}
