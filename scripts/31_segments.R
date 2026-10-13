#!/usr/bin/env Rscript
# 31_segments.R — step 31: train the behaviour segments (R/31_segments.R), then assign every
# snapshot in the lake. Afterwards the pipeline step "segments" assigns each new snapshot.
# Usage: Rscript scripts/31_segments.R          (after scripts/run_rebuild.R; exits 1 on failure)
# Retrain whenever behaviour has shifted (see the docs page 31_segments); the old model is
# replaced and data/_meta/models.csv keeps the history.
source(here::here("R", "setup.R"))
con <- db_connect(cfg)
tryCatch({
  model <- segments_train(con, cfg)
  cli::cli_alert_success("Trained k = {model$k} segments on {model$reference[1]} .. {model$reference[2]}.")
  print(select(model$profile, segment, segment_name, entities, share))
  steps <- run_steps(cfg, spec, "segments")
  cli::cli_alert_success("Assigned {sum(steps$rows, na.rm = TRUE)} entity-snapshots.")
}, error = \(e) {
  message(rlang::cnd_message(e))
  quit(status = 1)
}, finally = DBI::dbDisconnect(con))
