# HANDOFF.md — Phase 2 plan for steps 2–12 (Sonnet, with Haiku for mechanical sub-tasks)

> **Phase 2 is complete.** This file is the plan that produced it, kept for the record. What comes
> next lives in `ROADMAP.md`; every decision made along the way is in `progress.md`.

Written 2026-09-16 after step 1 by the model that wrote `R/utils_*.R`. This file does not replace
`docs/00_architecture_plan.qmd` (still authoritative) or `CLAUDE.md` (still the rules). It adds what
step 1 learned, the exact order of work, review gates, and the skills to build along the way.

## 0. State at handoff

**Updated 2026-09-17 — steps 0–7 done and green** (198 expectations, suite ≈ 5 min). Steps 4–7 added SCD2, the feature
spec engine (full + daily), player_state with a T−1 snapshot, `R/10_pipeline.R` runners, docs 04–05, skill
`rd-add-feature`. Earlier: lake plumbing
(`R/utils_*.R`, `sql/lake_*.sql`), simulator + bronze ingest + batch log (`R/02`, `R/03`,
`sql/simulator_hourly.sql`, `sql/bronze_batch.sql`), contracts (`R/08_quality_checks.R`), silver
player_day (`R/04`, `sql/silver_player_day.sql`, filled contract), docs `01_bronze.qmd` and
`02_silver.qmd`, skills `rd-implement-step`, `rd-onboard-source` (draft), `rd-add-silver-column`.
**Step 8 done 2026-09-17** (forward features + right-censored churn labels, class C spec rows, consumer view, `docs/03_gold.qmd`).
**Step 9 done 2026-09-17** (reconciliation: `R/09_reconcile.R`, `scripts/run_reconcile.R` exit 0/3/1, docs 05 section).
**Step 10 done 2026-09-17** (run log for every runner step, `run_sanity_checks()`, `docs/07_runbook.qmd`, skill `rd-operate`).
**Step 11 done 2026-09-17** (connector config/T-SQL/tests; ODBC path tested for real via the DuckDB ODBC driver).
**Step 12 done 2026-09-17 — Phase 2 complete.** 319 tests green; `quarto render docs/` clean; feature catalog written by both runners.
Remaining optional work is listed at the end of `progress.md`. Details of every decision: `progress.md`.

No stubs left: every `R/`, `sql/`, `scripts/`, `tests/` and `docs/` file is implemented.
Trap 8 is fully resolved (VIP order and label horizons both come from config).

## 1. Model assignment and review gates

| Steps | Model | Why |
|---|---|---|
| 0 (plan heading fix), 2–6, 8–11 | Sonnet | well-specified, tests define success |
| 7 | Sonnet, then **review gate** | only step with a correctness argument (state carry) |
| 12 | Sonnet; Haiku may draft contract YAML, README, catalog table | mechanical parts |

Review gates (user or Opus/Fable): after step 3 (silver is what every later step reads), after
step 7 (run `Rscript scripts/run_tests.R` and read `test-incremental.R` yourself), after step 12.

Rule for the cheaper model, added to the CLAUDE.md protocol: **before ticking a step, paste the
`run_tests.R` summary line into `progress.md` and list every file you created or changed.**

## 2. Traps found in step 1 — read before writing code

1. **duckplyr runs on its own DuckDB instance.** `lake_read()` relations do not see temp tables or
   views on `con`. Inside SQL templates read the lake with `read_parquet({glob}, hive_partitioning = true)`
   and get `{glob}` from `lake_glob(cfg, dataset)` (add this 2-line helper to `utils_lake.R` in step 2:
   `file.path(lake_path(cfg, dataset), "year=*", "month=*", "*.parquet")`, or `lake_whole_file()` for
   whole datasets). Use `lake_read()` for R-side inspection, docs and tests only.
2. **glue evaluates braces in SQL comments.** No literal `{...}` in any `sql/*.sql` comment.
3. **`sql_template()` forces its arguments** (`glue_data_sql(list(...))`). Pass values, not expressions
   that need the caller's frame. Identifiers as `` {`col`} `` or `` {`cols`*} ``; raw fragments as
   `DBI::SQL(...)`; dates/numbers as plain values.
4. **Family templates (`sql/families/*.sql`) are expression fragments**, not statements. Their `{src}`,
   `{trigger}` are column names → they must be written as `` {`src`} ``, otherwise glue_sql quotes them
   as string literals. `{h}` must be an integer, `{name}` a backticked identifier.
