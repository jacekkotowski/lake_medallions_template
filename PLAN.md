# PLAN.md — v2: a lean, general-purpose medallion template with a behavioural feature layer

Status: **steps 0–9 implemented and verified** (2026-10-11, revision 4). See `DECISIONS.md` for
what changed during implementation: file names, the dashboard as the copied RD_Quarto_Example
pattern, and the perspectiveR spike result. Supersedes
`archive/casino_v1/docs/00_architecture_plan.qmd`.

Revision history:
- r1 read "shaper" as Shapley values.
- r2 used the Shaper BI tool (taleshape.com).
- r3 switched to Quarto dashboards with crosstalk, because Shaper has no Windows build and WSL2 was
  declined. It also added perspectiveR as an optional explorer.
- r4 adds the **behavioural feature layer**: nine feature groups built in two visible aggregation
  steps, plus marketing moments, tier shifts and marketing participation. The user delegated the
  remaining decisions ("it is your call").
- r5 adds Shaper in Docker as an optional live server over the same views, next to the Quarto
  dashboards. WSL2 is now accepted. See `shaper/README.md` and DECISIONS 2026-10-12.
- r6 archives Shaper to `archive/shaper/` (works, but not lean on Windows) and explores a Quarto
  dashboard with Shiny for DAX-style drill-downs in tidyverse code.

---

## 1. Goal

A **small, universal, teachable scaffold** for any business whose entities do things over time
(customers, subscribers, patients, machines, accounts). Its centre is the layer where **behavioural
variables are built by aggregation**, grouped by type:
- lifecycle (time since first visit);
- recency;
- frequency;
- intensity;
- monetary;
- trend;
- category (tier) shifts;
- marketing participation;
- calendar moments.

On top of it sit interactive Quarto dashboards, reusing the crosstalk and drilldown patterns of
`C:\R_PROJECTS\RD_Quarto_Example`.

Four properties, in priority order:
1. **Clear** — every file is understandable in one read, and every concept is shown on real rows.
2. **Correct** — no leakage, honest (right-censored) labels, idempotent reruns. Tests prove these.
3. **Lean** — about a third of v1's code, 6 R packages for the pipeline, tests under a minute, no
   tools beyond R and Quarto.
4. **Growable** — every extension is "add a row / add a file". The heavier v1 machinery waits in
   `archive/` with a note on *when* to port it.

Non-goals: being an R package, a BI server, cloud, streaming, several fact streams, a model.

## 2. The archive

* Tag `casino-v1` points at the last v1 commit, so `git worktree add ../casino-v1 casino-v1` runs
  the original.
* All of v1 goes into `archive/casino_v1/` with `git mv`. The v1 lake (`data/`, 210 MB, git-ignored)
  moves to `archive/casino_v1/data/` and stays ignored.
* `archive/` is read-only reference: nothing sources it, and tests and Quarto ignore it.
  `archive/README.md` maps each v1 module to its v2 replacement, or to "not ported".

## 3. Layers, and the two aggregation steps

```
source (simulator | files)            one row per event: visit, purchase, refund, support,
        │                             campaign_contact, campaign_response
        ▼
BRONZE  events/event_date=D/          as delivered + lineage (_batch_id, _ingest_ts, _source);
        │                             append-only, never edited; one file per delivery
        ▼  ── aggregation 1: events → customer × day (nothing looks across days) ──
SILVER  customer_day/activity_date=D/ cleaned, deduplicated by event_id, then per day:
        │                             counts, sums, flags, end-of-day tier
        ▼  ── day-level change events (LAG, looks back only) ──
GOLD    (daily CTE)                   tier_changed / tier_up / tier_down, running active-day counter
        ▼  ── aggregation 2: customer × day → customer × snapshot S (only days ≤ S) ──
        features/snapshot_date=S/     one row per customer in the population on S,
        │                             ~45 features in 9 groups, compiled from config/features.csv
        ▼
VIEWS   labels, training_table, …     churned_{h}d, revenue_next_{h}d + label_{h}d_observed
        ▼
QUARTO  dashboards/, docs/            crosstalk dashboard (single HTML), teaching site
```

