# test-contracts.R — contract_check(): clean rows pass; every kind of violation is reported at once.

contract <- list(
  dataset = "toy", key = list("id"),
  columns = list(
    id     = list(type = "INTEGER", nullable = FALSE),
    kind   = list(type = "VARCHAR", allowed = list("a", "b")),
    amount = list(type = "DOUBLE", min = 0, max = 100),
    note   = list(type = "VARCHAR")))

# (a literal 10.0 is DECIMAL(3,1) in DuckDB, not DOUBLE — the contract would rightly reject it)
clean <- "SELECT * FROM (VALUES (1, 'a', 10.0::DOUBLE, 'x'), (2, 'b', NULL, NULL)) v(id, kind, amount, note)"

test_that("clean rows pass and every check is returned with zero bad rows", {
  cfg <- test_cfg(); con <- test_con(cfg)
  checks <- contract_check(con, DBI::SQL(clean), contract)
  expect_true(all(checks$bad_rows == 0))
  expect_setequal(checks$check, c("not null", "allowed values", ">= 0", "<= 100", "unique key"))
})

test_that("all violations are collected into one contract_error", {
  cfg <- test_cfg(); con <- test_con(cfg)
  dirty <- "SELECT * FROM (VALUES (1, 'a', -5.0::DOUBLE, 1), (1, 'c', 500.0, 2), (NULL, 'b', 1.0, 3))
              v(id, kind, amount, extra)"      # note missing, extra unexpected, id duplicated + NULL
  err <- expect_error(contract_check(con, DBI::SQL(dirty), contract), class = "contract_error")
  v <- err$violations

  expect_true(all(c("missing column", "unexpected column", "not null", "allowed values", ">= 0",
                    "<= 100", "unique key") %in% v$check))
  expect_equal(v$bad_rows[v$check == "allowed values"], 1L)
  expect_equal(v$bad_rows[v$check == "unique key"], 1L)
  expect_equal(v$column[v$check == "unexpected column"], "extra")
})

test_that("wrong types and missing extra columns are violations", {
  cfg <- test_cfg(); con <- test_con(cfg)
  typed <- "SELECT 1::BIGINT AS id, 'a' AS kind, 1.0::DOUBLE AS amount, 'n' AS note"
  err <- expect_error(contract_check(con, DBI::SQL(typed), contract, more_columns = "feature_x"),
                      class = "contract_error")
  expect_true("type BIGINT, expected INTEGER" %in% err$violations$check)
  expect_true(any(err$violations$column == "feature_x" & err$violations$check == "missing column"))
})
