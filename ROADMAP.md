# ROADMAP.md — where this goes next

Phase 2 (build the pipeline) is complete: `HANDOFF.md` describes it, `progress.md` records every
decision. This file is the plan for what comes after, written 2026-09-17 against a lake that is
green on simulated data and untried on real data.

Each item says **why**, **what to touch**, **how you know it worked**, and a rough size. Phases are
ordered by value: 3A makes it real, 3B makes it useful, 3C keeps it alive. 3D–3F are optional.

The working protocol stays the same as Phase 2 and is in `.claude/skills/rd-implement-step`:
one step at a time, tests green before the next, every deviation written into `progress.md`.
Steps marked **review** are worth reading yourself before moving on.

---

## Phase 3A — go live on real data

The pipeline has never seen a real row. Nothing else matters until it has.

**3A.1 Install Microsoft ODBC Driver 18 and connect.** The only untested code path is the T-SQL.
*Touch:* install the driver; fill `source.mssql` (server, database, schema, table, auth) in
`config/pipeline_config.yml`; credentials via Windows auth or `RD_MSSQL_UID`/`RD_MSSQL_PWD`.
*Done when:* the smoke test in `docs/07_runbook.qmd` § Connecting to SQL Server returns rows for one
closed day and `source_fetch_hourly()` does not complain about columns. *Size:* an hour, mostly
waiting for access. *Skill:* `rd-onboard-source`.

**3A.2 Reconcile the real schema with the bronze contract.** Real tables rarely match a contract
written from a specification. *Touch:* `config/contracts/bronze_fact_hourly.yml`,
`sql/source_fact_hourly.sql`, and `config/pipeline_config.yml` → `vip_sort_order` if the real status
codes differ. *Done when:* one ingested day passes `contract_check()` with zero violations.
*Watch for:* extra VIP codes, NULLs where the contract says not-null, `id_rg_gosc` semantics,
hazard-day boundaries that differ from the assumption `hazard_ts = doba_hazardowa + godzina24`.
*Size:* half a day to a week, entirely dependent on data quality. **review**

**3A.3 First real full rebuild, sized honestly.** *Touch:* `period.start` (how much history is
worth loading), `engine.memory_limit`, `parallel.ingest_workers` (the MSSQL connection budget).
*Done when:* `Rscript scripts/run_full_rebuild.R` exits 0, sanity checks pass, and the run log
timings are recorded in `progress.md` for comparison later. *Watch for:* the source query timing out
on a month-sized batch — if so, ingest by week. *Size:* a day, mostly runtime.

**3A.4 Schedule the daily run and the monthly reconciliation.** *Touch:* Task Scheduler (or cron),
plus somewhere for the output: `logs/daily.log`. *Done when:* three consecutive mornings run
unattended, and `meta_log_read(con, cfg, "runs")` shows `ok` for every step. *Size:* an hour.

**3A.5 Alert on failure.** Today a failed run only leaves a non-zero exit and a log row.
*Touch:* a scheduler action or a small wrapper that mails / posts on exit code (1 = failure,
3 = DRIFT from reconciliation). *Done when:* a deliberately broken run reaches a human.
*Size:* an hour or two.

## Phase 3B — turn the table into decisions

The project deliberately stops at the training table. This is the part that pays for it.

**3B.1 A baseline churn model.** *Touch:* a new `analysis/` folder (kept out of the pipeline).
Read `gold_player_day_features`, filter `label_90d_observed = 1`, split **by time** (train on
earlier days, test on later ones — never at random, the rows are not independent), fit a baseline
(logistic regression, then gradient boosting). *Done when:* a documented evaluation exists: AUC/PR
against a "always predict the base rate" baseline, and a calibration plot. *Watch for:* using
forward columns as inputs; `docs/03_gold.qmd` names them. *Size:* a few days. **review**

**3B.2 Feed the model back into the spec.** Feature importance usually suggests new features:
different horizons, ratios, volatility. Each is a row in `config/feature_spec.csv`
(skill: `rd-add-feature`), then a rebuild. *Done when:* the second model version beats the first on
the same time split. *Size:* ongoing.

