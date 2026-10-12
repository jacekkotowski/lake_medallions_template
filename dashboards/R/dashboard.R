# Vendored unchanged from the sibling project RD_Quarto_Example, R/dashboard.R (commit e05d323, 2026-10-11).
# Edit it there and copy it back, so the pattern stays one thing. See dashboards/CLAUDE.md.
#
# Reusable building blocks for dashboard.qmd.
#
# Nothing here knows your column names: the .qmd passes them in. Package
# prefixes are kept only where they tell the reader which library builds a
# thing (plotly, reactable, crosstalk, htmltools); attached tidyverse verbs
# are left bare.


# ---- the loaded data ---------------------------------------------------------

# Checks the prepared data against what the rest of the pipeline assumes, so a
# mistake is reported where it was made. Without this, a missing column
# surfaces as a tidyselect error inside the build chunk, a text measure as
# "invalid 'type' (character) of argument" from sum(), and a blank category
# only when its heading is emitted - all far from the cause.
#
# `measures` takes the same forms as in aggregate_by_key(). Returns `df`
# unchanged, so it can end a pipeline.

#' Check the prepared data frame against the pipeline's contract
#'
#' @param df         the prepared data, one row per record.
#' @param categories category column names, outermost first.
#' @param measures   a character vector or named list of functions, as for
#'                   aggregate_by_key().
#' @param x          the x axis column name.
#' @return `df`, unchanged; stops with a message naming the column otherwise.
#' @examples
#' validate_input(sales, c("Region", "Franchise"), c("Revenue", "Units"), "Date")
validate_input <- function(df, categories, measures, x) {
  fail <- \(...) stop(..., call. = FALSE)
  measure_cols <- if (is.character(measures)) measures else names(measures)

  if (is.null(df) || nrow(df) == 0) {
    fail("No rows were loaded. Check that the input folder exists and holds ",
         "data files matching the pattern in the read chunk.")
  }

  missing <- setdiff(c(categories, measure_cols, x), names(df))
  if (length(missing)) {
    fail("Column(s) named in the config are not in the data: ",
         str_flatten_comma(missing), ". Present: ", str_flatten_comma(names(df)),
         ". Fix the name in the config chunk or derive it in the prepare chunk.")
  }

  not_numeric <- measure_cols[!map_lgl(df[measure_cols], is.numeric)]
  if (length(not_numeric)) {
    fail("Measure(s) not numeric: ", str_flatten_comma(not_numeric), ". A ",
         "number stored as text (a stray header row, a thousands separator) ",
         "reads as character; convert it with readr::parse_number().")
  }

  # The same rule dashboard_markup() enforces later as a backstop, but here it
  # can name the column and count the rows.
  blanks <- map_int(df[categories], \(col) {
    sum(is.na(col) | !nzchar(str_trim(as.character(col))))
  })
  if (any(blanks > 0)) {
    fail("Category column(s) missing or blank: ",
         str_flatten_comma(sprintf("`%s` in %d row(s)", names(blanks), blanks)[blanks > 0]),
         ". Every category column must be complete: such rows would have no ",
         "tab of their own. Fill or drop them in the prepare chunk.")
  }

  if (!inherits(df[[x]], c("Date", "POSIXct")) && !is.numeric(df[[x]])) {
    fail("x column `", x, "` is ", class(df[[x]])[1], ", not a Date, POSIXct or ",
         "number, so it would plot as unordered categories. Convert it in the ",
         "prepare chunk, e.g. with ymd() or make_date().")
  }

  df
}


# ---- one node: aggregation and styling ------------------------------------

# Column name -> a bare symbol for use inside aes(). NULL passes straight
# through, and ggplot2 reads an aesthetic mapped to NULL as "not mapped", so
# the optional aesthetics below need no branching. A symbol rather than
# .data[[name]] also makes axes, legends and tooltips label themselves
# "Revenue" instead of '.data[["Revenue"]]'.
as_col <- function(name) if (is.null(name)) NULL else sym(name)

# Collapse the measures to one row per point on the x axis.
#
# Records routinely share a period, and at the Total levels dozens do, so
# without this a Total is a vertical smear rather than a total, and the trend
# line fits record-level noise instead of the branch's shape. Summing is also
# what makes a parent's series exactly the sum of its children's.
#
# `measures` is either a character vector - every column summed - or a named
# list of functions, one per column: list(Revenue = sum, Units = sum,
# BiggestOrder = max). Summing is only right for additive columns. A rate or a
# price summed per period is a number with the right shape and no meaning, and
# nothing downstream can tell; carry its numerator and denominator as additive
# measures and divide after aggregating instead (`derive` in
# linked_table_plot()). A mean is no fix either: the mean of a Total is not
# the mean of its children's means.
#
# Columns constant across the node name the branch itself (its Region, its
# Franchise) and are kept beside the measures. Ones that vary are a breakdown
# this node is not split by, meaningless on an aggregated row, so they drop out.

