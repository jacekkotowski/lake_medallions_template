# test-features.R — the behavioural layer on the hand-written fixture: every family checked by hand,
# no leakage, the population rule, spec validation and the generated catalog.

build_fixture_gold <- function(cfg, con, silver_to = cfg$period$end, snapshots = NULL) {
  bronze_ingest(con, cfg, cfg$period$start, cfg$period$end)
  silver_build(con, cfg, cfg$period$start, silver_to)
  gold_build(con, cfg, spec, snapshots %||% snapshot_dates(cfg, cfg$period$start, cfg$period$end))
}

gold_rows <- function(con, cfg) {
  DBI::dbGetQuery(con, str_c("SELECT * FROM ", lake_scan(cfg, "gold", "features", "snapshot_date", con))) |>
    as_tibble() |>
    arrange(snapshot_date, customer_id)
}

# Snapshot 2025-01-19, worked out by hand from the fixture (silver days on or before the 19th:
# 101: 01-02, 01-05, 01-15 contact only, 01-18 response + upgrade; 102: 01-03, 01-08, 01-15
# downgrade; 103: 01-04, 01-15 contact only). NA = "never happened" / undefined.
expected_0119 <- tribble(
  ~name,                             ~`101`,    ~`102`,     ~`103`,
  "tenure_days",                         17,        16,         15,
  "days_since_first_purchase",           17,        16,         NA,
  "days_to_tenure_anniversary",         348,       349,        350,
  "days_since_last_active",               1,         4,         15,
  "days_since_last_purchase",             1,         4,         NA,
  "days_since_last_support",             NA,        11,         NA,
  "active_days_7d",                       1,         1,          0,
  "active_days_30d",                      3,         3,          1,
  "active_days_90d",                      3,         3,          1,
  "active_days_lifetime",                 3,         3,          1,
  "purchase_days_90d",                    3,         2,          0,
  "active_share_lifetime",           3 / 18,    3 / 17,     1 / 16,
  "avg_days_between_active",          17 / 2,    16 / 2,         NA,
  "events_30d",                           8,         8,          1,
  "events_90d",                           8,         8,          1,
  "events_per_active_day_30d",        8 / 3,     8 / 3,          1,
  "high_intensity_days_30d",              0,         1,          0,
  "high_intensity_days_90d",              0,         1,          0,
  "max_daily_revenue_90d",               80,       300,          0,
  "revenue_7d",                          80,         0,          0,
  "revenue_30d",                        160,       300,          0,
  "revenue_90d",                        160,       300,          0,
  "revenue_lifetime",                   160,       300,          0,
  "purchases_90d",                        3,         2,          0,
  "refunds_90d",                          0,         0,          0,
  "big_spend_days_90d",                   0,         1,          0,
  "avg_basket_90d",                 160 / 3,       150,         NA,
  "revenue_trend_30_90",                  3,         3,         NA,
  "activity_trend_7_30",   (1 / 7) / (3 / 30), (1 / 7) / (3 / 30), 0,
  "tier_rank",                            2,         2,          1,
  "days_since_tier_change",               1,         4,         NA,
  "days_since_tier_upgrade",              1,        NA,         NA,
  "days_since_tier_downgrade",           NA,         4,         NA,
  "tier_changes_lifetime",                1,         1,          0,
  "active_days_since_tier_change",        0,         0,         NA,
  "days_since_last_contact",              4,        NA,          4,
  "days_since_last_response",             1,        NA,         NA,
  "active_days_since_last_response",      0,        NA,         NA,
  "contacts_lifetime",                    1,         0,          1,
  "responses_lifetime",                   1,         0,          0,
  "responses_90d",                        1,         0,          0,
  "response_rate_lifetime",               1,        NA,          0,
  "in_campaign",                          1,         1,          1,   # Winter sale 01-15 .. 01-28
  "days_since_campaign_start",            4,         4,          4,
  "days_to_next_campaign",               50,        50,         50,   # Spring launch starts 03-10
  "in_holiday_or_season",                 0,         0,          0
)

