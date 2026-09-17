# =============================================================================
# 06_feature_spec_engine.R — spec table → SQL (plan §7).
# Adding a feature = adding a row to config/feature_spec.csv. No code changes.
#
#   feature_spec.csv ─spec_validate()─▶ rows with class (A/B/C) and level
#        │
#        ├─ feature_input_sql()  → temp view feat_input (densified spine; + state__* in daily mode)
#        ├─ emit_<family>()      → one SQL expression per output column (sql/families/*.sql)
#        └─ apply_feature_spec() → SELECT … FROM l0 → l1 → … (sql/gold_backward.sql)
#
# Classes (plan §4.3): A = windowed (lag, rolling_*): same SQL in both modes, daily reads W_MAX days.
# B = history folds (cumulative, counters, recency, event flags, ratios): full mode uses unbounded
# frames, daily mode reads player_state (the state columns come from spec_state_columns()).
# C = forward-looking (direction = after): not handled here — sql/gold_forward.sql.
# =============================================================================

FEATURE_FAMILIES <- c("counter_since_event", "lag", "rolling_sum", "rolling_avg",
                      "rolling_avg_active", "rolling_count", "cumulative",
                      "recency_prev_visit", "frequency_ratio", "event_flag")
WINDOWED_FAMILIES <- c("lag", "rolling_sum", "rolling_avg", "rolling_avg_active", "rolling_count")
EVENT_FLAG_OPERATORS <- c(change = "<>", increase = ">", decrease = "<")
SILVER_TECH_COLUMNS <- c("_silver_run_id", "_silver_ts", "year", "month")
SPEC_COLUMNS <- c("feature_name", "family", "source_column", "horizons", "direction", "lag_kind",
                  "event_trigger", "event_which", "denominator", "fill_inactive", "inclusive", "description")

# ---- spec: load, validate, expand ---------------------------------------------------------

#' Read and validate the feature spec
#' @param cfg config list (cfg$features$spec_file)
#' @param path spec CSV path
#' @return validated spec tibble (see spec_validate())
spec_load <- function(cfg, path = here::here(cfg$features$spec_file)) {
  spec <- utils::read.csv(path, colClasses = "character", na.strings = c("", "NA"), check.names = FALSE)
  spec_validate(spec, cfg)
}

#' Silver columns the spec may reference (silver contract minus technical columns)
#' @return character vector
spec_silver_columns <- function() {
  setdiff(names(contract_load("silver_player_day")$columns), SILVER_TECH_COLUMNS)
}

#' Is a spec cell empty?
#' @param x character
#' @return logical
spec_blank <- function(x) is.na(x) | trimws(x) == ""

#' Column names referenced by a denominator expression (validated characters only)
#' @param expr character(1)
#' @return character vector of identifiers, or NULL if the expression has forbidden characters
spec_denominator_refs <- function(expr) {
  if (!grepl("^[A-Za-z0-9_ +*/().-]+$", expr)) return(NULL)
  ids <- regmatches(expr, gregexpr("[A-Za-z_][A-Za-z0-9_]*", expr))[[1]]
  unique(ids)
}

#' Expand one spec row into feature column names (one per horizon)
#' @param row one-row spec tibble
#' @return character vector
spec_expand_names <- function(row) {
  if (spec_blank(row$horizons)) return(row$feature_name)
  h <- as.integer(strsplit(row$horizons, ";")[[1]])
  vapply(h, function(x) sub("{h}", x, row$feature_name, fixed = TRUE), character(1))
}

