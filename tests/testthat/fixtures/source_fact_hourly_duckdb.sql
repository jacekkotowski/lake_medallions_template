-- DuckDB-dialect twin of sql/source_fact_hourly.sql, used only by tests/testthat/test-source-mssql.R to
-- exercise the ODBC path (connect, bind two date parameters, fetch, types) through the DuckDB ODBC driver.
-- Same placeholder ({table}), same two question-mark parameters, same output columns; only the T-SQL
-- functions differ (DATEADD -> to_hours, no OPTION clause).
SELECT
    f.int_global_id_gosc,
    f.id_rg_gosc,
    CAST(f.doba_hazardowa AS DATE)                                     AS doba_hazardowa,
    CAST(f.godzina24 AS SMALLINT)                                      AS godzina24,
    CAST(f.doba_hazardowa AS DATE) + to_hours(f.godzina24)             AS hazard_ts,
    f.bet_cnt,
    f.win_cnt,
    f.bet_amt,
    f.win_amt,
    f.drop_amt,
    f.net_result_amt,
    CAST(f.status_vip AS SMALLINT)                                     AS status_vip,
    CAST(f.pierwszy_holding AS SMALLINT)                               AS pierwszy_holding
FROM {table} AS f
WHERE f.doba_hazardowa >= CAST(? AS date)
  AND f.doba_hazardowa <= CAST(? AS date)
