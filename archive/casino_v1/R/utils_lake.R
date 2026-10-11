# =============================================================================
# utils_lake.R — the ONLY place that knows lake paths and write conventions.
# =============================================================================

PARQUET_COMPRESSIONS <- c("ZSTD", "SNAPPY", "GZIP", "LZ4", "BROTLI", "UNCOMPRESSED")

#' Absolute directory of a configured dataset (or meta/tmp/logs directory)
#' @param cfg config list
#' @param dataset one of names(cfg$paths)
#' @return character path with forward slashes
lake_path <- function(cfg, dataset) {
  if (!dataset %in% names(cfg$paths)) {
    rlang::abort(glue::glue("unknown lake dataset '{dataset}'"), class = "rd_lake_unknown_dataset")
  }
  cfg$paths[[dataset]]
}

#' Is the dataset written as one whole file (vs. year/month partitioned day files)?
#' @param cfg config list
#' @param dataset dataset name
#' @return logical(1)
lake_is_whole <- function(cfg, dataset) dataset %in% cfg$whole_datasets

#' Path of the single file of a whole dataset: <dir>/<basename(dir)>.parquet
#' @param cfg config list
#' @param dataset a dataset listed in cfg$whole_datasets
#' @return character path
lake_whole_file <- function(cfg, dataset) {
  dir <- lake_path(cfg, dataset)
  file.path(dir, paste0(basename(dir), ".parquet"))
}

#' Existing files of one hazard day in a partitioned dataset
#' @param cfg config list
#' @param dataset partitioned dataset name
#' @param day Date(1)
#' @return character vector of paths (0, 1, or — only in bronze — several)
lake_day_files <- function(cfg, dataset, day) {
  day <- as.Date(day)
  Sys.glob(file.path(lake_path(cfg, dataset),
                     paste0("year=", lubridate::year(day)),
                     paste0("month=", lubridate::month(day)),
                     paste0("day_", format(day), "_*.parquet")))
}

#' New run id (plan §3.1 rule 3)
#' @return character "YYYYmmddHHMMSS"
lake_run_id <- function() format(Sys.time(), "%Y%m%d%H%M%S")

#' Lazy duckplyr relation over a lake dataset, prudence from config ("stingy")
#'
#' Partitioned datasets are read with hive partitioning; `year`/`month` are cast back to
#' INTEGER (DuckDB infers BIGINT from directory names; the cast keeps partition pruning).
#' @param cfg config list
#' @param dataset one of names(cfg$paths) for a lake dataset
#' @return duckplyr lazy frame; errors instead of silently materializing (plan §5.1)
lake_read <- function(cfg, dataset) {
  prudence <- cfg$engine$duckplyr_prudence
  if (lake_is_whole(cfg, dataset)) {
    file <- lake_whole_file(cfg, dataset)
    if (!file.exists(file)) {
      rlang::abort(glue::glue("lake dataset '{dataset}' has no file yet"), class = "rd_lake_empty")
    }
    return(duckplyr::read_parquet_duckdb(file, prudence = prudence))
  }
  dir <- lake_path(cfg, dataset)
  if (!length(Sys.glob(file.path(dir, "year=*", "month=*", "*.parquet")))) {
    rlang::abort(glue::glue("lake dataset '{dataset}' has no files yet"), class = "rd_lake_empty")
  }
  duckplyr::read_parquet_duckdb(file.path(dir, "year=*", "month=*", "*.parquet"),
                                prudence = prudence,
                                options = list(hive_partitioning = TRUE)) |>
    dplyr::mutate(year = as.integer(year), month = as.integer(month))
}

#' Materialize a SELECT into a connection-local temp table
#' @param con DuckDB connection
#' @param relation_sql character SELECT
#' @param stage temp table name
#' @return stage name (invisibly)
lake_stage <- function(con, relation_sql, stage) {
  run_sql(con, glue::glue_sql("CREATE OR REPLACE TEMP TABLE {`stage`} AS {DBI::SQL(relation_sql)}",
                              .con = con))
  invisible(stage)
}

#' Validated COMPRESSION keyword from config
#' @param cfg config list
#' @return character(1)
lake_compression <- function(cfg) {
  comp <- toupper(cfg$engine$parquet$compression)
  if (!comp %in% PARQUET_COMPRESSIONS) rlang::abort(glue::glue("unsupported parquet compression '{comp}'"))
  comp
}

#' Glob of all Parquet files of a dataset (partitioned: year=*/month=*/*.parquet)
#' @param cfg config list
#' @param dataset dataset name
#' @return character glob / file path
lake_glob <- function(cfg, dataset) {
  if (lake_is_whole(cfg, dataset)) return(lake_whole_file(cfg, dataset))
  file.path(lake_path(cfg, dataset), "year=*", "month=*", "*.parquet")
}

