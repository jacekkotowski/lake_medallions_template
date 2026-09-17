# =============================================================================
# 08_quality_checks.R — contracts and run-time sanity checks (plan §9).
# A contract is config/contracts/<name>.yml:
#   key: [col, ...]                      # unique together
#   columns_from: other_contract         # optional: inherit its columns (minus exclude_columns)
#   extra_columns: true                  # optional: columns not listed are allowed (spec-generated)
#   columns:
#     col: {type: BIGINT, nullable: false, min: 0, max: 23, allowed: [0, 1]}
# =============================================================================

#' Load a YAML contract
#' @param contract_name file name without extension, e.g. "bronze_fact_hourly"
#' @return list(dataset, key, columns, ...)
contract_load <- function(contract_name) {
  path <- here::here("config", "contracts", paste0(contract_name, ".yml"))
  if (!file.exists(path)) rlang::abort(glue::glue("no contract file {path}"), class = "rd_contract_missing")
  contract <- yaml::read_yaml(path)
  if (!is.null(contract$columns_from)) {
    # inherit another contract's columns (e.g. gold backward carries every silver column)
    base <- contract_load(contract$columns_from)$columns
    base <- base[setdiff(names(base), unlist(contract$exclude_columns))]
    contract$columns <- c(base, contract$columns[setdiff(names(contract$columns), names(base))])
  }
  if (!length(contract$columns)) {
    rlang::abort(glue::glue("contract '{contract_name}' has no columns yet"), class = "rd_contract_missing")
  }
  contract
}

#' SELECT that casts contract columns to their DuckDB types
#' @param con DuckDB connection
#' @param contract loaded contract
#' @param from relation name to select from, or NULL for a typed empty relation (LIMIT 0)
#' @param columns subset of contract columns (default all, in contract order)
#' @return DBI::SQL SELECT
contract_select <- function(con, contract, from = NULL, columns = names(contract$columns)) {
  types <- purrr::map_chr(contract$columns[columns], "type")
  stopifnot(all(grepl("^[A-Z]+$", types)))   # types are spliced as SQL keywords
  cols <- purrr::imap_chr(types, function(type, col) {
    src <- if (is.null(from)) DBI::SQL("NULL") else DBI::dbQuoteIdentifier(con, col)
    glue::glue_sql("CAST({src} AS {DBI::SQL(type)}) AS {`col`}", .con = con)
  })
  if (is.null(from)) {
    glue::glue_sql("SELECT {DBI::SQL(cols)*} LIMIT 0", .con = con)
  } else {
    glue::glue_sql("SELECT {DBI::SQL(cols)*} FROM {`from`}", .con = con)
  }
}

#' Violation-count fragments for contract_profile.sql, one per rule in the contract
#' @param con DuckDB connection
#' @param contract loaded contract
#' @param present columns present in the relation (rules for missing columns are skipped)
#' @return named list: rule name -> DBI::SQL fragment
contract_rules <- function(con, contract, present) {
  rules <- list()
  for (col in intersect(names(contract$columns), present)) {
    spec <- contract$columns[[col]]
    add <- function(rule, condition) {
      nm <- paste0(col, "__", rule)
      rules[[nm]] <<- glue::glue_sql("count(*) FILTER (WHERE {condition}) AS {`nm`}", .con = con)
    }
    if (isFALSE(spec$nullable)) add("null", glue::glue_sql("{`col`} IS NULL", .con = con))
    if (!is.null(spec$min)) add("below_min", glue::glue_sql("{`col`} < {spec$min}", .con = con))
    if (!is.null(spec$max)) add("above_max", glue::glue_sql("{`col`} > {spec$max}", .con = con))
    if (!is.null(spec$allowed)) {
      add("not_allowed", glue::glue_sql("{`col`} NOT IN ({unlist(spec$allowed)*})", .con = con))
    }
  }
  rules
}

#' Check a relation against a YAML contract (columns, types, nullability, key uniqueness, ranges)
#'
#' Collects every violation before failing, so one run shows everything that is wrong.
#' @param con DuckDB connection
#' @param relation_sql SELECT to check (e.g. over `lake_scan()` of the written days)
#' @param contract_name contract file name without extension
#' @param cfg config list (unused today; kept for the plan's signature)
#' @return invisible tibble(rule, n) of all checked rules; aborts with class "rd_contract_error"
#'   and field `violations` (character) when any rule is broken
contract_check <- function(con, relation_sql, contract_name, cfg = NULL) {
  contract <- contract_load(contract_name)
  relation <- DBI::SQL(as.character(relation_sql))
  described <- run_sql(con, glue::glue_sql("DESCRIBE SELECT * FROM (\n{relation}\n) AS rel", .con = con),
                       fetch = TRUE)
  actual <- setNames(described$column_type, described$column_name)
  expected <- purrr::map_chr(contract$columns, "type")

  violations <- c(
    sprintf("missing column %s", setdiff(names(expected), names(actual))),
    if (isTRUE(contract$extra_columns)) character() else {
      sprintf("unexpected column %s", setdiff(names(actual), names(expected)))
    },
    purrr::imap_chr(expected[intersect(names(expected), names(actual))], function(type, col) {
      if (identical(actual[[col]], type)) NA_character_
      else sprintf("column %s has type %s, contract says %s", col, actual[[col]], type)
    }) |> stats::na.omit() |> as.character()
  )

  rules <- contract_rules(con, contract, names(actual))
  checks <- if (length(rules)) unname(rules) else list(DBI::SQL("0 AS no_rules"))
  counts <- run_sql(con, sql_template("contract_profile.sql", con,
                                      checks = checks, relation = relation), fetch = TRUE)
  report <- tibble::tibble(rule = names(rules), n = as.numeric(unlist(counts[1, names(rules)])))
  violations <- c(violations,
                  with(report[report$n > 0, ], sprintf("%s: %s rows", rule, format(n, big.mark = ","))))

  key <- unlist(contract$key)
  if (length(key) && all(key %in% names(actual))) {
    dups <- run_sql(con, sql_template("contract_key_duplicates.sql", con, key = key, relation = relation),
                    fetch = TRUE)$n_duplicate_keys
    report <- tibble::add_row(report, rule = "key__duplicates", n = as.numeric(dups))
    if (dups > 0) violations <- c(violations, sprintf("key (%s) duplicated %s times", toString(key), dups))
  }

  if (length(violations)) {
    rlang::abort(c(glue::glue("contract '{contract_name}' violated ({length(violations)} problem(s))"),
                   rlang::set_names(violations, "x")),
                 class = "rd_contract_error", violations = violations)
  }
  invisible(report)
}

