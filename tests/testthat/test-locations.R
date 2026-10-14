# test-locations.R — step 36 and the stores in the simulator: every own action has a known store,
# our contacts have none, and the per-place measures add up.

test_that("the simulator gives every customer action a store from locations.csv, and contacts none", {
  cfg <- sim_cfg(); con <- test_con(cfg)
  run_rebuild(cfg, spec)
  stores <- read_csv(cfg$locations_file, show_col_types = FALSE)$store_id
  events <- lake_tbl(con, cfg, "bronze", "events", "event_date") |> count(event_type, store_id) |> collect()
  expect_true(all(is.na(events$store_id[events$event_type == "campaign_contact"])))
  expect_true(all(events$store_id[events$event_type != "campaign_contact"] %in% stores))
  # most of a customer's actions are at one (home) store
  home <- lake_tbl(con, cfg, "bronze", "events", "event_date") |>
    filter(!is.na(store_id)) |>
    count(customer_id, store_id) |>
    mutate(share = n / sum(n, na.rm = TRUE), .by = customer_id) |>
    summarise(top = max(share, na.rm = TRUE), .by = customer_id) |>
    collect()
  expect_gt(median(home$top), 1 - 2 * cfg$simulator$away_share)
})

test_that("measures per store add up to the city and to the lake; model measures appear with their views", {
  cfg <- sim_cfg(); con <- test_con(cfg)
  run_rebuild(cfg, spec)
  views_register(con, cfg)
  stores <- locations_summary(con, cfg, "store")
  expect_false("mean_p_churn" %in% names(stores))                     # no scores step has run
  per_snapshot <- tbl(con, "features") |> filter(!is.na(store)) |> count(snapshot_date) |> collect() |> arrange(snapshot_date)
  expect_equal(summarise(stores, n = sum(customers), .by = snapshot_date) |> arrange(snapshot_date) |> pull(n),
               as.numeric(per_snapshot$n))
  cities <- locations_summary(con, cfg, "city")
  expect_equal(sum(cities$revenue_30d), sum(stores$revenue_30d))
  expect_true(all(between(stores$active_share, 0, 1)))
  expect_s3_class(locations_map(filter(stores, snapshot_date == max(snapshot_date)), "active_share"), "leaflet")
})

test_that("store distances are great-circle kilometres", {
  cfg <- sim_cfg(); con <- test_con(cfg)
  run_rebuild(cfg, spec)
  views_register(con, cfg)
  points <- locations_sf(con)
  expect_s3_class(points, "sf")
  warsaw <- filter(points, city == "Warsaw")
  expect_true(all(warsaw$nearest_km < 10))                            # two stores in one city
  expect_true(all(between(filter(points, city != "Warsaw")$nearest_km, 50, 400)))
})
