#!/usr/bin/env Rscript
# run_daily.R — load the days not loaded yet, one at a time (bronze -> silver -> gold on snapshot days).
# Usage: Rscript scripts/run_daily.R                          # catch up to period.end (null = yesterday)
#        Rscript scripts/run_daily.R 2025-06-01               # (re)load one day
#        Rscript scripts/run_daily.R 2025-06-01 2025-06-07    # (re)load a range
# Exits 1 on failure; data/_meta/runs.csv records every step either way.
source(here::here("R", "setup.R"))
args <- as.Date(commandArgs(trailingOnly = TRUE), optional = TRUE)   # NA for anything that is not a date
if (length(args) > 2 || anyNA(args)) {
  cli::cli_alert_danger("usage: run_daily.R [from [to]]   (dates as YYYY-MM-DD)")
  quit(status = 2)
}
days <- switch(as.character(length(args)),
  "0" = NULL,
  "1" = args[[1]],
  "2" = seq(args[[1]], args[[2]], by = "day"))

tryCatch({
  steps <- run_daily(cfg, spec, days)
  if (nrow(steps) > 0) cli::cli_alert_success("Loaded {n_distinct(steps$date_from)} day{?s} in {sum(steps$seconds)} s.")
}, error = \(e) {
  message(rlang::cnd_message(e))   # the message and its causes, without a backtrace
  quit(status = 1)
})
