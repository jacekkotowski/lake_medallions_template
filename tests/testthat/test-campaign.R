# test-campaign.R — step 35: the campaign event study on a small simulated lake (model_cfg():
# January to August, so the latest campaign with a loaded POST is c04, Summer offer).

study_lake <- local({
  cache <- NULL
  \() {
    if (is.null(cache)) {
      env <- new.env()
      cfg <- model_cfg(env = env)
      # a clear effect on a small lake: more responders, a stronger boost
      cfg$simulator <- utils::modifyList(cfg$simulator, list(
        response_boost = 3, profiles = map(cfg$simulator$profiles, \(p) list(p_response = 0.5))))
      con <- db_connect(cfg)
      run_rebuild(cfg, spec)
      cache <<- list(cfg = cfg, con = con, env = env, study = campaign_study(con, cfg))
    }
    cache
  }
})

test_that("the study picks the latest complete campaign and splits the PRE-active entities into groups", {
  l <- study_lake(); s <- l$study; cfg <- l$cfg
  expect_equal(s$campaign$moment_id, "c04")
  expect_equal(sum(s$periods$period == "ACTION"), as.integer(s$campaign$end_date - s$campaign$start_date) + 1)
  expect_equal(sum(str_starts(s$periods$period, "PRE")), cfg$models$campaign$pre_days)
  expect_setequal(s$sizes$group, c("responded", "contacted, no response", "not contacted"))

  # every responder has a response event for this campaign
  responders <- lake_tbl(l$con, cfg, "bronze", "events", "event_date") |>
    filter(campaign_id == "c04", event_type == "campaign_response") |>
    distinct(customer_id) |> pull(customer_id)
  groups <- campaign_groups(l$con, cfg, s$campaign, s$periods)
  expect_true(all(groups$customer_id[groups$group == "responded"] %in% responders))
  expect_equal(sum(s$sizes$entities), nrow(groups))
  expect_error(campaign_pick(l$con, cfg, "c99"), "No campaign")
})

test_that("the rates are per day, with zeros for inactive entities", {
  l <- study_lake(); s <- l$study; cfg <- l$cfg
  groups <- campaign_groups(l$con, cfg, s$campaign, s$periods)
  rates <- campaign_rates(l$con, cfg, groups, s$periods)
  expect_equal(nrow(rates), nrow(groups) * length(cfg$models$campaign$kpis))   # the scaffold
  one <- groups$customer_id[1]
  action <- s$periods$date[s$periods$period == "ACTION"]
  by_hand <- lake_tbl(l$con, cfg, "silver", "customer_day", "activity_date") |>
    filter(customer_id == !!one, activity_date %in% !!action) |>
    summarise(n = sum(is_active, na.rm = TRUE)) |> pull(n)
  expect_equal(filter(rates, customer_id == one, kpi == "active_days")$ACTION, coalesce(by_hand, 0) / length(action))
})

test_that("responders are more active during the campaign (the simulator's boost), and not before", {
  e <- study_lake()$study$effects |> filter(comparison == "responded vs not contacted", kpi == "active_days")
  expect_gt(e$lower[e$window == "action"], 0)
  expect_lt(e$lower[e$window == "placebo"], 0)                          # the placebo interval holds 0
  expect_gt(e$upper[e$window == "placebo"], 0)
})

test_that("the difference-in-differences helper agrees with hand-made cases, and is seeded", {
  expect_equal(campaign_did(c(1, 1), c(0, 0), 10), tibble(effect = 1, lower = 1, upper = 1))
  expect_equal(campaign_did(c(3, 1), c(1, 1), 1)$effect, 1)
  expect_true(is.na(campaign_did(c(1, 2), numeric(), 10)$effect))      # an empty arm: no effect, no error
  l <- study_lake()
  expect_equal(campaign_study(l$con, l$cfg)$effects, l$study$effects)
})
