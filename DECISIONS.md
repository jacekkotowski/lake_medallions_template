# DECISIONS.md — what was decided, why, and what else was considered

Newest at the bottom. One entry per decision or deviation from `PLAN.md`.

## 2026-10-11 — Step 0: v1 archived

* **Decision:** tag `casino-v1` (annotated) at the last v1 commit, then work on branch
  `v2-template`. v1 moved to `archive/casino_v1/` with `git mv`, so history follows the files.
  * `CLAUDE.md` became `CLAUDE_v1.md`, and `.claude/skills/` became `claude_skills/`.
  * `docs/_freeze`, `docs/_site` and `docs/.quarto` (build output) were removed.
  * The v1 lake (`data/`, 210 MB, ignored) moved to `archive/casino_v1/data/`, with an explicit
    ignore rule. The root `data/` patterns don't match nested paths.
* **Why the renames:** Claude Code auto-loads nested `CLAUDE.md` files and `.claude/skills/`
  directories. Leaving v1's would inject the Phase 2 implementer rules ("you are implementing
  00_architecture_plan.qmd") into v2 sessions.
* **Alternative:** keep only the git tag, with no folder. Rejected because the user asked for an
  archive subfolder, and the folder makes v1 greppable next to v2.

## 2026-10-11 — Dashboards: Quarto + crosstalk, not Shaper

* **Decision:** dashboards are Quarto (`format: dashboard`) with crosstalk, following the user's
  `RD_Quarto_Example`.
* **Why:** Shaper (taleshape.com) has no Windows build. Release v0.25.1 ships only Linux/macOS
  binaries, and its npm launcher throws "Unsupported platform: win32-x64". WSL2 and Docker were
  declined. Quarto 1.10.18 is already installed.
* **Alternatives:**
  * Evidence: the vendor's focus moved to its hosted product, with no open-source release since
    2026-02.
  * Taleshape Cloud: $59/month and the data would have to be uploaded.
  * Metabase: dashboards aren't files, so they can't be versioned in git or edited by AI.
  * Shaper stays in the growth catalog.

## 2026-10-11 — The behavioural layer (user: "it is your call")

* **Decision:** gold features are one row per customer × snapshot (weekly), with nine groups
  (lifecycle, recency, frequency, intensity, monetary, trend, category, marketing, moments). They
  are built by two aggregations (events → customer_day → snapshot) plus a LAG step for tier changes.
  * Marketing participation travels in the event stream (`campaign_contact`, `campaign_response`).
  * Marketing moments come from `config/calendar.csv`.
* **Why:** the user asked for a universal example that shows grouped behavioural variables built
  by aggregation, including marketing moments, time from first visit, intensity, frequency,
  recency, counters since a category shift, and counters since marketing participation. A snapshot
  is a pure function of silver up to its date, so v1's state carry and dual code paths become
  unnecessary.
* **Alternatives:**
  * v1's "row per active day": you can't score inactive customers.
  * A customer dimension for birthdays: growth catalog; it isn't behavioural.

## 2026-10-11 — Tidyverse style (user: "prefer tidyverse")

* **Decision:**
  * All R code uses tidyverse idioms: dplyr, tidyr, purrr, tibble, readr, stringr, glue, `|>`.
  * Reading and querying the lake from R (tests, docs, dashboards) uses dplyr + dbplyr on DuckDB,
    and `show_query()` is the teaching tool.
  * Layer transformations stay as `.sql` files: silver aggregation, the compiled gold feature query,
    views, the simulator.
  * This reverses PLAN r3/r4's base-R "6 packages" target. The pipeline now loads 13 packages, all
    already installed.
* **Why SQL files for the transforms:** v1's own rules (written by the user) put non-trivial queries
  in `sql/`. The feature spec compiles to readable `FILTER (WHERE …)` lines. And SQL files are the
  tool-neutral artifact, reusable by any DuckDB tool (Shaper, dbt).
* **Alternative:** express silver and gold as dbplyr pipelines, with the spec's `where`/`expression`
  in R syntax. Possible, but the generated SQL is nested and harder to read than the hand-written
  CTEs. Open to revisit.
* **Not used:** duckplyr. v1 hit API drift; plain dbplyr on a DuckDB connection is stable and well
  known.

## 2026-10-11 — Steps 1–6 built; findings along the way

* **Files differ slightly from PLAN r4's layout**:
  * `R/features_spec.R` (spec → SQL lines) and `R/gold.R` (build, catalog) replace a single
    `R/features.R`, to keep files under ~200 lines.
  * `sql/labels_horizon.sql` is the per-horizon label block pasted into `sql/views.sql`.
  * `tests/testthat/helper-fixture.R` holds the two test data sets.
  * There is no `sql/contract_profile.sql`: the contract's value rules are dplyr expressions counted
    by dbplyr in one query (`R/contracts.R`).
* **glue_sql and `.envir = emptyenv()`:** named arguments are evaluated *in* `.envir`, so
  `cfg$x` failed. `sql_render()` evaluates arguments first and uses
  `glue_data_sql(list(...), .envir = emptyenv())`. A template can only see what it was given.
* **tidy eval inside `mutate()`:** `expr(!!sym(c))` inside a lambda in `mutate()` is unquoted by
  mutate itself, before the lambda runs. Contract rules are therefore built with
  `rlang::call2()`, which uses no `!!`.
* **DuckDB types:**
  * `sum()` of INTEGER returns HUGEINT, which cannot index a list; it is cast.
  * A literal `10.0` is DECIMAL(3,1), not DOUBLE; the contract rightly rejects it.
  * `SUM … FILTER` over no rows is NULL, so empty inputs count 0 bad rows and sum features
    `coalesce` to 0.