#' Validate the spec and derive class (A/B/C), dependency level, W_MAX
#'
#' Collects every problem before failing. Rules (plan §7.1 plus decisions in progress.md):
#' known family; `{h}` in the name exactly when horizons are given; horizons only for windowed
#' families; referenced columns (source, trigger, denominator, tenure feature) exist in silver or
#' in an EARLIER row; windowed (class A) features read only silver or class-A columns; family-specific
#' cells present/absent; no duplicate or silver-clashing names.
#' @param spec data frame read from feature_spec.csv (all character)
#' @param cfg config list (cfg$features$tenure_feature)
#' @param silver_columns columns available from silver
#' @return tibble with `class` and `level`; attributes `w_max` (largest class A horizon), `h_max` (largest
#'   label or class C horizon) and `event_triggers`;
#'   aborts with class "rd_spec_error" and field `problems`
spec_validate <- function(spec, cfg, silver_columns = spec_silver_columns()) {
  spec <- tibble::as_tibble(spec)
  missing_cols <- setdiff(SPEC_COLUMNS, names(spec))
  if (length(missing_cols)) {
    rlang::abort(glue::glue("feature spec lacks columns: {toString(missing_cols)}"), class = "rd_spec_error",
                 problems = missing_cols)
  }
  spec[SPEC_COLUMNS] <- lapply(spec[SPEC_COLUMNS], function(x) trimws(as.character(x)))
  problems <- character()
  problem <- function(i, msg) problems <<- c(problems, sprintf("row %d (%s): %s", i, spec$feature_name[i], msg))

  known <- tibble::tibble(name = silver_columns, class = "silver", level = 0L)
  spec$class <- NA_character_
  spec$level <- NA_integer_
  w_max <- 0L
  h_max <- max(0L, as.integer(unlist(cfg$labels$horizons_days)))   # forward window: labels and after-sums
  tenure <- cfg$features$tenure_feature

  for (i in seq_len(nrow(spec))) {
    r <- spec[i, ]
    fam <- r$family
    if (!fam %in% FEATURE_FAMILIES) { problem(i, glue::glue("unknown family '{fam}'")); next }
    windowed <- fam %in% WINDOWED_FAMILIES
    has_h <- !spec_blank(r$horizons)
    if (has_h != grepl("{h}", r$feature_name, fixed = TRUE)) {
      problem(i, "feature_name must contain {h} exactly when horizons are given")
    }
    if (windowed && !has_h) problem(i, "lag / rolling_* rows need horizons")
    if (!windowed && has_h) problem(i, "horizons are only allowed for lag / rolling_* rows")
    h <- if (has_h) suppressWarnings(as.integer(strsplit(r$horizons, ";")[[1]])) else integer()
    if (has_h && (anyNA(h) || any(h < 1))) problem(i, "horizons must be positive integers separated by ';'")

    direction <- if (spec_blank(r$direction)) "before" else r$direction
    if (!spec_blank(r$direction) && !startsWith(fam, "rolling_")) problem(i, "direction is only for rolling_* rows")
    if (!direction %in% c("before", "after")) problem(i, "direction must be 'before' or 'after'")
    if (!spec_blank(r$lag_kind) && fam != "lag") problem(i, "lag_kind is only for lag rows")
    if (fam == "lag" && !spec_blank(r$lag_kind) && r$lag_kind != "calendar") {
      problem(i, "lag_kind must be 'calendar' ('visit' is not implemented, see progress.md)")
    }
    if (!spec_blank(r$fill_inactive) && (!windowed || !r$fill_inactive %in% c("0", "NA"))) {
      problem(i, "fill_inactive must be 0 or NA and only on lag / rolling_* rows")
    }
    if (!spec_blank(r$inclusive) && (fam != "cumulative" || !r$inclusive %in% c("0", "1"))) {
      problem(i, "inclusive must be 0 or 1 and only on cumulative rows")
    }
    needs_source <- windowed || fam %in% c("cumulative", "frequency_ratio", "event_flag")
    if (needs_source == spec_blank(r$source_column)) {
      problem(i, if (needs_source) "source_column is required" else "source_column must be empty for this family")
    }
    if ((fam == "counter_since_event") == spec_blank(r$event_trigger)) {
      problem(i, "event_trigger is required for counter_since_event rows and only there")
    }
    allowed_which <- switch(fam, counter_since_event = c("first", "last"),
                            event_flag = names(EVENT_FLAG_OPERATORS), character())
    if (length(allowed_which) && !r$event_which %in% allowed_which) {
      problem(i, glue::glue("event_which must be one of {toString(allowed_which)}"))
    }
    if (!length(allowed_which) && !spec_blank(r$event_which)) problem(i, "event_which is not used by this family")
    if ((fam == "frequency_ratio") == spec_blank(r$denominator)) {
      problem(i, "denominator is required for frequency_ratio rows and only there")
    }

    refs <- c(if (!spec_blank(r$source_column)) r$source_column,
              if (!spec_blank(r$event_trigger)) r$event_trigger,
              if (fam == "rolling_avg") tenure)
    if (!spec_blank(r$denominator)) {
      den_refs <- spec_denominator_refs(r$denominator)
      if (is.null(den_refs)) problem(i, "denominator may only use column names, numbers, spaces and + - * / ( )")
      refs <- c(refs, den_refs)
    }
    unknown <- setdiff(refs, known$name)
    if (length(unknown)) {
      problem(i, glue::glue("unknown column(s) {toString(unknown)}: not in silver and not defined by an earlier row"))
    }
    ref_rows <- known[known$name %in% refs, ]
    if (any(ref_rows$class == "C")) {
      problem(i, "forward-looking (direction = after) features live in features_forward and cannot be read by other rows")
    }
    if (direction == "after") {
      if (!fam %in% c("rolling_sum", "rolling_count")) problem(i, "direction = after is only supported for rolling_sum / rolling_count")
      if (!spec_blank(r$source_column) && !r$source_column %in% silver_columns) {
        problem(i, "a direction = after row may only read silver columns")
      }
    } else if (windowed && !spec_blank(r$source_column)) {
      src_class <- known$class[known$name == r$source_column][1]
      if (!is.na(src_class) && !src_class %in% c("silver", "A")) {
        problem(i, "a lag / rolling_* row may only read silver columns or other lag / rolling_* features")
      }
    }

    names_i <- spec_expand_names(r)
    bad_names <- names_i[!grepl("^[a-z_][a-z0-9_]*$", names_i)]
    if (length(bad_names)) problem(i, glue::glue("invalid column name(s) {toString(bad_names)}"))
    clash <- intersect(names_i, known$name)
    if (length(clash)) problem(i, glue::glue("column(s) {toString(clash)} already defined"))

    class_i <- if (direction == "after") "C" else if (windowed) "A" else "B"
    level_i <- 1L + max(c(0L, ref_rows$level))
    spec$class[i] <- class_i
    spec$level[i] <- level_i
    if (class_i == "A" && length(h) && !anyNA(h)) w_max <- max(w_max, h)
    if (class_i == "C" && length(h) && !anyNA(h)) h_max <- max(h_max, h)
    new_names <- setdiff(names_i, known$name)                 # clashes were reported above
    known <- tibble::add_row(known, name = new_names, class = class_i, level = level_i)
  }
  if (length(problems)) {
    rlang::abort(c(glue::glue("feature spec is invalid ({length(problems)} problem(s))"),
                   rlang::set_names(problems, "x")),
                 class = "rd_spec_error", problems = problems)
  }
  attr(spec, "w_max") <- as.integer(w_max)
  attr(spec, "h_max") <- as.integer(h_max)
  attr(spec, "event_triggers") <- unique(stats::na.omit(spec$event_trigger))
  spec
}

