-- =============================================================================
-- simulator_events.sql — synthetic source events for the days [date_from, date_to].
-- Deterministic: every "random" choice is draw(key1, key2, 'name'), a hash mapped to [0, 1) (macro
-- created in R/10_source_simulator.R). The same config always yields the same rows, and generating one day alone
-- gives exactly the rows that day has inside a longer range — which daily runs rely on.
-- Story: customers join over the first months, belong to a home store and follow one of five
-- profiles (a store's sim_activity scales how active its customers are); they move between
-- tiers; when a campaign starts we contact some of them and some respond (and are more active
-- afterwards); churners stop for good. The data is deliberately a little dirty — duplicate
-- deliveries and broken amounts — so silver has real work to do.
-- Inputs (temp objects created by R/10_source_simulator.R): table sim_profiles, macro draw().
-- Placeholders: date_from, date_to, period_start, n_customers, n_profiles, first_customer_id,
--   join_window_days, churn_min, churn_max, tier_change_share, tiers, contact_share, response_boost,
--   holiday_effect, season_effect, refund_share, support_share, duplicate_share,
--   dirty_amount_share, web_share, app_share, calendar_file, locations_file, away_share
-- =============================================================================
WITH calendar AS (                    -- marketing moments: campaigns, holidays, seasons
    SELECT * FROM read_csv({calendar_file}, header = true,
                           types = {{'start_date': 'DATE', 'end_date': 'DATE'}})
),
stores AS (                           -- the stores, each owning a slice [cum_from, cum_to) of [0, 1) by sim_weight
    SELECT store_id, sim_activity,
           (sum(sim_weight) OVER (ORDER BY store_id) - sim_weight) / sum(sim_weight) OVER () AS cum_from,
           sum(sim_weight) OVER (ORDER BY store_id) / sum(sim_weight) OVER ()                AS cum_to
    FROM read_csv({locations_file}, header = true)
),
customers AS (                        -- who exists, since when, with which profile and home store
    SELECT {first_customer_id} + i                                                        AS customer_id,
           p.*,
           {period_start}::DATE + CAST(floor(draw(i, 0, 'join') * {join_window_days}) AS INTEGER) AS join_date,
           s.store_id AS home_store, s.sim_activity
    FROM range({n_customers}) r(i)
    JOIN sim_profiles p ON p.profile_no = i % {n_profiles}
    JOIN stores s ON draw(i, 0, 'store') >= s.cum_from AND draw(i, 0, 'store') < s.cum_to
),
lifetimes AS (                        -- churners stop being active for good after a random lifetime
    SELECT *,
           CASE WHEN profile = 'churner'
                THEN join_date + {churn_min}
                     + CAST(floor(draw(customer_id, 0, 'lifetime') * ({churn_max} - {churn_min})) AS INTEGER)
           END                                                                            AS churn_date
    FROM customers
),
tier_moves AS (                       -- up to three tier moves per customer; two in three go up
    SELECT customer_id,
           join_date + 20 + CAST(floor(draw(customer_id, k, 'tier_day') * 300) AS INTEGER) AS move_date,
           CASE WHEN draw(customer_id, k, 'tier_up') < 0.67 THEN 1 ELSE -1 END              AS delta
    FROM lifetimes, range(3) t(k)
    WHERE draw(customer_id, k, 'tier_move') < {tier_change_share}
),
days AS (
    SELECT range::DATE AS day FROM range({date_from}::DATE, {date_to}::DATE + 1, INTERVAL 1 DAY)
),
day_effect AS (                       -- activity multiplier of each day: holidays up, seasons down
    SELECT d.day,
           coalesce(product(CASE m.moment_type WHEN 'holiday' THEN {holiday_effect}
                                               WHEN 'season'  THEN {season_effect} END), 1) AS effect
    FROM days d
    LEFT JOIN calendar m ON d.day BETWEEN m.start_date AND m.end_date
    GROUP BY d.day
),
customer_days AS (                    -- every day of every customer who has joined, with that day's tier
    SELECT c.*, d.day,
           -- tier moves so far, kept on the ladder 1 .. number of tiers (sum() returns HUGEINT: cast)
           CAST(least(len([{tiers*}]), greatest(1, c.start_tier + coalesce(
               (SELECT sum(t.delta) FROM tier_moves t
                WHERE t.customer_id = c.customer_id AND t.move_date <= d.day), 0))) AS INTEGER) AS tier_rank
    FROM lifetimes c
    JOIN days d ON d.day >= c.join_date
),
contacts AS (                         -- on a campaign's first day we contact a share of those who joined before
    SELECT c.customer_id, c.p_response, c.churn_date, m.moment_id AS campaign_id, m.start_date, m.end_date
    FROM lifetimes c
    JOIN calendar m ON m.moment_type = 'campaign' AND c.join_date < m.start_date
    WHERE draw(c.customer_id, m.moment_id, 'contact') < {contact_share}
),
responses AS (                        -- some contacted customers take part, on a day inside the campaign
    SELECT *,
           start_date + CAST(floor(draw(customer_id, campaign_id, 'response_day')
                                   * (end_date - start_date + 1)) AS INTEGER)            AS response_date
    FROM contacts
    WHERE draw(customer_id, campaign_id, 'respond') < p_response
      AND (churn_date IS NULL OR churn_date > start_date)
),
active_days AS (                      -- active with probability: profile × weekday × moments × responded
    SELECT cd.*,
           1 + CAST(floor(draw(cd.customer_id, cd.day, 'n_visits') * (cd.extra_events + 1)) AS INTEGER) AS n_visits
    FROM customer_days cd
    JOIN day_effect e USING (day)
    WHERE (cd.churn_date IS NULL OR cd.day < cd.churn_date)
      AND draw(cd.customer_id, cd.day, 'active') < least(0.95,
              CASE WHEN isodow(cd.day) >= 5 THEN cd.p_weekend ELSE cd.p_active END     -- Fri–Sun
              * cd.sim_activity
              * e.effect
              * CASE WHEN EXISTS (SELECT 1 FROM responses r
                                  WHERE r.customer_id = cd.customer_id
                                    AND cd.day BETWEEN r.response_date AND r.end_date)
                     THEN {response_boost} ELSE 1 END)
),
purchases AS (                        -- on an active day a customer buys with probability p_buy
    SELECT customer_id, day, tier_rank, home_store,
           round(basket * -ln(1 - draw(customer_id, day, 'amount')), 2)                  AS amount  -- exponential around the basket
    FROM active_days
    WHERE draw(customer_id, day, 'buy') < p_buy
),
events AS (                           -- every event of the requested days
    SELECT customer_id, day, tier_rank, home_store, 'visit' AS event_type, unnest(range(n_visits))::VARCHAR AS seq,
           NULL::DOUBLE AS amount, NULL::VARCHAR AS campaign_id
    FROM active_days
    UNION ALL
    SELECT customer_id, day, tier_rank, home_store, 'purchase', '0', amount, NULL FROM purchases
    UNION ALL                         -- a few purchases are half refunded the same day
    SELECT customer_id, day, tier_rank, home_store, 'refund', '0', round(amount / 2, 2), NULL
    FROM purchases WHERE draw(customer_id, day, 'refund') < {refund_share}
    UNION ALL
    SELECT customer_id, day, tier_rank, home_store, 'support', '0', NULL, NULL
    FROM active_days WHERE draw(customer_id, day, 'support') < {support_share}
    UNION ALL
    SELECT cd.customer_id, cd.day, cd.tier_rank, cd.home_store, 'campaign_contact', '0', NULL, c.campaign_id
    FROM contacts c JOIN customer_days cd ON cd.customer_id = c.customer_id AND cd.day = c.start_date
    UNION ALL
    SELECT cd.customer_id, cd.day, cd.tier_rank, cd.home_store, 'campaign_response', '0', NULL, r.campaign_id
    FROM responses r JOIN customer_days cd ON cd.customer_id = r.customer_id AND cd.day = r.response_date
),
store_list AS (                       -- for away events: the n-th store
    SELECT list(store_id ORDER BY store_id) AS ids, count(*) AS n FROM stores
),
shaped AS (                           -- source shape: ids, timestamps, channels, tier names, broken amounts
    SELECT concat_ws('-', customer_id, strftime(day, '%Y%m%d'), event_type, coalesce(campaign_id, seq)) AS event_id,
           customer_id,
           day + to_minutes(CAST(480 + floor(draw(customer_id, concat(day, event_type, seq), 'minute') * 840)
                                 AS BIGINT))                                                AS event_ts,  -- 08:00–21:59
           event_type,
           CASE WHEN event_type <> 'purchase' THEN amount
                WHEN draw(customer_id, concat(day, seq), 'dirty') < {dirty_amount_share} / 2 THEN NULL     -- lost amount
                WHEN draw(customer_id, concat(day, seq), 'dirty') < {dirty_amount_share}     THEN -amount  -- sign error
                ELSE amount END                                                             AS amount,
           CASE WHEN event_type = 'campaign_contact' THEN 'email'
                WHEN draw(customer_id, concat(day, event_type, seq), 'channel') < {web_share} THEN 'web'
                WHEN draw(customer_id, concat(day, event_type, seq), 'channel') < {web_share} + {app_share} THEN 'app'
                ELSE 'store' END                                                            AS channel,
           [{tiers*}][tier_rank]                                                            AS tier,
           campaign_id,
           CASE WHEN event_type = 'campaign_contact' THEN NULL                   -- ours: no store
                WHEN draw(customer_id, concat(day, event_type, seq), 'away') < {away_share}  -- elsewhere
                THEN ids[1 + CAST(floor(draw(customer_id, concat(day, event_type, seq), 'away_store') * n) AS INTEGER)]
                ELSE home_store END                                                         AS store_id
    FROM events, store_list
)
SELECT * FROM shaped
UNION ALL                             -- a few events are delivered twice: same event_id, same content
SELECT * FROM shaped WHERE draw(customer_id, event_id, 'duplicate') < {duplicate_share}
