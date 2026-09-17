-- label_<h>d_observed (sql/gold_forward.sql) — 1 when the h days after the row are all closed days
-- (hazard_date + h <= obs_end), so the h-day label is known; 0 while it is still censored.
-- Placeholders: h (integer, from cfg labels.horizons_days), obs_end (DATE).
(hazard_date + {h} <= {obs_end})::INTEGER
