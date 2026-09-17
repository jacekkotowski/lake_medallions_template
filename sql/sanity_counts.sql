-- sanity_counts.sql — row counts behind the run-time sanity checks (plan §9, R/08_quality_checks.R).
-- One row of counts over the checked days; the R side compares them.
-- Placeholders: bronze_scan, silver_scan, backward_scan, forward_scan, state_scan, days (checked days),
--   as_of (the run's day), negative_hours (condition: any hours_* column below 0).
SELECT
    (SELECT count(*) FROM {bronze_scan}   WHERE doba_hazardowa IN ({days*}))                     AS bronze_rows,
    (SELECT count(*) FROM {silver_scan}   WHERE hazard_date IN ({days*}))                        AS silver_rows,
    (SELECT count(*) FROM {backward_scan} WHERE hazard_date IN ({days*}))                        AS backward_rows,
    (SELECT count(*) FROM {forward_scan}  WHERE hazard_date IN ({days*}))                        AS forward_rows,
    (SELECT count(*) FROM {silver_scan}   WHERE hazard_date IN ({days*}) AND ({negative_hours})) AS negative_hour_rows,
    (SELECT count(DISTINCT int_global_id_gosc) FROM {silver_scan} WHERE hazard_date <= {as_of})  AS silver_players,
    (SELECT count(*) FROM {state_scan})                                                          AS state_players,
    (SELECT max(_state_as_of) FROM {state_scan})                                                 AS state_as_of
