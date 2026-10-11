#!/usr/bin/env Rscript
# Monthly sample reconciliation (plan §4.4): full-rebuild code path on a rotating 5 % player sample,
# diffed against the incremental lake. Writes data/_meta/reconcile_<date>.parquet and a run-log row.
# Usage: Rscript scripts/run_reconcile.R [--run-number N]
# Exit codes: 0 = OK, 3 = DRIFT (differences found: inspect the file, then consider a full rebuild),
#             1 = the reconciliation itself failed.
# The steps live in R/10_pipeline.R::pipeline_reconcile() so tests run the same code.
source(here::here("R", "00_setup.R"))
args <- commandArgs(trailingOnly = TRUE)
at <- match("--run-number", args)

status <- tryCatch({
  result <- if (!is.na(at)) pipeline_reconcile(cfg, spec, as.integer(args[at + 1])) else pipeline_reconcile(cfg, spec)
  if (result$status == "DRIFT") print(utils::head(result$diff, 20))
  result$status
}, error = function(e) {
  cli::cli_alert_danger("{if (is.null(e$step)) '' else paste0('step ', e$step, ': ')}{conditionMessage(e)}")
  "ERROR"
})
quit(status = switch(status, OK = 0, DRIFT = 3, 1))
