#!/usr/bin/env Rscript
# shaper_init.R — write archive/shaper/init.sql: the semantic layer (sql/views.sql) with the
# container's paths, loaded into tables at start.
# Usage: Rscript archive/shaper/shaper_init.R      (from the project root; exits 1 on failure)
# Run it once after the first rebuild, and again whenever sql/views.sql, the label horizons, the
# tiers or archive/shaper/config.yml change; then restart Shaper. A plain lake rebuild needs only the
# restart: Shaper loads the lake into tables at start. The code lives in archive/shaper/R/shaper.R.
source(here::here("R", "setup.R"))
source(here::here("archive", "shaper", "R", "shaper.R"))
cfg <- shaper_cfg(cfg)

tryCatch({
  path <- shaper_write_init(cfg)
  cli::cli_alert_success("Wrote {.path {path}}. Next: {.code docker compose -f archive/shaper/docker-compose.yml restart} ({.code up -d} if it isn't running)")
}, error = \(e) {
  message(rlang::cnd_message(e))   # the message and its causes, without a backtrace
  quit(status = 1)
})