* **Bronze key:** none. Duplicates within one delivery are real (at-least-once exports), so
  `key: []` and silver deduplicates on `event_id`.
* **Progress comes from the run log, not the data:** a day without events leaves no folder.
  `run_loaded_through()` reads `runs.csv`: the last successful silver step since the last rebuild.
  A daily run catches up from there.
* **Hand-computed fixture:** 3 customers in January 2025 (`tests/testthat/fixtures/events_small.csv`).
  * Silver: all 12 rows × 17 columns match.
  * Gold: all 46 features × 3 customers at 2025-01-19 matched hand values on the first run.
  * Labels: censoring checked by hand with 7/14-day horizons.
* **Suite:** 86 expectations, 56 s. The rebuild == rebuild + daily replay (10 days, including a
  snapshot Sunday) dominates at ~12 s.
* **Full rebuild of the default simulator** (2 000 customers, 2025): 9.3 s.
  * Volumes: 291 245 events → 100 872 customer-days → 68 061 customer-snapshots × 46 features.
  * Lake size: 14 MB (bronze 6.2, silver 3.0, gold 4.7).
* **Signals are sensible:**
  * 30-day churn by recency: 2% (0–7 days), 18% (8–30), 81% (31–90), ~100% (90+).
  * By tier: 22% / 8% / 0.6%.
  * Campaign responders churn 3% vs 17% for non-responders.
  * 30-day labels stop being observed exactly 30 days before the last loaded day.
* **Runners:** exit 0 on success, 1 on failure (message + causes via `rlang::cnd_message()`, no
  backtrace), 2 on bad usage.

## 2026-10-11 — Steps 7–9: dashboard, docs, skills

* **Dashboard = RD_Quarto_Example, copied unchanged.**
  * `dashboards/R/dashboard.R`, `styles.css` and `check_render.R` are copied from commit e05d323.
    check_render only swaps `pacman::p_load()` for `library()`.
  * `dashboards/dashboard.qmd` keeps the pattern's chunk layout. Only the config and read chunks
    are lake-specific, plus a static "Lake" page in `knitr::kable`: htmlwidgets would break
    check_render's one-pair-per-node count.
  * Hierarchy: Tier → engagement Segment, giving 16 nodes. Measures are additive (Customers,
    Revenue, Churned, Observed). ChurnPct is derived after aggregation.
  * The data is aggregated in DuckDB to week × tier × segment before it is embedded.
  * Why copy rather than rewrite: the user built and browser-tested that pattern, and one copy
    keeps the two projects on the same mechanics. *Alternative:* sourcing it from the other project
    at render time. Rejected: the template must be self-contained when copied.
* **`engagement_segment`** (new / active / cooling / lapsing) is added as a `derived` CASE feature
  (lifecycle group). It is the dashboard's second level and the first text-valued feature. It is
  tested against the same rule written in R on a simulated lake.
* **Verification of the dashboard:**
  * `scripts/render_dashboard.R` passes 8/8 checks: 16 pairs, unique keys, plot keys = table keys,
    Revenue reconciling at every depth (7 725 175), the CSS shim inlined. The file is 7.7 MB
    against a 10 MB budget.
  * Brushing was tested in real Chrome (served from localhost, on the Total tab):
    - plot → table: a box over the Sep–Nov weeks filtered the table to those 15 rows;
    - table → plot: ticking two rows highlighted exactly two points.
  * Known cosmetic issue, from the pattern: data-bar labels are clipped for very small values
    (the first weeks).
* **perspectiveR spike** (`dashboards/explore.qmd`, perspectiveR 0.3.0 installed from CRAN):
  * `embed-resources: true`: the loader injects `perspective-all.mjs` (5 MB) relative to its own
    script URL, so Quarto cannot inline it. The 1.5 MB output loads no engine.
  * From `file://`: Chrome blocks module scripts. Not directly testable through the extension
    (no file access), but this is documented browser behaviour.
  * Served over http: **works in real Chrome**, grouped by segment and split by tier.
  * **Headless Chrome renders it blank in every mode, even a minimal widget**, so headless
    screenshots cannot judge it.
  * **Kept** as an optional, served explorer page. It does not link through crosstalk.
    Dependency added: perspectiveR (dashboards only).
* **Docs:**
  * `here()` treats a folder containing `_quarto.yml` as the project root, so `docs/_common.R`
    calls `here::i_am("docs/_common.R")` first.
  * `docs/04_dashboards.qmd` builds one live linked pair with the same function and inlines the
    CSS shim with `htmltools::includeCSS()`. A website cannot fetch `../dashboards/styles.css`
    reliably.
* **Skills:** `add-feature`, `adapt-to-new-domain` and `run-and-debug` are new.
  `linked-widget-pair`, `productionize-dashboard` and the `dashboard-builder` agent are copied with
  a path-mapping note. `dashboards/CLAUDE.md` carries the dashboard rules; Claude Code loads it
  when working in that folder.
* **Access:** `.claude/settings.local.json` (git-ignored) adds `C:/R_PROJECTS/RD_Quarto_Example` as an
  additional working directory. The user granted it explicitly; remove it at will.

## 2026-10-11 — docs/_freeze is not versioned

* **Decision:** `docs/_freeze/` is git-ignored. v1 committed it; here it would add 5.8 MB of JavaScript
  libraries and cached outputs.
* **Why:** the site renders from scratch in about a minute.
* **Trade-off:** a fresh clone must run `quarto render docs/` once before the site exists.