test_that("every feature of snapshot 2025-01-19 matches the hand-computed value", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  build_fixture_gold(cfg, con)
  numeric_features <- setdiff(spec$name, c("engagement_segment", "store"))   # the text features, tested below
  actual <- gold_rows(con, cfg) |>
    filter(snapshot_date == as.Date("2025-01-19")) |>
    select(customer_id, all_of(numeric_features)) |>
    pivot_longer(-customer_id, values_transform = as.numeric) |>
    pivot_wider(names_from = customer_id, values_from = value)

  expect_equal(actual$name, numeric_features)            # every spec feature, in spec order
  expect_equal(actual, expected_0119, tolerance = 1e-9)
})

test_that("the store is the last store a customer acted at; a contact-only day does not count", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  build_fixture_gold(cfg, con)
  stores <- gold_rows(con, cfg) |> filter(snapshot_date == as.Date("2025-01-19")) |>
    arrange(customer_id) |> pull(store)
  # 101: always s01; 102: s01, then s03 on 01-15; 103: s02 on 01-04, then only our contact on 01-15
  expect_equal(stores, c("s01", "s03", "s02"))
})

test_that("a categorical derived feature follows its CASE rule (checked against R on a simulated lake)", {
  cfg <- sim_cfg(); con <- test_con(cfg)
  run_rebuild(cfg, spec)
  rows <- DBI::dbGetQuery(con, str_c("SELECT * FROM ", lake_scan(cfg, "gold", "features", "snapshot_date", con))) |>
    as_tibble()
  expected <- case_when(rows$tenure_days < 28 ~ "new", rows$days_since_last_active <= 7 ~ "active",
                        rows$days_since_last_active <= 30 ~ "cooling", .default = "lapsing")
  expect_equal(rows$engagement_segment, expected)
  expect_setequal(unique(rows$engagement_segment), c("new", "active", "cooling", "lapsing"))
})

test_that("a week later the counters have moved on as expected", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  build_fixture_gold(cfg, con)
  c101 <- gold_rows(con, cfg) |> filter(snapshot_date == as.Date("2025-01-26"), customer_id == 101)
  expect_equal(c101$days_since_last_active, 0)          # active on the snapshot day itself
  expect_equal(c101$active_days_7d, 2)                  # 01-20 and 01-26
  expect_equal(c101$refunds_90d, 20)
  expect_equal(c101$active_days_since_last_response, 2) # active days after the 01-18 response
  expect_equal(c101$active_days_since_tier_change, 2)
  expect_equal(c101$in_campaign, 1)                     # Winter sale still runs on 01-26
})

test_that("no leakage: features on a date do not change when later days arrive", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  build_fixture_gold(cfg, con, silver_to = as.Date("2025-01-19"), snapshots = as.Date("2025-01-19"))
  only_past <- gold_rows(con, cfg)

  silver_build(con, cfg, as.Date("2025-01-20"), cfg$period$end)   # the future arrives
  gold_build(con, cfg, spec, as.Date("2025-01-19"))
  expect_equal(gold_rows(con, cfg), only_past)
})

test_that("the population drops customers inactive for longer than max_days_inactive", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  cfg$snapshots$max_days_inactive <- 10
  build_fixture_gold(cfg, con)
  on_0126 <- gold_rows(con, cfg) |> filter(snapshot_date == as.Date("2025-01-26"))
  expect_equal(on_0126$customer_id, c(101, 102))        # 103 was last active on 01-04
})

test_that("the compiled query and the expanded catalog are written for reading", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  build_fixture_gold(cfg, con)
  catalog <- read_csv(file.path(cfg$paths$meta, "feature_catalog.csv"), show_col_types = FALSE)
  expect_equal(catalog$name, spec$name)
  expect_setequal(unique(catalog$group), names(cfg$features$groups))
  expect_equal(catalog$code[catalog$name == "revenue_30d"],
               "coalesce(sum(if_else(activity_date > snapshot_date - 30L, revenue, NA), na.rm = TRUE), 0L)")
  compiled <- read_file(file.path(cfg$paths$meta, "features_compiled.sql"))
  expect_match(compiled, "snapshot_date >= RHS.activity_date", fixed = TRUE)   # the leakage guard, in SQL
  expect_match(compiled, "AS revenue_30d", fixed = TRUE)
})

