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

## 2026-10-12 — Shaper added, in Docker (reverses "not Shaper" for the live server)

* **Decision:** Shaper 0.25.1 runs in Docker Desktop (WSL2 backend) as an optional live BI server
  next to the Quarto dashboards, which stay. The user accepted Docker and WSL2 after an explanation
  of what WSL2 is and costs ("acceptable"). Windows 11 Home has no Hyper-V, so WSL2 is the only
  Docker backend.
* **One semantic layer:** `views_sql(cfg, con, path)` renders `sql/views.sql` with every file path
  passed through `path()`. R uses `identity`; `shaper_path()` maps the host folders to the
  container's read-only mounts (config `shaper.mounts`: `/lake`, `/meta`, `/config`).
  `scripts/shaper_init.R` writes the result to `shaper/init.sql` (generated, git-ignored), which
  Shaper runs at every start. ~~Nothing is copied, so a lake rebuild reaches Shaper on the next
  query.~~ Superseded the same day: Shaper snapshots the lake at start (entry below).
  `lake_scan()` and `run_log_source()` gained the same `path` argument, defaulting to `identity`,
  so every existing caller is unchanged.
* **New view `tiers`** (tier_rank → name, from config `tiers`): SQL-only consumers would otherwise
  hard-code the tier names that R reads from `cfg$tiers`.
* **The CLI on Windows:** the image ships the `shaper` binary, so `shaper/shaper.ps1` runs it with
  `docker compose exec` in the running container, with `shaper/` mounted at `/work`. Inside the
  container `localhost:5454` is the server. ~~The login link opens in the Windows browser through
  the port mapping.~~ Verified the same day: `ids` works, `login` does not; see the entry below.
  The fallback is pasting a file into the web editor.
* **Offline check:** `shaper_dry_run()` strips Shaper's display casts, sets each filter's variable
  to its first option and runs every statement in DuckDB. `test-shaper.R` runs it on every
  dashboard against the simulator, and checks that the compose mounts match `shaper.mounts`. It
  found two real bugs while the dashboards were written: `UNPIVOT INCLUDE NULLS (subquery)` is a
  parse error (the SQL-standard `FROM (…) UNPIVOT INCLUDE NULLS (value FOR name IN (…))` works),
  and `today()` needs the ICU extension.
* **Hardening:** port bound to `127.0.0.1`, `SHAPER_NO_PUBLIC_SHARING=true`, lake mounts read-only,
  image tag pinned.
