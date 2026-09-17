-- silver_player_day.sql — silver player_day for the requested hazard days (plan §3.3).
-- One CTE per silver responsibility, in plan order:
--   bronze_rows → cleaned (1) → conformed (2) → deduped (3) → player_day (4) → final SELECT (day ratios)
-- Steps 5 (SCD2) and 6 (incremental refresh) live in sql/silver_vip_scd2.sql and R/04_silver_build.R.
-- Nothing here looks across days: every output row depends only on bronze rows of its own day.
--
-- Placeholders: bronze_scan (lake_scan of bronze), days (Date list), date_from, date_to,
--   ym_from, ym_to (year*100+month bounds), vip_to_sorter, sorter_to_vip (CASE fragments from
--   cfg vip_sort_order), high_intensity_bet_cnt, high_intensity_bet_amt, big_loss_threshold,
--   night_hour_start, night_hour_end, long_session_min_hours, run_id, silver_ts.
WITH bronze_rows AS (                               -- 0. only the bronze files of the requested days
    SELECT *
    FROM {bronze_scan}
    WHERE year * 100 + month BETWEEN {ym_from} AND {ym_to}   -- hive keys: skips other months' directories
      AND doba_hazardowa BETWEEN {date_from} AND {date_to}   -- min/max statistics skip other days' files
      AND doba_hazardowa IN ({days*})
),
cleaned AS (                                        -- 1. cleaning
    SELECT
        int_global_id_gosc,
        id_rg_gosc,
        doba_hazardowa                                               AS hazard_date,
        -- TRY_CAST: a value that does not fit the type becomes NULL instead of failing the run
        TRY_CAST(godzina24 AS SMALLINT)                              AS godzina24,
        hazard_ts,
        CASE WHEN TRY_CAST(bet_cnt AS INTEGER) < 0 THEN NULL
             ELSE TRY_CAST(bet_cnt AS INTEGER) END                   AS bet_cnt,   -- negative count -> NULL
        CASE WHEN TRY_CAST(win_cnt AS INTEGER) < 0 THEN NULL
             ELSE TRY_CAST(win_cnt AS INTEGER) END                   AS win_cnt,
        TRY_CAST(bet_amt AS DOUBLE)                                  AS bet_amt,
        TRY_CAST(win_amt AS DOUBLE)                                  AS win_amt,
        TRY_CAST(drop_amt AS DOUBLE)                                 AS drop_amt,
        COALESCE(TRY_CAST(net_result_amt AS DOUBLE),                 -- missing net -> win - bet
                 TRY_CAST(win_amt AS DOUBLE) - TRY_CAST(bet_amt AS DOUBLE)) AS net_result_amt,
        TRY_CAST(status_vip AS SMALLINT)                             AS status_vip,
        TRY_CAST(pierwszy_holding AS SMALLINT)                       AS pierwszy_holding,
        _ingest_ts,
        _batch_id
    FROM bronze_rows
),
conformed AS (                                      -- 2. conformance: sort rank and hourly flags
    SELECT *,
        {vip_to_sorter}                                              AS status_vip_sorter,
        (COALESCE(bet_cnt, 0) > 0 OR COALESCE(bet_amt, 0) > 0 OR COALESCE(drop_amt, 0) > 0
         OR COALESCE(win_cnt, 0) > 0 OR COALESCE(win_amt, 0) > 0)::INTEGER             AS flag_any_activity_hour,
        (COALESCE(bet_cnt, 0) >= {high_intensity_bet_cnt}
         OR COALESCE(bet_amt, 0) >= {high_intensity_bet_amt})::INTEGER                  AS flag_high_intensity_hour,
        COALESCE(net_result_amt < 0, FALSE)::INTEGER                                   AS flag_loss_hour,
        COALESCE(net_result_amt <= {big_loss_threshold}, FALSE)::INTEGER               AS flag_big_loss_hour,
        (godzina24 >= {night_hour_start} OR godzina24 <= {night_hour_end})::INTEGER    AS flag_night_hour
    FROM cleaned
),
deduped AS (                                        -- 3. deduplication across bronze batches
    SELECT *
    FROM conformed
    -- QUALIFY filters on a window result without a subquery: keep exactly one row per player-hour,
    -- the one from the latest batch (_batch_id breaks ties when two batches share an _ingest_ts).
    QUALIFY row_number() OVER (PARTITION BY int_global_id_gosc, hazard_ts
                               ORDER BY _ingest_ts DESC, _batch_id DESC) = 1
),
player_day AS (                                     -- 4. daily aggregation per player
    SELECT
        int_global_id_gosc,
        hazard_date,
        max(id_rg_gosc)                                         AS id_rg_gosc,
        COALESCE(sum(bet_amt), 0)::DOUBLE                       AS bet_amt_day,
        COALESCE(sum(bet_cnt), 0)::BIGINT                       AS bet_cnt_day,
        COALESCE(sum(drop_amt), 0)::DOUBLE                      AS drop_amt_day,
        COALESCE(sum(win_amt), 0)::DOUBLE                       AS win_amt_day,
        COALESCE(sum(win_cnt), 0)::BIGINT                       AS win_cnt_day,
        COALESCE(sum(net_result_amt), 0)::DOUBLE                AS net_day,
        sum(flag_any_activity_hour)::INTEGER                    AS hours_active,
        sum(flag_high_intensity_hour)::INTEGER                  AS hours_high_intensity,
        sum(flag_loss_hour)::INTEGER                            AS hours_loss,
        sum(flag_big_loss_hour)::INTEGER                        AS hours_big_loss,
        sum(flag_night_hour)::INTEGER                           AS hours_night,
        max(status_vip_sorter)::SMALLINT                        AS status_vip_sorter_eod,  -- highest rank that day
        max(pierwszy_holding)::SMALLINT                         AS pierwszy_holding_eod,
        COALESCE(max(bet_amt), 0)::DOUBLE                       AS max_hourly_bet
    FROM deduped
    GROUP BY int_global_id_gosc, hazard_date
)
-- @final
SELECT
    *,
    {sorter_to_vip}                                                            AS status_vip_eod,
    (hours_active > 0)::INTEGER                                                AS flag_any_activity_day,
    (hours_active >= {long_session_min_hours})::INTEGER                        AS long_session,
    -- ratios: 0/0 is defined as 0 (reference .qmd semantics) via COALESCE(x / NULLIF(d, 0), 0)
    COALESCE(hours_high_intensity / NULLIF(hours_active, 0), 0)::DOUBLE        AS high_intensity_ratio,
    COALESCE(max_hourly_bet / NULLIF(bet_amt_day, 0), 0)::DOUBLE               AS concentration_ratio,
    COALESCE(bet_amt_day / NULLIF(bet_cnt_day, 0), 0)::DOUBLE                  AS avg_bet_size_day,
    COALESCE(win_amt_day / NULLIF(bet_amt_day, 0), 0)::DOUBLE                  AS win_to_bet_ratio_day,
    COALESCE(hours_night / NULLIF(hours_active, 0), 0)::DOUBLE                 AS night_activity_share_day,
    COALESCE(hours_loss / NULLIF(hours_active, 0), 0)::DOUBLE                  AS loss_hour_share_day,
    COALESCE(hours_big_loss / NULLIF(hours_active, 0), 0)::DOUBLE              AS big_loss_hour_share_day,
    COALESCE(net_day / NULLIF(drop_amt_day, 0), 0)::DOUBLE                     AS net_to_drop_ratio_day,
    COALESCE(net_day / NULLIF(bet_amt_day, 0), 0)::DOUBLE                      AS net_to_bet_ratio_day,
    year(hazard_date)::INTEGER                                                 AS year,
    month(hazard_date)::INTEGER                                                AS month,
    {run_id}                                                                   AS _silver_run_id,
    CAST({silver_ts} AS TIMESTAMP)                                             AS _silver_ts
FROM player_day