#' Collapse a node's rows to one row per x value
#'
#' @param df       one node's rows.
#' @param keys     columns defining a row of the result: the x column, plus a
#'                 tooltip column carrying the same instant in another format.
#' @param measures a character vector (each column summed) or a named list of
#'                 functions, one per column.
#' @return one row per distinct `keys` combination, sorted by `keys`, holding the
#'   keys, the aggregated measures and any column constant across `df`.
#' @examples
#' aggregate_by_key(sales, c("Date", "Period"), list(Revenue = sum, Units = max))
aggregate_by_key <- function(df, keys, measures) {
  if (is.character(measures)) measures <- map(set_names(measures), \(col) sum)
  constant <- names(keep(df, \(col) n_distinct(col) == 1))

  df |>
    summarise(!!!imap(measures, \(f, col) expr((!!f)(!!sym(col)))),
              .by = all_of(union(setdiff(constant, names(measures)), keys))) |>
    # summarise(.by =) returns groups in first-appearance order, which for
    # row-bound spreadsheets is arbitrary rather than chronological.
    arrange(across(all_of(keys)))
}

# Every look-and-feel choice of a panel, in one place. Change one field with
#   panel_style <- modifyList(panel_style_default, list(page_size = 20))
# in the config chunk; the build chunk passes `style = panel_style`.
panel_style_default <- list(
  table_theme  = reactablefmtr::espn(),
  bar_fill     = c("#FFF2D9", "#FFE1A6", "#FFCB66", "#FFB627"),
  number_fmt   = scales::comma_format(accuracy = 1),
  page_size    = 12,
  # Bootstrap grid columns of the table; NA gives the chart the rest.
  widths       = c(6, NA),
  # The chart's box in px. plotly's own height is 40px less, leaving room for
  # its modebar.
  chart_height = 600,
  # turbo is the one viridis option that is dark at BOTH ends, so extremes
  # stand out on a light panel; a blue->red gradient washes mid-values out.
  colour_scale = "turbo"
)

# A date x axis reads as yyyy-mm; any other kind of x is left alone. Both
# classes are handled because readxl returns Excel dates as POSIXct, not Date -
# so a spreadsheet with a real date column arrives as a datetime. Miss that and
# the axis falls back to ggplot's default labels, which spell months in the
# render machine's locale ("sty", "kwi", "lip").
date_axis <- function(values) {
  if (inherits(values, "Date")) {
    scale_x_date(date_labels = "%Y-%m")
  } else if (inherits(values, "POSIXct")) {
    scale_x_datetime(date_labels = "%Y-%m")
  }
}


# ---- charts: fn(keyed, df, x, y, size, colour, tooltip, style) -> plotly ----
#
# A chart receives the keyed data and must plot THAT object, never `df` - `df`
# is there only to inspect (row count, column classes). Plotting `df` renders
# perfectly and links nothing. The linking itself, plotly::highlight(), is
# added by linked_table_plot(), so no chart can forget it.

# One bubble per period, sized and coloured by `size` / `colour`, with a trend.
bubble_chart <- function(keyed, df, x, y, size, colour, tooltip, style) {

  # Scoped to the point layer on purpose. In the top-level aes() `text` is a
  # discrete aesthetic, so ggplot2 would derive `group` from it and the trend
  # line would be fitted once per value instead of once overall; `size` and
  # `colour` would likewise be inherited by that line and its ribbon.
  point_aes <- aes(
    size   = !!as_col(size),
    colour = !!as_col(colour),
    text   = !!as_col(tooltip)
  )

  # loess needs about six points; below that it fails with a wall of warnings
  # and drops the layer, invisibly under `include: false`. A straight line
  # still says something with three, and `+ NULL` adds no layer at all. Neutral
  # grey either way, so the trend stays separate from the data's colour scale.
  trend <- if (nrow(df) >= 6) {
    geom_smooth(formula = y ~ x, colour = "grey25", fill = "grey70")
  } else if (nrow(df) >= 3) {
    geom_smooth(formula = y ~ x, method = "lm", colour = "grey25", fill = "grey70")
  }

  plot <- keyed |>
    ggplot(aes(!!as_col(x), !!as_col(y))) +
    geom_point(point_aes, alpha = 0.75) +
    trend +
    # Bubble AREA proportional to the value - the only size scale people read
    # correctly. scale_size() scales the radius and exaggerates big values.
    scale_size_area(max_size = 10) +
    # Assumes a numeric `colour` column; unused when colour is NULL.
    scale_colour_viridis_c(option = style$colour_scale) +
    # The table's number format on the axis too, so 1e+05 never appears.
    scale_y_continuous(labels = style$number_fmt) +
    date_axis(df[[x]])

  # An explicit tooltip column stands in for x, so the hover does not repeat
  # the same value in two formats; colour is listed only when it is not
  # already shown as size.
  hover <- c(if (is.null(tooltip)) "x" else "text", "y", "size",
             if (!identical(colour, size)) "colour")

  plotly::ggplotly(plot, tooltip = hover, height = style$chart_height - 40)
}

