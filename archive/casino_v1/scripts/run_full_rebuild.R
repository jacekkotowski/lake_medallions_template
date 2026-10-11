#!/usr/bin/env Rscript
# Full rebuild from cfg$period$start to yesterday (plan §4.1). Exit non-zero on failure.
# Usage: Rscript scripts/run_full_rebuild.R [--wipe-bronze] [--end YYYY-MM-DD]
# The steps live in R/10_pipeline.R::pipeline_full_rebuild() so tests run the same code.
source(here::here("R", "00_setup.R"))
args <- commandArgs(trailingOnly = TRUE)
wipe_bronze <- "--wipe-bronze" %in% args
end_at <- match("--end", args)
end_day <- if (!is.na(end_at)) as.Date(args[end_at + 1]) else Sys.Date() - 1

tryCatch({
  pipeline_full_rebuild(cfg, spec, end_day = end_day, wipe_bronze = wipe_bronze)
  cli::cli_alert_success("full rebuild finished: lake as of {end_day}")
}, error = function(e) {
  cli::cli_alert_danger("{if (is.null(e$step)) '' else paste0('step ', e$step, ': ')}{conditionMessage(e)}")
  quit(status = 1)
})
