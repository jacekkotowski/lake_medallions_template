---
name: productionize-dashboard
description: Turn the RD_Quarto_example drill-down dashboard pattern into a real report against real data - agreeing the hierarchy and measures with the requester, replacing the xlsx glob with a proper ingestion step, and deciding what belongs in the plot versus the table. Use when someone wants to point this pattern at their own data, "make this real", productionise it, or asks what should go in the charts and tables.
---

> **In this repository** (copied unchanged from RD_Quarto_Example, commit e05d323), read the paths as follows. `R/dashboard.R` is `dashboards/R/dashboard.R` (vendored: change the pattern in RD_Quarto_Example, then copy it back). `dashboard.qmd` is `dashboards/dashboard.qmd`; its config and read chunks are the parts you edit. `CLAUDE.md` is `dashboards/CLAUDE.md`. `tools/build.sh` and `tools/check_render.R` are `Rscript scripts/render_dashboard.R`. The data is not `input/*.xlsx`: it comes from the lake views, aggregated in DuckDB in the read chunk.

# Productionising the drill-down dashboard

This project is a **working reference implementation**, not a finished report. The
job here is to keep its two mechanics — the generated tab hierarchy and the linked
table+plot pairs — while replacing the demo data and demo choices with real ones.

Read `CLAUDE.md` first for the mechanics and the silent-failure list. This skill is
about the decisions, not the code.

## Work in this order

Requirements before ingestion, always. The hierarchy and the measures determine the
shape of the query; discovering them afterwards means rewriting the ingestion.

---

## Phase 1 — Agree the report with the requester

The requester usually describes the *artefact* ("a dashboard with tabs by region").
You need the *decision* underneath it. Ask these, and write the answers down in the
config chunk as comments — they are the spec.

**The decision**
- What decision does this report support, and who makes it?
- What would make them act? What number, moving which way, means "do something"?
- Do they need to drill *down* to explain a number, or scan *across* to compare?
  This pattern is built for drilling down. If they mainly want to compare siblings
  side by side, tabs are the wrong container — say so now.

**The hierarchy** (becomes `categories`)
- Which grouping do they open first? That is the outermost column — it becomes Pages.
- Then what? Each further answer is one more level of nested tabs.
- Roughly how many distinct values at each level? Multiply them: that product is the
  number of widget pairs. **Check it against the budget in Phase 2 before promising.**
- Is every combination meaningful, or are some impossible? Only combinations present
  in the data get a tab, so impossible ones vanish on their own.

**The grain**
- What does one row mean? One transaction, one day, one customer-month?
- This is the single most common source of a wrong report. The pattern sums to
  **one bubble per x value** (`aggregate_by_key()`), so the grain the reader sees is the
  x variable, not the row. Confirm that summing is the right roll-up for each
  measure: revenue and units add up, but a rate, a ratio or an average does not.
  Carry its numerator and denominator as additive measures and compute the ratio
  in `derive` (config chunk), which runs after aggregation. Other roll-ups (max,
  min) go in `measures` as a named list of functions.

**The measures**
- Which number goes on the y axis — the one they are trying to move?
- Which is the volume/weight behind it (the bubble size)?
- Is there a time column, and at what resolution do they read it: month, week, day?

**The audience**
- Emailed file, or somewhere they browse? Affects the file-size budget.
- Does the file leave the organisation? See the confidentiality warning in Phase 2.

If the requester's answers are vague, do not guess. Propose a concrete reading back
to them in one sentence — "one page per region, tabs per franchise then product
group, revenue over time with bubbles sized by units" — and let them correct it.

---

## Phase 2 — Ingestion

### Two hard constraints to check before building

**File size.** Every widget pair is embedded in the single output HTML. Measured on
this project: **9 pairs → 7.5 MB**, of which roughly 4-5 MB is fixed library payload,
so each additional pair costs **~250-350 KB**. Budget accordingly:

| Pairs | Approx. size | Verdict |
| --- | --- | --- |
| ~10 | 7-8 MB | fine, emails cleanly |
| ~30 | 13-15 MB | usable, slow first paint |
| ~60 | 20-25 MB | past most mail limits; host it |
| 100+ | 30 MB+ | do not; cut a level or pre-filter |

Measure, never estimate: render and check the actual size.

**Confidentiality.** `embed-resources: true` puts **the entire dataset** inside the
HTML — every row behind every table, readable in the file. A recipient can open it in
a text editor. Before anyone emails this externally, confirm the full row-level data
is cleared for that audience. If it is not, aggregate during ingestion so the rows
that ship are already safe. Raise this unprompted; requesters rarely think of it.

