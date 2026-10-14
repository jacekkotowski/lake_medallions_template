# test-explore.R — drill(), explore_trend(), explore_points(), compare_selection(): measures in a
# filter context, on a hand-made table and on DuckDB; explore_data() on a simulated lake.

toy <- tibble(
  snapshot_date = as.Date("2025-03-02") + c(0, 0, 0, 0, 0, 7, 7, 7),
  tier = c("basic", "basic", "plus", "plus", "plus", "basic", "plus", "plus"),
  engagement_segment = c("new", "loyal", "new", "new", "loyal", "loyal", "new", "loyal"),
  customer_id = c(1, 2, 3, 4, 5, 2, 3, 5),
  revenue_30d = c(10, 20, 30, 40, 50, 25, 35, 55),
  churned_30d = c(1, 0, 0, NA, 1, 0, 0, 1),
  days_since_last_active = c(5, 1, 9, 2, 0, 3, 1, 0),
  revenue_90d = c(100, 200, 300, 400, 500, 210, 310, 510))
day1 <- filter(toy, snapshot_date == min(snapshot_date))
h <- explore_hierarchy(c("tier", "engagement_segment"), cfg)

test_that("the hierarchy always ends with the entity, once", {
  expect_equal(h, c("tier", "engagement_segment", cfg$entity))
  expect_equal(explore_hierarchy(c(cfg$entity, "tier"), cfg), c("tier", cfg$entity))
  expect_equal(explore_hierarchy(NULL, cfg), cfg$entity)
})

test_that("measures and dimensions the table cannot compute are left out", {
  expect_named(explore_measures(cfg, toy), c("customers", "revenue_30d", "churn_rate_30d"))
  expect_equal(explore_dimensions(toy, cfg), c("tier", "engagement_segment"))
})

test_that("drill summarises the measures by the next level, within the picked values", {
  top <- drill(day1, list(), h, cfg) |> arrange(tier)
  expect_equal(top$tier, c("basic", "plus"))
  expect_equal(top$customers, c(2, 3))
  expect_equal(top$revenue_30d, c(30, 120))
  expect_equal(top$churn_rate_30d, c(0.5, 0.5))          # NA is not "stayed"
  plus <- drill(day1, list(tier = "plus"), h, cfg) |> arrange(engagement_segment)
  expect_equal(plus$engagement_segment, c("loyal", "new"))
  expect_equal(sum(plus$revenue_30d), top$revenue_30d[top$tier == "plus"])   # parts add up to the parent
  expect_equal(drill(day1, list(tier = "plus", engagement_segment = "new"), h, cfg)[[cfg$entity]], c(3, 4))
})

test_that("drill runs in DuckDB through dbplyr and gives the same numbers", {
  con <- test_con(test_cfg())
  duckdb::duckdb_register(con, "toy", day1)
  expect_equal(drill(tbl(con, "toy"), list(tier = "plus"), h, cfg) |> arrange(engagement_segment),
               drill(day1, list(tier = "plus"), h, cfg) |> arrange(engagement_segment),
               ignore_attr = TRUE)
})

test_that("explore_trend gives the measure per snapshot for the context and the chosen members", {
  t <- explore_trend(toy, list(tier = "plus"), h, "revenue_30d", c("new", "loyal"), cfg)
  expect_equal(sort(unique(t$member)), c("All", "loyal", "new"))
  all <- filter(t, member == "All")
  expect_equal(all$value, c(120, 90))                     # plus on each snapshot
  parts <- filter(t, member != "All") |> summarise(value = sum(value), .by = snapshot_date) |> arrange(snapshot_date)
  expect_equal(parts$value, all$value)                    # the members add up to the context
  con <- test_con(test_cfg())
  duckdb::duckdb_register(con, "toy", toy)
  expect_equal(explore_trend(tbl(con, "toy"), list(tier = "plus"), h, "revenue_30d", c("new", "loyal"), cfg),
               t, ignore_attr = TRUE)
})

test_that("explore_points gives one row per id in the context, the largest by y, capped", {
  small <- cfg
  small$explore$scatter$max_points <- 2
  p <- explore_points(day1, list(tier = "plus"), h, small)
  expect_equal(p[[cfg$entity]], c(5, 4))
  expect_named(p, c(cfg$entity, "engagement_segment", "days_since_last_active", "revenue_90d"))
})

test_that("compare_selection splits the context into the brushed group and the rest", {
  both <- compare_selection(day1, list(tier = "plus"), c(3, 5), cfg)
  expect_equal(both$group, c("selected", "rest"))
  expect_equal(both$revenue_30d, c(80, 40))
  expect_equal(sum(both$customers), 3)                    # the context, split in two
  con <- test_con(test_cfg())
  duckdb::duckdb_register(con, "toy", day1)
  expect_equal(compare_selection(tbl(con, "toy"), list(tier = "plus"), c(3, 5), cfg), both,
               ignore_attr = TRUE)
})

test_that("explore_data keeps one row per entity and snapshot and adds the views' dimensions", {
  cfg <- sim_cfg(); con <- test_con(cfg)
  run_rebuild(cfg, spec)
  views_register(con, cfg)
  data <- explore_data(con, cfg)
  expect_equal(data |> count() |> pull(n), tbl(con, "features") |> count() |> pull(n))
  expect_true(all(c("tier", "city", "store_name", "churned_30d") %in% colnames(data)))
  expect_false("risk_band" %in% colnames(data))           # no scores yet: the derived band waits
  expect_false("mean_p_churn" %in% names(explore_measures(cfg, data)))
  s <- data |> filter(snapshot_date == max(snapshot_date, na.rm = TRUE))
  by_city <- drill(s, list(), explore_hierarchy("city", cfg), cfg)
  expect_equal(sum(by_city$customers), s |> count() |> pull(n))
})
