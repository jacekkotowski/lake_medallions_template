-- silver_vip_scd2.sql — VIP status history as SCD2 intervals, full rebuild (plan §3.3 step 5).
-- One row per player per run of consecutive active days with the same end-of-day status.
-- valid_from = first day of the run; valid_to = the day before the next run starts (NULL = still open).
-- Days without a visit belong to the interval that was open: status is assumed unchanged until seen.
-- Placeholders: silver_scan, as_of_date (last silver day included), run_id.
WITH daily_status AS (                              -- 1. end-of-day status of every active day
    SELECT int_global_id_gosc, hazard_date, status_vip_eod
    FROM {silver_scan}
    WHERE hazard_date <= {as_of_date}
),
changes AS (                                        -- 2. does a new interval start on this day?
    SELECT *,
        -- LAG looks at the player's previous active day. IS DISTINCT FROM treats NULL as a value;
        -- a player's first day (no previous day) always starts an interval.
        (lag(hazard_date) OVER w IS NULL
         OR status_vip_eod IS DISTINCT FROM lag(status_vip_eod) OVER w)::INTEGER AS is_start
    FROM daily_status
    WINDOW w AS (PARTITION BY int_global_id_gosc ORDER BY hazard_date)
),
islands AS (                                        -- 3. number the runs: running count of starts
    SELECT *,
        sum(is_start) OVER (PARTITION BY int_global_id_gosc ORDER BY hazard_date
                            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS run_no
    FROM changes
),
intervals AS (                                      -- 4. one row per run
    SELECT int_global_id_gosc, run_no,
           any_value(status_vip_eod) AS status_vip_eod,   -- identical within a run
           min(hazard_date)          AS valid_from
    FROM islands
    GROUP BY int_global_id_gosc, run_no
)
-- @final
SELECT
    int_global_id_gosc,
    status_vip_eod,
    valid_from,
    -- LEAD: the next run's first day closes this interval on the day before it
    CAST(lead(valid_from) OVER (PARTITION BY int_global_id_gosc ORDER BY valid_from)
         - INTERVAL 1 DAY AS DATE)                                    AS valid_to,
    {run_id}                                                          AS _scd2_run_id
FROM intervals
