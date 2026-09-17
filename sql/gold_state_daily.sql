-- gold_state_daily.sql — player_state, DAILY mode (plan §4.2 step 6).
-- New state = the state as of the day before, extended by the gold features_backward rows written for
-- target_day. Players without a visit keep their row (only _state_as_of moves). Because the base is
-- always the state as of target_day − 1 (never the file being replaced), re-running a day cannot
-- add its values twice (plan §4.3 edge case 4).
-- Placeholders: previous_select (state as of target_day − 1), backward_scan, target_day,
--               state_folds (list of "<fold of p.* and t.*> AS <col>"), run_id.
WITH previous AS (                                  -- 1. state as of the day before
    SELECT * FROM ({previous_select}) AS p0
),
today AS (                                          -- 2. feature rows written for target_day
    SELECT *
    FROM {backward_scan}
    WHERE hazard_date = {target_day}
)
-- @final
SELECT                                              -- 3. fold today into yesterday's state
    COALESCE(t.int_global_id_gosc, p.int_global_id_gosc) AS int_global_id_gosc,
    {state_folds*},
    CAST({target_day} AS DATE)                       AS _state_as_of,
    {run_id}                                         AS _state_run_id
FROM previous AS p
FULL OUTER JOIN today AS t
  ON t.int_global_id_gosc = p.int_global_id_gosc
