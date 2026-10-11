-- source_fact_hourly.sql — SQL Server (T-SQL): hourly gameplay facts for one closed date range.
-- Sent over ODBC by R/01_source_mssql.R::source_fetch_hourly_mssql() once per batch (a day, or a month in
-- a full rebuild). Output column names == bronze contract source columns; bronze adds the technical ones.
-- Placeholders: table (the configured schema.table, quoted by the ODBC connection).
-- Parameters: two positional question marks — date_from, then date_to (both inclusive) — bound as ISO
-- yyyy-mm-dd text and cast to date here: the ISO form converts to date independently of the server's
-- language / DATEFORMAT, and some ODBC drivers crash on native date parameters (see progress.md).
SELECT
    f.int_global_id_gosc,
    f.id_rg_gosc,
    CAST(f.doba_hazardowa AS date)                                  AS doba_hazardowa,
    CAST(f.godzina24 AS smallint)                                   AS godzina24,
    -- the hazard hour as a timestamp: hazard day + godzina24 hours
    DATEADD(hour, f.godzina24, CAST(f.doba_hazardowa AS datetime2)) AS hazard_ts,
    f.bet_cnt,
    f.win_cnt,
    f.bet_amt,
    f.win_amt,
    f.drop_amt,
    f.net_result_amt,
    CAST(f.status_vip AS smallint)                                  AS status_vip,
    CAST(f.pierwszy_holding AS smallint)                            AS pierwszy_holding
FROM {table} AS f
-- a closed day range; the source is never asked for the current, still-open hazard day
WHERE f.doba_hazardowa >= CAST(? AS date)
  AND f.doba_hazardowa <= CAST(? AS date)
-- one plan per call: the date range decides whether a seek or a scan is cheaper
OPTION (RECOMPILE)
