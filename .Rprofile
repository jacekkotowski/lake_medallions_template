# Project-local startup. Keep minimal: no side effects beyond options.
options(
  scipen = 999,
  dplyr.summarise.inform = FALSE,
  # duckdb keeps downloaded extensions here instead of a temp dir that vanishes with the session
  duckdb.extension_directory = file.path(Sys.getenv("USERPROFILE", "~"), ".duckdb", "extensions")
)
if (interactive()) message("Lake template: source('R/setup.R') to load the pipeline.")
