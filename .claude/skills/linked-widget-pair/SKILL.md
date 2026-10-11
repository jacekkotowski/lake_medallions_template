---
name: linked-widget-pair
description: Change or extend the crosstalk-linked table+plot pair inside each dashboard tab - a different chart type, an extra widget, different table behaviour - without silently breaking the two-way brushing. Use when changing what a tab contains, swapping the scatter for another chart, adding a third widget or a value box, or when linking/highlighting has stopped working.
---

> **In this repository** (copied unchanged from RD_Quarto_Example, commit e05d323), read the paths as follows. `R/dashboard.R` is `dashboards/R/dashboard.R` (vendored: change the pattern in RD_Quarto_Example, then copy it back). `dashboard.qmd` is `dashboards/dashboard.qmd`; its config and read chunks are the parts you edit. `CLAUDE.md` is `dashboards/CLAUDE.md`. `tools/build.sh` and `tools/check_render.R` are `Rscript scripts/render_dashboard.R`. The data is not `input/*.xlsx`: it comes from the lake views, aggregated in DuckDB in the read chunk.

# Changing what lives inside a tab

Every tab of the dashboard - Totals included - is one call to `panel_builder` (set in
the config chunk): `linked_table_plot()` or `linked_table_bar()` in `R/dashboard.R`,
returning a `crosstalk::bscols()` of a reactable and a plotly. This skill covers
changing that. For the tab hierarchy instead, see `CLAUDE.md`.

**To change only the chart, write a chart function, not a new builder.** A chart is
`fn(keyed, df, x, y, size, colour, tooltip, style)` returning a plotly object built
from `keyed`. Pass it as `linked_table_plot(..., chart = my_chart)`, the way
`linked_table_bar()` passes `bar_chart`. `linked_table_plot()` then keeps every
linking invariant below for you: one key, `highlight()`, the table options.

The whole point of the pair is the two-way link. Everything below exists to protect
it, because **every way of breaking it is silent** — the widgets still render, they
just stop talking to each other.

## The one rule

**One `highlight_key()` object per tab, feeding every linked widget in it.**

```r
keyed <- plotly::highlight_key(df)   # both widgets get `keyed`
```

Breaking this is the single most common failure:
- Passing `df` to one widget and `keyed` to the other → both render, no linking.
- Calling `highlight_key()` twice → two independent key sets, no linking.
- Aggregating or filtering **after** keying → the widgets key different row sets.

Do all reshaping *before* `highlight_key()`. Everything downstream shares those rows.
`linked_table_plot()` already does this: `aggregate_by_key()` aggregates to one row per
period first, and only then is the result keyed.

## The second rule: one key, one row

**Crosstalk resolves a key to a single row.** Two rows sharing a key means the second
one is unreachable — not an error, just a link that half-works.

This kills the obvious-looking idea of showing a *summed* plot beside a *raw* table
in one shared crosstalk `group`, keyed on the period. It was measured in the browser:
with three raw rows carrying the key `2024-02`, selecting that key filtered the table
to **one** row, on both the `selection` and the `filter` channel. That is why the
table is aggregated together with the plot rather than kept at record level.

If a request needs record-level rows beside a period-level chart, crosstalk cannot
link them. Say so and offer the choice: aggregate both, or drop the linking.

## What can and cannot be linked

Crosstalk works only with widgets built for it:

| Widget | Linked? |
| --- | --- |
| `plotly` / `ggplotly` | yes, both directions |
| `reactable` | yes, with `selection = "multiple"`, `onClick = "select"` |
| `DT::datatable` | yes |
| `leaflet` | yes |
| `summarywidget` | yes (filter-aware totals — good for a KPI line) |
| static `ggplot`, `gt`, `kableExtra`, `reactablefmtr` charts | **no** |
| Quarto `valuebox` | **no** — it is rendered once, not reactive |

If asked for a KPI number that reacts to brushing, `summarywidget` is the option that
actually works. A Quarto value box will show a fixed number and look broken.

Crosstalk also cannot **aggregate** on selection — it filters and highlights rows,
nothing more. A "show the mean of the selection" request needs Shiny, not crosstalk.
Say so early rather than attempting it.

## Scope of the link

Each tab has its own `SharedData`, so **linking never crosses tabs**. Brushing in one
tab does not affect any other. This is correct — widgets are built independently per
group — but requesters often assume the opposite. Confirm what they expect.

## Adding a third widget

`bscols()` takes any number of children with matching `widths` (12-column grid):

```r
crosstalk::bscols(
  widths = c(4, 4, NA),
  htmltools::div(style = htmltools::css(width = "100%", height = "100%"), table),
  htmltools::div(style = htmltools::css(width = "100%", height = "600px"), plot),
  htmltools::div(style = htmltools::css(width = "100%", height = "600px"), plot2)
)
```

Then **update `styles.css`**. `bscols()` emits Bootstrap 3 `col-xs-*` classes and
Quarto ships Bootstrap 5, which has no rules for them. The shim in `styles.css`
already covers `col-xs-1` through `col-xs-12`, so standard widths work — but if a
layout collapses to stacked full-width, that shim is what to look at first. See the
silent-failure note in `CLAUDE.md`.

Also raise `height` in the `ggplotly()` call if you shrink a plot's column; the plotly
height is fixed in pixels and does not follow the grid.

## Changing the chart type

`linked_table_plot()` takes column *names* as strings and maps them with
`!!as_col(name)`. Keep it that way — it is what keeps the function free of any
knowledge of the data.

When editing the ggplot:

- **Scope `text` and `size` to the point layer, never the top-level `aes()`.** In the
  top-level mapping `text` is discrete, so ggplot2 derives `group` from it and
  `geom_smooth()` fits one curve per value instead of one overall.
- **Never write a conditional inside `aes()`.** The source text leaks into the plotly
  tooltip verbatim (`if (is.null(size)) NULL else Units: 174`). Build the mapping with
  `!!as_col(x)`, which passes `NULL` through as "not mapped".
- **`ggplotly()` drops size and shape legends** but keeps continuous colour bars. If
  an encoding needs a visible key, it must be colour. This is why `Units` is mapped to
  both size and colour.
- **Bar and column charts:** `geom_col()` links fine, but brushing a bar selects every
  row behind it. If the requester wants to brush individual records, keep points.
- **Faceting inside a tab is usually a mistake** — the tab is already filtered to one
  branch. If facets seem necessary, the hierarchy has one level too few; add the
  column to `categories` instead.

## Changing the table

`reactable()` options live in the same function. The two that must not change:
`selection = "multiple"` and `onClick = "select"` — together they enable the
table → plot direction. Remove either and linking silently becomes one-way.

To hide a column, use the `hide` argument rather than dropping it from the data —
dropped columns are gone from the tooltip and any later plotting too. Hidden columns
also lose their data bars automatically, since bars are built from *visible* numeric
columns.

## After any change

Render, then verify from the generated HTML rather than the render's exit code:

```bash
tools/build.sh      # render + tools/check_render.R: node count, crosstalk groups,
                    # unique keys, plot keys == table keys, totals per depth, CSS shim
```

Then check by hand, in a Total tab *and* a deepest tab:
1. Brush points in the plot → table filters to those rows.
2. Select rows in the table → matching points highlight, others dim.
3. Brush in one tab → no other tab changes.

Serving the file over `python -m http.server` and driving it in a real browser is the
only way to confirm 1 and 2; the JSON cannot show them.

If any of these fails, work back up this file from the one rule.
