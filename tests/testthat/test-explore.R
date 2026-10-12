# test-explore.R — drill(), explore_points(), compare_selection(): measures in a filter context,
# on a hand-made table and on DuckDB.

toy <- tibble(
  tier = c("basic", "basic", "plus", "plus", "plus"),
  engagement_segment = c("new", "loyal", "new", "new", "loyal"),
  customer_id = c(1, 2, 3, 4, 5),
  revenue_7d = c(10, 20, 30, 40, 50),
  churned_30d = c(1, 0, 0, NA, 1),
  days_since_last_active = c(5, 1, 9, 2, 0),
  revenue_90d = c(100, 200, 300, 400, 500))

test_that("drill summarises the measures by the next level, within the picked values", {
  top <- drill(toy, list(), cfg) |> arrange(tier)
  expect_equal(top$tier, c("basic", "plus"))
  expect_equal(top$customers, c(2, 3))
  expect_equal(top$revenue_7d, c(30, 120))
  expect_equal(top$churn_rate_30d, c(0.5, 0.5))          # NA is not "stayed"
  plus <- drill(toy, list(tier = "plus"), cfg) |> arrange(engagement_segment)
  expect_equal(plus$engagement_segment, c("loyal", "new"))
  expect_equal(sum(plus$revenue_7d), top$revenue_7d[top$tier == "plus"])   # parts add up to the parent
  expect_equal(drill(toy, list(tier = "plus", engagement_segment = "new"), cfg)$customer_id, c(3, 4))
})

test_that("drill runs in DuckDB through dbplyr and gives the same numbers", {
  con <- test_con(test_cfg())
  duckdb::duckdb_register(con, "toy", toy)
  expect_equal(drill(tbl(con, "toy"), list(tier = "plus"), cfg) |> arrange(engagement_segment),
               drill(toy, list(tier = "plus"), cfg) |> arrange(engagement_segment),
               ignore_attr = TRUE)
})

test_that("explore_points gives one row per id in the context, the largest by y, capped", {
  small <- cfg
  small$explore$scatter$max_points <- 2
  p <- explore_points(toy, list(tier = "plus"), small)
  expect_equal(p$customer_id, c(5, 4))
  expect_named(p, c("customer_id", "engagement_segment", "days_since_last_active", "revenue_90d"))
})

test_that("compare_selection splits the context into the brushed group and the rest", {
  both <- compare_selection(toy, list(tier = "plus"), c(3, 5), cfg)
  expect_equal(both$group, c("selected", "rest"))
  expect_equal(both$revenue_7d, c(80, 40))
  expect_equal(sum(both$customers), 3)                    # the context, split in two
  con <- test_con(test_cfg())
  duckdb::duckdb_register(con, "toy", toy)
  expect_equal(compare_selection(tbl(con, "toy"), list(tier = "plus"), c(3, 5), cfg), both,
               ignore_attr = TRUE)
})