#' SQL table-function call that scans a dataset inside a query on `con`
#'
#' Use this in SQL templates (not `lake_read()`, whose relations live on duckplyr's own
#' connection). Hive keys are typed INTEGER to match the contracts.
#' @param con DuckDB connection (for quoting)
#' @param cfg config list
#' @param dataset dataset name
#' @return DBI::SQL, e.g. read_parquet('…/year=*/month=*/*.parquet', hive_partitioning = true, …)
lake_scan <- function(con, cfg, dataset) {
  glob <- lake_glob(cfg, dataset)
  if (lake_is_whole(cfg, dataset)) return(glue::glue_sql("read_parquet({glob})", .con = con))
  # paste0, not glue: the hive_types struct literal contains braces
  DBI::SQL(paste0("read_parquet(", DBI::dbQuoteString(con, glob), ", hive_partitioning = true, ",
                  "hive_types = {'year': INTEGER, 'month': INTEGER})"))
}

#' Days that have at least one file in a partitioned dataset
#' @param cfg config list
#' @param dataset partitioned dataset name
#' @return sorted unique Date vector (length 0 if empty)
lake_days_present <- function(cfg, dataset) {
  files <- Sys.glob(lake_glob(cfg, dataset))
  days <- sub("^day_(\\d{4}-\\d{2}-\\d{2})_.*$", "\\1", basename(files))
  sort(unique(as.Date(days)))
}

#' Write a set of whole days into a year/month-partitioned dataset, one file per day.
#'
#' The relation is staged once into a temp table, profiled (day set and hive keys asserted),
#' then each day is written by deleting that day's old files and running one `COPY TO`
#' (delete-then-write, so re-running a day is idempotent). Bronze passes `replace = FALSE`:
#' old files are kept and the new file sits next to them (append-only). Bloom-filter datasets
#' (`cfg$engine$parquet$bloom_datasets`) get a raised dictionary size limit.
#' @param con DuckDB connection
#' @param cfg config list
#' @param relation_sql a SELECT (character) producing the rows; must contain `date_col`, year, month
#' @param days Date vector — the exact set of days the relation covers (asserted)
#' @param dataset target dataset name in cfg$paths (partitioned)
#' @param sort_by columns to ORDER BY before writing (default player, date → bloom/min-max friendly)
#' @param run_id run id used in file names
#' @param date_col name of the day column (bronze: "doba_hazardowa")
#' @param replace TRUE = delete the day's existing files first; FALSE = append a new file
#' @return tibble(day, file, rows)
lake_write_days <- function(con, cfg, relation_sql, days, dataset,
                            sort_by = c("int_global_id_gosc", "hazard_date"),
                            run_id = lake_run_id(), date_col = "hazard_date", replace = TRUE) {
  if (lake_is_whole(cfg, dataset)) {
    rlang::abort(glue::glue("'{dataset}' is a whole dataset; use lake_write_whole()"))
  }
  days <- sort(unique(as.Date(days)))
  stage <- "_lake_write_days_stage"
  lake_stage(con, relation_sql, stage)
  on.exit(run_sql(con, glue::glue_sql("DROP TABLE IF EXISTS {`stage`}", .con = con)), add = TRUE)

  profile <- run_sql(con, sql_template("lake_assert_days.sql", con, stage = stage, date_col = date_col),
                     fetch = TRUE)
  found <- as.Date(profile$day)
  if (!setequal(found, days)) {
    rlang::abort(c("relation days differ from requested days",
                   x = glue::glue("unexpected: {toString(format(setdiff(found, days)))}"),
                   x = glue::glue("missing: {toString(format(as.Date(setdiff(days, found))))}")),
                 class = "rd_lake_days_mismatch")
  }
  if (any(profile$n_bad_partition > 0)) {
    rlang::abort("year/month do not match hazard_date in the relation", class = "rd_lake_bad_partition")
  }

  bloom <- dataset %in% cfg$engine$parquet$bloom_datasets
  dictionary_option <- DBI::SQL(if (bloom) {
    paste0(", DICTIONARY_SIZE_LIMIT ", as.integer(cfg$engine$parquet$bloom_dictionary_size_limit))
  } else "")
  dir <- lake_path(cfg, dataset)
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)

  purrr::map(days, function(day) {
    old <- lake_day_files(cfg, dataset, day)
    stem <- paste0("day_", format(day), "_", run_id, "_")
    if (replace) {
      if (length(old) && !all(file.remove(old))) {
        rlang::abort(glue::glue("could not delete old files for {day} in {dataset}"))
      }
    } else if (any(startsWith(basename(old), stem))) {
      # append-only: COPY would silently overwrite a file of the same run id
      rlang::abort(glue::glue("{dataset} already has a file for {day} from run {run_id}"),
                   class = "rd_lake_file_exists")
    }
    rows <- run_sql(con, sql_template(
      "lake_copy_day.sql", con,
      stage = stage, date_col = date_col, day = day, sort_by = sort_by, target_dir = dir,
      compression = lake_compression(cfg),
      row_group_size = as.integer(cfg$engine$parquet$row_group_size),
      filename_pattern = paste0(stem, "{i}"),
      dictionary_option = dictionary_option))
    new <- setdiff(lake_day_files(cfg, dataset, day), if (replace) character() else old)
    tibble::tibble(day = day, file = new, rows = as.numeric(rows))
  }) |>
    purrr::list_rbind()
}

