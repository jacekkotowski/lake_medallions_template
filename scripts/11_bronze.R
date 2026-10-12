#!/usr/bin/env Rscript
# 11_bronze.R — step 11 alone: land the source events of a range in bronze (R/11_bronze.R).
# Usage: Rscript scripts/11_bronze.R [from [to]]     (default: config period; dates YYYY-MM-DD)
# Days already in bronze are skipped. The run is logged in data/_meta/runs.csv. Exits 1 on failure.
source(here::here("R", "setup.R"))
script_step("bronze")
