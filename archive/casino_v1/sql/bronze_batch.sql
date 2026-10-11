-- bronze_batch.sql — one source fetch typed to the bronze contract plus the technical columns
-- (plan §3.2). Used by R/03_bronze_ingest.R::bronze_write_batch(); written by lake_write_days()
-- with replace = FALSE (bronze is append-only).
-- Placeholders: source_select (SELECT casting the registered fetch to contract types), days,
--               ingest_ts (UTC timestamp text), run_id, source_kind.
WITH source_typed AS (                  -- source columns, cast to the types in bronze_fact_hourly.yml
{source_select}
)
-- @final
SELECT
  *,
  CAST({ingest_ts} AS TIMESTAMP)                                          AS _ingest_ts,
  'bronze_' || strftime(doba_hazardowa, '%Y-%m-%d') || '_' || {run_id}    AS _batch_id,
  {source_kind}                                                           AS _source,
  year(doba_hazardowa)::INTEGER                                           AS year,
  month(doba_hazardowa)::INTEGER                                          AS month
FROM source_typed
-- only the days being ingested in this batch
WHERE doba_hazardowa IN ({days*})
