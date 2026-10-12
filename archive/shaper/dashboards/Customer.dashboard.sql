-- shaperid:i6mpnhzzwfrjlb3d9wen9t69
-- shapersync:2026-10-12T09:05:38Z

-- Customer — one customer through the layers: silver days, gold snapshots, every feature on the
-- latest snapshot with its group and meaning. The drill-down the Quarto dashboard hash-samples;
-- here it queries the lake live, so any customer can be picked.

SELECT 'Customer drill-down'::SECTION,
       'Pick a customer: the top 500 by lifetime revenue on the last snapshot are listed'::SUBTITLE;

-- A dropdown value is VARCHAR. The ::LABEL column is the text shown for each value.
SELECT 'Customer'::LABEL;
SELECT f.customer_id::VARCHAR::DROPDOWN AS customer,
       (f.customer_id || ' · ' || t.tier || ' · ' || f.engagement_segment)::LABEL
FROM features f
JOIN tiers t USING (tier_rank)
WHERE f.snapshot_date = (SELECT max(snapshot_date) FROM features)
ORDER BY f.revenue_lifetime DESC
LIMIT 500;

CREATE TEMP TABLE snapshots AS (
  SELECT f.*, t.tier
  FROM training_table f
  JOIN tiers t USING (tier_rank)
  WHERE f.customer_id::VARCHAR = getvariable('customer')
);

CREATE TEMP TABLE days AS (
  SELECT * FROM customer_day WHERE customer_id::VARCHAR = getvariable('customer')
);

-- A one-row STRUCT renders as a key-value card, not as a one-row table.
SELECT 'Last snapshot'::LABEL;
SELECT profile FROM (
  SELECT snapshot_date AS "Snapshot", tier AS "Tier", engagement_segment AS "Segment",
         tenure_days AS "Tenure (days)", days_since_last_active AS "Days since active",
         round(revenue_lifetime) AS "Lifetime revenue", round(revenue_90d) AS "Revenue 90d",
         responses_lifetime || ' of ' || contacts_lifetime AS "Campaign responses"
  FROM snapshots
  ORDER BY snapshot_date DESC
  LIMIT 1
) profile;

SELECT 'Revenue per active day'::LABEL, 'Silver customer_day: one bar per day with activity'::SUBTITLE;
SELECT activity_date::XAXIS,
       revenue::BARCHART,
       CASE WHEN is_big_spend_day = 1 THEN '#ee5674' ELSE '#19b2ee' END::COLOR
FROM days
WHERE is_active = 1
ORDER BY activity_date;

SELECT 'Activity in the last 30 days, per snapshot'::LABEL, 'Gold features: active_days_30d and events_30d'::SUBTITLE;
SELECT snapshot_date::XAXIS, measure::CATEGORY, value::LINECHART
FROM (
  SELECT snapshot_date, 'active days' AS measure, active_days_30d AS value FROM snapshots
  UNION ALL
  SELECT snapshot_date, 'events', events_30d FROM snapshots
)
ORDER BY snapshot_date, measure;

-- LAG compares each day's end-of-day tier with the day before: a change is a tier move.
SELECT 'Tier moves'::LABEL;
SELECT activity_date AS "Day", previous AS "From", tier_eod AS "To"
FROM (
  SELECT activity_date, tier_eod, lag(tier_eod) OVER (ORDER BY activity_date) AS previous
  FROM days
)
WHERE previous IS DISTINCT FROM tier_eod
ORDER BY activity_date;

SELECT 'Every feature on the last snapshot'::SECTION,
       'Unpivoted to one row per feature and joined with the expanded catalog'::SUBTITLE;
SELECT c."group" AS "Group", v.feature AS "Feature", v.value AS "Value", c.description AS "Meaning"
FROM (
  SELECT COLUMNS(* EXCLUDE (customer_id, snapshot_date))::VARCHAR   -- one value column holds every type
  FROM features
  WHERE customer_id::VARCHAR = getvariable('customer')
  ORDER BY snapshot_date DESC
  LIMIT 1
) UNPIVOT INCLUDE NULLS (value FOR feature IN (COLUMNS(*))) v       -- keep features that are NULL
JOIN feature_catalog c ON c.name = v.feature
ORDER BY c."group", v.feature;
