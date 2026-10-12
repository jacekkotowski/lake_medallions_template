source("renv/activate.R")
# Project-local startup. Keep minimal: no side effects beyond options.
options(
  scipen = 999,
  dplyr.summarise.inform = FALSE,
  # duckdb keeps downloaded extensions here instead of a temp dir that vanishes with the session
  # (tools::R_user_dir: the per-user cache folder on Windows, macOS and Linux alike)
  duckdb.extension_directory = tools::R_user_dir("duckdb", "cache")
)
if (interactive()) message("Lake template: source('R/setup.R') to load the pipeline.")
