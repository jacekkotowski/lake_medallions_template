-- gold_views.sql — consumer view: one modelling row per player per visit day (plan §3.4).
-- features_backward (everything known up to that day) LEFT JOIN features_forward (what happened after:
-- labels and forward sums). Never train on forward columns as inputs; filter label_final_flag = 1 or on
-- the label_<h>d_observed flag of the label you use. Registered by R/07_labels_forward.R::gold_register_views().
-- Placeholders: backward_scan, forward_scan.
CREATE OR REPLACE TEMP VIEW gold_player_day_features AS
SELECT b.* EXCLUDE (_backward_run_id),
       f.* EXCLUDE (int_global_id_gosc, hazard_date, year, month, _forward_run_id)
FROM {backward_scan} AS b
LEFT JOIN {forward_scan} AS f
  USING (int_global_id_gosc, hazard_date)