#' Run-time checks after a daily/full run (plan §9): day coverage, row counts, hours, state as-of
#'
#' Checked days: every day up to `day` (full) or the forward rewrite window [day − H_MAX, day] (daily).
#' Each write step already checked its own contract; these checks look ACROSS layers:
#' bronze/silver/gold hold the same days, silver has no more rows than bronze, every silver row has a
#' backward and a forward row, no negative hour counts, player_state is as of `day` and has one row per
#' player seen in silver.
#' @param con DuckDB connection
#' @param cfg config list
#' @param spec validated spec (attr h_max)
#' @param mode "full" or "daily"
#' @param day Date: end day (full) or target day (daily)
#' @return invisible tibble(check, ok, detail); aborts with class "rd_sanity_error" (field `checks`)
#'   when any check fails
run_sanity_checks <- function(con, cfg, spec, mode = c("full", "daily"), day) {
  mode <- rlang::arg_match(mode)
  day <- as.Date(day)
  from <- if (mode == "full") as.Date(cfg$period$start) else day - attr(spec, "h_max")
  in_scope <- function(d) d[d >= from & d <= day]
  present <- purrr::map(c(bronze = "bronze", silver = "silver_player_day", backward = "gold_backward",
                          forward = "gold_forward"), ~ in_scope(lake_days_present(cfg, .x)))
  same_days <- function(name, dataset) {
    missing <- setdiff(present$silver, present[[name]])
    extra <- setdiff(present[[name]], present$silver)
    tibble::tibble(check = glue::glue("{dataset} days == silver days"), ok = !length(missing) && !length(extra),
                   detail = glue::glue("missing: {toString(format(as.Date(missing)))}; extra: {toString(format(as.Date(extra)))}"))
  }
  checks <- dplyr::bind_rows(same_days("bronze", "bronze"), same_days("backward", "gold_backward"),
                             same_days("forward", "gold_forward"))

  if (length(present$silver) && file.exists(lake_whole_file(cfg, "gold_state"))) {
    hours <- grep("^hours_", names(contract_load("silver_player_day")$columns), value = TRUE)
    negative_hours <- DBI::SQL(paste(glue::glue_sql("{`hours`} < 0", .con = con), collapse = " OR "))
    n <- run_sql(con, sql_template(
      "sanity_counts.sql", con,
      bronze_scan = lake_scan(con, cfg, "bronze"), silver_scan = lake_scan(con, cfg, "silver_player_day"),
      backward_scan = lake_scan(con, cfg, "gold_backward"), forward_scan = lake_scan(con, cfg, "gold_forward"),
      state_scan = lake_scan(con, cfg, "gold_state"), days = present$silver, as_of = day,
      negative_hours = negative_hours), fetch = TRUE)
    checks <- dplyr::bind_rows(checks, tibble::tribble(
      ~check, ~ok, ~detail,
      "silver rows <= bronze rows", n$silver_rows <= n$bronze_rows, glue::glue("silver {n$silver_rows}, bronze {n$bronze_rows}"),
      "gold_backward rows == silver rows", n$backward_rows == n$silver_rows, glue::glue("backward {n$backward_rows}, silver {n$silver_rows}"),
      "gold_forward rows == silver rows", n$forward_rows == n$silver_rows, glue::glue("forward {n$forward_rows}, silver {n$silver_rows}"),
      "no negative hour counts", n$negative_hour_rows == 0, glue::glue("{n$negative_hour_rows} silver rows"),
      "player_state as of the run day", isTRUE(as.Date(n$state_as_of) == day), glue::glue("state as of {n$state_as_of}, run day {day}"),
      "player_state has every silver player", n$state_players == n$silver_players,
      glue::glue("state {n$state_players}, silver {n$silver_players}")))
  } else {
    checks <- tibble::add_row(checks, check = "silver and player_state exist", ok = FALSE,
                              detail = glue::glue("silver days in scope: {length(present$silver)}; state file exists: {file.exists(lake_whole_file(cfg, 'gold_state'))}"))
  }
  checks$detail <- as.character(checks$detail)
  failed <- checks[!checks$ok, ]
  if (nrow(failed)) {
    rlang::abort(c(glue::glue("sanity checks failed ({mode}, {day}): {nrow(failed)} of {nrow(checks)}"),
                   rlang::set_names(paste0(failed$check, " — ", failed$detail), "x")),
                 class = "rd_sanity_error", checks = checks)
  }
  cli::cli_alert_success("sanity checks ({mode}, {day}): {nrow(checks)} passed")
  invisible(checks)
}