5. **Bronze must not delete old day files** (append-only, two batches may coexist). Add
   `replace = TRUE` to `lake_write_days()`; bronze passes `replace = FALSE`. The run id in the file
   name already makes the second file unique.
6. **Meta logs are appended only from the main process** (they rewrite one file). furrr workers return
   their batch rows; the caller appends once.
7. **Quarto pages** start with `here::i_am("docs/<page>.qmd")` before `source(here::here("R","00_setup.R"))`.
8. **Two config rules already broken in pre-written SQL** — fix them in their steps: the VIP sort-order
   `CASE` in `silver_player_day.sql` must be generated from `cfg$vip_sort_order` (step 3); the
   30/60/90 label columns and the `30d_after` sums in `gold_forward.sql` must be generated from
   `cfg$labels` (step 8).
9. `run_sql(..., step = "name")` is the logging hook; use it for every write so the run log (step 10)
   gets rows and seconds for free (`attr(res, "seconds")` exists only on `fetch = FALSE` results).
10. **Status after steps 2–3 (2026-09-16):** traps 1, 5, 6, 8 (VIP part) are implemented — `lake_scan()`, `replace = FALSE`,
   `bronze_ingest_range()`, `sql_case_map()`. Use `sql_preview_cte()` + a `-- @final` marker in every new template.
   testthat runs in edition 2: no `ignore_attr`, no `skip_on_cran()`. Test suite ≈ 100 s.

## 3. Step-by-step plan

### Step 0 — fix plan numbering (5 minutes)
In `docs/00_architecture_plan.qmd` change `# Column contracts` to `## Column contracts` and its three
`##` children to `###`. After that every §-reference inside the plan and in `CLAUDE.md` matches the
rendered numbering (§3.5 contracts, §4.3 lookback rule, §5.3 bloom, §7.3 families, §11 order, §13
verification). Note it in `progress.md`.

### Step 2 — simulator, bronze ingest, batch log
- `sql/simulator_hourly.sql` (new; CLAUDE.md rule 5): `generate_series` of players × hours in
  `[date_from, date_to]`; profile = `player_id % n_profiles` mapped to `cfg$source$simulator$profiles`;
  every draw = `(hash(int_global_id_gosc, hazard_ts, 'draw_name') % 1000000) / 1000000.0`; the
  `returner` profile is inactive for `returner_gap_days` after its 30th day (edge-case test 1 needs a
  gap > W_MAX); `pierwszy_holding = 1` on the first active hour ever; VIP status monotone non-decreasing
  with rare hash-triggered promotions. Output = bronze contract minus technical columns.
- `source_fetch_hourly_simulator()` runs that SQL on a connection passed in (workers open their own) and
  returns a tibble. Keep the plan's tibble interface.
- `bronze_ingest_day(con, cfg, day, force)`: batch-log check → fetch → register tibble →
  `lake_write_days(..., dataset = "bronze", replace = FALSE, sort_by = c("int_global_id_gosc","hazard_ts"))`
  → return the batch-log row. `bronze_ingest_month()` = loop over days with its own `lake_connect()`;
  returns rows; caller appends.
- Pull `contract_check(con, relation_sql, contract_name, cfg)` forward from step 3 into this step: the
  bronze contract exists and the "shape" test needs it. Reuse the meta-log YAML format (`columns:
  {type, nullable, min, max, allowed}`, `key:`). Violations → `rd_contract_error` listing all of them.
- Fixture: `fixture_lake()` in `helper-fixture.R` builds bronze (200 players, `Sys.Date() - 240`) once
  per test session into `withr::local_tempdir(.local_envir = testthat::teardown_env())` and caches the
  cfg in a helper environment. Later steps extend it to silver/gold (`fixture_build_full()`).
- Tests: same day twice without force → 1 file, 1 log row, second call returns `status = "skipped"`;
  with force → 2 files, both logged; bronze passes `contract_check`; determinism: two fetches of the
  same day are identical.
- Docs: replace the synthetic frame in `01_bronze.qmd` with simulator output; inspect a batch.

### Step 3 — silver player_day  (review gate after)
- Finish `sql/silver_player_day.sql`: `{bronze_glob}` from `lake_glob()`; replace both hard-coded VIP
  `CASE`s with `{vip_to_sorter}` / `{sorter_to_vip}` built by a helper `sql_case_map(con, col, mapping)`
  in `utils_duckdb.R` from `cfg$vip_sort_order`; thresholds from `cfg$thresholds`.
