-- gold_input_frame_daily.sql — DAILY mode input of the feature engine (plan §4.2 step 5, §7.2).
-- Players active on target_day ("touched"), silver of [target_day − W_MAX, target_day] densified the
-- same way as in full mode, plus the player's state as of the day before (columns state__*).
-- The spine starts at the window start, or at the player's first visit if that is later, so every
-- frame of up to W_MAX days sees exactly the rows it sees in full mode.
-- Placeholders: silver_scan, state_select (SELECT over the state as of target_day − 1),
--               target_day, window_from, frame_columns, state_columns (list of "st.col AS state__col").
WITH touched AS (                                   -- 1. players with a visit on target_day
    SELECT DISTINCT int_global_id_gosc
    FROM {silver_scan}
    WHERE hazard_date = {target_day}
),
state AS (                                          -- 2. their stored running totals (none for new players)
    SELECT *
    FROM ({state_select}) AS st
    WHERE int_global_id_gosc IN (SELECT int_global_id_gosc FROM touched)
),
silver AS (                                         -- 3. their silver rows inside the window
    SELECT *
    FROM {silver_scan}
    WHERE hazard_date BETWEEN {window_from} AND {target_day}
      AND int_global_id_gosc IN (SELECT int_global_id_gosc FROM touched)
),
bounds AS (                                         -- 4. spine start: window start or first visit
    SELECT t.int_global_id_gosc,
           greatest(CAST({window_from} AS DATE),
                    COALESCE(st.first_active_date, w.first_in_window)) AS spine_from
    FROM touched AS t
    LEFT JOIN state AS st USING (int_global_id_gosc)
    LEFT JOIN (SELECT int_global_id_gosc, min(hazard_date) AS first_in_window
               FROM silver GROUP BY int_global_id_gosc) AS w USING (int_global_id_gosc)
),
spine AS (                                          -- 5. every calendar day up to target_day
    SELECT int_global_id_gosc,
           CAST(unnest(generate_series(spine_from::TIMESTAMP, CAST({target_day} AS TIMESTAMP), INTERVAL 1 DAY))
                AS DATE) AS hazard_date
    FROM bounds
)
-- @final
SELECT                                              -- 6. spine LEFT JOIN silver, plus state columns
    sp.int_global_id_gosc,
    sp.hazard_date,
    {frame_columns*},
    (s.hazard_date IS NOT NULL)::INTEGER             AS is_active,
    year(sp.hazard_date)::INTEGER                    AS year,
    month(sp.hazard_date)::INTEGER                   AS month,
    {state_columns*}
FROM spine AS sp
LEFT JOIN silver AS s
  ON s.int_global_id_gosc = sp.int_global_id_gosc AND s.hazard_date = sp.hazard_date
LEFT JOIN state AS st
  ON st.int_global_id_gosc = sp.int_global_id_gosc
