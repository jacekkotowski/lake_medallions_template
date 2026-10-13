# =============================================================================
# Step 21 · gold — aggregation 2: customer x day -> customer x snapshot date (behavioural features).
# A snapshot is a pure function of silver up to its date: building it twice gives the same rows,
# and building it later (when more days exist) gives the same rows too. That is why there is no
# state table and no separate "daily" code path.
# Five dplyr stages on lazy tables, compiled by dbplyr into one query that DuckDB runs:
#   gold_daily()  ->  gold_aggregate()  [+ gold_moments()]  ->  gold_population()  ->  gold_derive()
# Reads:   silver customer_day; config/calendar.csv; the compiled spec (R/21_features_spec.R)
# Writes:  data/lake/gold/features/snapshot_date=YYYY-MM-DD/data_0.parquet,
#          data/_meta/features_compiled.sql, data/_meta/feature_catalog.csv
# Checks:  the query binds (names the broken feature); config/contracts/features.yml
# Config:  snapshots.cadence, snapshots.max_days_inactive; config/features.csv; config/calendar.csv
# Adapt:   a new feature = one row in config/features.csv (skill add-feature)
# Run:     Rscript scripts/21_gold.R [from [to]]        (or as part of run_rebuild / run_daily)
# Called by: step_gold() via the pipeline (R/00_pipeline.R); tests; docs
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
  gold_prepare(con, cfg, snapshots)
  key <- list("gold", cfg$entity, spec$name, spec$kind, spec$code, cfg$snapshots$max_days_inactive, cfg$calendar_file)
  query <- tryCatch(sql_once(key, \() gold_features(con, cfg, spec)),
                    error = \(e) NULL)   # a feature that cannot even be translated: gold_check names it
  gold_check(con, cfg, spec, query)
  gold_write_catalog(cfg, spec, query)

  staged <- db_stage(con, "gold_rows", query)
  contract_check(con, staged, contract_load("features"), more_columns = spec$name)
  lake_write(con, cfg, staged, "gold", "features", "snapshot_date", mode = "replace")
}

