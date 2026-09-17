-- simulator_hourly.sql — synthetic MSSQL-shaped hourly facts for doba_hazardowa in [date_from, date_to].
-- Plan §8. Runs on the simulator's own DuckDB connection (it stands in for the SQL Server source).
--
-- Determinism (CLAUDE.md rule 7): no random(). Every draw is a uniform number in [0, 1) made from
-- hash(player, day [, hour], 'draw name'), so fetching the same day twice returns identical rows,
-- whatever date range the day was fetched with.
--
-- Placeholders: profiles (registered table: profile_idx, profile, p_day, p_weekend, bet_scale,
-- start_rank), n_profiles, n_players, player_id_offset, anchor_date, join_window_days, date_from,
-- date_to, churn_lo, churn_hi, returner_days_before_gap, returner_gap_days, no_flag_share,
-- null_net_share, p_promo, p_demo, rank_to_code (CASE fragment built from cfg vip_sort_order).
WITH players AS (                                   -- 1. who exists: id, join date, fixed traits
    SELECT
        i                                                              AS player_idx,
        ({player_id_offset} + i)::BIGINT                               AS int_global_id_gosc,
        {anchor_date} + (hash(i, 'join') % {join_window_days})::INTEGER AS join_date,
        {churn_lo} + (hash(i, 'churn') % ({churn_hi} - {churn_lo} + 1))::INTEGER AS churn_lifetime,
        (hash(i, 'no_flag') % 1000000) / 1000000.0 < {no_flag_share}   AS no_first_visit_flag
    FROM range({n_players}) AS r(i)
),
profiled AS (                                       -- 2. behaviour profile = player index mod n
    SELECT p.*, pr.profile, pr.p_day, pr.p_weekend, pr.bet_scale, pr.start_rank
    FROM players AS p
    JOIN {`profiles`} AS pr ON pr.profile_idx = p.player_idx % {n_profiles}
),
player_days AS (                                    -- 3. one row per player per day since joining
    -- The spine starts at join_date (not date_from) so that the running VIP rank and the first
    -- active day are the same whatever range is fetched.
    SELECT *, date_diff('day', join_date, doba_hazardowa) AS tenure_days
    FROM (
        SELECT pf.*,
               unnest(generate_series(pf.join_date::TIMESTAMP, {date_to}::TIMESTAMP,
                                      INTERVAL 1 DAY))::DATE AS doba_hazardowa
        FROM profiled AS pf
    )
),
activity AS (                                       -- 4. does the player visit that day?
    SELECT *,
        CASE
            WHEN profile = 'churner' AND tenure_days >= churn_lifetime THEN FALSE
            WHEN profile = 'returner'
                 AND tenure_days >= {returner_days_before_gap}
                 AND tenure_days <  {returner_days_before_gap} + {returner_gap_days} THEN FALSE
            ELSE (hash(int_global_id_gosc, doba_hazardowa, 'visit') % 1000000) / 1000000.0
                 < CASE WHEN p_weekend IS NOT NULL AND isodow(doba_hazardowa) >= 5  -- Fri..Sun
                        THEN p_weekend ELSE p_day END
        END AS is_active,
        CASE
            WHEN (hash(int_global_id_gosc, doba_hazardowa, 'vip_up') % 1000000) / 1000000.0 < {p_promo} THEN 1
            WHEN (hash(int_global_id_gosc, doba_hazardowa, 'vip_down') % 1000000) / 1000000.0 < {p_demo} THEN -1
            ELSE 0
        END AS vip_delta
    FROM player_days
),
ranked AS (                                         -- 5. running VIP rank and first active day
    SELECT *,
        greatest(0, least(5, start_rank + sum(vip_delta) OVER (
            PARTITION BY int_global_id_gosc ORDER BY doba_hazardowa
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)))           AS vip_rank,
        min(CASE WHEN is_active THEN doba_hazardowa END)
            OVER (PARTITION BY int_global_id_gosc)                       AS first_active_day
    FROM activity
),
sessions AS (                                       -- 6. active days in range: one session each
    SELECT *,
        (hash(int_global_id_gosc, doba_hazardowa, 'start') % 24)::INTEGER AS start_hour,
        1 + (hash(int_global_id_gosc, doba_hazardowa, 'len') % 6)::INTEGER AS session_hours
    FROM ranked
    WHERE is_active AND doba_hazardowa BETWEEN {date_from} AND {date_to}
),
hours AS (                                          -- 7. one row per session hour (no wrap past 23)
    SELECT *,
        unnest(range(start_hour, least(24, start_hour + session_hours)))::INTEGER AS godzina24
    FROM sessions
),
draws AS (                                          -- 8. per-hour uniform draws
    SELECT *,
        1 + (hash(int_global_id_gosc, doba_hazardowa, godzina24, 'bet_cnt') % 20)::INTEGER AS n_bets,
        (hash(int_global_id_gosc, doba_hazardowa, godzina24, 'amt')  % 1000000) / 1000000.0 AS u_amt,
        (hash(int_global_id_gosc, doba_hazardowa, godzina24, 'win')  % 1000000) / 1000000.0 AS u_win,
        (hash(int_global_id_gosc, doba_hazardowa, godzina24, 'drop') % 1000000) / 1000000.0 AS u_drop,
        (hash(int_global_id_gosc, doba_hazardowa, godzina24, 'null') % 1000000) / 1000000.0 AS u_null,
        hash(int_global_id_gosc, doba_hazardowa, godzina24, 'win_cnt')                     AS h_win_cnt
    FROM hours
),
amounts AS (                                        -- 9. money: RTP around 80 %, high variance
    SELECT *,
        round(n_bets * bet_scale * (0.5 + u_amt) / 10, 2) AS bet,
        round(n_bets * bet_scale * (0.5 + u_amt) / 10 * (1.6 * u_win), 2) AS win
    FROM draws
)
-- @final
SELECT
    int_global_id_gosc,
    CASE WHEN hash(int_global_id_gosc, 'rg') % 20 = 0 THEN NULL
         ELSE int_global_id_gosc + 50000000 END::BIGINT                  AS id_rg_gosc,
    doba_hazardowa,
    godzina24::SMALLINT                                                  AS godzina24,
    (doba_hazardowa + to_hours(godzina24))::TIMESTAMP                    AS hazard_ts,
    n_bets                                                               AS bet_cnt,
    (h_win_cnt % (n_bets + 1))::INTEGER                                  AS win_cnt,
    bet::DOUBLE                                                          AS bet_amt,
    win::DOUBLE                                                          AS win_amt,
    round(bet * (0.3 + 0.4 * u_drop), 2)::DOUBLE                         AS drop_amt,
    CASE WHEN u_null < {null_net_share} THEN NULL
         ELSE round(win - bet, 2) END::DOUBLE                            AS net_result_amt,
    {rank_to_code}                                                       AS status_vip,
    CASE WHEN NOT no_first_visit_flag
              AND doba_hazardowa = first_active_day
              AND godzina24 = start_hour THEN 1 ELSE 0 END::SMALLINT     AS pierwszy_holding
FROM amounts
