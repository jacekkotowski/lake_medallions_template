#!/usr/bin/env Rscript
# run_rebuild.R — rebuild the whole lake for the configured period: wipe, then bronze -> silver -> gold.
# Usage: Rscript scripts/run_rebuild.R            (from the project root; exits 1 on failure)
# The steps live in R/pipeline.R::run_rebuild(), so tests run the same code.
source(here::here("R", "setup.R"))

tryCatch({
  steps <- run_rebuild(cfg, spec)
  print(steps |> select(step, rows, seconds))
  cli::cli_alert_success("Rebuilt {cfg$period$start} .. {cfg$period$end} in {sum(steps$seconds)} s. Next: views_register(con, cfg).")
}, error = \(e) {
  message(rlang::cnd_message(e))   # the message and its causes, without a backtrace
  quit(status = 1)
})
