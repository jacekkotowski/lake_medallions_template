#!/usr/bin/env Rscript
# 12_quality.R — step 12 alone: data-quality checks on the bronze days of a range (R/12_quality.R).
# Usage: Rscript scripts/12_quality.R [from [to]]   (default: config period; dates YYYY-MM-DD)
# Prints the warnings; every result is in the `quality` view. Exits 1 only if the step itself fails:
# a quality warning is information, not a failure.
source(here::here("R", "setup.R"))
script_step("quality")
