#!/usr/bin/env Rscript
# Daily incremental run (plan §4.2). Refuses to skip days (plan §4.3 edge case 3). Exit non-zero on failure.
# Usage: Rscript scripts/run_daily.R                      # T = yesterday
#        Rscript scripts/run_daily.R 2026-09-10           # one explicit day
#        Rscript scripts/run_daily.R 2026-09-10 2026-09-15  # catch-up: every day of the range, in order
# The steps live in R/10_pipeline.R::pipeline_daily() so tests run the same code.
source(here::here("R", "00_setup.R"))
args <- as.Date(commandArgs(trailingOnly = TRUE))
target_days <- switch(as.character(length(args)),
                      "0" = Sys.Date() - 1,
                      "1" = args[1],
                      "2" = seq(args[1], args[2], by = "day"),
                      { cli::cli_alert_danger("usage: run_daily.R [from [to]]"); quit(status = 2) })

tryCatch({
  pipeline_daily(cfg, spec, target_days)
  cli::cli_alert_success("daily run finished: {toString(format(range(target_days)))}")
}, error = function(e) {
  cli::cli_alert_danger("{if (is.null(e$step)) '' else paste0('step ', e$step, ': ')}{conditionMessage(e)}")
  quit(status = 1)
})
