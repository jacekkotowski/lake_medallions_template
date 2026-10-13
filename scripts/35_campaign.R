#!/usr/bin/env Rscript
# 35_campaign.R — step 35: the campaign event study (R/35_campaign.R).
# Usage: Rscript scripts/35_campaign.R [moment_id]   (default: models.campaign.campaign; exits 1 on failure)
# Prints the groups and the effects; writes data/_meta/campaign_effects.csv.
source(here::here("R", "setup.R"))
args <- commandArgs(trailingOnly = TRUE)
con <- db_connect(cfg)
tryCatch({
  study <- campaign_study(con, cfg, if (length(args)) args[[1]] else NULL)
  cli::cli_alert_info("{study$campaign$name} ({study$campaign$moment_id}): {study$campaign$start_date} .. {study$campaign$end_date}")
  print(study$sizes)
  print(study$effects |> select(comparison, kpi, window, effect, lower, upper, relative), n = Inf, width = 120)
  if (!is.null(study$by_segment)) print(filter(study$by_segment, kpi == first(names(cfg$models$campaign$kpis))))
  write_csv(mutate(study$effects, moment_id = study$campaign$moment_id, .before = 1),
            file.path(cfg$paths$meta, "campaign_effects.csv"), na = "")
}, error = \(e) {
  message(rlang::cnd_message(e))
  quit(status = 1)
}, finally = DBI::dbDisconnect(con))
