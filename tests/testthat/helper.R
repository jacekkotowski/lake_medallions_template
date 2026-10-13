# helper.R — loaded by testthat before the test files: the pipeline plus small temporary lakes.
source(here::here("R", "setup.R"), encoding = "UTF-8")

#' A config whose lake, meta and landing folders live in a temporary directory
#'
#' The directory is deleted when the calling test (or `env`) ends. Further arguments are merged into
#' the config with `utils::modifyList()`, e.g. `test_cfg(simulator = list(n_customers = 40))`.
#' @param ... config overrides
#' @param env environment that owns the temporary directory
#' @return config list
test_cfg <- function(..., env = parent.frame()) {
  root <- withr::local_tempdir(.local_envir = env)
  paths <- list(lake = "lake", meta = "_meta", landing = "landing", models = "models") |>
    map(\(p) normalizePath(file.path(root, p), winslash = "/", mustWork = FALSE))
  utils::modifyList(cfg, list(paths = paths, ...))
}

#' A DuckDB connection closed when the calling test ends
#' @param cfg config list
#' @param env environment that owns the connection
#' @return DBI connection
test_con <- function(cfg, env = parent.frame()) {
  con <- db_connect(cfg)
  withr::defer(DBI::dbDisconnect(con), envir = env)
  con
}