# ---- player_state columns derived from the spec ---------------------------------------------

#' The player_state columns the spec needs, with their full-mode aggregate and daily fold
#'
#' Always: first_active_date, last_active_date. Per cumulative source: sum_incl__<src>. Per
#' counter_since_event trigger: first_event_date__<trigger> / last_event_date__<trigger>. Per
#' event_flag source: last_value__<src>. In folds, `p` is yesterday's state and `t` today's gold row.
#' @param spec validated spec
#' @param con DuckDB connection (quoting)
#' @return tibble(column, aggregate, fold) — SQL fragments, one row per distinct column
spec_state_columns <- function(spec, con) {
  q <- function(x) DBI::dbQuoteIdentifier(con, x)
  rows <- list(
    tibble::tibble(column = "first_active_date", aggregate = "min(hazard_date)",
                   fold = "COALESCE(p.first_active_date, t.hazard_date)"),
    tibble::tibble(column = "last_active_date", aggregate = "max(hazard_date)",
                   fold = "COALESCE(t.hazard_date, p.last_active_date)"))
  b <- spec[spec$class == "B", ]
  for (i in seq_len(nrow(b))) {
    r <- b[i, ]
    rows[[length(rows) + 1]] <- switch(
      r$family,
      cumulative = {
        col <- paste0("sum_incl__", r$source_column)
        tibble::tibble(column = col,
                       aggregate = glue::glue("CAST(COALESCE(sum({q(r$source_column)}), 0) AS DOUBLE)"),
                       fold = glue::glue("CAST(COALESCE(p.{q(col)}, 0) + COALESCE(t.{q(r$source_column)}, 0) AS DOUBLE)"))
      },
      counter_since_event = {
        which <- r$event_which
        col <- paste0(which, "_event_date__", r$event_trigger)
        trig <- q(r$event_trigger)
        tibble::tibble(
          column = col,
          aggregate = glue::glue("{if (which == 'first') 'min' else 'max'}(CASE WHEN {trig} = 1 THEN hazard_date END)"),
          fold = if (which == "first") {
            glue::glue("COALESCE(p.{q(col)}, CASE WHEN t.{trig} = 1 THEN t.hazard_date END)")
          } else {
            glue::glue("CASE WHEN t.{trig} = 1 THEN t.hazard_date ELSE p.{q(col)} END")
          })
      },
      event_flag = {
        col <- paste0("last_value__", r$source_column)
        src <- q(r$source_column)
        tibble::tibble(column = col,
                       aggregate = glue::glue("arg_max({src}, hazard_date) FILTER (WHERE {src} IS NOT NULL)"),
                       fold = glue::glue("COALESCE(t.{src}, p.{q(col)})"))
      },
      NULL)
  }
  out <- purrr::list_rbind(rows)
  out[!duplicated(out$column), ]
}

