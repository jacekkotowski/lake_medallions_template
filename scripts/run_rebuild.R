#!/usr/bin/env Rscript
# run_rebuild.R — rebuild the whole lake for the configured period: wipe, then every step of
# config pipeline.steps in order (now bronze -> silver -> gold).
# Usage: Rscript scripts/run_rebuild.R            (from the project root; exits 1 on failure)
# The same steps one at a time: scripts/11_bronze.R, 20_silver.R, 21_gold.R, then 22_views.R.
# The logic is run_rebuild() in R/00_pipeline.R, so tests run the same code.
source(here::here("R", "setup.R"))

tryCatch({
  steps <- run_rebuild(cfg, spec)
  print(steps |> select(step, status, rows, seconds))
  cli::cli_alert_success("Rebuilt {cfg$period$start} .. {cfg$period$end} in {sum(steps$seconds)} s. Next: Rscript scripts/22_views.R")
}, error = \(e) {
  message(rlang::cnd_message(e))   # the message and its causes, without a backtrace
  quit(status = 1)
})
