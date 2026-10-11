-- Missing rows of reconcile_diff.sql: keys that only one side has.
-- Placeholders: dataset (label), hazard_date (SQL expression or typed NULL for player_state).
SELECT
    {dataset}                                                   AS dataset,
    COALESCE(e.int_global_id_gosc, a.int_global_id_gosc)        AS int_global_id_gosc,
    {hazard_date}                                               AS hazard_date,
    '(row)'                                                     AS column_name,
    CASE WHEN e._present THEN 'present' ELSE 'absent' END       AS expected,
    CASE WHEN a._present THEN 'present' ELSE 'absent' END       AS actual
FROM pairs
WHERE e._present IS NULL OR a._present IS NULL
