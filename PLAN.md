# PLAN.md — v2: a lean, general-purpose medallion template with a behavioural feature layer

Status: **revision 7, implemented and verified** (2026-10-14, branch `cleanup`): the lake in
dbplyr, numbered steps, the data-science steps ported from RD_churn, stores and a map, a Shiny
explorer and a models report. `DECISIONS.md` records every change on the way. Supersedes
`archive/casino_v1/docs/00_architecture_plan.qmd`.

Revision history:
- r1 read "shaper" as Shapley values.
- r2 used the Shaper BI tool (taleshape.com).
- r3 switched to Quarto dashboards with crosstalk (Shaper has no Windows build; WSL2 declined).
- r4 added the **behavioural feature layer**: feature groups built in two visible aggregation
  steps, plus marketing moments, tier shifts and marketing participation.
- r5 added Shaper in Docker as an optional live server over the same views.
- r6 archived Shaper to `archive/shaper/` and added a Quarto + Shiny drill-down (DAX-style
  measures in tidyverse code).
- r7 (the cleanup plan): every layer in **dbplyr** with its rules in config; **numbered steps**
  (one number in `R/`, `scripts/`, `docs/`); `config/domain.yml` for what is analysed; renv;
  **data science** (segments, churn, revenue, scores and monitoring, a campaign event study, stores
  and a map, ported from RD_churn); a configurable **Shiny explorer** with trends; a **models
  report**.

---

## 1. Goal

A **small, universal, teachable scaffold** for any business whose entities do things over time
(customers, subscribers, patients, machines, accounts). Its centre is the layer where **behavioural
variables are built by aggregation**, in ten groups: lifecycle, recency, frequency, intensity,
monetary, trend, category (tier) shifts, marketing participation, calendar moments, location.
On top sit models that use them, and ways to show both to people.

Four properties, in priority order:
1. **Clear** — every file is understandable in one read; every concept is shown on real rows.
2. **Correct** — no leakage, honest (right-censored) labels, idempotent reruns, leakage-safe model
   windows. Tests and golden outputs prove these.
3. **Lean** — tidyverse + DuckDB + Parquet, no server, no cloud; files under ~200 lines.
4. **Growable** — every extension is "add a row / a line / a file". Heavier v1 machinery waits in
   `archive/` with a note on *when* to port it.

Non-goals: being an R package, a BI server, cloud, streaming, several fact streams.

## 2. The archive

`archive/` is read-only reference: the v1 casino project (`archive/casino_v1/`, tag `casino-v1`)
and the Shaper experiment (`archive/shaper/`). Nothing sources it; tests and Quarto ignore it.

## 3. Steps and layers

```
10 source (simulator | files)        one row per event: visit, purchase, refund, support,
        │                             campaign_contact, campaign_response — each at a store
11 BRONZE events/event_date=D/        as delivered + lineage; append-only; contract-checked
12 quality                            soft checks per day (volume, duplicates, bad amounts): warn
        ▼  ── aggregation 1: events → entity × day (nothing looks across days) ──
20 SILVER customer_day/activity_date=D/   cleaned, deduplicated; counts, sums, flags, end-of-day state
        ▼  ── aggregation 2: entity × day → entity × snapshot S (only days ≤ S) ──
21 GOLD   features/snapshot_date=S/   48 features in 10 groups, compiled from config/features.csv
22 VIEWS  labels, training_table, …   churned_{h}d, revenue_next_{h}d + label_{h}d_observed
        ▼
3x DATA SCIENCE  trained by scripts/3x_*.R, saved in data/models/; applied by pipeline steps
   31 segments (gold)  32 churn (model)  33 revenue (gold)  34 scores + monitoring (gold)
   35 campaign event study (analysis)   36 locations: stores, cities, map (analysis)
        ▼
4x PRESENTATION  40 crosstalk dashboard (one HTML)  41 Shiny explorer  42 models report
```

A lake step is `step_<name>(ctx, date_from, date_to)`; `config: pipeline.steps` lists which run.
A model step is skipped until its model exists, then runs in every daily run.

## 4. Data

### 4.1 Source and bronze `events`

| column | meaning |
|---|---|
| `event_id` | source key; may arrive twice |
| the entity (`cfg$entity`, here `customer_id`) | who did it |
| `event_ts`, `event_type` | when, and what: customer actions or our `campaign_contact` |
| `amount` | money for purchase/refund, NULL otherwise |
| `channel`, `tier` | where, and the tier at event time |
| `campaign_id` | for campaign events, the `moment_id` from `config/calendar.csv` |
| `store_id` | the store (`config/locations.csv`); NULL for our contacts |
| `_batch_id`, `_ingest_ts`, `_source`, `event_date` | lineage, hive partition |

**Simulator** (`sql/simulator_events.sql`, the one SQL file): 2 000 customers over 2025, five
profiles, tier paths, campaigns with random contacts and boosted responders, a home store per
customer, dirty data. Every draw is `hash(...)`, never `random()`.

### 4.2 Silver `customer_day` — aggregation 1

One row per entity per day with an event, defined in `silver:` of `config/domain.yml` as dplyr
expressions: counts, sums, distinct counts, end-of-day state (`tier_eod`, `store_eod`), ranks and
flags. A contact-only day is not activity (`is_active = 0`). Dedup on `event_id`, latest delivery
wins.

### 4.3 Gold `features` — aggregation 2

