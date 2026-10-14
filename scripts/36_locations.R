#!/usr/bin/env Rscript
# 36_locations.R — step 36: measures per store and city over every snapshot (R/36_locations.R).
# Usage: Rscript scripts/36_locations.R        (after scripts/run_rebuild.R; exits 1 on failure)
# Prints the latest snapshot per city and store; writes data/_meta/locations.csv (store x snapshot).
# The map: docs/36_locations.qmd, or locations_map() in a session.
source(here::here("R", "setup.R"))
con <- db_connect(cfg)
tryCatch({
  views_register(con, cfg)
  stores <- locations_summary(con, cfg, "store")
  write_csv(stores, file.path(cfg$paths$meta, "locations.csv"), na = "")
  latest <- max(stores$snapshot_date)
  cli::cli_alert_info("Snapshot {latest}, by city:")
  print(locations_summary(con, cfg, "city", latest) |> select(-snapshot_date, -lat, -lon), width = 120)
  cli::cli_alert_info("By store:")
  print(filter(stores, snapshot_date == latest) |> select(-snapshot_date, -lat, -lon), width = 120)
}, error = \(e) {
  message(rlang::cnd_message(e))
  quit(status = 1)
}, finally = DBI::dbDisconnect(con))
