-- lake_copy_day.sql — write ONE hazard day of a staged relation as ONE Parquet file into a
-- year=/month= hive-partitioned dataset (plan §3.1). Used only by R/utils_lake.R::lake_write_days().
-- Placeholders: stage (temp table), date_col (the day column), day (DATE), sort_by (columns),
--               target_dir, filename_pattern,
--               compression (validated keyword), row_group_size, dictionary_option (optional clause).
-- Notes:
--   * PARTITION_BY (year, month) creates/uses year=YYYY/month=M directories; with one day per COPY
--     there is exactly one partition and therefore one file.
--   * FILENAME_PATTERN must contain the i or uuid placeholder (DuckDB appends i otherwise);
--     the caller passes "day_<date>_<runid>_" + i-placeholder, so the file ends in _0.parquet.
--   * OVERWRITE_OR_IGNORE writes into an existing partition directory and only replaces a file of
--     the same name; other files there (other days of the same month) are kept. APPEND is not
--     used: it requires a uuid file name, which would make day file names non-deterministic.
--     The caller deletes this day's old files beforehand.
COPY (
  SELECT *
  FROM {`stage`}
  WHERE {`date_col`} = {day}
  ORDER BY {`sort_by`*}
)
TO {target_dir} (
  FORMAT PARQUET,
  PARTITION_BY (year, month),
  COMPRESSION {compression},
  ROW_GROUP_SIZE {row_group_size},
  OVERWRITE_OR_IGNORE,
  FILENAME_PATTERN {filename_pattern}
  {dictionary_option}
)
