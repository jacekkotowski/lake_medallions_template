# =============================================================================
# 01_source_mssql.R — production SQL Server connector (plan §8).
#
#   cfg$source$mssql ─mssql_connection_args()─▶ odbc::dbConnect ─▶ source_query_sql() (T-SQL file)
#                    ─dbBind(date_from, date_to)─▶ tibble in bronze source shape ─▶ bronze_write_batch()
#
# Not exercised against a live server in the tests. The ODBC mechanics (binding dates, fetching, types)
# are tested through the same function with the DuckDB ODBC driver and a DuckDB-dialect copy of the query
# (tests/testthat/test-source-mssql.R); the T-SQL text itself is checked statically.
# =============================================================================

#' ODBC connection arguments for SQL Server from cfg$source$mssql (no connection is opened)
#'
#' Credentials never live in the config: Windows authentication (`trusted_connection: true`) or the
#' environment variables RD_MSSQL_UID / RD_MSSQL_PWD.
#' @param cfg config list
#' @return named list for DBI::dbConnect(odbc::odbc(), ...)
mssql_connection_args <- function(cfg) {
  m <- cfg$source$mssql
  missing <- c(driver = m$driver, server = m$server, database = m$database, table = m$table)
  missing <- names(missing)[!nzchar(trimws(missing))]
  if (length(missing)) {
    rlang::abort(glue::glue("source.mssql is incomplete in config/pipeline_config.yml: set {toString(missing)}"),
                 class = "rd_source_error")
  }
  args <- list(Driver = m$driver, Server = m$server, Database = m$database,
               Encrypt = m$encrypt %||% "yes", TrustServerCertificate = m$trust_server_certificate %||% "no",
               timeout = as.integer(m$timeout_seconds %||% 30), timezone = "UTC", bigint = "numeric")
  if (isTRUE(m$trusted_connection)) {
    args$Trusted_Connection <- "yes"
  } else {
    uid <- Sys.getenv("RD_MSSQL_UID")
    pwd <- Sys.getenv("RD_MSSQL_PWD")
    if (!nzchar(uid) || !nzchar(pwd)) {
      rlang::abort("trusted_connection is false but RD_MSSQL_UID / RD_MSSQL_PWD are not set", class = "rd_source_error")
    }
    args$UID <- uid
    args$PWD <- pwd
  }
  args
}

#' Open an ODBC connection to SQL Server from cfg$source$mssql
#' @param cfg config list
#' @return DBI connection (odbc)
mssql_connect <- function(cfg) {
  args <- mssql_connection_args(cfg)
  installed <- unique(odbc::odbcListDrivers()$name)
  if (!args$Driver %in% installed) {
    rlang::abort(c(glue::glue("ODBC driver '{args$Driver}' is not installed"),
                   i = glue::glue("installed drivers: {toString(installed)}"),
                   i = "install Microsoft ODBC Driver 18 for SQL Server, or set source.mssql.driver"),
                 class = "rd_source_error")
  }
  do.call(DBI::dbConnect, c(list(odbc::odbc()), args))
}

#' The source query with the configured table filled in; date parameters stay as ? placeholders
#' @param cfg config list (source.mssql.query_file, schema, table)
#' @param con connection whose identifier quoting is used (SQL Server: [dbo].[t]); NULL = ANSI quotes
#' @return DBI::SQL with exactly two ? placeholders
source_query_sql <- function(cfg, con = NULL) {
  m <- cfg$source$mssql
  txt <- paste(readLines(here::here(m$query_file), encoding = "UTF-8"), collapse = "\n")
  quoting <- con %||% DBI::ANSI()
  table <- DBI::dbQuoteIdentifier(quoting, DBI::Id(schema = m$schema, table = m$table))
  sql <- glue::glue_data(list(table = table), txt, .envir = emptyenv())
  code <- gsub("--[^\n]*", "", sql)                     # comments may mention question marks
  n_params <- lengths(regmatches(code, gregexpr("\\?", code)))
  if (n_params != 2) {
    rlang::abort(glue::glue("{m$query_file} must have exactly 2 ? parameters (date_from, date_to); found {n_params}"),
                 class = "rd_source_error")
  }
  DBI::SQL(sql)
}

#' Fetch hourly facts for a closed date range from SQL Server (parameterized)
#' @param date_from,date_to Date (inclusive)
#' @param cfg config list
#' @param con optional open ODBC connection (tests pass one); otherwise a connection is opened and closed
#' @return tibble in bronze contract shape (without technical columns)
source_fetch_hourly_mssql <- function(date_from, date_to, cfg, con = NULL) {
  if (is.null(con)) {
    con <- mssql_connect(cfg)
    on.exit(DBI::dbDisconnect(con), add = TRUE)
  }
  rs <- DBI::dbSendQuery(con, source_query_sql(cfg, con))
  on.exit(DBI::dbClearResult(rs), add = TRUE, after = FALSE)
  # ISO text, cast to date in the query: portable across drivers (the DuckDB ODBC driver crashes on
  # native Date parameters) and unambiguous for SQL Server's date type
  DBI::dbBind(rs, list(format(as.Date(date_from), "%Y-%m-%d"), format(as.Date(date_to), "%Y-%m-%d")))
  out <- tibble::as_tibble(DBI::dbFetch(rs))
  expected <- setdiff(names(contract_load("bronze_fact_hourly")$columns), BRONZE_TECH_COLUMNS)
  if (!setequal(names(out), expected)) {
    rlang::abort(c("the source query returned the wrong columns",
                   x = glue::glue("missing: {toString(setdiff(expected, names(out)))}"),
                   x = glue::glue("unexpected: {toString(setdiff(names(out), expected))}")),
                 class = "rd_source_error")
  }
  out
}
