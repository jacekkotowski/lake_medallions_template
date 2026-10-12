# helper-golden.R — the layer outputs of the two test lakes, for the golden-output test.
# The golden files in fixtures/golden/ were written by tests/make_golden.R from the code before
# the dbplyr rewrite; test-golden.R rebuilds both lakes and compares. A rewrite that changes any
# number, type or column fails there.

#' The two test lakes: name -> config function
#' @return named list of functions(env) returning a config
golden_lakes <- function() {
  list(
    fixture = \(env) {
      c <- fixture_cfg(env = env)
      c$labels$horizons_days <- list(7, 14)   # some labels observed inside January
      c
    },
    sim = \(env) sim_cfg(env = env))
}

#' Silver, gold and labels of a built lake, sorted and without lineage columns
#' @param con DBI connection with the views registered
#' @return named list of tibbles
golden_tables <- function(con) {
  keys <- list(customer_day = c("activity_date", "customer_id"),
               features = c("snapshot_date", "customer_id"),
               labels = c("snapshot_date", "customer_id"))
  imap(keys, \(by, view) tbl(con, view) |>
    select(!starts_with("_")) |>
    collect() |>
    arrange(across(all_of(by))))
}

#' Path of one golden file
#' @param lake "fixture" or "sim"; @param table view name
#' @return path
golden_path <- function(lake, table) {
  here::here("tests", "testthat", "fixtures", "golden", str_c(lake, "_", table, ".parquet"))
}
