-- churn_<h>d (sql/gold_forward.sql) — 1 when the player does not come back within h days after the row,
-- 0 when they do; NULL while the h days are not all observed (right-censored).
-- next_visit_any is the next visit up to obs_end (NULL = none yet); if the row is observed and there is
-- no next visit, none happened within h days either.
-- Placeholders: h (integer, from cfg labels.horizons_days), obs_end (DATE).
CASE WHEN hazard_date + {h} > {obs_end} THEN NULL
     WHEN next_visit_any IS NULL OR date_diff('day', hazard_date, next_visit_any) > {h} THEN 1
     ELSE 0
END
