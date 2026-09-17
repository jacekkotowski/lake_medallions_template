# Shared fixture helpers.
#   fixture_cfg()  — a fresh, empty lake in a temp dir (per test); simulator shrunk to the test size
#   fixture_con()  — a DuckDB connection for that cfg, closed when the test ends
#   fixture_lake() — ONE simulator lake per test session: 200 players, bronze + silver over
#                    [today - 240, yesterday]; built on first use, then reused (read-only!)

FIXTURE_N_PLAYERS <- 200
FIXTURE_DAYS <- 240

#' Config whose lake/meta/tmp/log paths live in a temp dir removed when `env` ends
#' @param env frame that owns the temp dir (default: the calling test)
#' @return cfg list like load_cfg(), with relocated paths and the test-size simulator
fixture_cfg <- function(env = parent.frame()) {
  root <- normalizePath(withr::local_tempdir(.local_envir = env), winslash = "/")
  cfg <- load_cfg()
  rel <- yaml::read_yaml(here::here("config", "pipeline_config.yml"))$paths
  cfg$paths <- purrr::map(rel, ~ file.path(root, .x))
  cfg$source$kind <- "simulator"
  cfg$source$simulator$n_players <- FIXTURE_N_PLAYERS
  cfg$period$start <- Sys.Date() - FIXTURE_DAYS
  cfg
}

#' DuckDB connection for a fixture cfg, closed when `env` ends
#' @param cfg fixture cfg
#' @param env owning frame
#' @return DBI connection
fixture_con <- function(cfg, env = parent.frame()) {
  con <- lake_connect(cfg)
  withr::defer(lake_disconnect(con), envir = env)
  con
}

.fixture <- new.env()

#' The shared simulator lake (built once per test session with pipeline_full_rebuild(); read-only!)
#' @param layers kept for readability at call sites; the whole lake (bronze → gold) is built at once
#' @return cfg pointing at the shared lake (end day = yesterday)
fixture_lake <- function(layers = NULL) {
  if (is.null(.fixture$cfg)) {
    cfg <- fixture_cfg(env = testthat::teardown_env())
    suppressMessages(pipeline_full_rebuild(cfg, fixture_spec(cfg), end_day = Sys.Date() - 1, workers = 1))
    .fixture$cfg <- cfg
  }
  .fixture$cfg
}

#' The validated feature spec for a cfg (sets cfg$w_max in the caller's copy via the return value)
#' @param cfg cfg
#' @return spec
fixture_spec <- function(cfg) spec_load(cfg)

#' Compare two data frames column by column and name the columns that differ
#' @param actual,expected data frames with the same columns and row order
#' @param tolerance numeric tolerance for doubles
#' @return character vector of differing column names (empty = equal)
fixture_diff_columns <- function(actual, expected, tolerance = 1e-9) {
  stopifnot(identical(names(actual), names(expected)), nrow(actual) == nrow(expected))
  names(actual)[!purrr::map_lgl(names(actual), function(col) {
    isTRUE(all.equal(actual[[col]], expected[[col]], tolerance = tolerance, check.attributes = FALSE))
  })]
}

#' Write hand-made source rows to bronze and build silver for their days
#' @param con DuckDB connection
#' @param cfg fixture cfg
#' @param rows tibble from fixture_source_rows()
#' @return Date vector of the silver days built
fixture_silver <- function(con, cfg, rows) {
  days <- sort(unique(as.Date(rows$doba_hazardowa)))
  suppressMessages({
    bronze_write_batch(con, cfg, rows, days, run_id = "20200101000000")
    silver_build_player_day(con, cfg, days, run_id = "20200101000000")
  })
  days
}

#' Read a whole lake dataset in a stable order, run-id / timestamp columns dropped
#' @param con DuckDB connection
#' @param cfg cfg
#' @param dataset dataset name
#' @param order_by ORDER BY columns
#' @return tibble
fixture_read <- function(con, cfg, dataset, order_by = c("int_global_id_gosc", "hazard_date")) {
  rel <- run_sql(con, glue::glue_sql("SELECT * FROM {lake_scan(con, cfg, dataset)} LIMIT 0", .con = con),
                 fetch = TRUE)
  drop <- grep("(_run_id|_ts)$", names(rel), value = TRUE)
  drop <- setdiff(drop, "hazard_ts")
  exclude <- if (length(drop)) glue::glue_sql("EXCLUDE ({`drop`*})", .con = con) else DBI::SQL("")
  run_sql(con, glue::glue_sql("SELECT * {exclude} FROM {lake_scan(con, cfg, dataset)} ORDER BY {`order_by`*}",
                              .con = con), fetch = TRUE)
}

#' Hand-made bronze source rows (all contract source columns) for edge-case tests
#' @param ... columns overriding the defaults; recycled like tibble()
#' @return tibble in source shape
fixture_source_rows <- function(...) {
  defaults <- list(int_global_id_gosc = 1, id_rg_gosc = NA_real_, doba_hazardowa = as.Date("2025-07-01"),
                   godzina24 = 10L, bet_cnt = 5L, win_cnt = 2L, bet_amt = 100, win_amt = 80,
                   drop_amt = 50, net_result_amt = -20, status_vip = 0L, pierwszy_holding = 0L)
  args <- utils::modifyList(defaults, list(...))
  rows <- tibble::as_tibble(args)
  rows$hazard_ts <- as.POSIXct(rows$doba_hazardowa, tz = "UTC") + rows$godzina24 * 3600
  rows
}
