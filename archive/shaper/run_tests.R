#!/usr/bin/env Rscript
# run_tests.R — the Shaper extra's tests: path mapping, compose mounts, the snapshot, and an offline
# dry run of every dashboard. No Docker needed. Exits 1 if anything fails.
# Usage: Rscript archive/shaper/run_tests.R          (from the project root)
results <- testthat::test_dir(
  here::here("archive", "shaper", "tests"),
  reporter = testthat::ProgressReporter$new(show_praise = FALSE),
  stop_on_failure = FALSE)

totals <- tibble::as_tibble(results) |>
  dplyr::summarise(expectations = sum(nb), failed = sum(failed) + sum(error), skipped = sum(skipped))
cat(glue::glue("\n{totals$expectations} expectations, {totals$failed} failed, {totals$skipped} skipped\n\n"))
quit(status = as.integer(totals$failed > 0))
