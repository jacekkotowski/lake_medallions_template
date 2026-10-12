#!/usr/bin/env Rscript
# 20_silver.R — step 20 alone: bronze events -> silver customer_day for a range (R/20_silver.R).
# Usage: Rscript scripts/20_silver.R [from [to]]     (default: config period; dates YYYY-MM-DD)
# Needs bronze for those days (scripts/11_bronze.R). Rewrites exactly those days. Exits 1 on failure.
source(here::here("R", "setup.R"))
script_step("silver")
