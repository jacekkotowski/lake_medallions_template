# Step 5 (plan §7.1): spec validation — invalid rows rejected with all problems listed, W_MAX derived.

#' A spec data frame from rows given as named lists (missing cells empty)
spec_rows <- function(...) {
  rows <- list(...)
  purrr::map(rows, function(r) {
    base <- as.list(rlang::set_names(rep(NA_character_, length(SPEC_COLUMNS)), SPEC_COLUMNS))
    tibble::as_tibble(utils::modifyList(base, r))
  }) |> purrr::list_rbind()
}

tenure_row <- list(feature_name = "days_since_first_visit", family = "counter_since_event",
                   event_trigger = "pierwszy_holding_eod", event_which = "first")

test_that("the shipped spec is valid, with classes, levels and W_MAX", {
  spec <- spec_load(cfg)
  expect_equal(attr(spec, "w_max"), 90L)
  expect_setequal(unique(spec$class), c("A", "B", "C"))
  expect_equal(attr(spec, "h_max"), 90L)                              # labels 30/60/90, after-sums 30
  expect_equal(spec$class[spec$feature_name == "bet_{h}d_after"], "C")
  expect_equal(spec$class[spec$feature_name == "bet_amt_day_ma{h}"], "A")
  expect_equal(spec$class[spec$feature_name == "ltv_bet_before"], "B")
  # avg_days_between_visits reads gap_sum_incl, which reads days_since_prev_visit -> level 3
  expect_equal(spec$level[spec$feature_name == "avg_days_between_visits"], 3L)
  expect_true("days_since_last_vip_upgrade" %in% spec$feature_name)
  expect_equal(spec$level[spec$feature_name == "days_since_last_vip_upgrade"], 2L)
})

test_that("W_MAX is the largest windowed horizon", {
  spec <- spec_validate(spec_rows(
    tenure_row,
    list(feature_name = "bet_lag{h}", family = "lag", source_column = "bet_amt_day", horizons = "1;14"),
    list(feature_name = "bet_{h}d", family = "rolling_sum", source_column = "bet_amt_day", horizons = "7;45")), cfg)
  expect_equal(attr(spec, "w_max"), 45L)
})

test_that("every problem is reported at once", {
  bad <- spec_rows(
    list(feature_name = "x", family = "no_such_family"),
    list(feature_name = "bet_lag", family = "lag", source_column = "bet_amt_day", horizons = "1"),      # no {h}
    list(feature_name = "y{h}", family = "rolling_sum", source_column = "nope", horizons = "7"),          # unknown column
    list(feature_name = "z", family = "cumulative", source_column = "bet_amt_day", inclusive = "2"),     # bad inclusive
    list(feature_name = "bet_amt_day", family = "cumulative", source_column = "bet_amt_day"),            # clashes with silver
    list(feature_name = "r", family = "frequency_ratio", source_column = "bet_amt_day",
         denominator = "bet_cnt_day; DROP TABLE x"),                                                       # forbidden chars
    list(feature_name = "e", family = "event_flag", source_column = "status_vip_sorter_eod", event_which = "up"),
    list(feature_name = "v{h}", family = "lag", source_column = "bet_amt_day", horizons = "1", lag_kind = "visit"))
  err <- expect_error(spec_validate(bad, cfg), class = "rd_spec_error")
  p <- err$problems
  expect_length(p, 8)
  expect_match(p[1], "unknown family 'no_such_family'")
  expect_match(p[2], "must contain \\{h\\}")
  expect_match(p[3], "unknown column\\(s\\) nope")
  expect_match(p[4], "inclusive must be 0 or 1")
  expect_match(p[5], "bet_amt_day already defined")
  expect_match(p[6], "denominator may only use")
  expect_match(p[7], "event_which must be one of change, increase, decrease")
  expect_match(p[8], "'visit' is not implemented")
})

test_that("references must point to silver or to an EARLIER row", {
  later <- spec_rows(
    list(feature_name = "ratio", family = "frequency_ratio", source_column = "visits", denominator = "1"),
    list(feature_name = "visits", family = "cumulative", source_column = "flag_any_activity_day", inclusive = "1"))
  err <- expect_error(spec_validate(later, cfg), class = "rd_spec_error")
  expect_match(err$problems, "unknown column\\(s\\) visits")
})

test_that("rolling_avg needs the tenure feature defined first", {
  no_tenure <- spec_rows(list(feature_name = "ma{h}", family = "rolling_avg", source_column = "bet_amt_day", horizons = "7"))
  err <- expect_error(spec_validate(no_tenure, cfg), class = "rd_spec_error")
  expect_match(err$problems, "days_since_first_visit")
})

test_that("a windowed feature may not read a history (class B) feature", {
  bad <- spec_rows(
    list(feature_name = "ltv", family = "cumulative", source_column = "bet_amt_day"),
    list(feature_name = "ltv_lag{h}", family = "lag", source_column = "ltv", horizons = "1"))
  err <- expect_error(spec_validate(bad, cfg), class = "rd_spec_error")
  expect_match(err$problems, "may only read silver columns or other lag / rolling_\\* features")
})

test_that("forward-looking rows: rolling sums/counts of silver only, not readable by other rows, raise H_MAX", {
  ok <- spec_validate(spec_rows(
    list(feature_name = "bet_{h}d_after", family = "rolling_sum", source_column = "bet_amt_day",
         horizons = "120", direction = "after")), cfg)
  expect_equal(ok$class, "C")
  expect_equal(attr(ok, "h_max"), 120L)
  expect_equal(attr(ok, "w_max"), 0L)

  bad <- spec_rows(
    tenure_row,
    list(feature_name = "ma_after{h}", family = "rolling_avg", source_column = "bet_amt_day", horizons = "7", direction = "after"),
    list(feature_name = "ltv", family = "cumulative", source_column = "bet_amt_day"),
    list(feature_name = "ltv_after{h}", family = "rolling_sum", source_column = "ltv", horizons = "7", direction = "after"),
    list(feature_name = "bet_{h}d_after", family = "rolling_sum", source_column = "bet_amt_day", horizons = "7", direction = "after"),
    list(feature_name = "ratio", family = "frequency_ratio", source_column = "bet_7d_after", denominator = "1"))
  err <- expect_error(spec_validate(bad, cfg), class = "rd_spec_error")
  expect_match(err$problems[1], "only supported for rolling_sum / rolling_count")
  expect_match(err$problems[2], "may only read silver columns")
  expect_match(err$problems[3], "cannot be read by other rows")
})
