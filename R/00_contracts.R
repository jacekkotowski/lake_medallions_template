# =============================================================================
# 00 · contracts — infrastructure: check rows against a dataset's YAML contract, reporting every
# violation at once. The hard data-quality gate: a violation stops the run.
# Inputs:    config/contracts/<name>.yml (key, columns: type, nullable, allowed, min, max, description)
#            and a SQL query producing the rows to check
# Outputs:   the checks as a tibble (invisibly), or an error of class "contract_error" whose
#            $violations tibble lists column · check · bad_rows
# Called by: 11_bronze, 20_silver, 21_gold before every write; tests
# =============================================================================

#' Read a contract
#' @param name contract file name without extension, e.g. "events"
#' @return list (dataset, layer, grain, key, columns)
contract_load <- function(name) {
  read_yaml(here::here("config", "contracts", str_c(name, ".yml")))
}

#' The contract's columns as a tibble
#' @param contract list from `contract_load()`
#' @return tibble(column, type, nullable, allowed, min, max, description)
contract_columns <- function(contract) {
  contract$columns |>
    imap(\(x, name) tibble(
      column = name, type = x$type, nullable = x$nullable %||% TRUE,
      allowed = list(unlist(x$allowed)), min = x$min %||% NA_real_, max = x$max %||% NA_real_,
      description = x$description %||% NA_character_)) |>
    list_rbind()
}

#' Value rules as dplyr expressions: each one is TRUE for a row that breaks the rule
#'
#' Built with `rlang::call2()` rather than `expr(!!x)`: inside `mutate()`, `!!` would be evaluated
#' by mutate itself before the lambda runs.
#' @param columns tibble from `contract_columns()`, restricted to columns that exist
#' @return tibble(column, check, rule) where rule is a list of calls, e.g. is.na(amount)
contract_rules <- function(columns) {
  col <- rlang::sym
  bind_rows(
    columns |> filter(!nullable) |>
      mutate(check = "not null", rule = map(column, \(c) rlang::call2("is.na", col(c)))),
    columns |> filter(lengths(allowed) > 0) |>
      mutate(check = "allowed values",
             rule = map2(column, allowed, \(c, a) rlang::call2("!", rlang::call2("%in%", col(c), a)))),
    columns |> filter(!is.na(min)) |>
      mutate(check = str_c(">= ", min), rule = map2(column, min, \(c, m) rlang::call2("<", col(c), m))),
    columns |> filter(!is.na(max)) |>
      mutate(check = str_c("<= ", max), rule = map2(column, max, \(c, m) rlang::call2(">", col(c), m)))
  ) |>
    select(column, check, rule)
}

#' Check rows against a contract
#'
#' Shape (missing, unexpected and wrongly typed columns), values (not null, allowed values, min,
#' max — counted in one query by dbplyr) and key uniqueness. Everything is checked before failing,
#' so one run shows every problem.
#' @param con DBI connection
#' @param query SQL producing the rows
#' @param contract list from `contract_load()`
#' @param more_columns names of further required columns that the contract cannot list (the gold
#'   feature columns, which come from config/features.csv); they are checked for presence only
#' @return invisible tibble(column, check, bad_rows); aborts with class "contract_error" if any
#'   bad_rows > 0
contract_check <- function(con, query, contract, more_columns = character()) {
  DBI::dbExecute(con, glue_sql("CREATE OR REPLACE TEMP VIEW contract_rows AS {query}", .con = con))
  on.exit(DBI::dbExecute(con, "DROP VIEW IF EXISTS contract_rows"), add = TRUE)
  rows <- tbl(con, "contract_rows")

  actual <- DBI::dbGetQuery(con, "DESCRIBE contract_rows") |>
    as_tibble() |>
    select(column = column_name, actual_type = column_type)
  expected <- contract_columns(contract)

  shape <- bind_rows(
    expected |> anti_join(actual, by = "column") |> transmute(column, check = "missing column"),
    tibble(column = setdiff(more_columns, actual$column), check = "missing column"),
    actual |> filter(!column %in% c(expected$column, more_columns)) |>
      transmute(column, check = "unexpected column"),
    expected |> inner_join(actual, by = "column") |> filter(type != actual_type) |>
      transmute(column, check = str_glue("type {actual_type}, expected {type}"))
  ) |>
    mutate(bad_rows = NA_integer_)

  rules <- contract_rules(expected |> semi_join(actual, by = "column")) |>
    mutate(id = str_c("r", row_number()))
  # one aggregate per rule, e.g. r1 = sum(as.integer(is.na(amount)), na.rm = TRUE); one query for all
  bad_row_sums <- rules$rule |>
    map(\(r) rlang::call2("sum", rlang::call2("as.integer", r), na.rm = TRUE)) |>
    set_names(rules$id)
  counts <- rows |> summarise(!!!bad_row_sums) |> collect()
  # SUM over zero rows is NULL: an empty input has no bad rows
  values <- rules |> transmute(column, check, bad_rows = coalesce(as.integer(unlist(counts[id])), 0L))

  key <- unlist(contract$key)
  duplicated_keys <- if (length(key) && all(key %in% actual$column)) {
    rows |> count(across(all_of(key))) |> filter(n > 1) |> tally() |> pull(n) |> as.integer()
  } else 0L
  keys <- tibble(column = str_flatten(key, ", "), check = "unique key", bad_rows = duplicated_keys)

  checks <- bind_rows(shape, values, keys)
  violations <- checks |> filter(is.na(bad_rows) | bad_rows > 0)
  if (nrow(violations) > 0) {
    lines <- violations |>
      mutate(line = str_c(column, ": ", check, if_else(is.na(bad_rows), "", str_c(" (", bad_rows, " rows)"))),
             line = str_replace_all(line, c("\\{" = "{{", "\\}" = "}}"))) |>   # cli reads braces as glue
      pull(line)
    cli::cli_abort(
      c("Contract {.val {contract$dataset}}: {nrow(violations)} violation{?s}", set_names(lines, "x")),
      class = "contract_error", violations = violations)
  }
  invisible(checks)
}
