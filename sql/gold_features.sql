-- =============================================================================
-- gold_features.sql — aggregation 2, the behavioural layer: customer x day -> customer x snapshot date.
-- This file is the frame; the feature lines are compiled from config/features.csv by
-- R/21_features_spec.R (see data/_meta/features_compiled.sql for the assembled query).
-- The one rule that prevents leakage: a snapshot only sees silver days with activity_date <= snapshot_date.
-- One CTE per step:
--   snapshots   the as-of dates being built
--   calendar    marketing moments (config/calendar.csv)
--   moments     calendar features per snapshot — the same for every customer on a date
--   daily       silver + day-level change events that need the previous day (they only look back)
--   aggregated  one row per customer x snapshot: every behavioural feature is one aggregate
--   features    the population on each date, the calendar, and features computed from features
-- Placeholders: snapshot_dates, calendar_file, silver_scan, max_days_inactive,
--   moment_lines, aggregate_lines, derived_lines, feature_columns (compiled SQL)
-- =============================================================================
WITH snapshots AS (
    SELECT unnest([{snapshot_dates*}])::DATE AS snapshot_date
),
calendar AS (
    SELECT * FROM read_csv({calendar_file}, header = true,
                           types = {{'start_date': 'DATE', 'end_date': 'DATE'}})
),
moments AS (
    SELECT s.snapshot_date{moment_lines}
    FROM snapshots s
),
daily AS (
    SELECT *,
           -- LAG(x) OVER w is x on the customer's previous silver day: it only ever looks back
           coalesce((tier_rank_eod <> lag(tier_rank_eod) OVER w)::INTEGER, 0)  AS tier_changed,
           coalesce((tier_rank_eod >  lag(tier_rank_eod) OVER w)::INTEGER, 0)  AS tier_up,
           coalesce((tier_rank_eod <  lag(tier_rank_eod) OVER w)::INTEGER, 0)  AS tier_down,
           -- running count of active days up to and including this one (one row per customer and
           -- date, so the default frame — everything up to the current date — is the running total)
           CAST(sum(is_active) OVER w AS INTEGER)                               AS active_days_so_far
    FROM {silver_scan}
    WHERE activity_date <= (SELECT max(snapshot_date) FROM snapshots)
    WINDOW w AS (PARTITION BY customer_id ORDER BY activity_date)
),
aggregated AS (
    SELECT s.snapshot_date, d.customer_id,
           min(activity_date) FILTER (WHERE is_active = 1) AS first_active_date,   -- for the population
           max(activity_date) FILTER (WHERE is_active = 1) AS last_active_date{aggregate_lines}
    FROM snapshots s
    JOIN daily d ON d.activity_date <= s.snapshot_date      -- THE leakage guard: nothing after the snapshot
    GROUP BY s.snapshot_date, d.customer_id
),
features AS (
    SELECT *{derived_lines}               -- a derived feature may use any feature to its left
    FROM aggregated
    JOIN moments USING (snapshot_date)
    WHERE first_active_date IS NOT NULL                             -- population: active at least once by S
      AND snapshot_date - last_active_date <= {max_days_inactive}   -- ... and recently enough
)
SELECT snapshot_date, customer_id, {feature_columns}
FROM features
