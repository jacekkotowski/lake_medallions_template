-- =============================================================================
-- silver_customer_day.sql — aggregation 1: events -> one row per customer per day.
-- Nothing here looks across days: every output row depends only on its own day's bronze rows, so
-- any day can be rebuilt alone. One CTE per responsibility:
--   bronze_rows -> cleaned -> deduplicated -> per_day -> final SELECT (tier rank and day flags)
-- Placeholders: bronze_scan, date_from, date_to, tiers, high_intensity_events, big_spend_day
-- =============================================================================
WITH bronze_rows AS (                 -- the requested days only: a filter on the partition column skips other folders
    SELECT * FROM {bronze_scan}
    WHERE event_date BETWEEN {date_from} AND {date_to}
),
cleaned AS (                          -- normalise text; money only where it makes sense
    SELECT event_id, customer_id, event_ts, event_date,
           lower(trim(event_type))                                       AS event_type,
           lower(trim(channel))                                          AS channel,
           lower(trim(tier))                                             AS tier,
           campaign_id,
           -- an amount belongs to purchase/refund only; a negative one is a data error and becomes
           -- NULL ("unknown"), not 0 — so the purchase still counts but adds no revenue
           CASE WHEN lower(trim(event_type)) IN ('purchase', 'refund') AND amount >= 0 THEN amount END AS amount,
           _ingest_ts, _batch_id
    FROM bronze_rows
),
deduplicated AS (                     -- an event delivered twice counts once: keep its latest delivery
    SELECT *
    FROM cleaned
    -- QUALIFY filters on a window function without a subquery: number the copies of each event_id
    -- newest first and keep copy 1 (_batch_id breaks a tie between deliveries ingested together)
    QUALIFY row_number() OVER (PARTITION BY event_id ORDER BY _ingest_ts DESC, _batch_id DESC) = 1
),
per_day AS (                          -- the aggregation: one row per customer per day
    SELECT customer_id,
           event_date                                                    AS activity_date,
           -- FILTER (WHERE ...) restricts one aggregate to matching rows: many counters in one pass
           count(*) FILTER (WHERE event_type <> 'campaign_contact')      AS n_events,   -- the customer's own actions
           count(*) FILTER (WHERE event_type = 'visit')                  AS n_visits,
           count(*) FILTER (WHERE event_type = 'purchase')               AS n_purchases,
           count(*) FILTER (WHERE event_type = 'support')                AS n_support,
           count(*) FILTER (WHERE event_type = 'campaign_contact')       AS n_contacts, -- ours, not theirs
           count(*) FILTER (WHERE event_type = 'campaign_response')      AS n_responses,
           coalesce(sum(amount) FILTER (WHERE event_type = 'purchase'), 0) AS revenue,
           coalesce(sum(amount) FILTER (WHERE event_type = 'refund'), 0)   AS refund_amount,
           count(DISTINCT channel) FILTER (WHERE event_type <> 'campaign_contact') AS n_channels,
           -- arg_max(x, y) returns the x of the row with the largest y: the tier of the day's last event
           arg_max(tier, event_ts)                                       AS tier_eod
    FROM deduplicated
    GROUP BY customer_id, event_date
)
SELECT *,
       CAST(list_position([{tiers*}], tier_eod) AS INTEGER)              AS tier_rank_eod,  -- 1 = lowest tier
       (n_events > 0)::INTEGER                                           AS is_active,
       (n_events >= {high_intensity_events})::INTEGER                    AS is_high_intensity_day,
       (revenue >= {big_spend_day})::INTEGER                             AS is_big_spend_day,
       (isodow(activity_date) >= 6)::INTEGER                             AS is_weekend
FROM per_day