* **Alternatives:** waiting for a native Windows build (taleshape-com/shaper#151); a Linux server
  (still the route for sharing with colleagues, in the growth catalog).

## 2026-10-12 — Shaper on this machine: snapshot at start, API-key deploys, init.sql at /init

First real start on Docker Desktop 29.8 / WSL2 (Windows 11 Home), Shaper 0.25.1.

* **Snapshot at start (user's choice from three options: snapshot at start, snapshot plus a
  scheduled refresh, keep it live).** Measured: from the container, listing the lake's 1,118 Parquet
  files across the WSL2 file bridge takes 2.4 s and reading them all 7 s; the views use
  `union_by_name`, so every query opened every file, and `shaper validate` took 14–32 s per
  dashboard (97 s for four). Now `shaper_snapshot_sql()` turns each view that reads files into
  a table in schema `snapshot` (config `shaper.snapshot_schema`) plus a view of the same name over
  it: 0.3 s per dashboard, 1.4 s for four. Labels and `training_table` stay views over the
  tables, so rule 6 holds. Shaper shows the lake as of its last start; `run_rebuild.R` and
  `run_daily.R` print the restart command when `shaper/init.sql` exists. A view over a table,
  not a table in place of the view: Shaper's DuckDB file persists, DuckDB can't replace a view
  by a table, and `DROP VIEW IF EXISTS` errors on a table. A test runs the snapshot SQL twice on
  one DuckDB file and compares every view's row count to R's.
* **`init.sql` is mounted at `/init/init.sql`** (`SHAPER_INIT_SQL_FILE`), not
  `/var/lib/shaper/init.sql`. The image's entrypoint runs `chown -R` on `/data` and
  `/var/lib/shaper` as root and failed on the read-only file, so the container restarted forever.
* **Deploys use an API key**, not `shaper login`. Login waits for a browser callback on a random
  port inside the container, which isn't published. `shaper.ps1` asks for a Deploy-only key with
  hidden input (`Read-Host -MaskInput`) for `deploy` and `validate`, passes it to the container as
  `SHAPER_DEPLOY_API_KEY` for that one command and writes it nowhere. `pull` needs `login`, so it
  isn't available; the files are the only source. `shaper.ps1` uses `exec -T` when there's no
  terminal, so it also runs from scripts.
* **The dry run casts display types to `VARCHAR` instead of removing them.** It had passed
  `ORDER BY snapshot_date` under `GROUP BY ALL`, but Shaper groups the expression
  `snapshot_date::XAXIS`, so the bare column is ungrouped and Overview failed on the server. With
  the cast kept as an expression the test reproduces the error. Filter casts are still removed, so
  variables keep their types. Two Overview queries fixed (`ORDER BY 1, …`).

## 2026-10-12 — Shaper archived to `archive/shaper/`; next: Quarto + Shiny drill-downs

* **Decision (user):** Shaper isn't a lean Power BI alternative here ("it is not a lean
  alternative to powerbi"); everything related to it moves to `archive/shaper/`, and Docker/WSL2
  get uninstalled. Explore a Quarto dashboard with Shiny and DAX-style drill-downs in lean
  tidyverse code instead.
* **What moved:** `shaper/` (compose, dashboards, README, `shaper.ps1`, `shaper.json`), `R/shaper.R`,
  `scripts/shaper_init.R`, `tests/testthat/test-shaper.R` (+ a helper that loads the core
  helpers), `docs/06_shaper.qmd` (out of the site; renders standalone), and the `shaper:` block of
  `config/config.yml` (now `archive/shaper/config.yml`, read by `shaper_cfg()`). Its tests run
  with `Rscript archive/shaper/run_tests.R` (30 passing at the move). The runners' restart hint
  is gone.
* **What stays in the core:** the `path` argument of `views_sql()`, `lake_scan()` and
  `run_log_source()` (defaults to `identity`; useful for any tool that mounts the lake elsewhere),
  and the `tiers` view.
* **Unlike `casino_v1/`, `archive/shaper/` runs from where it is**, but the core doesn't have to
  keep it working (CLAUDE.md rule 10).
* **Not verified after the move:** the user asked to stop running commands. The core test suite
  and `quarto render docs/` were last run before `test-shaper.R` and `06_shaper.qmd` were removed.

## 2026-10-12 — Shiny drill-down in `apps/explore/`

* **Decision:** a Quarto dashboard with `server: shiny` (`apps/explore/explore.qmd`) as the lean
  Power BI alternative. Click a bar to drill one level down, "Up" to go back. A *measure* is a
  dplyr summary string in config `explore.measures`; the *filter context* is the values picked
  along `explore.hierarchy`. `drill()` in `R/explore.R` filters by them and summarises by the
  next level, in DuckDB on every click; only the summary is collected.
* **New dependency: `shiny`**, for `apps/` only (CLAUDE.md rule 9). The pipeline, tests and the
  static dashboards don't load it. ggplot2 was already allowed.
* **Why not crosstalk:** crosstalk filters data shipped to the browser; a drill path with
  measures recomputed per level needs a server. Shiny is the smallest one in R.
* **Verified:** `quarto render apps/explore/explore.qmd` renders; the server chunk, driven by
  `shiny::testServer`, drills tier > segment > customer, ignores clicks at the bottom level and
  goes back up. Rendered output is gitignored.

## 2026-10-12 — Explore app: plotly bars and a brushable customer scatter

* **Decision (user):** plotly instead of ggplot2 in `apps/explore/`. A clicked bar returns its
  member as `key` (no more rounding a click's y-coordinate), and box/lasso selection on a scatter
  of the customers in the drill context returns their ids. The brushed ids are one more filter:
  `compare_selection()` gives every measure for the group and for the rest of the context, in
  DuckDB. Brushing is cleared when the context (drill path or snapshot) changes.
* **Dependency:** `plotly` for `apps/` (already allowed for `dashboards/`); ggplot2 is no longer
  used there. CLAUDE.md rule 9 updated.
* **Config:** `explore.id`, and `explore.scatter` with `x_axis`, `y_axis`, `max_points` (the
  largest by `y_axis` are drawn; measures still use every customer). The keys aren't `x`/`y`:
  YAML 1.1 reads a bare `y` as `TRUE`.
* **Ids are matched in their own type.** Plotly returns keys as text; the app maps them back to
  the id column before filtering, because DuckDB casts a DOUBLE `3` to the text `"3.0"`.
* **Verified:** 14 explore tests pass (points capped by `y_axis`; selected + rest add up to the
  context; same numbers in DuckDB). `shiny::testServer` with simulated `plotly_click` and
  `plotly_selected` events: drill, brush 40 customers, compare, go up (brush cleared), click the
  same bar again.

## 2026-10-12 — Cleanup phase 0–1: golden outputs and portability (branch `cleanup`)

Plan agreed with the user: dbplyr everywhere (only the simulator stays SQL), numbered visible
steps, RD_churn's data science merged in, renv, drill paths chosen in the app.

* **Golden outputs (phase 0).** Before rewriting any layer, `tests/make_golden.R` saved silver
  `customer_day`, gold `features` and `labels` of the two test lakes (3-customer fixture with 7/14-day
  horizons; 80-customer simulator) to `tests/testthat/fixtures/golden/`. `test-golden.R` rebuilds
  both and requires identical tibbles (values, types, columns). Regenerating them is allowed only for
  an intended change, logged here.
* **renv (new dependency).** `renv.lock` pins every package (150 with dependencies, R 4.6.1);
  `.Rprofile` activates it; `scripts/00_install.R` restores it. `.renvignore` keeps `archive/` and
  build output out of the dependency scan, so the lockfile lists only what the project uses.
  reactablefmtr is recorded from GitHub (kcuilla/reactablefmtr), as installed.
* **Same line endings everywhere.** `.gitattributes` (`* text=auto eol=lf`, Parquet/RDS binary). No
  stored file had CRLF, so history is unchanged.
* **No machine-specific paths.** The DuckDB extension folder is `tools::R_user_dir("duckdb", "cache")`
  (was `USERPROFILE`, Windows only). Provenance comments name RD_Quarto_Example as a sibling project,
  not by its C:/ path. The `lake_wipe` refusal test points at a non-existent folder beside the
  project instead of `C:/Windows`. `test-portability.R` fails on any drive letter or home path in
  R/, scripts/, sql/, config/, apps/, dashboards/, docs/ or tests/.
* **`scripts/serve_explore.R`** starts the Shiny app on any OS: Quarto runs the app's R session in the
  document's folder, so the script serves from there (`quarto::quarto_serve`); port in config
  `explore.port`.
* **perspectiveR page removed** (`dashboards/explore.qmd`). It needed a web server, could not be
  embedded, did not link with crosstalk, and the Shiny app now covers self-service exploration.
  perspectiveR is no longer a dependency. The dashboard's browse check no longer needs Python's
  http.server: `dashboard.html` is self-contained.
* `.gitignore`: duplicate `.Rproj.user` lines removed. `execute01.txt` (a stale v1 prompt note,
  already out of the repo) deleted, and its ignore line with it.
* **Verified:** 109 expectations pass inside the renv library (golden 6/6, portability 1/1).

## 2026-10-12 — Cleanup phase 2: numbered, modular steps

The user asked for steps that are not only numbered but modular: easy to adapt to a new business
and easy to learn.

* **One number, three places.** `R/NN_<step>.R` (code), `scripts/NN_<step>.R` (run it alone),
  `docs/NN_<step>.qmd` (explain it). Numbered by tens per stage: 0x infrastructure, 1x ingestion
  and quality, 2x lake layers, 3x data science, 4x presentation, 90 adapt. The gaps let a new step
  fit in without renumbering. `setup.R` sources the files in that order.
* **Steps are a list in config.** A step is `step_<name>(ctx, date_from, date_to)`; `ctx` carries
  the connection, config and feature spec. `pipeline.steps: [bronze, silver, gold]` decides which
  run in `run_rebuild()` / `run_daily()` and in which order; `run_steps()` runs some of them
  without wiping (the numbered scripts). A step returning NULL had nothing to do and is logged as
  `skipped` (gold on a day that is not a snapshot date — previously not logged at all).
* **Sources are found by name.** `source_fetch()` calls `source_from_<source.kind>()`; each kind
  is its own file (`R/10_source_simulator.R`, `R/10_source_files.R`). A new system is one new file;
  a missing one is reported with the file to create. To make that true, the events contract no
  longer lists allowed `_source` values (lineage: whatever kind produced the batch).
* **Files split:** the run log moved from `pipeline.R` to `R/00_run_log.R`, so both stay short.
* **Renames:** `render_dashboard.R` → `scripts/40_dashboard.R`, `serve_explore.R` →
  `scripts/41_explore.R`; docs `01_bronze/02_silver/03_gold/04_dashboards/05_adapt` →
  `10_ingest/20_silver/21_gold/40_presentation/90_adapt`, grouped by stage in the sidebar.
  `scripts/22_views.R` registers the views and prints what the lake holds.
* **Pipeline loops are `for` loops.** `purrr::iwalk()` wrapped a step's error in its own
  "In index: i" error, so the failing step's name was lost (the test caught it). CLAUDE.md rule 8.
* **Step file headers** follow one template: Reads · Writes · Checks · Config · Adapt · Run ·
  Called by (CLAUDE.md rule 3).
* **No logic changed:** golden outputs identical. New tests: `pipeline.steps` controls which steps
  run; an unknown step names the missing function; a non-snapshot day logs gold as skipped; a new
  source kind works by defining one function.
* **Verified:** 117 expectations; docs render; `40_dashboard.R` 8/8 PASS; the step scripts run
  alone on the real lake and reject a malformed date with exit status 2.

## 2026-10-12 — Cleanup phase 3: data quality as its own step (12)

* **Two kinds of checks, two jobs.** Contracts stay the hard gate (shape, types, allowed values,
  keys; a violation stops the run). New step 12 asks "does this day look normal?" and only warns:
  a half-empty delivery passes every contract.
* **Checks are config, like the explore measures:** `quality.checks`, each a dplyr summary over one
  day's bronze rows (`metric`), optionally only rows matching `where`, judged by `max` / `min` or
  `max_factor`. A new check is one line. Defaults: events and customers within a factor 2 of usual;
  duplicate share <= 2%; bad purchase/refund amounts <= 3%; missing tier <= 1%; missing channel <= 5%.
* **"Usual" = median of the same weekday over the previous `baseline_weeks` (4) weeks**, so
  Mondays are compared with Mondays. Too little history gives `no_baseline`, not `ok`.
* **A factor, not a percentage.** First tried ±50%: it treats halving (−50%) and doubling (+100%)
  unequally, and flagged most of the simulator's growth months. `max_factor: 2` warns below half or
  above double the usual value. On the default year it flags 37 of 2,190 day-checks (±50% flagged
  104): the volume warnings fall on the campaign launch days, when `campaign_contact` events go out
  to many customers at once, and on a few Mondays after two launches whose spikes sit in the
  baseline; the share checks warn on small-sample days (one broken amount among few purchases).
  The docs page explains both.
* **Output:** `data/lake/meta/quality/event_date=…/`, contract `config/contracts/quality.yml`, view
  `quality` (registered only when the dataset exists, so a pipeline without the step still works).
  `pipeline.steps` is now `[bronze, quality, silver, gold]`.
* **Trap found and commented:** `def$max` partial-matched `max_change` on a list without `max`;
  config lists are read with `[["max"]]`.
* **Speed:** checks over the same rows share one `summarise()`, so the default six checks are two
  queries; about 0.7 s per day in a daily run, 3 s for a year. The test suite went from ~75 s to
  ~110 s, because every test rebuild now runs the step (CLAUDE.md says two minutes).
* **Docs:** `docs/12_quality.qmd` (contracts vs quality checks, the checks table from config, warnings
  per check and a chart of daily events against the "factor 2 of usual" band). Learned: `freeze:
  auto` keeps pages whose source did not change, so a page that reads config can go stale; noted in
  CLAUDE.md.
* **Verified:** 130 expectations; docs render.

## 2026-10-12 — Cleanup phase 4: silver in dbplyr, its business rules in config

* **`sql/silver_customer_day.sql` is gone.** `R/20_silver.R` is four dplyr stages on a lazy table,
  `silver_clean() -> silver_deduplicate() -> silver_per_day() -> silver_flags()`; dbplyr turns
  them into one query that DuckDB runs, saved as `data/_meta/silver_compiled.sql` on every run.
  Each stage can be run alone, which the docs page does on the fixture.
* **What an event means is config (`silver:`), one dplyr string per measure:** `lowercase`,
  `money_events`, `counts`, `sums`, `distinct`, `last`, `ranks`, `flags`. A new day measure is one
  line there plus its column in the silver contract; the code does not change (tested with a
  config-only `n_refunds` count and flag). Column order follows the config, so the output is
  identical to the SQL version.
* **`thresholds` moved into `silver.flags`** (`n_events >= 4`, `revenue >= 250`): the limit sits next
  to the flag it defines. Feature and contract descriptions point there.
* **Identical output, proved:** the golden test (fixture + 80-customer simulator) passes, and the
  full rebuild gives the same 100,872 customer-days, 68,061 snapshots and revenue 7,725,175 in the
  dashboard check (8/8 PASS). Silver takes 3.2 s for the year.
* **Caught by the golden test:** dbplyr's DuckDB translation of `n_distinct(x)` is
  `COUNT(DISTINCT row(x))`, and `row(NULL)` is not NULL, so contact-only days counted one channel.
  `n_distinct(x, na.rm = TRUE)` gives `COUNT(DISTINCT x)`. Also: dbplyr's `sql_render()` returns its
  own class, which `glue_sql()` quotes as a string, so it is wrapped in `DBI::SQL()`. Both traps
  are in CLAUDE.md rule 0.
* Integer counts are cast with `as.integer64()` (BIGINT), because DuckDB sums integers into
  HUGEINT and the contract says BIGINT. Flags use `as.integer()`, which dbplyr writes as `TRY_CAST`
  (a boolean always casts). `arg_max()` and `isodow()` are DuckDB functions passed through as is.
* New helpers: `lake_tbl()` (a dataset as a dbplyr table, also used by quality) and
  `meta_write_sql()`.
* **Verified:** 133 expectations; full rebuild 12 s; dashboard 8/8 PASS; silver docs page renders.

## 2026-10-13 — Cleanup phase 5: gold, labels and views in dbplyr; features.csv in dplyr syntax

* **`sql/` keeps one file, the simulator.** `gold_features.sql`, `views.sql` and
  `labels_horizon.sql` are gone; `sql_preview()` (a docs helper for CTEs) too.
* **Gold is dplyr stages** (`R/21_gold.R`): `gold_daily()` (tier changes with `lag()`, running
  active-day count with `cumsum()`), `gold_aggregate()`, `gold_moments()`, `gold_population()`,
  `gold_derive()`. The leakage guard is one visible line:
  `inner_join(snapshots, daily, by = join_by(snapshot_date >= activity_date))`.
* **`config/features.csv` is dplyr:** `is_active == 1`, `moment_type %in% c(...)`,
  `na_if(x, 0)`, `%%`, `case_when(..., .default = ...)`. Each family is a dplyr template in
  `feature_families()`; the compiled code is the catalog's `code` column (was `sql`).
* **Validation reads the code.** Every `where` and `expression` is parsed as R; it names the feature
  when the code does not parse, uses `=` (SQL habit), or uses a name that does not exist at that
  point: silver columns for aggregates, calendar columns for moments, features for derived ones. It
  caught a rule that was only implicit before: a derived feature may use *every* non-derived
  feature (they are computed first) plus the derived features to its left.
* **Labels and every view are dbplyr** (`R/22_views.R`): `views_labels()` builds the censored labels
  with an inequality join (`join_by(customer_id, snapshot_date < activity_date, window_end >=
  activity_date)`); views are created from lazy tables by `view_create()`. `views_sql()` is gone,
  so `archive/shaper/` (which rendered it) no longer runs against the core — allowed by rule 10.
* **Identical output:** golden test (silver, gold, labels on both test lakes, values and types),
  the hand-computed feature and label tests, the no-leakage test, and the full rebuild (68,061
  snapshots; dashboard revenue 7,725,175, 8/8 PASS; explore app the same numbers).
* **Speed, two findings.**
  1. dbplyr spends ~90 ms per aggregate without `na.rm = TRUE` (its "missing values are always
     removed" warning check) and ~3 ms with it. Every generated aggregate now says
     `na.rm = TRUE`; results are the same because SQL skips NULLs anyway. Rendering the gold query
     went from 4.3 s to 1 s.
  2. The date range used to be part of the SQL text, so each day of a daily run re-rendered it.
     Steps now pass dates through a temp view or table (`silver_input`, `gold_snapshots` +
     `gold_silver`, `quality_input`) and `sql_once()` renders each query once per session
     (keyed by a hash of the config it depends on). Per day: silver 0.95 -> 0.54 s, a gold
     snapshot 1.8 -> 0.7 s.
  The binding check (`gold_check()`) reuses the rendered query, and on failure tests aggregates one
  by one and derived features in order on a temp view of the rest (the failure-path test went
  from ~30 s to a few). Full suite 124 s, as before the phase; full rebuild 15 s (gold 3.9 s).
* **Known limit, written down:** `customer_id` is now spelled in the R stages too, not only in the
  contracts and simulator; renaming the entity touches code. A config `entity` name would fix it.
* **Verified:** 142 expectations; docs re-rendered from scratch (freeze cleared); dashboard 8/8
  PASS; explore app driven with `shiny::testServer`.

## 2026-10-13 — `config/domain.yml`: what is analysed, apart from the machinery

* **Decision (user):** the entity becomes a config setting, kept separately, for a particular event
  analysis. Read as: everything specific to one analysis moves out of `config.yml` into
  `config/domain.yml` — `entity: customer_id`, `tiers`, `calendar_file`, `silver:` (what events
  mean for the day) and `features:` (spec file and groups). `config.yml` keeps the machinery
  (paths, period, pipeline, quality, snapshots, labels, dashboard, explore) and names the domain
  with `domain_file:`. `cfg_load()` merges the two, so `cfg$entity`, `cfg$silver`, ... are unchanged
  for the code. Another business or event analysis = another domain file.
* **The steps no longer spell the entity.** Silver, gold, labels and the explore app use
  `cfg$entity` (`!!rlang::sym()`, `all_of()`, `join_by(!!entity, ...)`); `explore.id` is gone (the
  scatter is per entity). A test fails if `customer_id` appears in the code of those files.
  Still `customer_id`: the contracts (YAML column names), the simulator SQL and the fixture —
  renaming the entity means renaming those columns too, documented in docs/90 and the skill.
* **Verified:** 143 expectations (golden unchanged); the setup message shows the entity.

## 2026-10-13 — Cleanup phase 6a: the modelling base and segments (step 31)

* **RD_churn joins the lake (user).** Its data science is ported onto the lake's grain (entity ×
  snapshot from `training_table`), cleaned, in sub-steps 6a–6f. RD_churn itself is untouched; code
  comments name what came from where.
* **Not ported: RD_churn's recency adjustment.** It corrects visit-level scores for the quiet days
  between a visit and the decision date. The lake scores on snapshot dates, where
  `days_since_last_active` is already a feature, so there is nothing to correct.
* **New dependencies** (CLAUDE.md rule 9): rsample, recipes, parsnip, workflows, tune, dials,
  yardstick, tidyclust, cluster, withr for model seeds; glmnet and ranger engines; sf and leaflet
  for the map. Installed into renv; `renv.lock` records each one when code first uses it.
  `models_attach()` loads them only for model work (one spelled-out `library()` per package, so
  renv's scan sees them); `R/setup.R` stays fast.
* **Training is a script, applying is a pipeline step.** `scripts/31_segments.R` trains and saves
  `data/models/segments.rds` (+ a row in `data/_meta/models.csv`), then assigns every snapshot.
  `step_segments` (now in `pipeline.steps`) assigns each new snapshot and is `skipped` while no
  model exists. A lake rebuild keeps `data/models/`. Test and docs lakes get their own models
  folder (`paths.models`).
* **The split is counted backwards** from the last snapshot with an observed label: holdout, a
  one-horizon gap, calibration, a gap, then train (RD_churn's `make_split()` idea), so it fits any
  period without editing dates. Settings: `models.split` in `config/domain.yml`.
* **Segments:** log(1 + x) of long-tailed features, z-scores, k-means (`tidyclust`, 25 starts,
  seeded); k by the average silhouette over `k_range` on a sample; fitted on the latest 8 snapshots;
  every snapshot assigned to the nearest centre, so ids are stable over time. Names come from the
  data: the two features furthest from average. On the default lake: k = 3, and without seeing any
  label the segments separate 30-day churn (demo lake: 1%, 17%, 85%). Output: lake
  `gold/segments/`, contract `segments.yml`, optional view `segments`.
* `model_write()` casts each column to its contract type (R has no BIGINT, so ids came back as
  DOUBLE).
* **Verified:** segments tests (skip until trained, every snapshot assigned, reproducible, split
  gaps); docs page 31 renders.

## 2026-10-13 — Cleanup phase 6b: the churn model (step 32)

* **Ported from RD_churn 03** onto the lake: label `churned_30d`, predictors = every gold feature
  (minus `models.churn.exclude`); glmnet logistic regression tuned over penalty × mixture on CV
  folds grouped by entity, the one-standard-error rule, refit on train, Platt scaling on the
  calibration window, evaluation on the holdout; tier case weights; cluster bootstrap of the
  coefficients; contact economics. New: a ranger random forest on the same recipe as the
  comparison model. Helpers ported to `R/30_model_metrics.R` (yardstick for AUC, purrr, no globals).
* **Recipe change from RD_churn:** a missing `days_since_*` means "never happened" in the lake, so
  `step_indicate_na()` keeps it as a 0/1 column before median imputation. Step order matters:
  `step_log()` before `step_zv()` — in a small CV fold a named column can be constant, and
  `step_zv()` would drop it before `step_log()` looks for it (found by the test lake).
* **Economics value is a dplyr expression in config:** `revenue_lifetime / (tenure_days + 1) * 90`.
  RD_churn's recent revenue (`revenue_90d`) made every threshold lose money here: likely churners
  have usually stopped buying already. When no threshold is profitable the bundle says NA.
* **Real lake:** holdout AUC 0.974 (forest 0.980), calibration slope 1.11, 28 non-zero
  coefficients, best contact threshold p >= 0.84; training 113 s.
* **Three traps found and fixed, each with a test:**
  1. *Not reproducible:* DuckDB returns rows in no fixed order, so CV folds changed between
     trainings. Model frames are sorted (`arrange(snapshot_date, <entity>)`), and training seeds
     once at its start (`withr::local_seed`) for tune's internal draws too.
  2. *41 MB model files:* a fitted workflow keeps its training rows (the mold), the recipe
     template, and — via `~case_wt` and every recipe step's quosures — the environment of the
     function that built it, with all its data frames. `model_trim()` empties the copies; recipes are
     built in small functions that hold only a zero-row template. Now 1 MB; tests check predictions
     are identical after trimming.
  3. *Masked functions:* `models_attach()` put recipes and scales in front of the core, so
     `recipes::fixed()` and `scales::discard()` replaced `stringr::fixed()` and `purrr::discard()`
     mid-session (features tests failed after the churn tests). The modelling packages are now
     attached behind the core (`library(..., pos = <end>)`); a test checks the core names win.
* **Tests:** a model lake (`model_cfg()`: 8 months, 200 customers, tiny tuning grid) trained once per
  test file. 182 expectations pass.

## 2026-10-13 — Cleanup phase 6c: scores, reasons and monitoring (step 34)
* **Pipeline step `scores`** (after `segments` in `pipeline.steps`): applies `data/models/churn.rds` to
  every snapshot of the range and writes `gold/scores` (contract `scores.yml`): `p_churn`
  (Platt-calibrated), `expected_gain` (p × uplift × value − cost, the step-32 economics per row),
  `contact` (p reaches the holdout's most profitable threshold; never when none is profitable) and
  `reason_1..3`. Skipped until a churn model exists, like `segments`; view `scores` when present.
  `scripts/34_scores.R` scores the whole history after a retrain and writes the monitoring.
* **Reasons are exact, not approximations (RD_churn 05's `explain_linear`):** contribution =
  coefficient × baked value (z-score, so relative to an average training row); terms are summed back
  to their feature (`na_ind_<f>`, dummies `<f>_<level>`); the top positive ones are the reasons.
  Every rebuilt probability must equal `predict()` or the step stops; this also proves the sign flip
  (glmnet models "retained"). No SHAP/DALEX dependency needed for a linear model.
* **Monitoring (RD_churn 04), `scores_monitor()` → `data/_meta/monitoring.csv`:** per snapshot the
  score PSI against the training window's scores, the most drifted feature, and once labels are
  observed the actual rate and AUC. The status (stable / watch / act at 0.10 / 0.25) follows the
  **score** PSI only: a feature can drift for good reasons without moving the risk (the demo's
  closed cohort ages, so `tenure_days` always does). Features the calendar moves for everyone on the
  same date (`models.scores.drift.skip`: group `moments`, `days_since_last_contact` — campaigns
  contact everyone on one day) are left out: any one date differs from the pooled window.
* **PSI change:** a missing value is now a bin of its own (was dropped; an all-missing snapshot gave
  NaN). A "never happened" share can drift too.
* **Two fixes found by scoring new rows:** (1) the churn recipe required every training-frame column
  at `bake()` (y, value, set): `update_role_requirements("NA", bake = FALSE)`; the model was
  retrained (identical metrics). (2) parsnip attached glmnet on first prediction, and its Matrix
  masked `tidyr::expand()`, `pack()`, `unpack()`: `models_attach()` now attaches Matrix, glmnet and
  ranger behind the core too; the masking test covers tidyr.
* **Real lake:** 68 061 rows scored; scores stable mid-year, "act" in January–February (few
  customers yet) and "watch" from autumn as tenure drifts; observed AUC per snapshot 0.93–0.97.
* **Docs:** `docs/34_scores.qmd` (a customer's reasons, reason counts, drift and calibration charts,
  what to do when). Tests in `test-churn.R` (shares its trained lake). 194 expectations pass.

## 2026-10-13 — Cleanup phase 6d: the revenue regression (step 33)
* **New (RD_churn had no regression):** `revenue_next_30d` from `training_table`, every gold feature
  as predictor; glmnet linear regression on `log(1 + revenue)`, same split, recipe and grouped-CV
  one-SE tuning as churn. Both now come from `R/30_model_base.R` (`model_recipe()`,
  `model_predictors()`, `model_tune_glmnet()`); the retrained churn model is identical
  (holdout AUC 0.974, 28 coefficients, threshold 0.84).
* **Back to money with a smearing factor** fitted on the calibration window (total actual / total
  `expm1(pred)`): a log model predicts a median-like value, far below the mean of a long tail (×2.1
  on the docs lake). The calibration window has bias 0 by construction (a test checks it).
* **Two models to beat:** a ranger forest (same recipe, its own smearing; *not saved*: hundreds of
  trees on every training row, and it only competes) and the naive forecast `revenue_30d`
  (`models.revenue.baseline`). Metrics per model × window: rmse, mae, R², bias of the total,
  Spearman, capture of the top 10% (`reg_metrics()`).
* **Real lake holdout:** glmnet R² 0.50, RMSE 675, bias −3%; forest 0.44 / 714 / −23%; baseline
  0.32 / 785 / −7%. The 500-customer docs lake ranks the forest first (0.55 vs 0.45), so the page
  states whichever wins, not a fixed claim.
* **Pipeline step `revenue`** (before `scores`): writes `gold/revenue` (`predicted_revenue`, contract
  `revenue.yml`, view `revenue`), skipped until `data/models/revenue.rds` exists (0.2 MB).
  `p_churn × predicted_revenue` gives value at risk; the step-32 economics still use their config
  expression (switching them to the forecast is a later choice).
* **Config:** `models.revenue` in `domain.yml`; its `log` list reuses churn's through a YAML anchor
  (`&long_tails`).

## 2026-10-14 — Cleanup phase 6e: the campaign event study (step 35)
* **Ported from RD_churn 07** onto the lake's own data: the campaign's dates from
  `config/calendar.csv`, contacts and responses from bronze events (`campaign_id`), KPIs from silver
  `customer_day`. PRE (two halves) | ACTION | POST; the study population is every entity active in
  PRE (the same rule for all groups, against survivorship bias); KPIs per day with a scaffold
  (zeros for inactive entities); difference-in-differences with a bootstrap over entities.
* **Two comparisons instead of RD_churn's one:** *contacted vs not contacted* (intent to treat: the
  effect of sending; fair because the simulator draws contacts at random, `contact_share`) and
  *responded vs not contacted* (participants; self-selected). A **placebo** (PRE late − PRE early)
  checks the parallel-trends assumption for each.
* **Not ported:** RD_churn's k-means of reaction types; the effect by step-31 behaviour segment
  (on the last snapshot before the campaign) answers "for whom" with segments the lake already has.
  Segments with fewer than `min_entities` per arm are dropped; an empty arm gives NA, not an error.
* **An analysis, not a pipeline step:** nothing is written to the lake; `scripts/35_campaign.R`
  writes `data/_meta/campaign_effects.csv`. Everything (campaign, events, KPIs as dplyr
  expressions, windows, bootstrap) is in `models.campaign` of `domain.yml`. Seeded.
* **Real lake (Black week, c06):** responders +0.17 active days per day during ACTION (+66%), POST
  and placebo ≈ 0 — the simulator's boost, recovered; sending the campaign +0.027 (+12%). Revenue
  intervals are wide.
* **Test lake:** 200 customers detect no effect reliably at the default boost, so `test-campaign.R`
  raises `response_boost` to 3 and `p_response` to 0.5 for its lake; it checks groups against the
  events, the scaffold by hand, the effect, the placebo, and reproducibility.

## 2026-10-14 — Cleanup phase 6f: locations (step 36)
* **The simulator gains stores.** `config/locations.csv` (store_id, store_name, city, lat, lon) lists
  8 stores in 7 Polish cities; its `sim_weight` (share of customers) and `sim_activity` (scales a
  store's customers' activity) columns are read by the simulator only. Each customer draws a home
  store with `hash()` (rule 7); `away_share` (0.05, `config.yml`) of its own events happen at
  another store. Our `campaign_contact` events carry no store (NULL).
* **A new event column, `store_id`,** in the `events` contract (nullable) and, through silver
  `last: store_eod` (the store of the day's last event that has one), in `customer_day`. A day with
  only our contact has a NULL `store_eod`.
* **Feature `store`** (a tenth group, `location`): `last_value` of `store_eod` over non-NULL days, so
  a contact-only day never moves a customer. A text feature, like `engagement_segment`, so the
  hand-computed numeric test excludes it and a test of its own checks the fixture (101 s01, 102
  moved to s03, 103 stays s02 after a contact-only day).
* **Golden outputs regenerated** (`tests/make_golden.R`): the fixture CSV and both lakes now have
  `store_id`; the simulator draws one more hash per customer and per event, so simulated
  customer_day, features and labels shift slightly. An intended change, as this entry records.
* **Step 36 is an analysis, not a pipeline step** (like step 35): `R/36_locations.R` joins the view
  `locations` (registered by `views_register()` when `locations_file` is set) to the `store`
  feature and summarises each store or city and snapshot: customers, active share, revenue, and
  mean churn score, number to contact, predicted revenue and revenue at risk when steps 34 and 33
  have run (`locations_measures()` checks what the lake holds). `scripts/36_locations.R` writes
  `data/_meta/locations.csv`; `locations_map()` draws a leaflet bubble map via `sf`. Ported and
  cleaned from RD_churn 06_location_map.
* **Dependencies:** sf and leaflet were approved in the phase 6 entry; `renv.lock` now pins them
  and their dependencies (classInt, e1071, s2, units, wk, terra, raster, sp, leaflet.providers, png,
  proxy), plus ranger, which step 33 used but had not been snapshotted.
* **Docs fix found on the way:** `docs/21_gold.qmd` still called `gold_daily()` without its
  `entity` argument (added in ab6e8e7); `freeze: auto` had hidden the failure until the page
  re-rendered.

## 2026-10-14 — Cleanup phase 7a: the explore app gets chosen dimensions, a trend and model measures
* **What is explored moves to `config/domain.yml` `explore:`** (dimensions, derived dimensions,
  measures, scatter axes): it names domain columns. The machinery (port, top_n, trend_members,
  max_points) stays in `config.yml`; `cfg_load()`'s `modifyList()` merges the two blocks.
* **The app's table is `explore_data()`**, no longer `training_table`: features left-joined to tiers,
  labels, segments, scores, revenue and locations *when those views exist*, so every snapshot can be
  explored (the last 30 days have no labels yet; their churn rate is NA) and model measures appear
  once a model is trained. A dimension or measure whose columns are missing is not offered.
* **The user picks and orders the dimensions** (a selectize input); the entity is always the last
  level (`explore_hierarchy()`). `drill()`, `explore_points()` now take the hierarchy as an argument.
* **Derived dimensions** are dplyr expressions in config: `risk_band` from `p_churn` (0.2 / 0.5).
* **Trend panel** (`explore_trend()`): one measure over all snapshots for the context (dashed) and
  its top members; clicking a line drills into that member, like a bar.
* **Clickable breadcrumb** replaces the "Up" button: a link per depth sets `input$crumb`.
* Checked with the test suite (`test-explore.R`: hierarchy, measure filtering, trend adds up, DuckDB
  = R, `explore_data()` on a simulated lake), a `testServer` run of the server chunk, and once in
  Chrome (drill by trend line, breadcrumb back to All, no console errors). Chrome reaches the app on
  `127.0.0.1`, not `localhost` (IPv6 first); `quarto_serve` listens on IPv4 only.

## 2026-10-14 — Cleanup phase 7b: the models report (step 42)
* **`dashboards/reports/models.qmd`**, a static, self-contained HTML report of steps 31–36: model
  register, churn model card and diagnostics (calibration, gain, profit by threshold, bootstrap
  drivers), monitoring, segment profiles, revenue against its baselines, the campaign effect and a
  map of risk per city. It only *reads* what the 3x scripts saved (`data/models/*.rds`,
  `data/_meta/*.csv`) and the lake's views; it trains nothing. A missing model gives a sentence
  naming the script to run, not an error, so the report renders on a lake without models.
* **Numbered 42** (presentation stage), next to 40 dashboard and 41 explore; no `R/42_*.R` file:
  the report is plain ggplot2 + kable over existing functions (`calibration_bins()`,
  `gain_curve()`, `locations_summary()`, `locations_map()`). The plan's `scripts/12_present.R`
  name came from the old numbering.
* **`scripts/42_report.R` checks the file**, like `40_dashboard.R` does: render succeeds, every
  `##` section of the .qmd is in the HTML, no "not available" sentence for a model that exists, no
  entity column in any table (aggregates only in a file that is emailed), size under
  `dashboard.max_html_mb` (1.7 MB on the real lake, leaflet included).
* ggplot2 and leaflet are already approved for dashboards and step 36; no new dependency.
* Helpers in a knitr document must not shadow base functions knitr calls: a helper named
  `missing()` broke the render (knitr calls `missing(options)`).

## 2026-10-14 — Cleanup phase 7c–d: docs per step, PLAN.md r7, CLAUDE.md
* **The start page lists every step** (31–36 and 42 were missing) and a table of what each step
  reads, writes and checks, **parsed from the headers of `R/NN_*.R`**, so it cannot drift from the
  code. Six headers gained the `Checks:` line they lacked (22, 30, 32, 35, 36, 41). The table is
  emitted as escaped HTML: in markdown, `<kind>` vanished as a tag and `cfg$paths$landing` turned
  into a formula.
* **No new pages for 22 views and 30 model base:** views are explained on the gold page (labels),
  the model base on the churn page; a page per *stage* where a step is small keeps the site short.
* **The whole site re-rendered from an empty `_freeze/`** (13 pages), so no page is stale.
* **PLAN.md revision 7** (its history already had r5 and r6 for Shaper; the cleanup plan's "rev 5"
  is this one): describes the lake as built (dbplyr, numbered steps, domain.yml, 10 groups, stores),
  the data-science and presentation steps, the layout and the growth catalog, replacing the r4
  text (SQL files, nine groups, "a model" as a non-goal).
* **CLAUDE.md:** where model settings, explorer config, trained models, the 3x outputs and the
  report live; how to verify the report and open the app (`127.0.0.1`); the suite takes about five
  minutes now (250 expectations, model tests included), not two.