# ---- input frame ------------------------------------------------------------------------------

#' SELECT fragments that densify silver: measures 0 on days without a visit, no-fill columns NULL
#' @param con DuckDB connection
#' @param cfg config list (cfg$features$no_fill_columns)
#' @return list of DBI::SQL fragments over alias `s`
feature_frame_columns <- function(con, cfg) {
  contract <- contract_load("silver_player_day")
  cols <- setdiff(spec_silver_columns(), c("int_global_id_gosc", "hazard_date"))
  purrr::map(cols, function(col) {
    type <- contract$columns[[col]]$type
    if (col %in% cfg$features$no_fill_columns) {
      glue::glue_sql("s.{`col`} AS {`col`}", .con = con)
    } else {
      glue::glue_sql("COALESCE(s.{`col`}, CAST(0 AS {DBI::SQL(type)})) AS {`col`}", .con = con)
    }
  })
}

#' Fill the input-frame template for a mode (no execution)
#' @param con DuckDB connection
#' @param cfg config list
#' @param spec validated spec
#' @param mode "full" or "daily"
#' @param target_day Date (daily)
#' @param date_to Date (full: last silver day included)
#' @param state_file path of the player_state file as of target_day − 1 (daily)
#' @param player_filter DBI::SQL condition on silver rows (full; e.g. a hash bucket)
#' @return DBI::SQL SELECT
feature_input_sql <- function(con, cfg, spec, mode = c("full", "daily"), target_day = NULL, date_to = NULL,
                              state_file = NULL, player_filter = DBI::SQL("TRUE")) {
  mode <- rlang::arg_match(mode)
  silver_scan <- lake_scan(con, cfg, "silver_player_day")
  frame_columns <- feature_frame_columns(con, cfg)
  if (mode == "full") {
    return(sql_template("gold_input_frame.sql", con, silver_scan = silver_scan, date_to = as.Date(date_to),
                        player_filter = player_filter, frame_columns = frame_columns))
  }
  target_day <- as.Date(target_day)
  state_cols <- spec_state_columns(spec, con)$column
  sql_template("gold_input_frame_daily.sql", con,
               silver_scan = silver_scan,
               state_select = glue::glue_sql("SELECT * FROM read_parquet({state_file})", .con = con),
               target_day = target_day, window_from = target_day - attr(spec, "w_max"),
               frame_columns = frame_columns,
               state_columns = purrr::map(state_cols, ~ glue::glue_sql("st.{`.x`} AS {`paste0('state__', .x)`}",
                                                                      .con = con)))
}

