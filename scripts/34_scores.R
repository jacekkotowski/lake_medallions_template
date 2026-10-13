#!/usr/bin/env Rscript
# 34_scores.R — step 34: score every snapshot with the trained churn model (R/34_scores.R), then
# monitor it: drift against the training window and calibration where labels are observed.
# Usage: Rscript scripts/34_scores.R           (after scripts/32_churn.R; exits 1 on failure)
# Afterwards the pipeline step "scores" scores each new snapshot. Writes data/_meta/monitoring.csv.
source(here::here("R", "setup.R"))
con <- db_connect(cfg)
tryCatch({
  if (is.null(model_load(cfg, "churn"))) cli::cli_abort("No churn model yet: run {.code Rscript scripts/32_churn.R} first.")
  steps <- run_steps(cfg, spec, "scores")
  cli::cli_alert_success("Scored {sum(steps$rows, na.rm = TRUE)} entity-snapshots.")
  views_register(con, cfg)
  monitor <- scores_monitor(con, cfg, model_load(cfg, "churn"))
  write_csv(monitor, file.path(cfg$paths$meta, "monitoring.csv"), na = "")
  print(tail(monitor, 12), width = 120)
  cli::cli_alert_info("Status of the latest snapshot: {last(monitor$status)} (data/_meta/monitoring.csv holds every snapshot).")
}, error = \(e) {
  message(rlang::cnd_message(e))
  quit(status = 1)
}, finally = DBI::dbDisconnect(con))