## 4. Data

### 4.1 Source and bronze `events`

| column | type | meaning |
|---|---|---|
| `event_id` | VARCHAR | source key; may arrive twice |
| `customer_id` | BIGINT | the entity |
| `event_ts` | TIMESTAMP | when it happened |
| `event_type` | VARCHAR | `visit`, `purchase`, `refund`, `support` (customer actions); `campaign_contact` (we reached out); `campaign_response` (they took part) |
| `amount` | DOUBLE | money for purchase/refund, NULL otherwise |
| `channel` | VARCHAR | `web`, `app`, `store`, `email` |
| `tier` | VARCHAR | the customer's tier at event time (`config: tiers`, ordered low → high) |
| `campaign_id` | VARCHAR | for campaign events, the `moment_id` from the calendar |
| `_batch_id`, `_ingest_ts`, `_source` | | lineage |
| `event_date` | DATE | hive partition |

`config/calendar.csv` lists the **marketing moments**: `moment_id, moment_type (campaign | holiday |
season), name, start_date, end_date`. It is used three times:
- the simulator contacts customers when a campaign starts, and activity changes in holidays and
  seasons;
- moment features read it as of the snapshot date;
- the dashboard annotates its charts with it.

**Simulator**: 2 000 customers over a fixed year (2025), so docs and tests are reproducible.
- Five profiles: loyal, occasional, weekend, big spender, churner.
- Tier paths have up to three upgrades or downgrades.
- At each campaign start, about half the customers who are alive are contacted. Responders, decided
  by profile, become more active during the campaign.
- Dirty data: duplicate deliveries and bad amounts.
- Every draw is `hash(customer, day, name)`. `random()` is never used.

### 4.2 Silver `customer_day` — aggregation 1

One row per customer per day with at least one event. **Not every event is activity**:
`campaign_contact` is ours, so a contact-only day has `is_active = 0`.

| column | built as |
|---|---|
| `n_events`, `n_visits`, `n_purchases`, `n_support`, `n_responses` | counts of customer-initiated events by type |
| `n_contacts` | count of `campaign_contact` |
| `revenue`, `refund_amount` | sums of cleaned amounts |
| `n_channels` | distinct channels of customer events |
| `tier_eod`, `tier_rank_eod` | tier of the day's last event, and its rank in `config: tiers` |
| `is_active`, `is_high_intensity_day`, `is_big_spend_day`, `is_weekend` | 0/1 flags; thresholds in `config: thresholds` |

Cleaning:
- `TRY_CAST`;
- a negative or non-numeric purchase amount becomes NULL;
- dedup on `event_id` with `QUALIFY row_number() … = 1`, where the latest delivery wins.

### 4.3 Gold `features` — aggregation 2, the behavioural layer

One row per **customer × snapshot date S**. Snapshots fall at the end of each `config: snapshots.cadence`
period (week → Sundays).

**Population on S:** customers whose first active day is ≤ S and whose last active day is within
`max_days_inactive` before S.

**Leakage guard:** the only join condition is `activity_date <= S`. A test proves that changing
anything after S leaves the features at S unchanged.

`config/features.csv` has one row per feature:
`name, group, family, column, windows, where, expression, description`. `{w}` in a name expands over
`windows` (`7;30;90`). The **families** come in four kinds, and each compiles to one SQL line:

| kind | family | SQL shape (per customer, over days ≤ S) |
|---|---|---|
| windowed aggregate | `sum`, `count_days`, `max` | `SUM(col) FILTER (WHERE activity_date > S - w AND <where>)`; a blank window means lifetime |
| counter since an event | `days_since_last`, `days_since_first` | `S - MAX(activity_date) FILTER (WHERE <where>)` (NULL = never) |
| | `count_since_last` | active days after the last day matching `<where>` (uses a running counter) |
| state | `last_value` | `arg_max(col, activity_date)`: the value on the last day ≤ S |
| calendar moment | `moment_active`, `days_since_moment`, `days_to_moment` | from `calendar` rows matching `<where>`; planned future dates are known at S, unlike future behaviour |
| derived | `derived` | an SQL `expression` over features defined earlier (ratios, trends, anniversaries) |

The **nine groups** (defined in `config: features.groups`) with representative features:

| group | question | examples |
|---|---|---|
| lifecycle | how long have we known them? | `tenure_days`, `days_since_first_purchase`, `days_to_tenure_anniversary` |
| recency | how long since they last did X? | `days_since_last_active`, `days_since_last_purchase`, `days_since_last_support` |
| frequency | how often? | `active_days_{7,30,90}d`, `purchase_days_90d`, `active_share_lifetime`, `avg_days_between_active` |
| intensity | how much per active day? | `events_30d`, `events_per_active_day_30d`, `high_intensity_days_{30,90}d`, `max_daily_revenue_90d` |
| monetary | how much value? | `revenue_{7,30,90}d`, `revenue_lifetime`, `refunds_90d`, `avg_basket_90d` |
| trend | speeding up or slowing down? | `revenue_trend_30_90`, `activity_trend_7_30` |
| category | where on the tier ladder, and since when? | `tier_rank`, `days_since_tier_change`, `days_since_tier_upgrade`, `days_since_tier_downgrade`, `tier_changes_lifetime`, `active_days_since_tier_change` |
| marketing | how do they react to our actions? | `days_since_last_contact`, `days_since_last_response`, `responses_90d`, `response_rate_lifetime`, `active_days_since_last_response` |
| moments | what is on the calendar? | `in_campaign`, `days_since_campaign_start`, `days_to_next_campaign`, `in_holiday` |

Validation and compilation:
- **Rejected:** unknown families or groups, unknown columns, windows on non-windowed families, and
  duplicate names.
- **Checked by compiling:** `where` and `expression` are dry-run (`LIMIT 0`) against the real
  columns. If that fails, the error names the feature.
- **Written to disk:** the compiled query goes to `data/_meta/features_compiled.sql`, and the
  expanded catalog to `data/_meta/feature_catalog.csv` (a view).

### 4.4 Labels (views, never materialised)

For each `h` in `config: labels.horizons_days` (30, 90):
- `churned_{h}d` = no active day in `(S, S+h]`;
- `revenue_next_{h}d` = revenue in `(S, S+h]`;
- `label_{h}d_observed` = `S + h ≤ last loaded day`. Unobserved labels are **NULL, never 0**.

`training_table` = features ⨝ labels.

## 5. Layout

```
config/    config.yml, features.csv, calendar.csv, contracts/{events,customer_day,features}.yml
R/         setup.R, db.R, lake.R, contracts.R, source.R, bronze.R, silver.R, features_spec.R,
           gold.R, views.R, pipeline.R (+ dashboard.R in step 7)
sql/       simulator_events.sql, silver_customer_day.sql, gold_features.sql, views.sql,
           labels_horizon.sql (+ dashboard_*.sql)
scripts/   run_rebuild.R, run_daily.R, run_tests.R (+ render_dashboard.R)
tests/     testthat/: helper, fixtures/events_small.csv (hand-checked), one test file per concern
dashboards/ dashboard.qmd (+ optional explore.qmd), styles.css        — steps 7–8
docs/      Quarto site                                               — step 9
archive/   casino_v1/ + README.md
CLAUDE.md  README.md  DECISIONS.md  PLAN.md
```

Size budget: R ≤ ~800 lines, SQL ≤ ~400 lines, and no file over ~200 lines except the simulator.

## 6. Dashboards (Quarto + crosstalk) — steps 7–8