**3B.3 Decide what happens to a prediction.** A score nobody acts on is a cost centre. Define the
action (outreach, offer, exclusion), who receives the list, and how it is measured (a holdout
group, not a before/after comparison). *Done when:* one campaign ran with a holdout and the result
is written down. *Size:* organisational, not technical. **review**

## Phase 3C — keep it alive

**3C.1 Retention and privacy.** The lake holds customer-level behaviour. *Touch:* a documented
retention rule (how long bronze stays), who can read `data/`, and whether any column needs
pseudonymisation. *Done when:* the policy is written in the runbook and enforced by a scheduled
cleanup. *Size:* half a day plus whatever the legal conversation costs. **review**

**3C.2 Backups.** The lake rebuilds from bronze; bronze rebuilds from the source *only while the
source retains history*. Establish which of the two is the real backup. *Done when:* a restore has
been rehearsed once. *Size:* half a day.

**3C.3 A run dashboard.** `runs.parquet`, `batches.parquet` and the reconcile files already hold
everything; a small Quarto page rendered daily would show step timings, row counts and drift.
*Done when:* the page exists and is linked from the runbook. *Size:* half a day.

**3C.4 Watch the timings.** Row counts grow; the daily run does not, but the full rebuild does.
Record rebuild duration in `progress.md` each time one runs; act when it approaches the maintenance
window. *Size:* minutes per rebuild.

## Phase 3D — extend the engine (as needed, not before)

Each of these is a known gap, listed with what it would take. None is required today.

| gap | what it takes | when it matters |
|---|---|---|
| `lag_kind = "visit"` (plan D9): lag counted in visits, not calendar days | a family template over active rows plus a state column for the daily path; validation already rejects it | when "the previous three visits" beats "the last three days" |
| player-bucketed full rebuild is implemented but untested | a test that runs a rebuild with `full_rebuild_player_buckets: 4` and compares against 1 | when a rebuild spills to disk |
| new feature families (rolling max / stddev, streaks, session shape) | one template in `sql/families/` + an emitter + validation + a fixture expectation | when the model asks for them |
| several sources at different grains | a second bronze dataset and a join in silver; the current design assumes one fact stream | a new data source |
| intraday / hourly features | the grain assumption runs through silver, contracts and every window | real-time use cases |
| late-arriving corrections without a rebuild | merge logic in silver; today it is re-ingest + rebuild | when corrections are frequent |

## Phase 3E — performance, when the numbers demand it

Current: 1.73M source rows → 529k feature rows in 2 min 43 s, 212 MB, on a laptop. Before optimising
anything, measure: the run log has per-step seconds.

* Silver is the slowest step (56 s) because it reads every bronze hour; if it becomes the
  bottleneck, build months in parallel processes rather than sequentially.
* The gold backward pass (64 s) is a single window query; bucket it by player hash before reaching
  for a bigger machine.
* Check that partition pruning and bloom filters still do their job at real volumes:
  `docs/02_silver.qmd` shows how to read the Parquet metadata.
* Only then consider a bigger machine, and only after that a distributed engine.

## Phase 3F — reuse the template elsewhere

`docs/08_adapting.qmd` is the guide: what to change for another entity, source, or label. The
mechanical route for a second domain: copy the project, empty `config/feature_spec.csv`, rewrite the
bronze contract and the silver SQL for the new grain, keep everything else. If that happens twice,
extract the generic half (lake utilities, spec engine, runners, contracts) into a package and leave
the domain half (contracts, silver SQL, spec rows) in each project.

---

## Known debts (small, honest, non-blocking)

* The T-SQL has never executed against SQL Server (3A.1).
* `lag_kind = "visit"` validated-against, not implemented.
* Bucketed rebuild untested.
* The test suite takes ~17 minutes; fixtures already build once per session and are copied, but the
  two full-lake equality tests dominate. Splitting them into a "slow" set run before commits is an
  option if the loop starts to hurt.
* The DuckDB ODBC driver lives in `C:\Program Files\duckdb_odbc`; if it is moved, re-register it
  (`odbc_install.exe /CI /Install` as administrator) or `test-source-mssql.R` skips its round trip.
* Docs build a small demo lake on every render, which is why a full site render takes minutes.
