-- gold_forward.sql — class C: forward-looking features and right-censored churn labels (plan §4.3 C, D5).
-- One row per player per visit day in [date_from, date_to], computed from silver visits up to obs_end
-- (the last closed day the run knows about: end_day in a full rebuild, T in a daily run).
--
-- Right-censoring: a value that needs the h days after a row is NULL until those days are observed
-- (hazard_date + h <= obs_end). A row is FINAL (label_final_flag = 1) once hazard_date + h_max <= obs_end;
-- from then on no later run can change it, so the daily run only rewrites [T − h_max, T].
-- For the same reason next_visit_date only looks h_max days ahead: a later visit would appear only in a
-- rebuild long after the row became final.
--
-- Placeholders: silver_scan, date_from, date_to, obs_end, h_max, after_sources (silver columns summed
--   forward), forward_columns (list of "<expression> AS <name>": class C sums and labels), output_columns,
--   run_id.
WITH visits AS (                                    -- 1. visit days from the first output day to obs_end
    SELECT int_global_id_gosc, hazard_date, {`after_sources`*}
    FROM {silver_scan}
    WHERE hazard_date BETWEEN {date_from} AND {obs_end}
),
next_visit AS (                                     -- 2. the player's next visit, if within h_max days
    SELECT *,
        -- LEAD: the next row of the same player in date order = the next visit day
        lead(hazard_date) OVER (PARTITION BY int_global_id_gosc ORDER BY hazard_date) AS next_visit_any
    FROM visits
),
forward AS (                                        -- 3. forward sums and labels (window w looks ahead)
    SELECT
        int_global_id_gosc,
        hazard_date,
        CASE WHEN date_diff('day', hazard_date, next_visit_any) <= {h_max}
             THEN next_visit_any END                                            AS next_visit_date,
        CASE WHEN date_diff('day', hazard_date, next_visit_any) <= {h_max}
             THEN date_diff('day', hazard_date, next_visit_any) END             AS days_to_next_visit,
        {forward_columns*},
        (hazard_date + {h_max} <= {obs_end})::INTEGER                           AS label_final_flag
    FROM next_visit
    WINDOW w AS (PARTITION BY int_global_id_gosc ORDER BY hazard_date)
)
-- @final
SELECT {`output_columns`*},
       year(hazard_date)::INTEGER  AS year,
       month(hazard_date)::INTEGER AS month,
       {run_id}                    AS _forward_run_id
FROM forward
-- filtered after the windows above, so rows beyond date_to stayed visible to them
WHERE hazard_date BETWEEN {date_from} AND {date_to}
