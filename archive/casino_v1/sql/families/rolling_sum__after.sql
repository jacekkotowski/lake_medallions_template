-- rolling_sum / rolling_count with direction = after (class C, sql/gold_forward.sql) — sum of the source
-- over the h days AFTER today, today excluded. Rows are visits only (no spine): a RANGE frame on the date
-- counts calendar days, so missing days simply add nothing.
-- RANGE BETWEEN INTERVAL 1 DAY FOLLOWING AND INTERVAL h DAY FOLLOWING: the next h calendar days.
-- NULL until all h days are observed (right-censoring); 0 when observed and no visit fell in the frame.
-- Placeholders: src (column), h (integer), obs_end (DATE).
CASE WHEN hazard_date + {h} <= {obs_end}
     THEN COALESCE(sum({`src`}) OVER (w RANGE BETWEEN INTERVAL 1 DAY FOLLOWING AND INTERVAL {h} DAY FOLLOWING), 0)
END
