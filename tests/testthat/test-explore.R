# test-explore.R — drill(): measures in a filter context, on a hand-made table and on DuckDB.

toy <- tibble(
  tier = c("basic", "basic", "plus", "plus", "plus"),
  engagement_segment = c("new", "loyal", "new", "new", "loyal"),
  customer_id = c(1, 2, 3, 4, 5),
  revenue_7d = c(10, 20, 30, 40, 50),
  churned_30d = c(1, 0, 0, NA, 1))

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