# ---- emitters -----------------------------------------------------------------------------------

#' SQL literal for a row's fill_inactive (default 0)
#' @param row spec row
#' @return DBI::SQL "0" or "NULL"
spec_fill <- function(row) DBI::SQL(if (!spec_blank(row$fill_inactive) && row$fill_inactive == "NA") "NULL" else "0")

#' Horizons of a spec row
#' @param row spec row
#' @return integer vector
spec_horizons <- function(row) as.integer(strsplit(row$horizons, ";")[[1]])

#' Dispatch to the family emitter
#' @param row one spec row
#' @param mode "full" or "daily"
#' @param cfg config list
#' @param con DuckDB connection (quoting)
#' @return named list: output column -> SQL expression (DBI::SQL)
emit_feature <- function(row, mode, cfg, con) {
  fn <- get0(paste0("emit_", row$family), mode = "function")
  if (is.null(fn)) rlang::abort(glue::glue("no emitter for family {row$family}"))
  fn(row, mode, cfg, con)
}

#' One expression per horizon from a windowed template
#' @param row spec row
#' @param con DuckDB connection
#' @param make function(h) returning DBI::SQL
#' @return named list
emit_per_horizon <- function(row, make) {
  h <- spec_horizons(row)
  rlang::set_names(purrr::map(h, make), spec_expand_names(row))
}

#' lag (calendar) — class A; same in both modes
#' @param row spec row
#' @param mode "full" / "daily"
#' @param cfg config list
#' @param con DuckDB connection
#' @return named list of SQL expressions
emit_lag <- function(row, mode, cfg, con) {
  emit_per_horizon(row, function(h) sql_fragment(con, "lag.sql", src = row$source_column, h = h, fill = spec_fill(row)))
}

#' rolling_sum — class A; same in both modes
#' @inheritParams emit_lag
#' @return named list of SQL expressions
emit_rolling_sum <- function(row, mode, cfg, con) {
  emit_per_horizon(row, function(h) {
    sql_fragment(con, "rolling_sum.sql", src = row$source_column, h = h, fill = spec_fill(row))
  })
}

#' rolling_count — class A; same in both modes
#' @inheritParams emit_lag
#' @return named list of SQL expressions
emit_rolling_count <- function(row, mode, cfg, con) {
  emit_per_horizon(row, function(h) {
    sql_fragment(con, "rolling_count.sql", src = row$source_column, h = h, fill = spec_fill(row))
  })
}

#' rolling_avg — class A; tenure-capped calendar mean (plan D10)
#' @inheritParams emit_lag
#' @return named list of SQL expressions
emit_rolling_avg <- function(row, mode, cfg, con) {
  emit_per_horizon(row, function(h) {
    rs <- sql_fragment(con, "rolling_sum.sql", src = row$source_column, h = h, fill = spec_fill(row))
    sql_fragment(con, "rolling_avg.sql", rolling_sum = rs, h = h, tenure = cfg$features$tenure_feature)
  })
}

