-- lake_assert_days.sql — profile a staged relation before lake_write_days() writes it.
-- One row per day found, with the row count and the number of rows whose hive keys
-- disagree with the day (they would land in the wrong year=/month= directory).
-- Placeholders: stage (temp table), date_col (hazard_date, or doba_hazardowa in bronze).
SELECT
  {`date_col`} AS day,
  count(*) AS n_rows,
  -- FILTER (WHERE ...) counts only the offending rows inside the same aggregate pass.
  count(*) FILTER (WHERE year IS DISTINCT FROM year({`date_col`})
                      OR month IS DISTINCT FROM month({`date_col`})) AS n_bad_partition
FROM {`stage`}
GROUP BY {`date_col`}
ORDER BY {`date_col`}