# One column per period, filled by `colour`. `size` means nothing for a bar
# and is ignored. Brushing selects whole bars, which here are whole periods -
# exactly the rows of the table, so it is still one key per row.
bar_chart <- function(keyed, df, x, y, size, colour, tooltip, style) {
  plot <- keyed |>
    ggplot(aes(!!as_col(x), !!as_col(y))) +
    geom_col(aes(fill = !!as_col(colour), text = !!as_col(tooltip))) +
    scale_fill_viridis_c(option = style$colour_scale) +
    scale_y_continuous(labels = style$number_fmt) +
    date_axis(df[[x]])

  hover <- c(if (is.null(tooltip)) "x" else "text", "y",
             if (!is.null(colour)) "fill")

  plotly::ggplotly(plot, tooltip = hover, height = style$chart_height - 40)
}


# The full plotly.js is the largest thing in the file, embedded once however
# many plots there are. partial_bundle() swaps it for the smallest official
# bundle holding the trace types actually used. It downloads that bundle from
# the plotly CDN on first use, so a render without internet access falls back
# to the full bundle rather than failing.
shrink_plotly <- function(p) {
  tryCatch(suppressMessages(plotly::partial_bundle(p)), error = \(e) p)
}


# ---- panel builders: fn(df, x, y, ...) -> one tab's content -----------------
#
# THE CONTRACT with the rest of the pattern: a panel builder is any function of
# one node's rows (plus the config arguments) that returns an htmlwidget or an
# htmltools tag. dashboard_markup() never looks inside a tab, and the build
# chunk calls `panel_builder` once per node, so swapping the builder changes
# every tab and nothing else.

# highlight_key() wraps crosstalk::SharedData$new(). Two properties carry the
# whole design:
#
#   * the SAME keyed object feeds both widgets, which is what links them in
#     both directions - brushing the plot filters the table rows, selecting
#     rows highlights the matching points (selection = "multiple" +
#     onClick = "select" enable that second direction);
#   * each call mints its OWN crosstalk group, so every tab's pair is isolated
#     and brushing in one tab never disturbs another.
#
# Keys must also stay unique within a pair: crosstalk resolves a key to a
# single row, so a raw table behind a summed plot would link only the first
# record of each period. Hence the table is aggregated with the plot, not
# separately.
#
# `measures` says how each column aggregates (see aggregate_by_key()); NULL
# sums the plotted columns. `derive` is an optional function of the aggregated
# data frame, the place for anything computed FROM totals - a price as
# Revenue / Units - so it can be plotted or tabled like any other column.
# `chart` is any function with the chart signature above.