#' rolling_avg_active — class A; mean per active day
#' @inheritParams emit_lag
#' @return named list of SQL expressions
emit_rolling_avg_active <- function(row, mode, cfg, con) {
  emit_per_horizon(row, function(h) sql_fragment(con, "rolling_avg_active.sql", src = row$source_column, h = h))
}

#' cumulative — class B; unbounded frame (full) or state + today (daily)
#' @inheritParams emit_lag
#' @return named list with one SQL expression
emit_cumulative <- function(row, mode, cfg, con) {
  inclusive <- !spec_blank(row$inclusive) && row$inclusive == "1"
  expr <- if (mode == "full") {
    sql_fragment(con, "cumulative.sql", src = row$source_column,
                 frame_end = DBI::SQL(if (inclusive) "CURRENT ROW" else "1 PRECEDING"))
  } else {
    today <- if (inclusive) glue::glue_sql("COALESCE({`row$source_column`}, 0)", .con = con) else DBI::SQL("0")
    sql_fragment(con, "cumulative__daily.sql", state_sum = paste0("state__sum_incl__", row$source_column),
                 today = today)
  }
  rlang::set_names(list(expr), row$feature_name)
}

#' counter_since_event — class B; days since the first/last day the trigger was 1
#' @inheritParams emit_lag
#' @return named list with one SQL expression
emit_counter_since_event <- function(row, mode, cfg, con) {
  first <- row$event_which == "first"
  state_event <- paste0("state__", row$event_which, "_event_date__", row$event_trigger)
  expr <- if (mode == "full") {
    fallback <- if (first) {
      DBI::SQL("min(CASE WHEN is_active = 1 THEN hazard_date END) OVER (w ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)")
    } else DBI::SQL("NULL")
    sql_fragment(con, "counter_since_event.sql", trigger = row$event_trigger,
                 agg = DBI::SQL(if (first) "min" else "max"), fallback = fallback)
  } else if (first) {
    sql_fragment(con, "counter_since_event__daily_first.sql", trigger = row$event_trigger,
                 state_event = state_event, state_first_active = "state__first_active_date")
  } else {
    sql_fragment(con, "counter_since_event__daily_last.sql", trigger = row$event_trigger, state_event = state_event)
  }
  rlang::set_names(list(expr), row$feature_name)
}

#' recency_prev_visit — class B; days since the previous visit
#' @inheritParams emit_lag
#' @return named list with one SQL expression
emit_recency_prev_visit <- function(row, mode, cfg, con) {
  expr <- if (mode == "full") {
    sql_fragment(con, "recency_prev_visit.sql")
  } else {
    sql_fragment(con, "recency_prev_visit__daily.sql", state_last_active = "state__last_active_date")
  }
  rlang::set_names(list(expr), row$feature_name)
}

#' event_flag — class B; compare today's value with the previous visit's
#' @inheritParams emit_lag
#' @return named list with one SQL expression
emit_event_flag <- function(row, mode, cfg, con) {
  op <- DBI::SQL(EVENT_FLAG_OPERATORS[[row$event_which]])
  expr <- if (mode == "full") {
    sql_fragment(con, "event_flag.sql", src = row$source_column, op = op)
  } else {
    sql_fragment(con, "event_flag__daily.sql", src = row$source_column, op = op,
                 state_last_value = paste0("state__last_value__", row$source_column))
  }
  rlang::set_names(list(expr), row$feature_name)
}

#' frequency_ratio — current-row ratio; same in both modes
#' @inheritParams emit_lag
#' @return named list with one SQL expression
emit_frequency_ratio <- function(row, mode, cfg, con) {
  expr <- sql_fragment(con, "frequency_ratio.sql", src = row$source_column,
                       denominator = DBI::SQL(row$denominator))   # validated by spec_validate()
  rlang::set_names(list(expr), row$feature_name)
}

# ---- assembly ------------------------------------------------------------------------------------

