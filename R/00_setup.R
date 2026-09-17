# =============================================================================
# 00_setup.R — load packages, config and all pipeline functions.
# Usage: source("R/00_setup.R")  (from the project root; scripts do this first)
# =============================================================================
suppressPackageStartupMessages({
  library(here)
  library(yaml)
  library(DBI)
  library(duckdb)
  library(duckplyr)   # verify API names — see progress.md "Environment verification"
  library(dplyr)
  library(dbplyr)
  library(arrow)      # inspection only; never used for pipeline writes
  library(glue)
  library(lubridate)
  library(purrr)
  library(tibble)
  library(rlang)
  library(cli)
})

#' Load pipeline configuration
#' @return list (config/pipeline_config.yml) with absolute, forward-slash paths
load_cfg <- function(path = here::here("config", "pipeline_config.yml")) {
  cfg <- yaml::read_yaml(path)
  cfg$paths <- purrr::map(cfg$paths, ~ normalizePath(here::here(.x), winslash = "/", mustWork = FALSE))
  cfg$period$start <- as.Date(cfg$period$start)
  cfg$labels$h_max <- max(cfg$labels$horizons_days)
  cfg
}

cfg <- load_cfg()

# Source every function file except this one, in name order.
for (f in sort(setdiff(list.files(here::here("R"), pattern = "\\.R$", full.names = TRUE),
                       here::here("R", "00_setup.R")))) source(f, encoding = "UTF-8")

spec <- spec_load(cfg)                     # config/feature_spec.csv, validated (R/06_feature_spec_engine.R)
cfg$w_max <- attr(spec, "w_max")

cli::cli_alert_success("RD_lake_medallions loaded: source = {cfg$source$kind}, W_MAX = {cfg$w_max}, H_MAX = {cfg$labels$h_max}")
