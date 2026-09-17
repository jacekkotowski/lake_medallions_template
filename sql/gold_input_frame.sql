-- gold_input_frame.sql — FULL mode input of the feature engine (plan §7.2 step 2), registered as the
-- temp view feat_input. One row per player per CALENDAR day from the player's first to last visit
-- (the "densified spine"), so that calendar lags and RANGE frames see every day.
-- Visit days carry the silver row (is_active = 1); other days carry 0 in measure columns and NULL in
-- the no-fill columns (is_active = 0). The spine is an implementation detail: only is_active = 1 rows
-- are written to gold.
-- Placeholders: silver_scan, date_to, player_filter (SQL, e.g. a hash bucket, or TRUE),
--               frame_columns (list of "COALESCE(s.col, 0) AS col" / "s.col AS col" fragments).
WITH silver AS (                                    -- 1. silver rows in scope
    SELECT *
    FROM {silver_scan}
    WHERE hazard_date <= {date_to}
      AND {player_filter}
),
bounds AS (                                         -- 2. first and last visit per player
    SELECT int_global_id_gosc, min(hazard_date) AS spine_from, max(hazard_date) AS spine_to
    FROM silver
    GROUP BY int_global_id_gosc
),
spine AS (                                          -- 3. every calendar day between them
    SELECT int_global_id_gosc,
           CAST(unnest(generate_series(spine_from::TIMESTAMP, spine_to::TIMESTAMP, INTERVAL 1 DAY)) AS DATE)
               AS hazard_date
    FROM bounds
)
-- @final
SELECT                                              -- 4. spine LEFT JOIN silver
    sp.int_global_id_gosc,
    sp.hazard_date,
    {frame_columns*},
    (s.hazard_date IS NOT NULL)::INTEGER             AS is_active,
    year(sp.hazard_date)::INTEGER                    AS year,
    month(sp.hazard_date)::INTEGER                   AS month
FROM spine AS sp
LEFT JOIN silver AS s
  ON s.int_global_id_gosc = sp.int_global_id_gosc AND s.hazard_date = sp.hazard_date