#' Build one tab: a table and a chart linked both ways through crosstalk
#'
#' @param df       one node's rows (the build chunk passes each node in turn).
#' @param x,y      column names for the chart's axes.
#' @param size,colour,tooltip optional column names; NULL leaves them unmapped.
#' @param hide     columns to keep out of the table (they stay in the data).
#' @param bar_max  NULL scales data bars per tab; a number shares one scale.
#' @param measures how columns aggregate - see aggregate_by_key(); NULL sums
#'                 `y`, `size` and `colour`.
#' @param derive   optional function of the aggregated data frame, for columns
#'                 computed from totals (ratios).
#' @param style    look-and-feel list, see panel_style_default.
#' @param chart    function(keyed, df, x, y, size, colour, tooltip, style)
#'                 returning a plotly object built from `keyed`.
#' @return a crosstalk::bscols() tag: table left, chart right.
#' @examples
#' linked_table_plot(sales, "Date", "Revenue", size = "Units", colour = "Units",
#'                   tooltip = "Period", hide = "Date")
linked_table_plot <- function(df, x, y,
                              size = NULL, colour = NULL, tooltip = NULL,
                              hide = NULL, bar_max = NULL,
                              measures = NULL, derive = NULL,
                              style = panel_style_default,
                              chart = bubble_chart) {

  # `hide = NULL` reads as "hide nothing", but set_names(NULL) errors.
  hide <- hide %||% character()

  df <- aggregate_by_key(df,
                         keys     = unique(c(x, tooltip)),
                         measures = measures %||% unique(c(y, size, colour)))
  if (!is.null(derive)) df <- derive(df)

  keyed <- plotly::highlight_key(df)

  plot <- chart(keyed, df, x, y, size, colour, tooltip, style) |>
    plotly::highlight(
      on         = "plotly_selected",
      off        = "plotly_deselect",
      color      = NULL,
      opacityDim = 0.06
    ) |>
    shrink_plotly()

  # bar_max = NULL scales each bar to its own panel's maximum, so a full bar
  # means "the biggest period in THIS tab" and lengths do not compare between
  # tabs; one shared maximum makes them compare everywhere, at the cost of
  # resolution inside a tab. dashboard.qmd measures that trade on this data.
  bar <- reactable::colDef(
    cell = reactablefmtr::data_bars(
      data          = df,
      max_value     = bar_max,
      fill_color    = style$bar_fill,
      fill_gradient = FALSE,
      background    = "transparent",
      box_shadow    = TRUE,
      round_edges   = TRUE,
      text_position = "inside-end",
      number_fmt    = style$number_fmt
    )
  )

  table <- keyed |>
    reactable::reactable(
      theme           = style$table_theme,
      # Data bars belong on the numeric columns only. keep() selects them and
      # map() carries their names through, so no column list to keep in sync.
      # intersect() because aggregating drops the columns that vary within a
      # node - Month and Year go - and reactable rejects a colDef for a column
      # it cannot find.
      columns         = c(
        map(keep(df[setdiff(names(df), hide)], is.numeric), \(col) bar),
        map(set_names(intersect(hide, names(df))), \(col) reactable::colDef(show = FALSE))
      ),
      defaultPageSize = style$page_size,
      showSortable    = TRUE,
      filterable      = TRUE,
      searchable      = TRUE,
      pagination      = TRUE,
      highlight       = TRUE,
      striped         = TRUE,
      compact         = TRUE,
      selection       = "multiple",
      onClick         = "select"
    )

  # Table on the left, chart on the right.
  crosstalk::bscols(
    widths = style$widths,
    htmltools::div(style = htmltools::css(width = "100%", height = "100%"), table),
    htmltools::div(style = htmltools::css(width  = "100%",
                                          height = paste0(style$chart_height, "px")),
                   plot)
  )
}

# The same pair with columns instead of bubbles - and the proof that the
# builder is a swappable part: nothing but the chart differs.
#' linked_table_plot() with bar_chart() - same arguments, `size` ignored
#' @examples
#' linked_table_bar(sales, "Date", "Revenue", colour = "Units", tooltip = "Period")
linked_table_bar <- function(df, x, y, ...) {
  linked_table_plot(df, x, y, ..., chart = bar_chart)
}


# ---- the navigation tree ---------------------------------------------------

# Category values are pasted into headings, so they are markup, not plain text.
# Trailing braces are pandoc's attribute syntax - "R&D {ops}" would set the
# page's id and swallow the words - and a newline would end the heading
# halfway through the value.
as_heading <- function(value) {
  text <- value |> as.character() |> str_replace_all("\\s+", " ") |> str_trim()

  # A blank value gives a page or tab the reader cannot see or click, so its
  # rows would be in the file but out of reach.
  if (!nzchar(text)) stop("A category value is blank, so it has no tab label.",
                          call. = FALSE)

  str_replace_all(text, "([{}\\\\])", "\\\\\\1")
}

# Document metadata as markup, so the title can come from the config chunk (or
# a -P config file) instead of the YAML header. pandoc merges a metadata block
# found anywhere in the document, but the FIRST block to set a field wins, so
# dashboard.qmd's own header must not set `title`. Quarto fixes the HTML
# <title> from the file name before this block is read, hence the one-line
# script: without it the browser tab says "dashboard".
title_markup <- function(title) {
  quoted <- str_replace_all(title, '(["\\\\])', "\\\\\\1")
  c("---", sprintf('title: "%s"', quoted), "---", "",
    sprintf("<script>document.title = %s;</script>",
            jsonlite::toJSON(title, auto_unbox = TRUE)), "")
}

