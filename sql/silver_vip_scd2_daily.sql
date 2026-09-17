-- silver_vip_scd2_daily.sql — extend the SCD2 intervals by one hazard day (plan §4.2 step 4).
-- Reads the stored intervals and the silver rows of target_day; the result replaces the whole table.
-- Must give exactly what silver_vip_scd2.sql gives with as_of_date = target_day.
-- Placeholders: previous_select (stored intervals, or a typed empty SELECT), silver_scan, target_day, run_id.
WITH previous AS (                                  -- 1. the stored intervals
{previous_select}
),
rewound AS (                                        -- 2. undo an earlier run of target_day (idempotency)
    -- A run of target_day can only have (a) opened intervals starting on target_day and (b) closed
    -- open intervals on the day before. Dropping (a) and reopening (b) restores the state before it.
    SELECT int_global_id_gosc, status_vip_eod, valid_from,
           CASE WHEN valid_to >= CAST({target_day} - INTERVAL 1 DAY AS DATE) THEN NULL
                ELSE valid_to END AS valid_to
    FROM previous
    WHERE valid_from < {target_day}
),
today AS (                                          -- 3. end-of-day status of players active today
    SELECT int_global_id_gosc, status_vip_eod
    FROM {silver_scan}
    WHERE hazard_date = {target_day}
),
changed AS (                                        -- 4. players who need a new interval today
    SELECT t.int_global_id_gosc, t.status_vip_eod
    FROM today AS t
    LEFT JOIN rewound AS o
      ON o.int_global_id_gosc = t.int_global_id_gosc AND o.valid_to IS NULL
    WHERE o.int_global_id_gosc IS NULL                         -- new player: no open interval
       OR t.status_vip_eod IS DISTINCT FROM o.status_vip_eod    -- status differs from the open one
)
-- @final
SELECT                                              -- 5a. old intervals; close the open one of changed players
    r.int_global_id_gosc,
    r.status_vip_eod,
    r.valid_from,
    CASE WHEN r.valid_to IS NULL AND c.int_global_id_gosc IS NOT NULL
         THEN CAST({target_day} - INTERVAL 1 DAY AS DATE)
         ELSE r.valid_to END                                  AS valid_to,
    {run_id}                                                  AS _scd2_run_id
FROM rewound AS r
LEFT JOIN changed AS c USING (int_global_id_gosc)
UNION ALL
SELECT                                              -- 5b. new open intervals starting today
    int_global_id_gosc,
    status_vip_eod,
    {target_day}                                              AS valid_from,
    CAST(NULL AS DATE)                                        AS valid_to,
    {run_id}                                                  AS _scd2_run_id
FROM changed
