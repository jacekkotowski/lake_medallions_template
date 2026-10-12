-- shaperid:b0k3kd72l79b6h91l6qpmplo
-- shapersync:2026-10-12T09:20:28Z

-- Overview — customers, revenue and churn per week, by tier and engagement segment.
-- Reads the semantic layer only (training_table, tiers): the same views R, the docs and the Quarto
-- dashboard use. Each statement below is one widget. A `::TYPE` cast tells Shaper how to draw it.
-- Uses the 30-day label: if you change config labels.horizons_days, change churned_30d here too.

SELECT 'Customer overview'::SECTION,
       'Weekly snapshots of the gold layer: who is active, what they spend, who churns'::SUBTITLE;

-- Filters. The alias names a variable that later queries read with getvariable('...').
SELECT 'Tiers'::LABEL;
SELECT tier::DROPDOWN_MULTI AS tiers
FROM tiers
ORDER BY tier_rank;

SELECT min(snapshot_date)::DATEPICKER_FROM AS week_from,
       max(snapshot_date)::DATEPICKER_TO AS week_to
FROM features;

-- Filter once, then every widget reads the small cached table.
CREATE TEMP TABLE weekly AS (
  SELECT t.snapshot_date, s.tier, t.tier_rank, t.engagement_segment,
         count(*) AS customers,
         sum(t.revenue_7d) AS revenue,
         sum(t.churned_30d) AS churned,
         sum(t.label_30d_observed) AS observed
  FROM training_table t
  JOIN tiers s USING (tier_rank)
  WHERE s.tier IN getvariable('tiers')
    AND t.snapshot_date BETWEEN getvariable('week_from') AND getvariable('week_to')
  GROUP BY ALL
);

-- Headline cards: the last week in the range, compared with the week before.
SELECT sum(customers) FILTER (WHERE snapshot_date = (SELECT max(snapshot_date) FROM weekly)) AS "Customers, last week",
       sum(customers) FILTER (WHERE snapshot_date = (SELECT max(snapshot_date) - 7 FROM weekly))::COMPARE AS "Week before"
FROM weekly;

SELECT round(sum(revenue) FILTER (WHERE snapshot_date = (SELECT max(snapshot_date) FROM weekly))) AS "Revenue, last week",
       round(sum(revenue) FILTER (WHERE snapshot_date = (SELECT max(snapshot_date) - 7 FROM weekly)))::COMPARE AS "Week before"
FROM weekly;

SELECT '30-day churn'::LABEL, 'Over every observed snapshot in the range'::SUBTITLE;
SELECT (sum(churned) / nullif(sum(observed), 0))::PERCENT AS "Churned"
FROM weekly;

SELECT 'Customers per week'::LABEL, 'Stacked by engagement segment on the snapshot date'::SUBTITLE;
SELECT snapshot_date::XAXIS,
       engagement_segment::CATEGORY,
       sum(customers)::BARCHART_STACKED
FROM weekly
GROUP BY ALL
ORDER BY ALL;

SELECT 'Revenue per week'::LABEL, 'Sum of revenue_7d, one line per tier'::SUBTITLE;
SELECT snapshot_date::XAXIS,
       tier::CATEGORY,
       sum(revenue)::LINECHART
FROM weekly
GROUP BY ALL
ORDER BY 1, min(tier_rank);   -- 1, not snapshot_date: GROUP BY ALL grouped the cast expression

SELECT '30-day churn rate'::LABEL,
       'Churned / observed. The line stops 30 days before the end of the data: later weeks are censored, not churned'::SUBTITLE;
SELECT snapshot_date::XAXIS,
       tier::CATEGORY,
       (sum(churned) / sum(observed))::LINECHART_PERCENT
FROM weekly
GROUP BY ALL
HAVING sum(observed) > 0
ORDER BY 1, min(tier_rank);   -- 1, not snapshot_date: GROUP BY ALL grouped the cast expression

SELECT 'Week × tier × segment'::SECTION;
SELECT 'overview-weekly'::DOWNLOAD_CSV AS "CSV";   -- the file name; the next query is its content
SELECT snapshot_date AS "Week", tier AS "Tier", engagement_segment AS "Segment",
       customers AS "Customers", round(revenue) AS "Revenue",
       churned AS "Churned 30d", observed AS "Observed 30d"
FROM weekly
ORDER BY snapshot_date DESC, tier_rank, engagement_segment;