# A last page telling the reader how the dashboard is organised and how to use
# the linking, which is invisible until someone tries it. Built from the same
# config as everything else, so it cannot fall out of date.
about_markup <- function(categories, y, period, stamp, total_label = "Total") {
  levels <- if (length(categories) > 1) {
    sprintf("Pages are **%s**; the tabs inside them are %s, in that order.",
            categories[1], str_flatten_comma(sprintf("**%s**", categories[-1]), ", then "))
  } else {
    sprintf("Pages are **%s**.", categories[1])
  }

  c("", "# About", "",
    '::: {.card title="How to read this dashboard"}', "",
    levels, "",
    sprintf(paste("Every level opens on **%s**: the same view over the whole branch",
                  "before it splits. A %s is exactly the sum of the tabs beside it."),
            total_label, total_label), "",
    sprintf(paste("Each tab pairs a table and a chart of **%s** per **%s**, totalled",
                  "over everything in that tab. The two are linked:"), y, period), "",
    "- **Drag a box on the chart** to filter the table to those periods. Double-click the chart to clear.",
    "- **Click table rows** to highlight them in the chart. Click again to deselect.",
    "- Linking stays inside one tab. Other tabs are never affected.",
    "- Hover over the chart for exact values.",
    "", stamp, "", ":::", "")
}

# Turns a table of tree nodes into Quarto dashboard markup.
#
# Each call consumes the first remaining category column and recurses on the
# rows underneath it, so the data frame itself carries the recursion state -
# there is no level counter or list of active filters to thread through.
#
#   depth 1  -> "# Page" per value
#   depth 2+ -> one ::: {.panel-tabset} block holding a "## Tab" per value
#
# `nodes` must carry a .node column with each row's index into `widgets`, the
# name of the list of pre-built widgets the emitted chunks index into. A row
# still NA at a given level is a node not yet split there - the build chunk in
# dashboard.qmd makes exactly one such row per branch.

#' Emit the page and tab structure as Quarto markdown
#'
#' @param nodes       one row per tree node: the category columns (NA where the
#'                    node is not split by that column) and `.node`, its index
#'                    into the widget list.
#' @param categories  category column names still to consume, outermost first.
#' @param widgets     name of the list the emitted chunks index into.
#' @param total_label heading for each branch's undivided view.
#' @param depth       recursion depth; 1 emits pages, deeper emits tabsets.
#' @return a character vector of markdown, including one R chunk per node, to
#'   be knitted back into the document.
#' @examples
#' dashboard_markup(nodes, c("Region", "Franchise"), widgets = "panels")
dashboard_markup <- function(nodes, categories, widgets = "panels",
                             total_label = "Total", depth = 1) {

  if (length(categories) == 0) {
    return(c("", "```{r}", sprintf("%s[[%d]]", widgets, nodes$.node), "```", ""))
  }

  # Quarto uses "#" for dashboard pages and "##" for tabs inside a tabset;
  # deeper levels nest the tabset divs rather than adding further "#", so the
  # heading level stops at two.
  heading <- if (depth == 1) "#" else "##"

  # The one node still NA at this level is the branch itself, undivided.
  # Emitting it first gives the reader the whole before its parts.
  total <- nodes |> filter(is.na(.data[[categories[1]]]))
  parts <- nodes |> filter(!is.na(.data[[categories[1]]]))

  # A second unsplit node means a genuine NA in the data, which would be folded
  # silently into the Total instead of appearing as its own tab.
  if (nrow(total) != 1) {
    stop("Category column `", categories[1], "` has missing values. Every ",
         "category column must be complete, or those rows are absorbed into ",
         "the ", total_label, " and never appear on their own.", call. = FALSE)
  }

  sections <- c(
    sprintf("\n%s %s\n", heading, total_label),
    dashboard_markup(total, character(), widgets, total_label, depth + 1),
    parts |>
      # split() follows factor level order, so making the category columns
      # factors is all it takes to control the order of pages and tabs.
      # drop = TRUE stops levels this branch lacks becoming empty tabs.
      split(parts[[categories[1]]], drop = TRUE) |>
      imap(\(rows, value) c(
        sprintf("\n%s %s\n", heading, as_heading(value)),
        dashboard_markup(rows, categories[-1], widgets, total_label, depth + 1)
      )) |>
      list_c()
  )

  if (depth == 1) sections else c("\n::: {.panel-tabset}\n", sections, "\n:::\n")
}
