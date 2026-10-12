# =============================================================================
# 00 · lake — infrastructure: the only code that reads and writes the lake's Parquet folders.
# Layout:    data/lake/<layer>/<dataset>/<by>=YYYY-MM-DD/<prefix>_<i>.parquet   ("hive partitions":
#            the folder name carries the partition column, one folder per date)
# Inputs:    a SQL query producing the rows to write; cfg$paths$lake
# Outputs:   Parquet files; a tibble of the partitions written (date, rows)
# Called by: every step that writes (11_bronze, 20_silver, 21_gold) and 22_views; tests
# =============================================================================

#' Folder of a lake dataset
#' @param cfg config list
#' @param layer "bronze", "silver" or "gold"
#' @param dataset dataset name, e.g. "events"
#' @return path
lake_dir <- function(cfg, layer, dataset) {
  file.path(cfg$paths$lake, layer, dataset)
}

#' Dates that have a partition folder
#' @param cfg,layer,dataset see `lake_dir()`
#' @param by partition column name
#' @return sorted Date vector, empty when the dataset does not exist yet
lake_dates <- function(cfg, layer, dataset, by) {
  dir <- lake_dir(cfg, layer, dataset)
  if (!dir.exists(dir)) return(as.Date(character()))
  list.dirs(dir, full.names = FALSE, recursive = FALSE) |>
    str_subset(str_c("^", by, "=")) |>
    str_remove(str_c("^", by, "=")) |>
    as.Date() |>
    sort()
}

#' SQL that scans every partition of a dataset
#'
#' `hive_partitioning` turns the folder name (event_date=2025-01-01) back into a DATE column, so a
#' filter on that column skips whole folders. `union_by_name` lets older files lack newer columns.
#' @param cfg,layer,dataset,by see `lake_dates()`
#' @param con DBI connection, for quoting
#' @param path function applied to the file path before it is quoted; the default keeps this
#'   machine's path, or maps it to where another tool mounts the lake
#' @return a `DBI::SQL` fragment usable wherever a table name is
lake_scan <- function(cfg, layer, dataset, by, con, path = identity) {
  glob <- path(file.path(lake_dir(cfg, layer, dataset), "*", "*.parquet"))
  glue_sql(
    "read_parquet({glob}, hive_partitioning = true, hive_types = {{{by}: DATE}}, union_by_name = true)",
    .con = con)
}

#' A dataset as a dbplyr table: every partition, read lazily by DuckDB
#'
#' A table function cannot be a dbplyr subquery on its own; wrapped in a SELECT it can. Filter on
#' the partition column (`by`) first, so DuckDB reads only those folders.
#' @param con DBI connection
#' @param cfg,layer,dataset,by see `lake_scan()`
#' @return lazy table
lake_tbl <- function(con, cfg, layer, dataset, by) {
  tbl(con, sql(str_c("SELECT * FROM ", lake_scan(cfg, layer, dataset, by, con))))
}

#' Write rows to a dataset, one folder per date
#'
#' `mode = "replace"` deletes the folders of the dates present in `query`, then writes them again:
#' rerunning a day replaces exactly that day (silver, gold). `mode = "append"` adds files next to
#' the existing ones under a unique `prefix` and never overwrites anything (bronze keeps every
#' delivery). Not atomic: if the COPY fails after a delete, rerun the step.
#' @param con DBI connection
#' @param cfg config list
#' @param query SQL producing the rows; must contain the column `by`
#' @param layer,dataset target dataset
#' @param by partition column (DATE)
#' @param mode "replace" or "append"
#' @param prefix file name prefix; in append mode a unique batch id
#' @return tibble(date, rows), one row per partition written (empty if the query returned nothing)
lake_write <- function(con, cfg, query, layer, dataset, by, mode = c("replace", "append"),
                       prefix = "data") {
  mode <- rlang::arg_match(mode)
  DBI::dbExecute(con, glue_sql("CREATE OR REPLACE TEMP TABLE lake_write_rows AS {query}", .con = con))
  on.exit(DBI::dbExecute(con, "DROP TABLE IF EXISTS lake_write_rows"), add = TRUE)

  written <- tbl(con, "lake_write_rows") |>
    count(date = .data[[by]], name = "rows") |>
    arrange(date) |>
    collect() |>
    mutate(rows = as.integer(rows))
  if (nrow(written) == 0) return(written)

  dir <- lake_dir(cfg, layer, dataset)
  if (mode == "replace") unlink(file.path(dir, str_c(by, "=", format(written$date))), recursive = TRUE)
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)

  # PARTITION_BY writes one <by>=<value> folder per date; FILENAME_PATTERN must contain {i}.
  # OVERWRITE_OR_IGNORE lets COPY write into folders that already exist (append mode).
  pattern <- str_c(prefix, "_{i}")
  DBI::dbExecute(con, glue_sql(
    "COPY lake_write_rows TO {dir} (FORMAT parquet, COMPRESSION zstd, PARTITION_BY ({`by`}),
     OVERWRITE_OR_IGNORE, FILENAME_PATTERN {pattern})", .con = con))
  written
}