#' Main entry: build the gold backward SELECT for the spec
#'
#' Registers the temp view `feat_input` on `con`, then returns the feature SELECT over it.
#' @param spec validated spec
#' @param mode "full" (whole silver up to date_to, unbounded windows) or "daily" (window + state)
#' @param con DuckDB connection
#' @param cfg config list
#' @param target_day Date (daily)
#' @param date_to Date (full)
#' @param state_file player_state file as of target_day − 1 (daily; see gold_state_base())
#' @param run_id value of `_backward_run_id`
#' @param player_filter DBI::SQL condition on silver rows (full mode hash buckets)
#' @return DBI::SQL SELECT, ready for lake_write_days()
apply_feature_spec <- function(spec, mode = c("full", "daily"), con, cfg, target_day = NULL, date_to = NULL,
                               state_file = NULL, run_id = lake_run_id(), player_filter = DBI::SQL("TRUE")) {
  mode <- rlang::arg_match(mode)
  frame <- feature_input_sql(con, cfg, spec, mode, target_day, date_to, state_file, player_filter)
  run_sql(con, glue::glue_sql("CREATE OR REPLACE TEMP VIEW feat_input AS {frame}", .con = con))

  engine_spec <- spec[spec$class %in% c("A", "B"), ]
  exprs <- purrr::map(seq_len(nrow(engine_spec)), function(i) {
    e <- emit_feature(engine_spec[i, ], mode, cfg, con)
    tibble::tibble(level = engine_spec$level[i], name = names(e),
                   sql = purrr::imap_chr(e, ~ glue::glue_sql("CASE WHEN is_active = 1 THEN ({.x}) END AS {`.y`}",
                                                           .con = con)))
  }) |> purrr::list_rbind()

  levels <- sort(unique(exprs$level))
  ctes <- list(DBI::SQL("l0 AS (SELECT * FROM feat_input)"))
  prev <- "l0"
  for (k in levels) {
    this <- paste0("l", k)
    select_list <- DBI::SQL(paste(exprs$sql[exprs$level == k], collapse = ",\n    "))
    ctes[[length(ctes) + 1]] <- glue::glue_sql(
      "{`this`} AS (
  SELECT *,
    {select_list}
  FROM {`prev`}
  WINDOW w AS (PARTITION BY int_global_id_gosc ORDER BY hazard_date)
)", .con = con)
    prev <- this
  }
  output_columns <- c("int_global_id_gosc", "hazard_date",
                      setdiff(spec_silver_columns(), c("int_global_id_gosc", "hazard_date")),
                      exprs$name, "year", "month")
  row_filter <- if (mode == "daily") {
    glue::glue_sql("hazard_date = {as.Date(target_day)}", .con = con)
  } else DBI::SQL("TRUE")
  sql_template("gold_backward.sql", con, level_ctes = ctes, last_level = prev,
               output_columns = output_columns, row_filter = row_filter, run_id = run_id)
}

