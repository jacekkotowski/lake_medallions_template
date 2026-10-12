-- shaperid:dj41mqexutl6rm7kdayxckel
-- shapersync:2026-10-12T09:05:38Z

-- Pipeline — the medallion funnel and the run log: is the lake complete and fresh?
-- events (bronze) -> customer_day (silver) -> features (gold), plus data/_meta/runs.csv.

SELECT 'Pipeline health'::SECTION,
       'Each layer aggregates the one before: events -> customer-days -> customer-snapshots'::SUBTITLE;

SELECT count(*) AS "Bronze events" FROM events;
SELECT count(*) AS "Silver customer-days" FROM customer_day;
SELECT count(*) AS "Gold feature rows" FROM features;
SELECT max(activity_date)::VARCHAR AS "Loaded through" FROM customer_day;

SELECT 'Events per week, by type'::LABEL, 'Bronze, before cleaning and deduplication'::SUBTITLE;
SELECT date_trunc('week', event_date)::DATE::XAXIS,
       event_type::CATEGORY,
       count(*)::BARCHART_STACKED
FROM events
GROUP BY ALL
ORDER BY ALL;

SELECT 'Latest run'::SECTION, 'Rows written and seconds per step (data/_meta/runs.csv)'::SUBTITLE;

SELECT 'Seconds per step'::LABEL;
SELECT step::YAXIS, seconds::BARCHART
FROM runs
WHERE run_id = (SELECT max(run_id) FROM runs)
ORDER BY started_at;

SELECT 'Steps'::LABEL;
SELECT step AS "Step", status AS "Status", date_from AS "From", date_to AS "To",
       rows AS "Rows", seconds AS "Seconds", message AS "Message"
FROM runs
WHERE run_id = (SELECT max(run_id) FROM runs)
ORDER BY started_at;

SELECT 'Run history'::LABEL;
SELECT run_id AS "Run", any_value(mode) AS "Mode", min(started_at) AS "Started",
       count(*) FILTER (WHERE status <> 'ok') AS "Failed steps",
       round(sum(seconds), 1) AS "Seconds"
FROM runs
GROUP BY run_id
ORDER BY run_id DESC
LIMIT 20;

SELECT 'Marketing calendar'::SECTION, 'config/calendar.csv: campaigns, holidays and seasons'::SUBTITLE;
SELECT moment_type AS "Type", name AS "Moment", start_date AS "From", end_date AS "To"
FROM calendar
ORDER BY start_date;
