-- =============================================================================
-- views.sql — the semantic layer: one name per dataset, used by tests, docs, dashboards and any
-- DuckDB tool. Registered on a connection by R/22_views.R (views_register()).
-- Labels are views, never materialised: they are recomputed from silver on every read, so they are
-- always as fresh as the lake and can never go stale.
-- Placeholders: events_scan, customer_day_scan, features_scan, calendar_file, tier_rows,
--   catalog_file, runs_source, h_max, label_lines (one block per horizon, from sql/labels_horizon.sql)
-- =============================================================================

-- the three layers
CREATE OR REPLACE VIEW events       AS FROM {events_scan};
CREATE OR REPLACE VIEW customer_day AS FROM {customer_day_scan};
CREATE OR REPLACE VIEW features     AS FROM {features_scan};

-- configuration and metadata, readable like tables
CREATE OR REPLACE VIEW calendar AS
    FROM read_csv({calendar_file}, header = true, types = {{'start_date': 'DATE', 'end_date': 'DATE'}});
CREATE OR REPLACE VIEW tiers AS      -- config `tiers` as a lookup: tier_rank (1 = lowest) -> name
    SELECT * FROM (VALUES {tier_rows}) AS t(tier_rank, tier);
CREATE OR REPLACE VIEW feature_catalog AS FROM read_csv({catalog_file}, header = true);
CREATE OR REPLACE VIEW runs AS FROM {runs_source};

-- outcomes after each snapshot date: what the model is asked to predict
CREATE OR REPLACE VIEW labels AS
WITH last_loaded AS (                 -- the newest day in silver: nothing after it is known yet
    SELECT max(activity_date) AS last_day FROM customer_day
),
future_days AS (                      -- each customer's days after the snapshot, up to the longest horizon
    SELECT f.snapshot_date, f.customer_id, d.activity_date, d.is_active, d.revenue
    FROM features f
    JOIN customer_day d ON d.customer_id = f.customer_id
                       AND d.activity_date >  f.snapshot_date
                       AND d.activity_date <= f.snapshot_date + {h_max}
)
SELECT f.snapshot_date, f.customer_id{label_lines}
FROM features f
CROSS JOIN last_loaded l
LEFT JOIN future_days u USING (snapshot_date, customer_id)
GROUP BY f.snapshot_date, f.customer_id, l.last_day;

-- the modelling table: what was known on the snapshot date, next to what happened afterwards
CREATE OR REPLACE VIEW training_table AS
SELECT * FROM features JOIN labels USING (snapshot_date, customer_id);
