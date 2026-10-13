# helper-fixture.R — configs for the two test data sets.
#   fixture_cfg(): the hand-written 3-customer file tests/testthat/fixtures/events_small.csv
#                  (source.kind = files), January 2025 — every expected value is computed by hand
#   sim_cfg():     a small simulator (80 customers, Jan–Apr 2025) with generous marketing shares,
#                  so contacts, responses and tier moves all occur

#' Config reading the hand-written fixture through the files source
#' @param env environment owning the temporary lake
#' @return config list
fixture_cfg <- function(env = parent.frame()) {
  c <- test_cfg(env = env,
                source = list(kind = "files", files_glob = "events_small.csv"),
                period = list(start = as.Date("2025-01-01"), end = as.Date("2025-01-31")))
  c$paths$landing <- normalizePath(testthat::test_path("fixtures"), winslash = "/")
  c
}

#' Config for a simulated lake long enough to train a model on (8 months, 200 customers who all
#' join in January, so churners have had time to churn), with small, fast model settings
#' @param env environment owning the temporary lake
#' @return config list
model_cfg <- function(env = parent.frame()) {
  c <- test_cfg(env = env,
                period = list(start = as.Date("2025-01-01"), end = as.Date("2025-08-31")),
                simulator = list(n_customers = 200, join_window_days = 30))
  c$models$split <- list(holdout_weeks = 2, calibration_weeks = 3)
  c$models$churn$tuning <- list(folds = 3, penalty_log10 = list(-2, -1), n_penalty = 3, mixture = list(1))
  c$models$churn$forest <- list(trees = 50, min_n = 10)
  c$models$churn$bootstrap_reps <- 3
  c$models$revenue$tuning <- c$models$churn$tuning
  c$models$revenue$forest <- c$models$churn$forest
  c
}

#' Config for a small simulated lake
#' @param env environment owning the temporary lake
#' @return config list
sim_cfg <- function(env = parent.frame()) {
  test_cfg(env = env,
           period = list(start = as.Date("2025-01-01"), end = as.Date("2025-04-30")),
           simulator = list(n_customers = 80, join_window_days = 60, contact_share = 0.9,
                            profiles = map(cfg$simulator$profiles, \(p) list(p_response = 0.6))))
}
