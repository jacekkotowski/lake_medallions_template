# _common.R — sourced by every docs page: the pipeline plus two small lakes built in a temp folder,
# so the docs never touch your data/lake and always show what the current code produces.
#   fixture_lake()  the hand-written 3-customer file (tests/testthat/fixtures/events_small.csv),
#                   January 2025 — small enough to read every row; label horizons of 7 and 14 days
#                   so that some labels are already observed inside the month
#   demo_lake()     the simulator with 500 customers over 2025, for distributions and charts
here::i_am("docs/_common.R")   # docs/_quarto.yml would otherwise make docs/ the "project root" for here()
source(here::here("R", "setup.R"), encoding = "UTF-8")
library(ggplot2)
theme_set(theme_minimal(base_size = 12))
options(knitr.kable.NA = "–")   # NULL ("never happened") shows as a dash, not "NA"

#' Build a lake in a temp folder (once per page render) and register its views
#' @param name folder name under tempdir()
#' @param overrides config overrides (merged with utils::modifyList)
#' @param landing folder holding source files for source.kind = files, or NULL
#' @return list(cfg, con)
docs_lake <- function(name, overrides, landing = NULL) {
  root <- file.path(tempdir(), name)
  paths <- list(lake = "lake", meta = "_meta", landing = "landing", models = "models") |>
    map(\(p) normalizePath(file.path(root, p), winslash = "/", mustWork = FALSE))
  if (!is.null(landing)) paths$landing <- normalizePath(landing, winslash = "/")
  c <- utils::modifyList(cfg, overrides)
  c$paths <- paths
  if (!dir.exists(paths$lake)) run_rebuild(c, spec)
  con <- db_connect(c)
  views_register(con, c)
  list(cfg = c, con = con)
}

fixture_lake <- function() {
  docs_lake("docs_fixture",
    list(source = list(kind = "files", files_glob = "events_small.csv"),
         period = list(start = as.Date("2025-01-01"), end = as.Date("2025-01-31")),
         labels = list(horizons_days = list(7, 14))),
    landing = here::here("tests", "testthat", "fixtures"))
}

demo_lake <- function() {
  docs_lake("docs_demo", list(simulator = list(n_customers = 500)))
}

#' Show the first rows of a lazy table or a data frame as a compact table
#' @param x dbplyr table or data frame; @param n rows
#' @return a knitr table
show <- function(x, n = 12) {
  x |> head(n) |> collect() |> knitr::kable(digits = 2)
}