- `silver_build_player_day(con, cfg, days)` → `lake_write_days()` (bloom applies automatically) →
  `contract_check()`. Fill `config/contracts/silver_player_day.yml` from `DESCRIBE` of the query
  (Haiku-able), key unique.
- Tests: dedup (ingest day twice with force → silver identical, `silver_rows < bronze_rows`); contract;
  ratios `0/0 → 0`.
- Docs `02_silver.qmd`: the six responsibilities as six `collect()`s (one per CTE — expose them by
  running the template up to a CTE name), and the bloom-filter volume check (`parquet_metadata` on one
  real day file) that plan §5.3 requires.
- **Write skill `rd-add-silver-column`** (§4 below).

### Step 4 — silver SCD2
- `sql/silver_vip_scd2.sql`: from silver ordered by date per player, `LAG(status_vip_eod)` to flag
  changes, `LEAD(hazard_date) - 1 day` for `valid_to` (NULL when open). `lake_write_whole()`.
- Test: per player, intervals = changes + 1; no overlaps; open interval per player exactly one.

### Step 5 — spec engine, class A, full mode
- Complete `spec_validate()` (source column exists in silver or an earlier row; `direction = after`
  only for rolling_*; `lag h ≤ W_MAX`; duplicate names after `{h}` expansion; `denominator` parsed as a
  DuckDB expression over known columns).
- `sql/gold_input_frame.sql` full mode: players × `generate_series(first_visit_date, max_date)` LEFT JOIN
  silver, numeric columns COALESCEd to 0, `is_active`. Register as `TEMP VIEW feat_input` on `con`.
- **Assemble layered CTEs, not one SELECT**: assign each spec row a level = 1 + max level of the
  features it references (silver columns are level 0). `WITH l0 AS (SELECT * FROM feat_input), l1 AS
  (SELECT *, <level-1 exprs> FROM l0 WINDOW w AS (...)), l2 AS ...`. This makes `rolling_avg`'s use of
  `days_since_first_visit`, and `frequency_ratio` over earlier features, work without relying on
  same-SELECT alias resolution. Final SELECT keeps `is_active = 1`.
- Emitters read `sql/families/<family>.sql` with `glue_data_sql` (trap 4).
- Test: `tests/testthat/fixtures/three_players.csv` (hand-computed, ≤ 40 rows, spanning a month
  boundary and a gap > 7 days) with expected `lag`, `rolling_sum`, `rolling_avg` (tenure-capped),
  `rolling_avg_active`, `rolling_count` values.

### Step 6 — class B full mode, state, full rebuild end to end
- Emitters: `cumulative`, `counter_since_event`, `recency_prev_visit`, `frequency_ratio`, `event_flag`
  per plan §7.3. `sql/gold_state_from_backward.sql`: last row per player (`QUALIFY`) mapped to the
  §3.5 state columns; the `*_event_date__<trigger>` columns come from `attr(spec, "event_triggers")`.
- `gold_build_backward_full()` with the optional hash-bucket loop; `run_full_rebuild.R` complete.
- Fill `config/contracts/gold_player_state.yml`; add `gold_backward` contract file (columns generated
  from the spec, so the contract check for backward validates key + types of silver columns only).
- Test: extend the three-player fixture with `ltv_*`, `visit_seq_period`, `days_since_*`;
  `Rscript scripts/run_full_rebuild.R` on the fixture cfg exits 0.

### Step 7 — daily mode, run_daily, edge cases  (review gate after)
- Input frame daily mode: silver `[T − W_MAX, T]` for touched players UNION the state anchor row at
  `_state_as_of` (carrying `*_incl` totals, `last_visit_date`, `last_status_vip_eod`, `*_event_date__*`),
  then densified. Class-B daily emitters read the anchor via `first_value(...) OVER w`.
- `gold_build_state(mode = "daily")` = old state for untouched players UNION state derived from the
  gold backward rows of T (never incremented in place — plan §4.3 edge case 4).
- `run_daily.R`: the 8 steps, the refuse-to-skip check, structured result, exit codes.
- Tests: the 5 edge cases of §4.3 by name, and the equality test (full over `[S,E]` == full over
  `[S,E−10]` + 10 daily runs, all columns, `1e-9` tolerance).
- **Write skill `rd-add-feature`** (draft after step 5, finalise here).

### Step 8 — forward features and labels
- Parameterise `gold_forward.sql`: `{label_cols}` generated from `cfg$labels$horizons_days`; add config
  key `labels.after_horizons_days: [30]` for the `*_{h}d_after` sums; `{h_max}` already exists.
