-- reconcile_diff.sql — compare what a full rebuild computes (expected) with what the incremental
-- pipeline stored (actual) for one dataset, cell by cell (plan §4.4).
-- Output: one row per differing cell, plus one row per key present on only one side.
-- Each side gets a _present marker: in a FULL OUTER JOIN a missing side is a struct of NULL fields,
-- so "e._present IS NULL" is how "no expected row" is detected.
-- Placeholders: expected_sql, actual_sql, join_condition (e.k = a.k AND …), checks (SQL: the per-column
--   and missing-row SELECTs from sql/reconcile/*.sql joined with UNION ALL).
WITH expected AS (                                  -- 1. full-rebuild result for the sample
    SELECT *, TRUE AS _present FROM ({expected_sql}) AS x
),
actual AS (                                         -- 2. stored incremental result for the same rows
    SELECT *, TRUE AS _present FROM ({actual_sql}) AS y
),
pairs AS (                                          -- 3. one row per key; e and a are whole-row structs
    SELECT e, a
    FROM expected AS e
    FULL OUTER JOIN actual AS a ON {join_condition}
)
-- @final
{checks}
