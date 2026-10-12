# dashboards/ — the drill-down dashboard on the lake

`dashboard.qmd` turns gold `training_table` into one self-contained HTML file. It uses the
drill-down pattern of the sibling project RD_Quarto_Example: pages per **Tier**, tabs per engagement
**Segment**, and every tab, Totals included, holds a crosstalk-linked reactable table + plotly
chart of weekly revenue. For interactive, server-side exploration see `apps/explore/` (Shiny).

## Commands
```bash
Rscript scripts/run_rebuild.R          # the lake first (the dashboard reads its views)
Rscript scripts/render_dashboard.R     # render + check_render.R + size budget; exit 1 on any failure
```
The render exits 0 even when linking is broken, Totals do not add up, or every pair stacks
full-width. **A change is done only when `render_dashboard.R` prints all PASS.** Brushing itself
needs a browser. Open `dashboards/dashboard.html` (self-contained, no server needed) and
brush in a Total tab and a deepest tab, in both directions.

## What is vendored, what is ours
| file | origin | edit here? |
|---|---|---|
| `R/dashboard.R` | RD_Quarto_Example `R/dashboard.R` (commit e05d323), unchanged | no: change the pattern there, copy back |
| `styles.css` | RD_Quarto_Example (unchanged). **Load-bearing:** the Bootstrap 3 → 5 shim for `crosstalk::bscols()` | no |
| `check_render.R` | RD_Quarto_Example `tools/check_render.R`; only `library()` replaces `pacman` | no |
| `dashboard.qmd` | the pattern's chunk layout; **config** and **read** chunks are ours | yes, those two chunks |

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
