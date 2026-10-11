#!/usr/bin/env Rscript
source(here::here("R", "00_setup.R"))
library(testthat)
res <- testthat::test_dir(here::here("tests", "testthat"), reporter = "summary", stop_on_failure = TRUE)