### Replacing the demo loader

The demo globs `input/*.xlsx`. That is deliberate — dropping in a file adds its
categories with no code change — and it is genuinely good for a hand-maintained
extract. Keep it if the data really does arrive as spreadsheets.

Replace it when the source is a database, an API, or anything that needs credentials.
Change only the `read` chunk; everything downstream is column-name driven.
Whatever you swap in must still hand back **one tidy data frame**; the `prepare`
chunk then derives the time column and states the contract in a comment:
complete category columns as factors, a Date/POSIXct/numeric x, numeric measures.
`validate_input()` enforces it and names the offending column.

For a real source, add three things the demo does not need:

1. **Validate before rendering.** Fail loudly on missing required columns, on a
   category column that is entirely `NA`, or on zero rows. A dashboard that renders
   with empty tabs looks fine and is wrong.
2. **Decide what `NA` in a category means.** It silently becomes no tab at all. Either
   drop those rows explicitly or recode to `"Unknown"` — but do it on purpose.
3. **Aggregate to the reporting grain here**, not in the plot function.

### Aggregation and the linking trade-off

If you aggregate, aggregate **once**, and let both widgets read the aggregated frame.
The table and plot must share the same rows — that is what crosstalk links. Never
aggregate for the plot and leave the table at row level: `highlight_key()` would then
key two different row sets and the brushing silently stops matching.

Say this out loud to the requester, because it is a genuine trade-off:
- **Row level** — brushing selects individual records; the table is a drill-down list.
- **Aggregated** (e.g. one row per month) — the plot reads as a clean trend, but
  brushing selects *months*, not records, and the detail is gone.

---

## Phase 3 — What goes in the plot, and what goes in the table

They are not two views of the same thing. Divide by job:

**The plot answers "is anything unusual?"** — shape, trend, outliers. Keep it to the
measure over time plus one weighting. Resist adding series; each one costs more than
it returns, and in a tab already filtered to one branch, most encodings are constant
anyway.

**The table answers "what were the numbers?"** — it is where someone lands after
spotting something odd, and it carries the exact values behind each point.

Note what it is *not*: `aggregate_by_key()` sums both widgets to one row per x value, so
the table is period-level, not record-level. That is forced, not stylistic —
crosstalk resolves a key to a single row, so a record-level table cannot be linked to
a period-level chart. **Ask early whether the requester needs individual records.**
If they do, the honest options are to add the record identifier to the x/tooltip key
(no aggregation happens, and the chart goes back to overplotting), or to drop the
linking on that tab. Do not promise both.

Column rules that earn their place:
- **Drop anything constant within a tab.** Inside "North / North-Alpha / Bikes",
  those three columns repeat on every row. The demo still shows them; for a real
  report add them to `hide_vars`.
- **Drop redundant encodings of the same fact.** The demo hides `Date`, `Month` and
  `Year` because `Period` (`yyyy-mm`) carries all three. Keep the machine-readable
  version for sorting, show the human-readable one.
- **Data bars belong on measures only**, never on identifiers or years — a bar on a
  year is noise. `linked_table_plot()` already restricts them to *visible* numeric
  columns, so hiding a column also removes its bar.
- Order columns as someone reads them: identity, then time, then measures.

**Give every number a unit.** `number_fmt` in the `data_bars()` call controls this —
currency, thousands, decimals. Percentages and currencies that render as bare
integers are the most common complaint on a first review.

---

## Phase 4 — Making the change

Almost everything lives in the config chunk of `dashboard.qmd`:

```r
categories  <- c(...)   # the hierarchy: first = Pages, rest = nested tabs
x_var, y_var            # axes
size_var, colour_var    # keep these equal unless you need two encodings
tooltip_var             # stands in for x in the hover
hide_vars               # columns to keep out of the table
```

Touch `R/dashboard.R` only for a change in *kind* — a different chart type, a third
widget, different table behaviour. It knows no column names; keep it that way.

## Before handing it over

- Render, then verify by parsing the widget JSON (see `CLAUDE.md`) — a Quarto render
  can succeed while producing a wrong or unstyled dashboard.
- Confirm the node count: one pair per prefix of `categories`, Totals included, not
  one per full combination.
- Check that each level's Total reconciles — the measure summed across the nodes at
  any one depth must equal the raw total.
- Brush the plot, confirm the table filters. Select rows, confirm points highlight.
  Do this in a browser; the JSON cannot show it.
- Check the file size against the budget above.
- Confirm the confidentiality question from Phase 2 was actually answered.
