# =============================================================================
# 00 · db — infrastructure: the DuckDB connection and SQL-file rendering.
# Inputs:    cfg$engine; templates in sql/*.sql with {placeholders} (glue syntax — a literal brace in
#            SQL, e.g. a struct {'a': 1}, is written {{'a': 1}} in the file)
# Outputs:   a DBI connection; rendered SQL for DBI::dbExecute() / DBI::dbGetQuery()
# Called by: every layer (bronze, silver, features, views), tests and docs
# =============================================================================

#' Open an in-memory DuckDB connection
#'
#' The lake lives in Parquet files, so the database itself is empty and disposable: a session reads
#' the files through `lake_scan()` or through the views registered by `views_register()`.
#' @param cfg config list
#' @return DBI connection; close it with `DBI::dbDisconnect(con)`
db_connect <- function(cfg) {
  con <- DBI::dbConnect(duckdb::duckdb())
  if (!is.null(cfg$engine$threads)) {
    DBI::dbExecute(con, glue_sql("SET threads = {cfg$engine$threads}", .con = con))
  }
  con
}

#' Run a query once into a temporary table, so it can be checked and then written without running
#' it twice
#' @param con DBI connection
#' @param name temporary table name
#' @param query SQL
#' @return `DBI::SQL` selecting everything from the staged table
db_stage <- function(con, name, query) {
  DBI::dbExecute(con, glue_sql("CREATE OR REPLACE TEMP TABLE {`name`} AS {query}", .con = con))
  glue_sql("SELECT * FROM {`name`}", .con = con)
}

#' Show what one CTE of a query produces — a teaching aid for the docs
#'
#' Keeps the query's WITH chain and replaces its final top-level SELECT (the last line starting
#' with SELECT) by `SELECT * FROM <cte>`.
#' @param query rendered SQL whose last statement starts at the beginning of a line
#' @param cte name of the CTE to look at
#' @return `DBI::SQL`
sql_preview <- function(query, cte) {
  final_select <- str_locate_all(query, regex("^SELECT", multiline = TRUE))[[1]]
  head <- str_sub(query, 1, final_select[nrow(final_select), "start"] - 1)
  DBI::SQL(str_c(head, "SELECT * FROM ", cte))
}

#' Render a SQL template from sql/
#'
#' Values are quoted by `glue::glue_sql()`, never pasted. SQL fragments (a table scan, compiled
#' feature lines) must be wrapped in `DBI::SQL()` to be inserted verbatim; `{x*}` expands a vector
#' into a comma-separated list.
#' @param name file name in sql/ without the .sql extension
#' @param ... named values for the template's placeholders
#' @param con DBI connection, used for quoting
#' @return a `DBI::SQL` string
sql_render <- function(name, ..., con) {
  template <- read_file(here::here("sql", str_c(name, ".sql")))
  # values are evaluated here, then looked up as data: a template sees only what was passed
  glue_data_sql(list(...), template, .con = con, .envir = emptyenv())
}
