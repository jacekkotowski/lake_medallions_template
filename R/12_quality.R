# =============================================================================
# Step 12 · quality — soft data-quality checks on each day of bronze: volume, duplicates, bad
# amounts, missing values. A check warns; it never stops the run (the contracts in
# R/00_contracts.R are the hard gate). Results become the `quality` view, so a drop in volume or a
# rise in bad amounts shows up as a row, not as a strange number weeks later in a feature.
# Reads:   bronze events (the checked days plus quality.baseline_weeks weeks before them)
# Writes:  data/lake/meta/quality/event_date=YYYY-MM-DD/data_0.parquet
# Checks:  config/contracts/quality.yml before every write
# Config:  quality.baseline_weeks, quality.checks (each: metric, optional where, max | min | max_factor)
# Adapt:   a new check = one line in quality.checks; a metric is any dplyr summary over one day's
#          bronze rows, e.g. "n_distinct(campaign_id)" or "mean(if_else(amount > 10000, 1, 0))"
# Run:     Rscript scripts/12_quality.R [from [to]]   (or as part of run_rebuild / run_daily)
# Called by: step_quality() via the pipeline (R/00_pipeline.R); tests
# =============================================================================

#' Pipeline step "quality": check the bronze days of a date range
#' @param ctx pipeline context from `pipeline_context()`
#' @param date_from,date_to Date range, inclusive
#' @return tibble(date, rows) of the partitions written, or NULL when bronze has none of these days
step_quality <- function(ctx, date_from, date_to) {
  if (!any(between(lake_dates(ctx$cfg, "bronze", "events", "event_date"), as.Date(date_from), as.Date(date_to)))) {
    return(NULL)
  }
  quality_build(ctx$con, ctx$cfg, as.Date(date_from), as.Date(date_to))
}

#' Measure, judge and write the checks of a date range
#' @param con DBI connection; @param cfg config list
#' @param date_from,date_to Date range, inclusive
#' @return tibble(date, rows) of the partitions written
quality_build <- function(con, cfg, date_from, date_to) {
  lookback <- date_from - 7 * cfg$quality$baseline_weeks
  judged <- quality_metrics(con, cfg, lookback, date_to) |>
    quality_judge(cfg, date_from, date_to)

  warnings <- judged |> filter(status == "warn")
  if (nrow(warnings) > 0) {
    cli::cli_alert_warning(
      "{nrow(warnings)} data-quality warning{?s} in {date_from} .. {date_to}: {.val {unique(warnings$check)}}. See the {.code quality} view.")
  }
  DBI::dbWriteTable(con, "quality_rows", judged, temporary = TRUE, overwrite = TRUE)
  staged <- DBI::SQL("SELECT * FROM quality_rows")
  contract_check(con, staged, contract_load("quality"))
  lake_write(con, cfg, staged, "meta", "quality", "event_date", mode = "replace")
}

#' Every check's metric for every bronze day of a range, computed in DuckDB
#' @param con DBI connection; @param cfg config list
#' @param date_from,date_to Date range, inclusive
#' @return tibble(event_date, check, value), one row per day with events per check
quality_metrics <- function(con, cfg, date_from, date_to) {
  # the range goes into a view (hive partitions: only these days' folders are read), so each
  # query's SQL text depends only on the config and is rendered once (sql_once)
  db_temp_view(con, "quality_input", glue_sql(
    "SELECT * FROM {lake_scan(cfg, 'bronze', 'events', 'event_date', con)}
     WHERE event_date BETWEEN {date_from} AND {date_to}", .con = con))
  checks <- tibble(check = names(cfg$quality$checks),
                   metric = map_chr(cfg$quality$checks, "metric"),
                   where = map_chr(cfg$quality$checks, \(def) def$where %||% NA_character_))
  # checks over the same rows share one summarise(): all those without `where`, then one per `where`
  checks |>
    split(~ coalesce(where, "")) |>
    map(\(group) {
      query <- sql_once(list("quality", group), \() {
        bronze <- tbl(con, "quality_input")
        rows <- if (is.na(group$where[1])) bronze else filter(bronze, !!rlang::parse_expr(group$where[1]))
        metrics <- map(group$metric, \(m) rlang::expr(as.numeric(!!rlang::parse_expr(m)))) |> set_names(group$check)
        rows |> group_by(event_date) |> summarise(!!!metrics, .groups = "drop")
      })
      DBI::dbGetQuery(con, query) |> as_tibble()
    }) |>
    map(\(wide) pivot_longer(wide, -event_date, names_to = "check", values_to = "value")) |>
    list_rbind()
}

#' Judge each day's metrics: fixed limits, or the change against the same weekday in earlier weeks
#' @param metrics tibble from `quality_metrics()`, including the baseline weeks before date_from
#' @param cfg config list
#' @param date_from,date_to the days to judge
#' @return tibble(event_date, check, value, usual, change, rule, status)
quality_judge <- function(metrics, cfg, date_from, date_to) {
  weeks <- cfg$quality$baseline_weeks
  rules <- cfg$quality$checks |>
    # [["max"]], not $max: `$` partial-matches on lists, so def$max would return max_factor
    imap(\(def, name) tibble(check = name, max = def[["max"]] %||% NA_real_, min = def[["min"]] %||% NA_real_,
                             max_factor = def[["max_factor"]] %||% NA_real_)) |>
    list_rbind()
  # each value is part of the baseline of the same weekday 1..weeks weeks later
  usual <- metrics |>   # (in R, not SQL: median of the same weekday's earlier values)
    cross_join(tibble(weeks_later = seq_len(weeks))) |>
    mutate(event_date = event_date + 7 * weeks_later) |>
    summarise(usual = median(value, na.rm = TRUE), baseline_days = n(), .by = c(event_date, check))

  metrics |>
    filter(between(event_date, date_from, date_to)) |>
    left_join(usual, by = c("event_date", "check")) |>
    left_join(rules, by = "check") |>
    mutate(
      usual = if_else(is.na(max_factor), NA_real_, usual),
      change = value / usual - 1,
      rule = case_when(
        !is.na(max_factor) ~ str_c("within a factor ", max_factor, " of usual"),
        !is.na(max) & !is.na(min) ~ str_c("between ", min, " and ", max),
        !is.na(max) ~ str_c("<= ", max),
        !is.na(min) ~ str_c(">= ", min),
        .default = "none"),
      status = case_when(
        !is.na(max) & value > max ~ "warn",
        !is.na(min) & value < min ~ "warn",
        !is.na(max_factor) & coalesce(baseline_days, 0L) < weeks ~ "no_baseline",
        # a factor, so halving and doubling weigh the same: 50 and 200 are both a factor 2 from 100
        !is.na(max_factor) & (value > usual * max_factor | value < usual / max_factor) ~ "warn",
        .default = "ok")) |>
    select(event_date, check, value, usual, change, rule, status) |>
    arrange(event_date, check)
}
