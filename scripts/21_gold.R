#!/usr/bin/env Rscript
# 21_gold.R — step 21 alone: silver -> gold features for the snapshot dates in a range (R/21_gold.R).
# Usage: Rscript scripts/21_gold.R [from [to]]       (default: config period; dates YYYY-MM-DD)
# Needs silver up to those dates (scripts/20_silver.R). Writes data/_meta/features_compiled.sql:
# read it to see exactly what ran. Exits 1 on failure.
source(here::here("R", "setup.R"))
script_step("gold")
