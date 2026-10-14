# Lake medallions — a template for behavioural features

A small, complete, teachable template that turns an **event stream** into **one row per
customer per date**: behaviour up to that date, grouped into ten kinds of features, and honest
labels for what happened afterwards. Plain R + DuckDB + Parquet, no server, no cloud. Every step is
tidyverse code (dplyr pipelines that dbplyr runs in DuckDB), the business rules are dplyr
expressions in config, and a test suite proves the important properties.

The example is a neutral business: customers who visit, buy, get contacted by marketing and move
between tiers. The same shape fits subscriptions, retail, gaming, telecoms, health services and
B2B usage. `docs/90_adapt.qmd` shows what to change.

```
 10 source      11 bronze        20 silver            21 gold                     22 views              40 dashboard
(simulator|  -> events        -> customer_day      -> features per snapshot S  -> labels,            -> 41 explore app
 files|...)     as delivered     aggregation 1:       aggregation 2: days <= S    training_table
                 |               events -> day        -> customer x S
                 +-> 12 quality: is this day normal? (volume, duplicates, bad amounts; warns)
```

Each step has one number, used three times: `R/20_silver.R` (the code), `scripts/20_silver.R`
(run it alone) and `docs/20_silver.qmd` (the explanation). Tens are stages: 0x infrastructure,
1x ingestion and quality, 2x lake layers, 3x data science, 4x presentation. The steps that run
are a list in `config/config.yml` (`pipeline.steps`), and a new data source is one new file
`R/10_source_<kind>.R`.

## Quick start

```bash
Rscript scripts/00_install.R         # once per machine: the exact package versions of renv.lock
Rscript scripts/run_rebuild.R        # a year of simulated data, 2 000 customers: ~10 s
Rscript scripts/22_views.R           # what the lake holds now
Rscript scripts/run_tests.R          # about two minutes
Rscript scripts/40_dashboard.R       # dashboards/dashboard.html, verified
Rscript scripts/41_explore.R         # the Shiny drill-down app, opens a browser
quarto render docs/                  # the teaching site (docs/_site/index.html)
```

Or step by step: `11_bronze.R`, `12_quality.R`, `20_silver.R`, `21_gold.R`, `22_views.R` (each
takes an optional `from [to]` date range).

Data science (steps 3x) trains on `training_table` and writes back to the lake:

```bash
Rscript scripts/31_segments.R        # k-means behaviour segments, assigned to every snapshot
Rscript scripts/32_churn.R           # calibrated churn model (glmnet, random forest to compare)
Rscript scripts/33_revenue.R         # next-30-day revenue (glmnet vs forest vs "same as last month")
Rscript scripts/34_scores.R          # score every snapshot (p_churn, contact, reasons) + monitoring
Rscript scripts/35_campaign.R [c06]  # event study: did a campaign change behaviour, for whom?
Rscript scripts/36_locations.R       # customers, risk and revenue per store and city, a map
Rscript scripts/42_report.R          # dashboards/reports/models.html: every model in one file, verified
```

Once a model is trained, its pipeline step (`segments`, `revenue`, `scores`) runs in every daily run too.

```r
source("R/setup.R")
con <- db_connect(cfg)
views_register(con, cfg)
tbl(con, "training_table") |> filter(label_30d_observed == 1) |> count(engagement_segment, churned_30d)
```

## The behavioural layer: 48 features in ten groups

Every feature is one row of `config/features.csv`, compiled to one SQL aggregate over the
customer's days **up to the snapshot date only** (a test proves nothing later leaks in).

| group | question | examples |
|---|---|---|
| lifecycle | how long have we known them? | `tenure_days`, `days_to_tenure_anniversary`, `engagement_segment` |
| recency | how long since they last did X? | `days_since_last_active`, `days_since_last_purchase` |
| frequency | how often? | `active_days_{7,30,90}d`, `avg_days_between_active` |
| intensity | how much per active day? | `events_per_active_day_30d`, `high_intensity_days_30d` |
| monetary | how much value? | `revenue_{7,30,90}d`, `avg_basket_90d` |
| trend | speeding up or slowing down? | `revenue_trend_30_90`, `activity_trend_7_30` |
| category | where on the tier ladder, since when? | `tier_rank`, `days_since_tier_upgrade`, `active_days_since_tier_change` |
| marketing | how do they react to our actions? | `days_since_last_response`, `response_rate_lifetime` |
| moments | what is on the calendar? | `in_campaign`, `days_to_next_campaign` |
| location | where do they shop? | `store` (stores in `config/locations.csv`) |

Labels (`churned_{h}d`, `revenue_next_{h}d`) are views with an explicit `label_{h}d_observed`
flag. They are NULL, never 0, until the horizon has passed.

## What is where

| | |
|---|---|
| `config/config.yml` | every path, date, threshold and setting |
| `config/features.csv` | one row per feature |
| `config/calendar.csv` | marketing moments: campaigns, holidays, seasons |
| `config/contracts/*.yml` | shape and meaning of every dataset, checked on every write |
| `R/` | one numbered file per step (`00_` infrastructure … `41_explore.R`), loaded by `source("R/setup.R")` |
| `sql/` | one file: the simulator (deterministic, DuckDB `hash()`); every layer is dbplyr |
| `scripts/` | `00_install.R`; one script per step (`11_bronze.R` … `41_explore.R`); `run_rebuild.R`, `run_daily.R`, `run_tests.R` |
| `tests/testthat/` | 142 expectations, golden outputs of silver/gold/labels, a portability check and a hand-computed 3-customer fixture |
| `dashboards/` | the crosstalk drill-down dashboard (pattern from RD_Quarto_Example): one self-contained HTML file; `reports/models.qmd`, the static models report (model card, diagnostics, monitoring, segments, revenue, campaign effect, map) |
| `apps/explore/` | a Shiny drill-down (Quarto dashboard + `server: shiny`, plotly): pick and order the dimensions (tier, segment, risk band, city, store...), click a bar or a trend line to go a level down, a breadcrumb to go back, lasso customers to compare them with the rest; dimensions, measures and axes in `explore:` of `config/domain.yml`. Run `Rscript scripts/41_explore.R` |
| `docs/` | the teaching site, one page per step: Ingestion, Silver, Gold, Presentation, Adapt & grow |
| `archive/shaper/` | archived, self-contained: Shaper (SQL-file BI server) in Docker over the same views. Works; see its README |
| `.claude/skills/` | add-feature, adapt-to-new-domain, run-and-debug, and the two dashboard skills |
| `archive/casino_v1/` | the original casino project this was distilled from (read-only; tag `casino-v1` runs it) |
| `PLAN.md`, `DECISIONS.md` | the specification, and every decision with its reason |

## Numbers (default simulator, this laptop)

A full rebuild takes 15 s, data-quality checks included: 291 245 events → 100 872 customer-days → 68 061 customer-snapshots ×
47 features. The lake is 14 MB on disk. The dashboard has 16 linked pairs in 7.7 MB, one offline
file.

## Status

The pipeline, tests, docs and dashboard are complete and verified. Brushing was tested in Chrome
in both directions.

Shaper, a live BI server over the same views, was tried and archived in `archive/shaper/`: on
Windows it needs Docker, WSL2 and a snapshot step, which isn't lean (DECISIONS 2026-10-12).

Next steps live in `docs/90_adapt.qmd` ("What to build next"): a model, and incremental state for
very large histories.
