# =============================================================================
# setup.R — load packages, the configuration and every pipeline function.
# Usage:     source("R/setup.R")   (from the project root; scripts, tests and docs start here)
# Produces:  `cfg` (config/config.yml with absolute paths and Date periods) + all functions in R/
# The files are numbered by stage and sourced in that order:
#   00 infrastructure · 10 ingestion and quality · 20 lake layers · 30 data science · 40 presentation
# =============================================================================
suppressPackageStartupMessages({
  library(DBI)
  library(duckdb)
  library(dplyr)
  library(dbplyr)
  library(tidyr)
  library(purrr)
  library(tibble)
  library(readr)
  library(stringr)
  library(glue)
  library(yaml)
  library(here)
  library(cli)
})

#' Load the configuration: config/config.yml (the machinery) plus its domain file (what is analysed)
#'
#' Paths become absolute with forward slashes (DuckDB SQL accepts them on Windows too) and the
#' period becomes `Date`; `period$end: null` means "yesterday", the production setting.
#' @param path the YAML file
#' @return list
cfg_load <- function(path = here::here("config", "config.yml")) {
  abs_path <- \(p) normalizePath(here::here(p), winslash = "/", mustWork = FALSE)
  cfg <- yaml::read_yaml(path)
  cfg <- utils::modifyList(cfg, yaml::read_yaml(abs_path(cfg$domain_file)))   # entity, tiers, silver, features
  cfg$paths <- map(cfg$paths, abs_path)
  cfg$calendar_file <- abs_path(cfg$calendar_file)
  cfg$locations_file <- abs_path(cfg$locations_file)
  cfg$features$spec_file <- abs_path(cfg$features$spec_file)
  cfg$period$start <- as.Date(cfg$period$start)
  cfg$period$end <- if (is.null(cfg$period$end)) Sys.Date() - 1 else as.Date(cfg$period$end)
  cfg
}

cfg <- cfg_load()

# Source every other R/ file, in name order.
here::here("R") |>
  list.files(pattern = "\\.R$", full.names = TRUE) |>
  setdiff(here::here("R", "setup.R")) |>
  sort() |>
  walk(\(f) source(f, encoding = "UTF-8"))

spec <- spec_load(cfg)   # config/features.csv, validated and compiled (R/21_features_spec.R)

cli::cli_alert_success(
  "{cfg$project} loaded: entity = {cfg$entity}, source = {cfg$source$kind}, period {cfg$period$start} .. {cfg$period$end}, {nrow(spec)} features")