test_that("validation reads where and expression as dplyr code and names unknown names", {
  bad <- tribble(
    ~name, ~group, ~family, ~column, ~windows, ~where, ~expression, ~description,
    "a", "recency", "days_since_last", NA, NA, "is_active = 1", NA, "SQL equals",
    "b", "recency", "days_since_last", NA, NA, "n_logins > 0", NA, "unknown silver column",
    "c", "trend", "derived", NA, NA, NA, "a / na_if(nope, 0)", "unknown feature",
    "d", "trend", "derived", NA, NA, NA, "case_when(a > 1 ~ 'x'", "not R",
    "e", "moments", "moment_active", NA, NA, "moment_kind == 'campaign'", NA, "unknown calendar column")
  path <- withr::local_tempfile(fileext = ".csv")
  write_csv(bad, path, na = "")
  cfg2 <- cfg; cfg2$features$spec_file <- path
  err <- expect_error(spec_load(cfg2), class = "spec_error")
  expect_length(err$problems, 5)
  expect_match(err$problems[1], "^a: .* uses `=`")
  expect_match(err$problems[2], "^b: unknown name n_logins")
  expect_match(err$problems[3], "^c: unknown name nope")
  expect_match(err$problems[4], "^d: cannot read")
  expect_match(err$problems[5], "^e: unknown name moment_kind")
})

test_that("spec validation reports every problem at once", {
  bad <- tribble(
    ~name, ~group, ~family, ~column, ~windows, ~where, ~expression, ~description,
    "a",       "monetary", "sum",       "nope",    NA,     NA, NA,  "unknown column",
    "b_{w}d",  "monetary", "sum",       "revenue", "7;x",  NA, NA,  "bad window")
  path <- withr::local_tempfile(fileext = ".csv")
  write_csv(bad, path, na = "")
  cfg2 <- cfg; cfg2$features$spec_file <- path
  err <- expect_error(spec_load(cfg2), class = "spec_error")
  expect_match(err$problems, "windows must be whole numbers")    # caught before expanding

  bad2 <- tribble(
    ~name, ~group, ~family, ~column, ~windows, ~where, ~expression, ~description,
    "a",     "monetary", "sum",       "nope",    NA,   NA, NA,       "unknown column",
    "b",     "nowhere",  "count_days", NA,       NA,   NA, NA,       "unknown group",
    "c",     "trend",    "median",    "revenue", NA,   NA, NA,       "unknown family",
    "d",     "trend",    "last_value", "revenue", "30", NA, NA,      "window on a state",
    "e",     "trend",    "derived",    NA,       NA,   NA, NA,       "no expression",
    "a",     "monetary", "count_days", NA,       NA,   NA, NA,       "duplicate name")
  write_csv(bad2, path, na = "")
  err <- expect_error(spec_load(cfg2), class = "spec_error")
  expect_length(err$problems, 6)
})

test_that("a feature whose compiled code does not bind is named (the safety net behind validation)", {
  cfg <- fixture_cfg(); con <- test_con(cfg)
  bronze_ingest(con, cfg, cfg$period$start, cfg$period$end)
  silver_build(con, cfg, cfg$period$start, cfg$period$end)
  broken <- spec |>
    mutate(code = if_else(name == "revenue_trend_30_90", "revenue_30d / no_such_feature", code))
  err <- expect_error(gold_build(con, cfg, broken, as.Date("2025-01-19")), class = "spec_error")
  expect_match(err$problems, "^revenue_trend_30_90: ")
})

test_that("snapshot dates follow the cadence", {
  c2 <- cfg
  c2$snapshots$cadence <- "month"
  expect_equal(snapshot_dates(c2, as.Date("2025-01-01"), as.Date("2025-03-31")),
               as.Date(c("2025-01-31", "2025-02-28", "2025-03-31")))
  c2$snapshots$cadence <- "week"
  expect_true(all(format(snapshot_dates(c2, as.Date("2025-01-01"), as.Date("2025-03-31")), "%u") == "7"))
})
