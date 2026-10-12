-- shaperid:zou5tdbxpmolvc1pkk1ysku5
-- shapersync:2026-10-12T09:05:38Z

-- Features — the feature catalog, one group at a time: what each feature means, how it is computed,
-- and how it is distributed on one snapshot. Plus label censoring and churn by segment.
-- Reads feature_catalog (data/_meta/feature_catalog.csv, generated from config/features.csv).

SELECT 'Behavioural features'::SECTION,
       'Nine groups, one question each. Pick a group and a snapshot'::SUBTITLE;

-- The catalog in file order (lifecycle first, as in config features.groups).
CREATE TEMP TABLE catalog AS (
  SELECT *, row_number() OVER () AS position FROM feature_catalog
);

SELECT 'Group'::LABEL;
SELECT "group"::DROPDOWN AS feature_group, any_value(question)::LABEL
FROM catalog
GROUP BY "group"
ORDER BY min(position);

SELECT 'Snapshot'::LABEL;
SELECT snapshot_date::VARCHAR::DROPDOWN AS snapshot
FROM features
GROUP BY snapshot_date
ORDER BY snapshot_date DESC;

SELECT 'Definitions'::LABEL, 'The SQL is what gold runs (data/_meta/features_compiled.sql)'::SUBTITLE;
SELECT name AS "Feature", description AS "Meaning", sql AS "SQL"
FROM catalog
WHERE "group" = getvariable('feature_group')
ORDER BY position;

-- One row per customer × feature of the group on the chosen snapshot. Every column becomes
-- VARCHAR so that one value column can hold them all. TRY_CAST below turns text features
-- (engagement_segment) into NULL, so the numeric summary skips them instead of failing.
CREATE TEMP TABLE long AS (
  SELECT v.feature, v.value, c.position
  FROM (
    SELECT COLUMNS(* EXCLUDE (customer_id, snapshot_date))::VARCHAR
    FROM features
    WHERE snapshot_date::VARCHAR = getvariable('snapshot')
  ) UNPIVOT INCLUDE NULLS (value FOR feature IN (COLUMNS(*))) v
  JOIN catalog c ON c.name = v.feature
  WHERE c."group" = getvariable('feature_group')
);

SELECT 'Distribution on the snapshot'::LABEL, 'Over every customer in the population on that date'::SUBTITLE;
SELECT feature AS "Feature",
       count(*) AS "Customers",
       (count(*) FILTER (WHERE value IS NULL) / count(*))::PERCENT AS "NULL",
       round(avg(TRY_CAST(value AS DOUBLE)), 2) AS "Mean",
       round(quantile_cont(TRY_CAST(value AS DOUBLE), 0.5), 2) AS "Median",
       round(quantile_cont(TRY_CAST(value AS DOUBLE), 0.9), 2) AS "P90",
       round(max(TRY_CAST(value AS DOUBLE)), 2) AS "Max"
FROM long
GROUP BY feature
ORDER BY min(position);

SELECT 'Labels'::SECTION, 'What a model would be asked to predict, and when it is known'::SUBTITLE;

SELECT 'Share of snapshots with an observed label'::LABEL,
       'A label is NULL until its whole horizon has been loaded (right-censoring)'::SUBTITLE;
SELECT snapshot_date::XAXIS, horizon::CATEGORY, observed::LINECHART_PERCENT
FROM (
  SELECT snapshot_date, '30 days' AS horizon, avg(label_30d_observed) AS observed FROM labels GROUP BY ALL
  UNION ALL
  SELECT snapshot_date, '90 days', avg(label_90d_observed) FROM labels GROUP BY ALL
)
ORDER BY snapshot_date, horizon;

SELECT '30-day churn by engagement segment'::LABEL, 'Observed snapshots only'::SUBTITLE;
SELECT engagement_segment::XAXIS,
       avg(churned_30d)::BARCHART_PERCENT
FROM training_table
WHERE label_30d_observed = 1
GROUP BY engagement_segment
ORDER BY engagement_segment;
