#!/usr/bin/env Rscript
# 22_views.R — step 22: register the views (R/22_views.R) and print what the lake holds.
# Usage: Rscript scripts/22_views.R
# Views are never materialised, so nothing is written. In R, the same in two lines:
#   con <- db_connect(cfg); views_register(con, cfg)
#   tbl(con, "training_table") |> count(snapshot_date)
source(here::here("R", "setup.R"))
con <- db_connect(cfg)
tryCatch({
  views_register(con, cfg)
  print(views_summary(con), n = Inf)
  tbl(con, "training_table") |> head(3) |> collect() |> glimpse()
}, error = \(e) {
  message(rlang::cnd_message(e))
  quit(status = 1)
}, finally = DBI::dbDisconnect(con))