#' Hand the snapshot dates to the gold query: a temporary table of dates, and a view of the silver
#' days up to the last of them (a partition filter: later days' folders are not read)
#' @param con DBI connection; @param cfg config list; @param snapshots Date vector
#' @return invisible NULL
gold_prepare <- function(con, cfg, snapshots) {
  DBI::dbWriteTable(con, "gold_snapshots", tibble(snapshot_date = as.Date(snapshots)), temporary = TRUE, overwrite = TRUE)
  db_temp_view(con, "gold_silver", glue_sql(
    "SELECT * FROM {lake_scan(cfg, 'silver', 'customer_day', 'activity_date', con)}
     WHERE activity_date <= {max(as.Date(snapshots))}", .con = con))
}

#' The whole gold chain, as one lazy query over the dates set by `gold_prepare()`
#' @param con DBI connection; @param cfg config list; @param spec compiled spec
#' @return lazy table: snapshot_date, the entity id and one column per feature, in spec order
gold_features <- function(con, cfg, spec) {
  snaps <- tbl(con, "gold_snapshots")
  tbl(con, "gold_silver") |>
    gold_daily(cfg$entity) |>
    gold_aggregate(snaps, spec, cfg$entity) |>
    left_join(gold_moments(snaps, gold_calendar(con, cfg), spec), by = "snapshot_date") |>
    gold_population(cfg) |>
    gold_derive(spec) |>
    select(snapshot_date, all_of(cfg$entity), all_of(spec$name))
}

#' Stage 1 · daily: silver plus day-level change events, which need the previous day
#'
#' lag() looks at the customer's previous silver day, so it only ever looks back. The running
#' count of active days serves the count_since_last family.
#' @param silver silver customer_day (lazy); @param entity the entity id column (config/domain.yml)
#' @return lazy table, one row per entity per day
gold_daily <- function(silver, entity) {
  silver |>
    group_by(!!rlang::sym(entity)) |>
    window_order(activity_date) |>                    # LAG(...) OVER (PARTITION BY <entity> ORDER BY activity_date)
    mutate(tier_changed = coalesce(as.integer(tier_rank_eod != lag(tier_rank_eod)), 0L),
           tier_up      = coalesce(as.integer(tier_rank_eod >  lag(tier_rank_eod)), 0L),
           tier_down    = coalesce(as.integer(tier_rank_eod <  lag(tier_rank_eod)), 0L),
           active_days_so_far = as.integer(cumsum(is_active))) |>
    ungroup()
}

#' Stage 2 · aggregate: every behavioural feature is one summary over the days up to the snapshot
#' @param daily lazy table from `gold_daily()`; @param snaps lazy table of snapshot dates
#' @param spec compiled spec; @param entity the entity id column
#' @return lazy table, one row per snapshot x entity with history up to it
gold_aggregate <- function(daily, snaps, spec, entity) {
  features <- spec_exprs(spec, "aggregate")
  snaps |>
    inner_join(daily, by = join_by(snapshot_date >= activity_date)) |>   # THE leakage guard: nothing after S
    group_by(snapshot_date, !!rlang::sym(entity)) |>
    summarise(first_active_date = min(if_else(is_active == 1, activity_date, NA), na.rm = TRUE),   # for the population
              last_active_date  = max(if_else(is_active == 1, activity_date, NA), na.rm = TRUE),
              !!!features, .groups = "drop")
}

#' Calendar features: the same for every customer on a snapshot date (planned dates are known)
#' @param snaps lazy table of snapshot dates; @param calendar lazy calendar table; @param spec compiled spec
#' @return lazy table, one row per snapshot date
gold_moments <- function(snaps, calendar, spec) {
  moments <- spec_exprs(spec, "moment")
  if (length(moments) == 0) return(snaps)
  snaps |>
    cross_join(calendar) |>
    group_by(snapshot_date) |>
    summarise(!!!moments, .groups = "drop")
}

#' Stage 3 · population: who gets a row on S — active at least once by S, and recently enough
#' @param features lazy table; @param cfg config list
#' @return lazy table, fewer rows
gold_population <- function(features, cfg) {
  features |>
    filter(!is.na(first_active_date),
           snapshot_date - last_active_date <= !!cfg$snapshots$max_days_inactive)
}

#' Stage 4 · derive: features computed from features (a derived feature may use any to its left)
#' @param features lazy table; @param spec compiled spec
#' @return lazy table, same rows plus the derived columns
gold_derive <- function(features, spec) {
  features |> mutate(!!!spec_exprs(spec, "derived"))
}

#' The compiled features of one kind, as named expressions
#' @param spec compiled spec; @param kind "aggregate", "moment" or "derived"
#' @return named list of expressions
spec_exprs <- function(spec, kind) {
  rows <- spec[spec$kind == kind, ]
  map(rows$code, rlang::parse_expr) |> set_names(rows$name)
}

#' config/calendar.csv as a lazy table
#' @param con DBI connection; @param cfg config list
#' @return lazy table
gold_calendar <- function(con, cfg) {
  tbl(con, sql(glue_sql("SELECT * FROM read_csv({cfg$calendar_file}, header = true,
                         types = {{'start_date': 'DATE', 'end_date': 'DATE'}})", .con = con)))
}

#' Check that the gold query binds; if not, name the feature that breaks it
#'
#' EXPLAIN binds every column and function without running anything. On failure: each aggregate and
#' calendar feature is tried alone (one expression: quick to render), then each derived feature on
#' top of a view of all the others (so it can resolve its inputs).
#' @param con,cfg,spec see `gold_build()` (after `gold_prepare()`)
#' @param query the rendered full query, or NULL if it could not be rendered
#' @return invisible TRUE, or aborts with class "spec_error"
gold_check <- function(con, cfg, spec, query) {
  explain <- \(q) tryCatch({ DBI::dbGetQuery(con, str_c("EXPLAIN ", q)); TRUE }, error = \(e) conditionMessage(e))
  if (!is.null(query) && isTRUE(explain(query))) return(invisible(TRUE))
  binds <- \(lazy) tryCatch(explain(dbplyr::sql_render(lazy())), error = \(e) conditionMessage(e))

  base <- spec |> filter(kind != "derived")
  base_query <- tryCatch(dbplyr::sql_render(gold_features(con, cfg, base)), error = \(e) NULL)
  base_ok <- !is.null(base_query) && isTRUE(explain(base_query))
  if (base_ok) db_temp_view(con, "gold_check_base", DBI::SQL(base_query))
  results <- base |>
    mutate(result = map(name, \(n) if (base_ok) TRUE else binds(\() gold_features(con, cfg, filter(spec, name == n)))))
  if (base_ok) {
    # derived features in order, each on top of the ones before it that passed (a for loop: each
    # test depends on the previous results)
    passed <- spec[0, ]
    for (n in spec$name[spec$kind == "derived"]) {
      trial <- bind_rows(passed, filter(spec, name == n))
      result <- binds(\() tbl(con, "gold_check_base") |> gold_derive(trial))
      if (isTRUE(result)) passed <- trial
      results <- bind_rows(results, tibble(name = n, result = list(result)))
    }
  }
  problems <- results |>
    filter(!map_lgl(result, isTRUE)) |>
    mutate(problem = str_c(name, ": ", map_chr(result, \(r) str_squish(str_extract(r, "^[^\n]*\n?[^\n]*"))))) |>
    pull(problem)
  spec_abort(if (length(problems)) problems else "the assembled query does not bind; see data/_meta/features_compiled.sql")
}

#' Write the compiled query and the expanded feature catalog next to the lake
#' @param cfg config list; @param spec compiled spec; @param query the assembled gold SQL
#' @return invisible paths
gold_write_catalog <- function(cfg, spec, query) {
  sql_path <- meta_write_sql(cfg, "features_compiled.sql", query, "R/21_gold.R from config/features.csv")
  csv_path <- file.path(cfg$paths$meta, "feature_catalog.csv")
  spec |>
    mutate(group = factor(group, levels = names(cfg$features$groups)),
           question = unlist(cfg$features$groups)[as.character(group)], .after = group) |>
    write_csv(csv_path, na = "")
  invisible(c(sql_path, csv_path))
}
