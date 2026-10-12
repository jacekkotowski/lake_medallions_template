# =============================================================================
# Step 10 · source: files — CSV or Parquet exports dropped in the landing folder. Any system that
# can export a file can feed the lake this way.
# Reads:   cfg$paths$landing / source.files_glob
# Writes:  nothing; returns SQL producing the source columns of config/contracts/events.yml
# Config:  source.kind: files; source.files_glob; paths.landing
# Adapt:   other column names in the export = rename them in the SELECT below, or (better) export
#          with the contract's names; other columns = change config/contracts/events.yml
# Called by: source_fetch() in R/10_source.R
# =============================================================================

#' Events from files in the landing folder
#'
#' Column types come from the bronze contract, so a file with a wrong or missing column fails here
#' or at the contract check, not weeks later in a feature.
#' @inheritParams source_fetch
#' @return `DBI::SQL`
source_from_files <- function(con, cfg, date_from, date_to) {
  glob <- file.path(cfg$paths$landing, cfg$source$files_glob)
  cols <- source_columns()
  reader <- if (str_detect(glob, "(?i)\\.parquet$")) {
    glue_sql("read_parquet({glob})", .con = con)
  } else {
    # types = {'customer_id': 'BIGINT', ...}: read every column with the contract's type
    types <- glue_sql("{cols$column}: {cols$type}", .con = con) |> glue_sql_collapse(", ")
    glue_sql("read_csv({glob}, header = true, types = {{{types}}})", .con = con)
  }
  glue_sql("SELECT {`cols$column`*} FROM {reader}
            WHERE CAST(event_ts AS DATE) BETWEEN {date_from} AND {date_to}", .con = con)
}