- `gold_build_forward()`: full = all days; daily = `forward_open_days()`, one `lake_write_days()` call
  for the 91 days. Fill `gold_features_forward.yml`.
- Tests per plan §9 (`test-labels.R`): censoring, final-flag timing, daily rewrite leaves final rows
  byte-identical.

### Step 9 — reconciliation
`reconcile_sample()` per §4.4 (hash bucket, full-path SQL over `[D−120, D−1]`, anti-join excluding
`label_final_flag = 0`); `run_reconcile.R` exits 1 on DRIFT. Test injects a state edit.

### Step 10 — quality checks and run log
`run_sanity_checks()`; both runners log every step through `meta_log_append(con, cfg, "runs", ...)`
using `attr(res, "seconds")` from `run_sql()`. Failure mid-run logs `status = "failed"` for that step
then aborts. **Write skill `rd-operate`.**

### Step 11 — MSSQL connector
Code exists; add `sql/source_fact_hourly.sql` review, a test that the SQL has exactly two `?`
placeholders, and a `mssql_connect()` test with `cfg$source$mssql$driver` missing → clear error.
The machine has only the legacy "SQL Server" ODBC driver; the config default ("ODBC Driver 18 for
SQL Server") stays, documented in `07_runbook.qmd`. **Write skill `rd-onboard-source`.**

### Step 12 — docs, catalog, README
Fill `02`–`07` (`03_gold`, `04_feature_spec_pattern` with the four worked examples and one 3-player
hand example per family, `05_incremental_logic` absorbing the findings from `progress.md`,
`06_skills_inventory` from plan §12, `07_runbook` with a "Known traps" section = §2 of this file).
`feature_catalog_write()`; README status; `quarto render docs/` clean. Then the **skills pass** (§4).

## 4. Skills to build (`.claude/skills/<name>/SKILL.md`)

Format: YAML frontmatter (`name`, `description` = when to use it), then sections **When**, **Inputs**,
**Steps**, **Verify**, **Traps**. Derive each skill from its triad — the test file, the doc page and
the function signatures — by answering: what does the user edit, in which order, what command proves it
worked, and what forces a full rebuild.

| skill | write at | derived from | must cover |
|---|---|---|---|
| `rd-implement-step` | now (step 0) | `CLAUDE.md`, §2 of this file | the loop: read plan §, implement, `run_tests.R`, paste summary, tick, doc paragraph; the 9 traps |
| `rd-add-silver-column` | step 3 | `silver_player_day.sql`, `silver_player_day.yml`, `02_silver.qmd`, `test-silver-dedup.R` | which CTE gets the column (hourly flag vs day aggregate vs ratio), threshold goes to config, contract row, test, doc `collect()`, full rebuild required |
| `rd-add-feature` | steps 5→7 | `feature_spec.csv`, `spec_validate()`, `04_feature_spec_pattern.qmd`, `test-feature-engine.R` | choosing the family by the class table (§4.3), filling the row, `{h}` rule, when a new `event_trigger` adds a state column (full rebuild), when W_MAX grows, adding a 3-player expectation, catalog refresh |
| `rd-onboard-source` | steps 2 + 11 | `bronze_fact_hourly.yml`, `source_fetch_hourly()`, `sql/source_fact_hourly.sql`, simulator | mapping a new source to the bronze contract, `source.kind`, credentials via env vars, adding a simulator profile so tests cover the new behaviour, first full rebuild |
| `rd-operate` | step 10 | `run_*.R`, `meta_runs.yml`, `07_runbook.qmd` | daily run, catch-up loop, reading `runs.parquet`, DRIFT → full rebuild, exit codes |

## 5. Documentation hygiene for the reader

- `progress.md` stays append-only and terse; at step 12 its findings are rewritten as prose in
  `05_incremental_logic.qmd` and `07_runbook.qmd` (the reader's versions).
- Every doc page: ≥ 60 % prose, every function introduced with one paragraph and one `collect()`.
- README gets a "Status" line updated at every gate.

## 6. Prompt to paste for the next model

```
Read CLAUDE.md, HANDOFF.md and docs/00_architecture_plan.qmd. Do HANDOFF step 0, then plan step 2.
Follow the rd-implement-step protocol: tests green via Rscript scripts/run_tests.R, paste the summary
line and the list of changed files into progress.md, tick the box, add the doc paragraph. Stop after
step 3 and report.
```
Then: "Continue with steps 4–7, stop after 7 and report." Then: "Continue with steps 8–12."
