# =============================================================================
# Step 21 · gold: the feature spec — config/features.csv -> one validated row per feature, each
# compiled to one SQL expression for sql/gold_features.sql.
# Inputs:    config/features.csv (name, group, family, column, windows, where, expression, description)
# Outputs:   a tibble, one row per feature, with its `sql`
# Called by: setup.R (spec_load at startup, so a bad spec fails fast), 21_gold.R, tests
#
# Families, one SQL template each. Inside aggregates the rows are the customer's silver days up to
# the snapshot date s.snapshot_date; {condition} is the window and/or the `where` event filter.
# =============================================================================
family_templates <- c(
  # windowed aggregates — over the last `w` days, or the whole history when windows is empty
  sum               = "coalesce(sum({column}) FILTER (WHERE {condition}), 0)",
  count_days        = "count(*) FILTER (WHERE {condition})",
  max               = "coalesce(max({column}) FILTER (WHERE {condition}), 0)",
  # state — the value on the last day up to the snapshot (arg_max: x of the row with the largest y)
  last_value        = "arg_max({column}, activity_date) FILTER (WHERE {condition})",
  # counters since an event — the event is the `where` filter; NULL means "never happened"
  days_since_last   = "s.snapshot_date - max(activity_date) FILTER (WHERE {condition})",
  days_since_first  = "s.snapshot_date - min(activity_date) FILTER (WHERE {condition})",
  count_since_last  = "count(*) FILTER (WHERE is_active = 1) - arg_max(active_days_so_far, activity_date) FILTER (WHERE {condition})",
  # calendar moments — `where` filters config/calendar.csv rows; planned dates are known in advance
  moment_active     = "(EXISTS (SELECT 1 FROM calendar c WHERE ({where}) AND s.snapshot_date BETWEEN c.start_date AND c.end_date))::INTEGER",
  days_since_moment = "s.snapshot_date - (SELECT max(c.start_date) FROM calendar c WHERE ({where}) AND c.start_date <= s.snapshot_date)",
  days_to_moment    = "(SELECT min(c.start_date) FROM calendar c WHERE ({where}) AND c.start_date > s.snapshot_date) - s.snapshot_date",
  # derived — an SQL expression over features defined earlier
  derived           = "{expression}"
)

family_kind <- c(sum = "aggregate", count_days = "aggregate", max = "aggregate", last_value = "aggregate",
                 days_since_last = "aggregate", days_since_first = "aggregate", count_since_last = "aggregate",
                 moment_active = "moment", days_since_moment = "moment", days_to_moment = "moment",
                 derived = "derived")

# Columns the `daily` CTE of sql/gold_features.sql adds to silver (change events, running counter)
daily_extra_columns <- c("tier_changed", "tier_up", "tier_down", "active_days_so_far")

#' Read, expand and validate the feature spec
#' @param cfg config list
#' @return tibble: name, group, family, kind, column, window, where, expression, description, sql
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
  raw |>
    mutate(window = str_split(coalesce(windows, ""), ";")) |>
    unnest_longer(window) |>
    mutate(window = as.integer(na_if(str_trim(window), "")),
           name = str_replace_all(name, fixed("{w}"), coalesce(as.character(window), "")),
           kind = unname(family_kind[family]), .after = family) |>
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
  daily_columns <- c(contract_columns(contract_load("customer_day"))$column, daily_extra_columns)
  needs_column <- c("sum", "max", "last_value")
  windowed <- c("sum", "count_days", "max")
  problems <- c(
    spec |> filter(!family %in% names(family_templates)) |>
      str_glue_data("{name}: unknown family '{family}' (use {str_flatten(names(family_templates), ', ')})"),
    spec |> filter(!group %in% names(cfg$features$groups)) |>
      str_glue_data("{name}: unknown group '{group}' (groups are listed in config features.groups)"),
    spec |> filter(family %in% needs_column, is.na(column)) |> str_glue_data("{name}: family {family} needs a column"),
    spec |> filter(!is.na(column), !column %in% daily_columns) |>
      str_glue_data("{name}: unknown column '{column}' (silver customer_day or {str_flatten(daily_extra_columns, ', ')})"),
    spec |> filter(!is.na(window), !family %in% windowed) |> str_glue_data("{name}: family {family} takes no window"),
    spec |> filter(family == "derived", is.na(expression)) |> str_glue_data("{name}: a derived feature needs an expression"),
    spec |> filter(family != "derived", !is.na(expression)) |> str_glue_data("{name}: only derived features take an expression"),
    spec |> filter(!str_detect(name, "^[a-z][a-z0-9_]*$")) |> str_glue_data("{name}: names are lower_snake_case"),
    spec |> count(name) |> filter(n > 1) |> str_glue_data("{name}: defined {n} times"))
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

#' Compile every feature to its SQL expression
#' @param spec validated, expanded spec
#' @return spec with a `sql` column, e.g. coalesce(sum(revenue) FILTER (WHERE activity_date > s.snapshot_date - 30), 0)
spec_compile <- function(spec) {
  spec |>
    mutate(
      condition = case_when(
        !is.na(window) & !is.na(where) ~ str_c("activity_date > s.snapshot_date - ", window, " AND (", where, ")"),
        !is.na(window) ~ str_c("activity_date > s.snapshot_date - ", window),
        !is.na(where) ~ str_c("(", where, ")"),
        .default = "true"),
      sql = pmap_chr(list(family, column, condition, where, expression),
                     \(family, column, condition, where, expression)
                       glue(family_templates[[family]], .na = "NULL"))) |>
    select(-condition)
}
