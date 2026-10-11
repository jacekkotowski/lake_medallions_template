-- labels_horizon.sql — the label columns for one horizon h, pasted into the labels view of
-- sql/views.sql once per config labels.horizons_days. Placeholder: h (days).
-- A label is "observed" only when the whole window (S, S + h] has been loaded. Until then it is
-- NULL — never 0 — because "has not come back yet" is not the same as "churned" (right-censoring).
,
    (f.snapshot_date + {h} <= l.last_day)::INTEGER                       AS label_{h}d_observed,
    CASE WHEN f.snapshot_date + {h} <= l.last_day
         THEN (count(u.activity_date) FILTER (WHERE u.is_active = 1
                                               AND u.activity_date <= f.snapshot_date + {h}) = 0)::INTEGER
    END                                                                   AS churned_{h}d,
    CASE WHEN f.snapshot_date + {h} <= l.last_day
         THEN coalesce(sum(u.revenue) FILTER (WHERE u.activity_date <= f.snapshot_date + {h}), 0)
    END                                                                   AS revenue_next_{h}d
