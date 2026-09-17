-- lake_copy_whole.sql — write a staged relation as ONE non-partitioned Parquet file (plan §3.1:
-- player_state, vip_status_scd2, _meta logs). Used by R/utils_lake.R::lake_write_whole() and
-- meta_log_append(). The caller writes to a temp file name and renames it over the target.
-- Placeholders: stage (temp table), sort_by (columns), target_file, compression, row_group_size.
COPY (
  SELECT *
  FROM {`stage`}
  ORDER BY {`sort_by`*}
)
TO {target_file} (
  FORMAT PARQUET,
  COMPRESSION {compression},
  ROW_GROUP_SIZE {row_group_size}
)
