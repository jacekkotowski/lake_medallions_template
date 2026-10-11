# =============================================================================
# utils_duckdb.R — one connection, engine settings, SQL templating.
# =============================================================================

#' Open the (single) DuckDB connection with pipeline settings applied (plan §5.2)
#'
#' Settings come from `cfg$engine`; `threads = null` keeps DuckDB's default (all cores).
#' The same settings are applied to duckplyr's default connection, because `lake_read()`
#' relations run there, not on `con`.
#' @param cfg config list
#' @param dbdir ":memory:" (default) — the lake is Parquet; DuckDB is compute only
#' @return DBI connection; scripts call `lake_disconnect(con)` on exit
lake_connect <- function(cfg, dbdir = ":memory:") {
  tmp <- lake_path(cfg, "tmp")
  dir.create(tmp, recursive = TRUE, showWarnings = FALSE)
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = dbdir)
  settings <- engine_settings_sql(cfg)
  for (s in settings) run_sql(con, s)
  for (s in settings) duckplyr::db_exec(s)
  con
}

#' Build the SET statements for the engine settings in cfg$engine
#' @param cfg config list
#' @return character vector of SQL statements
engine_settings_sql <- function(cfg) {
  e <- cfg$engine
  c(
    if (!is.null(e$threads)) glue::glue("SET threads = {as.integer(e$threads)}"),
    glue::glue("SET memory_limit = '{e$memory_limit}'"),
    glue::glue("SET temp_directory = '{lake_path(cfg, 'tmp')}'"),
    glue::glue("SET preserve_insertion_order = {tolower(isTRUE(e$preserve_insertion_order))}"),
    glue::glue("SET enable_object_cache = {tolower(isTRUE(e$enable_object_cache))}")
  )
}

#' Close a connection opened by lake_connect()
#' @param con DuckDB connection
#' @return invisible NULL
lake_disconnect <- function(con) {
  DBI::dbDisconnect(con, shutdown = TRUE)
  invisible(NULL)
}

#' Read a SQL template from sql/ and interpolate with glue_sql
#' @param name file name without directory, e.g. "silver_player_day.sql"
#' @param con connection used for quoting
#' @param ... named values for {placeholders}; use glue::glue_sql escaping rules
#' @return DBI::SQL string
sql_template <- function(name, con, ...) {
  txt <- paste(readLines(here::here("sql", name), encoding = "UTF-8"), collapse = "\n")
  # Force the values here: glue_sql would evaluate forwarded `...` expressions in this frame.
  glue::glue_data_sql(list(...), txt, .con = con, .envir = emptyenv())
}

#' Fill a fragment from sql/<dir>/ (comment lines removed so it can sit inside a larger statement)
#' @param con DuckDB connection
#' @param name file name in sql/<dir>/
#' @param ... placeholder values (identifiers are backticked in the template)
#' @param dir subdirectory of sql/ ("families" for feature expressions, "reconcile" for diff checks)
#' @return DBI::SQL expression
sql_fragment <- function(con, name, ..., dir = "families") {
  lines <- readLines(here::here("sql", dir, name), encoding = "UTF-8")
  txt <- paste(lines[!grepl("^\\s*--", lines)], collapse = "\n")
  glue::glue_data_sql(list(...), txt, .con = con, .envir = emptyenv())
}

#' CASE expression mapping integer codes, e.g. raw status_vip -> sort rank from cfg$vip_sort_order
#' @param con DuckDB connection
#' @param column column name to map (quoted as identifier)
#' @param from integer vector of input values
#' @param to integer vector of output values (same length)
#' @param type SQL type of the result
#' @return DBI::SQL `CAST(CASE col WHEN .. THEN .. END AS type)`; unmapped values give NULL
sql_case_map <- function(con, column, from, to, type = "SMALLINT") {
  stopifnot(length(from) == length(to), grepl("^[A-Z]+$", type))
  whens <- glue::glue_sql("WHEN {as.integer(from)} THEN {as.integer(to)}", .con = con)
  glue::glue_sql("CAST(CASE {`column`} {DBI::SQL(paste(whens, collapse = ' '))} END AS {DBI::SQL(type)})",
                 .con = con)
}

#' Run the WITH-chain of a template up to one CTE and return a few rows of it (for docs/debugging)
#'
#' Templates mark their final SELECT with a line `-- @final`; everything before it is the CTE chain.
#' @param con DuckDB connection
#' @param sql filled template (DBI::SQL / character)
#' @param cte name of the CTE to show
#' @param n rows to return
#' @return tibble
sql_preview_cte <- function(con, sql, cte, n = 5) {
  parts <- strsplit(as.character(sql), "\n\\s*--\\s*@final[^\n]*\n")[[1]]
  if (length(parts) != 2) rlang::abort("template has no single `-- @final` marker line")
  run_sql(con, paste0(parts[1], "\n", glue::glue_sql("SELECT * FROM {`cte`} LIMIT {n}", .con = con)),
          fetch = TRUE)
}

#' Execute SQL with timing and structured logging
#'
#' Errors are re-raised as class `rd_sql_error` carrying the step name and the SQL text.
#' A cli line is printed only when `step` is given, so internal calls stay quiet.
#' @param con DuckDB connection
#' @param sql character / DBI::SQL statement
#' @param fetch TRUE → dbGetQuery (returns tibble); FALSE → dbExecute (returns rows affected)
#' @param step optional step label for logging and error context
#' @return tibble (fetch = TRUE) or numeric rows affected with attribute `seconds` (fetch = FALSE)
run_sql <- function(con, sql, fetch = FALSE, step = NULL) {
  t0 <- Sys.time()
  res <- tryCatch(
    if (fetch) tibble::as_tibble(DBI::dbGetQuery(con, sql)) else DBI::dbExecute(con, sql),
    error = function(e) {
      rlang::abort(
        c(glue::glue("SQL failed{if (is.null(step)) '' else paste0(' in step ', step)}"),
          x = conditionMessage(e)),
        class = "rd_sql_error", step = step, sql = as.character(sql), parent = e)
    })
  secs <- as.numeric(difftime(Sys.time(), t0, units = "secs"))
  if (!is.null(step)) {
    n <- if (fetch) nrow(res) else res
    cli::cli_alert_info("{step}: {n} row{?s}, {round(secs, 2)}s")
  }
  if (!fetch) attr(res, "seconds") <- secs   # not on tibbles: it would break all.equal() comparisons
  res
}