#' Write a staged relation to one Parquet file via temp file + rename
#' @param con DuckDB connection
#' @param cfg config list
#' @param stage temp table name holding the rows
#' @param target_file final path
#' @param sort_by ORDER BY columns
#' @return numeric rows written
lake_copy_whole <- function(con, cfg, stage, target_file, sort_by) {
  dir.create(dirname(target_file), recursive = TRUE, showWarnings = FALSE)
  tmp_file <- paste0(target_file, ".tmp")
  rows <- run_sql(con, sql_template(
    "lake_copy_whole.sql", con,
    stage = stage, sort_by = sort_by, target_file = tmp_file,
    compression = lake_compression(cfg),
    row_group_size = as.integer(cfg$engine$parquet$row_group_size)))
  if (!file.rename(tmp_file, target_file)) {
    rlang::abort(glue::glue("could not replace {target_file}"), class = "rd_lake_rename_failed")
  }
  as.numeric(rows)
}

#' Full rewrite of a small non-partitioned dataset (player_state, vip_status_scd2)
#'
#' The relation is staged first, so it may read the file it replaces (e.g. old state + delta).
#' @param con DuckDB connection
#' @param cfg config list
#' @param relation_sql character SELECT
#' @param dataset a dataset listed in cfg$whole_datasets
#' @param sort_by ORDER BY columns
#' @return tibble(file, rows)
lake_write_whole <- function(con, cfg, relation_sql, dataset, sort_by = "int_global_id_gosc") {
  if (!lake_is_whole(cfg, dataset)) {
    rlang::abort(glue::glue("'{dataset}' is partitioned; use lake_write_days()"))
  }
  stage <- "_lake_write_whole_stage"
  lake_stage(con, relation_sql, stage)
  on.exit(run_sql(con, glue::glue_sql("DROP TABLE IF EXISTS {`stage`}", .con = con)), add = TRUE)
  file <- lake_whole_file(cfg, dataset)
  rows <- lake_copy_whole(con, cfg, stage, file, sort_by)
  tibble::tibble(file = file, rows = rows)
}

#' Contract (columns, types, ordering) of a meta log from config/contracts/meta_<log>.yml
#' @param log_name "batches" or "runs"
#' @return list(columns = named list of {type, ...}, order_by = character)
meta_log_contract <- function(log_name) contract_load(paste0("meta_", log_name))

#' Path of a meta log file
#' @param cfg config list
#' @param log_name "batches" or "runs"
#' @return character path
meta_log_file <- function(cfg, log_name) file.path(lake_path(cfg, "meta"), paste0(log_name, ".parquet"))

#' Append rows to the bronze batch log / pipeline run log in data/_meta
#'
#' Rewrites the single log file (old rows UNION ALL new rows) via temp file + rename.
#' Call from the main process only; parallel workers return their rows to the caller.
#' @param con DuckDB connection
#' @param cfg config list
#' @param log_name "batches" or "runs"
#' @param row data frame with exactly the contract columns (one or more rows)
#' @return invisible number of rows in the log after the append
meta_log_append <- function(con, cfg, log_name = c("batches", "runs"), row) {
  log_name <- rlang::arg_match(log_name)
  contract <- meta_log_contract(log_name)
  if (!setequal(names(row), names(contract$columns))) {
    rlang::abort(c(glue::glue("row does not match the '{log_name}' log contract"),
                   x = glue::glue("missing: {toString(setdiff(names(contract$columns), names(row)))}"),
                   x = glue::glue("unexpected: {toString(setdiff(names(row), names(contract$columns)))}")),
                 class = "rd_meta_log_contract")
  }
  new_view <- "_meta_log_new"
  duckdb::duckdb_register(con, new_view, as.data.frame(row), overwrite = TRUE)
  on.exit(duckdb::duckdb_unregister(con, new_view), add = TRUE)

  file <- meta_log_file(cfg, log_name)
  new_sql <- contract_select(con, contract, from = new_view)
  relation_sql <- if (file.exists(file)) {
    glue::glue_sql("SELECT * FROM read_parquet({file}) UNION ALL BY NAME {new_sql}", .con = con)
  } else new_sql

  stage <- "_meta_log_stage"
  lake_stage(con, relation_sql, stage)
  on.exit(run_sql(con, glue::glue_sql("DROP TABLE IF EXISTS {`stage`}", .con = con)), add = TRUE)
  invisible(lake_copy_whole(con, cfg, stage, file, contract$order_by))
}

#' Read a meta log as a tibble (empty tibble with the contract columns if absent)
#' @param con DuckDB connection
#' @param cfg config list
#' @param log_name "batches" or "runs"
#' @return tibble
meta_log_read <- function(con, cfg, log_name = c("batches", "runs")) {
  log_name <- rlang::arg_match(log_name)
  contract <- meta_log_contract(log_name)
  file <- meta_log_file(cfg, log_name)
  sql <- if (file.exists(file)) {
    glue::glue_sql("SELECT * FROM read_parquet({file}) ORDER BY {`contract$order_by`*}", .con = con)
  } else contract_select(con, contract)
  run_sql(con, sql, fetch = TRUE)
}
