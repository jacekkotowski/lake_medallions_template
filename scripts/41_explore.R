#!/usr/bin/env Rscript
# 41_explore.R — step 41: start the Shiny drill-down app (apps/explore/explore.qmd, logic in
# R/41_explore.R) and open a browser.
# Usage: Rscript scripts/41_explore.R          (from the project root, on any OS; Ctrl+C stops it)
# Quarto runs the app's R session in the document's own folder, so the app is served from there;
# called from the project root directly, `quarto serve apps/explore/explore.qmd` fails.
# Needs a built lake (scripts/run_rebuild.R). Port: config explore.port.
cfg <- yaml::read_yaml(here::here("config", "config.yml"))
app_dir <- here::here("apps", "explore")

setwd(app_dir)
cli::cli_alert_info("Serving {.path apps/explore/explore.qmd} on http://127.0.0.1:{cfg$explore$port}")   # not localhost: browsers may try IPv6 first
quarto::quarto_serve("explore.qmd", port = cfg$explore$port, browse = TRUE)
