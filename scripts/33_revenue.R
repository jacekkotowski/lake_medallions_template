#!/usr/bin/env Rscript
# 33_revenue.R — step 33: train and evaluate the revenue regression (R/33_revenue.R), then predict
# every snapshot in the lake. Afterwards the pipeline step "revenue" predicts each new snapshot.
# Usage: Rscript scripts/33_revenue.R          (after scripts/run_rebuild.R; exits 1 on failure)
# Prints the holdout quality of glmnet, the random forest and the naive baseline.
source(here::here("R", "setup.R"))
con <- db_connect(cfg)
tryCatch({
  views_register(con, cfg)
  t0 <- Sys.time()
  bundle <- revenue_train(con, cfg)
  print(bundle$windows)
  print(filter(bundle$metrics, set == "holdout") |> select(model, n, mean_actual, mean_pred, rmse, mae, rsq, bias, capture))
  cli::cli_alert_success("Revenue model saved ({sum(bundle$coefficients$beta != 0) - 1} non-zero coefficients) in {round(as.numeric(Sys.time() - t0, units = 'secs'))} s.")
  steps <- run_steps(cfg, spec, "revenue")
  cli::cli_alert_success("Predicted {sum(steps$rows, na.rm = TRUE)} entity-snapshots.")
}, error = \(e) {
  message(rlang::cnd_message(e))
  quit(status = 1)
}, finally = DBI::dbDisconnect(con))
