# dashboards/ — the drill-down dashboard on the lake

`dashboard.qmd` turns gold `training_table` into one self-contained HTML file. It uses the
drill-down pattern of `C:/R_PROJECTS/RD_Quarto_Example`: pages per **Tier**, tabs per engagement
**Segment**, and every tab, Totals included, holds a crosstalk-linked reactable table + plotly
chart of weekly revenue. `explore.qmd` is a perspectiveR pivot of one snapshot. It needs a web
server (see the end of this file).

## Commands
```bash
Rscript scripts/run_rebuild.R          # the lake first (the dashboard reads its views)
Rscript scripts/render_dashboard.R     # render + check_render.R + size budget; exit 1 on any failure
quarto preview dashboards/explore.qmd  # the perspective explorer, served on localhost
```
The render exits 0 even when linking is broken, Totals do not add up, or every pair stacks
full-width. **A change is done only when `render_dashboard.R` prints all PASS.** Brushing itself
needs a browser. Serve the folder (`python -m http.server 8765 --directory dashboards`) and
brush in a Total tab and a deepest tab, in both directions.

## What is vendored, what is ours
| file | origin | edit here? |
|---|---|---|
| `R/dashboard.R` | RD_Quarto_Example `R/dashboard.R` (commit e05d323), unchanged | no: change the pattern there, copy back |
| `styles.css` | RD_Quarto_Example (unchanged). **Load-bearing:** the Bootstrap 3 → 5 shim for `crosstalk::bscols()` | no |
| `check_render.R` | RD_Quarto_Example `tools/check_render.R`; only `library()` replaces `pacman` | no |
| `dashboard.qmd` | the pattern's chunk layout; **config** and **read** chunks are ours | yes, those two chunks |
| `explore.qmd` | ours | yes |

## The contracts (from the pattern; any change must keep them)
1. **`categories` alone builds the tree.** Pages = the first column, nested tabs = the rest. Adding a
   level is one more column (it must exist in the read chunk's result). Node count is
   `1 + n1 + n1·n2 + …` (16 now), and each node embeds its rows: check the size budget
   (`config: dashboard.max_html_mb`) before adding a level.
2. **`R/dashboard.R` knows no column names.** Everything specific lives in the config chunk.
3. **One row per x value, additive measures only.** Each pair is summed per week, which keeps
   crosstalk keys unique and makes a Total the sum of its tabs. Customers, revenue, churned and
   observed add up. **A rate does not:** `ChurnPct` is computed in `derive` from `Churned / Observed`
   after aggregation. Never put a rate, average or ratio in `measures`.
4. **Aggregate in DuckDB, in the read chunk.** crosstalk embeds every row it is given in the HTML,
   so only week × tier × segment aggregates leave the lake. Customer-level rows must never reach a
   dashboard that is emailed.

## Gotchas (from the pattern's history; each one cost time there)
- One `plotly::highlight_key()` per tab feeds both widgets. Passing `df` to one silently unlinks.
- A crosstalk key resolves to **one row**. A summed chart beside a raw table cannot link.
- `ggplotly()` drops the size legend, so size and colour map the same column (Customers).
- `text`/`size` aesthetics belong on the point layer, never the top-level `aes()`.
- `geom_smooth()` needs ~6 points; the builder falls back to lm (3–5) or no trend (<3).
- Extra static pages (the "Lake" page) must use plain tables (`knitr::kable`), not htmlwidgets:
  `check_render.R` counts every reactable/plotly as a node's pair.
- `plotly::partial_bundle()` downloads the smaller plotly bundle at render time. Offline, it
  silently falls back to the full one (~8 MB file instead of ~7.7 MB).
- Data-bar labels sit at the inside end of the bar. Very small values (the first weeks) clip their
  label: a property of the pattern, not of the data.

## perspectiveR (explore.qmd): tested 2026-10-11
FINOS Perspective as an htmlwidget: drag-and-drop pivot, filter and chart. Its loader injects a
5 MB ES module (`perspective-all.mjs`) at run time, relative to its own script URL. Consequences:
- `embed-resources: true` cannot inline it. The 1.5 MB file it produced loads no engine.
- Chrome refuses module scripts from `file://`, so even the non-embedded page fails when
  double-clicked.
- **Served over http it works.** Real Chrome rendered the page, grouped by segment and split by
  tier. Headless Chrome shows a blank viewer, so judge it in a real browser only.
- No crosstalk: it cannot link to the dashboard's widgets. Keep it a separate page.