One row per entity × snapshot S (end of each `snapshots.cadence` period). Population: first active
day ≤ S and last active day within `max_days_inactive`. The only join condition is
`activity_date <= S`; a test proves later rows change nothing. `config/features.csv` has one row
per feature (`name, group, family, column, windows, where, expression, description`); families
are windowed aggregates, counters since an event, state (`last_value`), calendar moments and
derived features, each compiled to one dplyr expression (`data/_meta/feature_catalog.csv`).

### 4.4 Labels (views, never materialised)

`churned_{h}d`, `revenue_next_{h}d` and `label_{h}d_observed` for each `h` in
`labels.horizons_days`. Unobserved labels are **NULL, never 0**. `training_table` = features ⨝ labels.

## 5. Data science (steps 3x)

Settings in `models:` of `config/domain.yml`; seeds from `models.seed` (rule 7).
- **Split** (`model_split()`): train / calibration / holdout in time order, a label horizon apart.
- **31 segments:** k-means on standardised behaviour, k by silhouette; named profiles.
- **32 churn:** glmnet logistic regression, tuned on time folds, Platt-calibrated on its own
  window; a ranger forest to beat; bootstrap stability of coefficients; a profit-optimal threshold.
- **33 revenue:** glmnet on log revenue with a smearing factor; the forest and "same as last month"
  to beat.
- **34 scores:** every snapshot scored (`p_churn`, expected gain, contact flag, top reasons);
  monitoring of AUC and PSI drift (`data/_meta/monitoring.csv`).
- **35 campaign:** an event study (PRE | ACTION | POST), difference in differences with a bootstrap
  and a placebo; contacted vs not contacted, responders vs not contacted; by segment.
- **36 locations:** customers, activity, risk and revenue per store and city; a leaflet map.

## 6. Presentation (steps 4x)

- **40 dashboard:** the RD_Quarto_Example crosstalk drill-down, one self-contained HTML, aggregates
  only; `scripts/40_dashboard.R` checks linking, totals and size.
- **41 explore:** a Shiny app (Quarto dashboard + `server: shiny`). The user orders dimensions
  (tier, segment, risk band, city, store...; one config line each), drills by bars or trend lines,
  jumps back by a breadcrumb, lassos entities to compare with the rest. Measures are dplyr
  summaries in config; the table joins whatever views exist.
- **42 report:** `dashboards/reports/models.qmd`, every model in one static HTML; checked by
  `scripts/42_report.R`.

## 7. Layout

```
config/      config.yml (machinery), domain.yml (what is analysed), features.csv, calendar.csv,
             locations.csv, contracts/*.yml
R/           setup.R + one numbered file per step (00_db … 41_explore; 40 and 42 live in dashboards/)
sql/         simulator_events.sql
scripts/     00_install.R, NN_<step>.R, run_rebuild.R, run_daily.R, run_tests.R
tests/       testthat/: helpers, hand-checked fixture, golden outputs, one file per concern
dashboards/  dashboard.qmd (+ vendored R/, check_render.R, styles.css), reports/models.qmd
apps/        explore/explore.qmd
docs/        Quarto site: one page per step (or stage), Adapt & grow
archive/     casino_v1/, shaper/
```

## 8. Docs and AI-friendliness

- One docs page per step, on small lakes built in a temp folder; the start page lists what each
  step reads, writes and checks, read from the step files' headers.
- Each file opens with a header (`Step NN · name — purpose`, Reads · Writes · Checks · Config ·
  Adapt · Run · Called by). Each kind of thing lives in one place (see `CLAUDE.md`).
- The SQL dbplyr generated is written to `data/_meta/*_compiled.sql`.
- Every decision is logged in `DECISIONS.md`. Skills: `add-feature`, `adapt-to-new-domain`,
  `run-and-debug`, plus the dashboard skills.

## 9. Growth catalog (documented, not built)

| when you hit this | do | from |
|---|---|---|
| a live BI server for colleagues | Shaper in Docker (`archive/shaper/`) on a Linux server | r5, r6 |
| Shapley explanations, boosting | add an engine to the 3x steps (DECISIONS entry first) | r1 |
| customer master data (birthdays, region) | a static dimension view | new |
| snapshots get slow (daily cadence × years × millions) | state carry (running totals extended by one day) | `archive/casino_v1/R/05_gold_build.R` |
| tier *history* as intervals | SCD2 (gaps-and-islands) | `archive/casino_v1/sql/silver_vip_scd2.sql` |
| SQL Server source | one file `R/10_source_mssql.R` | `archive/casino_v1/R/01_source_mssql.R` |
| a second code path to check the first | sampled reconciliation | `archive/casino_v1/R/09_reconcile.R` |
| id lookups on large files | bloom filters, row-group sizing | `archive/casino_v1/R/utils_lake.R` |

## 10. Dependencies

As listed in `CLAUDE.md` rule 9 and pinned in `renv.lock`: the pipeline (DBI, duckdb, dplyr,
dbplyr, tidyr, purrr, tibble, readr, stringr, glue, yaml, here, cli); tests and docs (testthat,
withr, quarto, ggplot2, knitr); dashboards (crosstalk, plotly, reactable, reactablefmtr,
htmltools; rvest, jsonlite, rmarkdown for the check); the app (shiny, plotly); data science
(tidymodels pieces, glmnet, ranger, tidyclust, cluster; sf and leaflet for the map).