The decision record is in revision 3 and still stands:
- **Why not Shaper:** it has no Windows build, and WSL2 was declined. Evidence, Taleshape Cloud and
  Metabase were rejected.
- **What to build:** a single self-contained `dashboards/dashboard.qmd` with crosstalk-linked
  widgets, data pre-aggregated in SQL, a hash-sampled drilldown, and an HTML size budget.
- **Pages:**
  - Overview;
  - Drilldown (customer → snapshots → feature groups);
  - Features & labels, grouped by the nine groups, with censoring made visible;
  - Pipeline health, showing the aggregation funnel events → customer-days → feature rows.
- **Prerequisite:** `/add-dir C:\R_PROJECTS\RD_Quarto_Example`. Port its helpers, drilldown config,
  render check, styles and skills.
- **perspectiveR:** an optional separate `explore.qmd`, gated by a spike (no crosstalk; probably needs
  serving).

## 7. Docs and AI-friendliness

Docs are six pages:
1. Start here;
2. Bronze;
3. Silver;
4. Gold: the behavioural layer, group by group, on a 3-customer example;
5. Dashboards;
6. Adapt & grow.

Conventions, written into `CLAUDE.md`:
- Each file opens with a header: purpose · inputs · outputs · called by.
- Each kind of thing lives in exactly one place: tunables in config, features in the spec, shapes in
  contracts, views in `sql/views.sql`.
- Compiled SQL is written to disk.
- Every decision is logged in `DECISIONS.md`.
- Skills are short.
- `archive/` is read-only.

## 8. Growth catalog (documented, not built)

| when you hit this | do | from |
|---|---|---|
| a live BI server for colleagues | built in r5, **archived in r6** (`archive/shaper/`, Docker). On a Linux server the compose file works as is | plan r2, r5, r6 |
| a model | time split with an `h`-day gap, glm + boosting, calibration, Shapley values | plan r1, archived ROADMAP 3B |
| customer master data (birthdays, region) | a `customers` dimension; static attributes only, never time-varying ones | new |
| snapshots get slow (daily cadence × years × millions) | state carry (running totals extended by one day) | `archive/casino_v1/R/05_gold_build.R` |
| tier *history* as intervals | SCD2 (gaps-and-islands) | `archive/casino_v1/sql/silver_vip_scd2.sql` |
| SQL Server source | DBI adapter in `R/source.R` | `archive/casino_v1/R/01_source_mssql.R` |
| a second code path to check the first | sampled reconciliation | `archive/casino_v1/R/09_reconcile.R` |
| id lookups on large files | bloom filters, row-group sizing | `archive/casino_v1/R/utils_lake.R` |

## 9. Implementation order

Each step ends with green tests and an entry in `DECISIONS.md`. Commits happen only when the user
asks.

0. Archive: tag, branch `v2-template`, `git mv`, move the v1 data, `archive/README.md`, `CLAUDE.md`.
1. Skeleton: config, `setup.R`, `db.R`, `lake.R`, `contracts.R`, `run_tests.R`.
2. Source + bronze: simulator, files source, ingest.
3. Silver: `customer_day`.
4. Gold: the spec engine and snapshot features (hand-checked fixture, no-leakage test).
5. Labels + views.
6. Runners: rebuild, daily, run log (rebuild == daily replay).
7. Dashboard scaffold (needs `/add-dir`). 8. Remaining pages + perspectiveR spike.
9. Docs, skills, README.

## 10. Dependencies

* **Pipeline:** DBI, duckdb, dplyr, dbplyr, tidyr, purrr, tibble, readr, stringr, glue, yaml, here,
  cli. The user prefers tidyverse: R code uses tidyverse idioms, and R-side queries use dbplyr.
  Layer transforms stay in `.sql` files.
* **Tests and docs:** testthat, withr, quarto.
* **Dashboard:** crosstalk, plotly, reactable/DT, htmltools, bslib (all installed).
* **Optional:** perspectiveR.
