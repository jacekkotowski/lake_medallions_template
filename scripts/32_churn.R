#!/usr/bin/env Rscript
# 32_churn.R — step 32: train, calibrate, evaluate and save the churn model (R/32_churn.R).
# Usage: Rscript scripts/32_churn.R            (after scripts/run_rebuild.R; exits 1 on failure)
# Prints the windows and the holdout quality; data/_meta/models.csv keeps every training.
source(here::here("R", "setup.R"))
con <- db_connect(cfg)
tryCatch({
  views_register(con, cfg)
  t0 <- Sys.time()
  bundle <- churn_train(con, cfg)
  print(bundle$windows)
  print(bundle$metrics |> select(set, n, rate, mean_predicted, auc, brier_skill, cal_slope))
  cli::cli_alert_info("Random forest on the holdout: AUC {round(bundle$forest$auc, 3)}, Brier skill {round(bundle$forest$brier_skill, 3)}.")
  threshold <- if (is.na(bundle$threshold)) "none is profitable" else str_c("p >= ", bundle$threshold)
  cli::cli_alert_success("Churn model saved ({sum(bundle$coefficients$beta != 0) - 1} non-zero coefficients; best contact threshold: {threshold}) in {round(as.numeric(Sys.time() - t0, units = 'secs'))} s.")
}, error = \(e) {
  message(rlang::cnd_message(e))
  quit(status = 1)
}, finally = DBI::dbDisconnect(con))