#' One row per gold feature column: where it comes from and the SQL that computes it
#'
#' Covers the spec (classes A, B → features_backward; class C → features_forward) and the fixed
#' forward columns generated from `cfg$labels$horizons_days`. `obs_end` in forward SQL is the run's
#' last closed day.
#' @param con DuckDB connection (quoting)
#' @param cfg config list
#' @param spec validated spec
#' @return tibble, one row per output column
feature_catalog <- function(con, cfg, spec) {
  obs_end <- DBI::SQL("obs_end")
  from_spec <- purrr::map(seq_len(nrow(spec)), function(i) {
    r <- spec[i, ]
    names_i <- spec_expand_names(r)
    horizons <- if (spec_blank(r$horizons)) NA_integer_ else spec_horizons(r)
    sql <- if (r$class == "C") {
      rlang::set_names(purrr::map(spec_horizons(r), ~ sql_fragment(con, "rolling_sum__after.sql",
                                                                   src = r$source_column, h = .x, obs_end = obs_end)),
                       names_i)
    } else {
      emit_feature(r, "full", cfg, con)
    }
    daily <- if (r$class == "C") rlang::set_names(rep(list(NA), length(names_i)), names_i) else emit_feature(r, "daily", cfg, con)
    tibble::tibble(
      feature_name = names_i, spec_name = r$feature_name, family = r$family, class = r$class,
      dataset = if (r$class == "C") "gold_features_forward" else "gold_features_backward",
      level = r$level, horizon = horizons, source_column = r$source_column, direction = r$direction,
      event_trigger = r$event_trigger, event_which = r$event_which, denominator = r$denominator,
      fill_inactive = r$fill_inactive, inclusive = r$inclusive,
      # the spec description is written for the template ("over previous h days"); name the horizon
      description = if (all(is.na(horizons))) r$description else {
        vapply(horizons, function(h) gsub("\\bh\\b", h, r$description), character(1))
      },
      sql_full = as.character(unlist(sql[names_i])), sql_daily = as.character(unlist(daily[names_i])),
      added_on = r$added_on %||% NA_character_, owner = r$owner %||% NA_character_)
  }) |> purrr::list_rbind()

  horizons <- as.integer(unlist(cfg$labels$horizons_days))
  labels <- purrr::map(horizons, function(h) {
    tibble::tibble(
      feature_name = c(paste0("label_", h, "d_observed"), paste0("churn_", h, "d")),
      spec_name = NA_character_, family = "label", class = "C", dataset = "gold_features_forward",
      level = NA_integer_, horizon = h, source_column = NA_character_,
      description = c(glue::glue("1 when the {h} days after the row are all observed"),
                      glue::glue("1 when the player does not return within {h} days; NULL until observed")),
      sql_full = c(as.character(sql_fragment(con, "label_observed.sql", h = h, obs_end = obs_end)),
                   as.character(sql_fragment(con, "churn_label.sql", h = h, obs_end = obs_end))),
      sql_daily = NA_character_)
  }) |> purrr::list_rbind()
  fixed <- tibble::tibble(
    feature_name = c("next_visit_date", "days_to_next_visit", "label_final_flag"),
    spec_name = NA_character_, family = "forward_fixed", class = "C", dataset = "gold_features_forward",
    level = NA_integer_, horizon = attr(spec, "h_max"), source_column = NA_character_,
    description = c("the player's next visit, if it falls within H_MAX days",
                    "days to that next visit",
                    "1 once the longest horizon has elapsed: the row is final"),
    sql_full = NA_character_, sql_daily = NA_character_)
  dplyr::bind_rows(from_spec, labels, fixed)
}

#' Render the feature catalog to data/_meta/feature_catalog.parquet (plan §3.1)
#'
#' Written by both runners, so the catalog always matches the spec that produced the lake.
#' @param spec validated spec
#' @param cfg config list
#' @param con DuckDB connection
#' @param run_id run id stored in `_catalog_run_id`
#' @return tibble(file, rows)
feature_catalog_write <- function(spec, cfg, con, run_id = lake_run_id()) {
  catalog <- feature_catalog(con, cfg, spec)
  catalog$`_catalog_run_id` <- run_id
  view <- "_feature_catalog"
  duckdb::duckdb_register(con, view, as.data.frame(catalog), overwrite = TRUE)
  on.exit(duckdb::duckdb_unregister(con, view), add = TRUE)
  stage <- "_feature_catalog_stage"
  lake_stage(con, glue::glue_sql("SELECT * FROM {`view`}", .con = con), stage)
  on.exit(run_sql(con, glue::glue_sql("DROP TABLE IF EXISTS {`stage`}", .con = con)), add = TRUE)
  file <- file.path(lake_path(cfg, "meta"), "feature_catalog.parquet")
  rows <- lake_copy_whole(con, cfg, stage, file, c("dataset", "feature_name"))
  cli::cli_alert_success("feature catalog: {rows} columns described in {basename(file)}")
  tibble::tibble(file = file, rows = rows)
}
