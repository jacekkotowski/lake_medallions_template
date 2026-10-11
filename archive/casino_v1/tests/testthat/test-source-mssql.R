# Step 11 (plan §8): SQL Server connector — configuration, T-SQL text, and the ODBC path.
# No live SQL Server: the ODBC mechanics run through the DuckDB ODBC driver when it can be loaded.

mssql_cfg <- function(env = parent.frame()) {
  cfg <- fixture_cfg(env)
  cfg$source$kind <- "mssql"
  cfg$source$mssql[c("server", "database", "schema", "table")] <- list("sqlhost,1433", "casino", "dbo", "fact_hourly")
  cfg
}

test_that("connection arguments come from config; credentials only from Windows auth or env vars", {
  cfg <- mssql_cfg()
  args <- mssql_connection_args(cfg)
  expect_equal(args[c("Driver", "Server", "Database", "Trusted_Connection")],
               list(Driver = "ODBC Driver 18 for SQL Server", Server = "sqlhost,1433", Database = "casino",
                    Trusted_Connection = "yes"))
  expect_equal(args$Encrypt, "yes")
  expect_null(args$PWD)

  cfg$source$mssql$trusted_connection <- FALSE
  withr::local_envvar(RD_MSSQL_UID = "", RD_MSSQL_PWD = "")
  expect_error(mssql_connection_args(cfg), class = "rd_source_error")
  withr::local_envvar(RD_MSSQL_UID = "etl_user", RD_MSSQL_PWD = "s3cret")
  args <- mssql_connection_args(cfg)
  expect_equal(c(args$UID, args$PWD), c("etl_user", "s3cret"))
  expect_null(args$Trusted_Connection)
})

test_that("an incomplete config or a missing ODBC driver fails with a clear message", {
  cfg <- mssql_cfg()
  cfg$source$mssql$table <- ""
  expect_error(mssql_connection_args(cfg), "set table", class = "rd_source_error")
  cfg <- mssql_cfg()
  cfg$source$mssql$driver <- "No Such ODBC Driver 99"
  err <- expect_error(mssql_connect(cfg), class = "rd_source_error")
  expect_match(conditionMessage(err), "not installed")
})

test_that("the T-SQL query names the configured table, has two date parameters and every bronze column", {
  cfg <- mssql_cfg()
  sql <- as.character(source_query_sql(cfg))
  expect_match(sql, 'FROM "dbo"."fact_hourly" AS f', fixed = TRUE)
  code <- gsub("--[^\n]*", "", sql)
  expect_equal(lengths(regmatches(code, gregexpr("\\?", code))), 2)
  expect_match(code, "DATEADD(hour, f.godzina24", fixed = TRUE)
  source_cols <- setdiff(names(contract_load("bronze_fact_hourly")$columns), BRONZE_TECH_COLUMNS)
  select_list <- sub("(?s)^.*?SELECT(.*?)FROM.*$", "\\1", code, perl = TRUE)
  output_names <- purrr::map_chr(strsplit(select_list, ",\n")[[1]], function(item) {
    item <- trimws(item)
    if (grepl("\\bAS\\s+\\w+$", item)) sub("^.*\\bAS\\s+(\\w+)$", "\\1", item) else sub("^.*\\.", "", item)
  })
  expect_setequal(output_names, source_cols)

  bad <- withr::local_tempfile(fileext = ".sql")
  writeLines(c("SELECT 1 FROM {table} WHERE a = ?"), bad)
  cfg$source$mssql$query_file <- bad
  expect_error(source_query_sql(cfg), "exactly 2", class = "rd_source_error")
})

#' Open a DuckDB ODBC connection, or skip when the driver is not usable on this machine
duckdb_odbc_or_skip <- function(db_file, env = parent.frame()) {
  if (!"DuckDB Driver" %in% odbc::odbcListDrivers()$name) skip("DuckDB ODBC driver is not installed")
  con <- tryCatch(DBI::dbConnect(odbc::odbc(), Driver = "DuckDB Driver", Database = db_file,
                                 timezone = "UTC", bigint = "numeric"),
                  error = function(e) NULL)
  if (is.null(con)) skip("DuckDB ODBC driver is registered but cannot be loaded (check its DLL path)")
  withr::defer(DBI::dbDisconnect(con), envir = env)
  con
}

test_that("the ODBC path binds dates, fetches the bronze shape, and bronze ingests it (DuckDB ODBC driver)", {
  cfg <- mssql_cfg()
  con <- fixture_con(cfg)
  day <- Sys.Date() - 3
  expected <- source_fetch_hourly_simulator(day - 1, day + 1, cfg)            # 3 days of realistic rows
  parquet <- file.path(lake_path(cfg, "tmp"), "source_rows.parquet")
  duckdb::duckdb_register(con, "_source_rows", expected)
  run_sql(con, glue::glue_sql("COPY _source_rows TO {parquet} (FORMAT PARQUET)", .con = con))

  odbc_con <- duckdb_odbc_or_skip(file.path(lake_path(cfg, "tmp"), "source.duckdb"))
  DBI::dbExecute(odbc_con, "CREATE SCHEMA IF NOT EXISTS dbo")
  DBI::dbExecute(odbc_con, glue::glue_sql("CREATE TABLE dbo.fact_hourly AS SELECT * FROM read_parquet({parquet})", .con = con))
  cfg$source$mssql$query_file <- "tests/testthat/fixtures/source_fact_hourly_duckdb.sql"

  fetched <- source_fetch_hourly_mssql(day, day, cfg, con = odbc_con)          # only the middle day
  want <- expected[expected$doba_hazardowa == day, ]
  expect_equal(nrow(fetched), nrow(want))
  expect_setequal(names(fetched), names(want))
  sort_rows <- function(x) dplyr::arrange(x, int_global_id_gosc, hazard_ts)[names(want)]
  expect_equal(as.data.frame(sort_rows(fetched)), as.data.frame(sort_rows(want)), tolerance = 1e-9,
               check.attributes = FALSE)

  cfg$source$kind <- "mssql"
  log <- bronze_write_batch(con, cfg, fetched, day, run_id = "20260101000000")
  expect_equal(log$source, "mssql")
  report <- contract_check(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, 'bronze')}", .con = con),
                           "bronze_fact_hourly")
  expect_true(all(report$n == 0))
})
