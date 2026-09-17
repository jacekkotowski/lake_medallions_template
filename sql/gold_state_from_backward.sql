-- gold_state_from_backward.sql — player_state, FULL mode (plan §3.5, §4.1 step 6).
-- One row per player seen in gold features_backward up to as_of_date: the running totals and
-- last-event dates the daily run needs to extend class-B features by one day.
-- The set of state columns is derived from the feature spec (R: spec_state_columns()).
-- Placeholders: backward_scan, as_of_date, state_aggregates (list of "<aggregate> AS <col>"), run_id.
WITH backward AS (                                  -- 1. all written feature rows up to as_of_date
    SELECT *
    FROM {backward_scan}
    WHERE hazard_date <= {as_of_date}
)
-- @final
SELECT                                              -- 2. fold each player's history into one row
    int_global_id_gosc,
    {state_aggregates*},
    CAST({as_of_date} AS DATE)                       AS _state_as_of,
    {run_id}                                         AS _state_run_id
FROM backward
GROUP BY int_global_id_gosc
