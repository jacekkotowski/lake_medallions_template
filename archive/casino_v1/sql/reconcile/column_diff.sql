-- One column of reconcile_diff.sql: rows present on both sides whose value differs.
-- Placeholders: dataset (label), hazard_date (SQL expression or typed NULL for player_state),
--   column (name), differs (SQL condition over e.<column> and a.<column>).
SELECT
    {dataset}                                                   AS dataset,
    COALESCE(e.int_global_id_gosc, a.int_global_id_gosc)        AS int_global_id_gosc,
    {hazard_date}                                               AS hazard_date,
    {column}                                                    AS column_name,
    CAST(e.{`column`} AS VARCHAR)                               AS expected,
    CAST(a.{`column`} AS VARCHAR)                               AS actual
FROM pairs
WHERE e._present AND a._present AND ({differs})
