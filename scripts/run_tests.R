#!/usr/bin/env Rscript
# run_tests.R — run the test suite from the project root; exit 1 if anything fails.
# Usage: Rscript scripts/run_tests.R            # every file in tests/testthat
#        Rscript scripts/run_tests.R features   # only test files whose name matches "features"
args <- commandArgs(trailingOnly = TRUE)

results <- testthat::test_dir(
  here::here("tests", "testthat"),
  filter = if (length(args) > 0) args[[1]] else NULL,
  reporter = testthat::ProgressReporter$new(show_praise = FALSE),
  stop_on_failure = FALSE)

totals <- tibble::as_tibble(results) |>
  dplyr::summarise(expectations = sum(nb), failed = sum(failed) + sum(error), skipped = sum(skipped))
cat(glue::glue("\n{totals$expectations} expectations, {totals$failed} failed, {totals$skipped} skipped\n\n"))
quit(status = as.integer(totals$failed > 0))
