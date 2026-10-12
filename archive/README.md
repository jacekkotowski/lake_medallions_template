# archive/ — read-only reference

`shaper/` is the Shaper experiment (SQL-file BI server in Docker over the same views), archived on
2026-10-12: it works, but on Windows it isn't lean (Docker + WSL2). Unlike `casino_v1/`, it runs
from this location; see its `README.md`.

`casino_v1/` is the complete Phase 2 project (casino gameplay → player × day features), moved here
on 2026-10-11 when the repository became a general-purpose template (see `../PLAN.md`).

**Nothing here runs from this location.** Its paths assume the old layout. To run v1, check out its tag:

```bash
git worktree add ../casino-v1 casino-v1      # a separate folder with the v1 tree
cd ../casino-v1 && Rscript scripts/run_full_rebuild.R
```

Two files were renamed on the way in, so that AI assistants working in this repo don't pick up v1
instructions automatically:
- `CLAUDE.md` became `CLAUDE_v1.md`.
- `.claude/skills/` became `claude_skills/`.

`casino_v1/data/` is the v1 lake (210 MB). It is git-ignored and can be regenerated from the tag.

## Where each v1 piece went

| v1 (in `casino_v1/`) | what it did | v2 |
|---|---|---|
| `R/00_setup.R` | packages, config, sourcing | `R/setup.R` |
| `R/01_source_mssql.R`, `sql/source_fact_hourly.sql` | SQL Server source over ODBC | **not ported**; growth catalog (a DBI adapter in `R/source.R`) |
| `R/02_source_simulator.R`, `sql/simulator_hourly.sql` | hourly gameplay simulator | `R/source.R`, `sql/simulator_events.sql` (event grain, same hash-based determinism) |
| `R/03_bronze_ingest.R`, `sql/bronze_batch.sql` | bronze batches + batch log | `R/bronze.R` |
| `R/04_silver_build.R`, `sql/silver_player_day.sql` | silver player × day | `R/silver.R`, `sql/silver_customer_day.sql` |
| `sql/silver_vip_scd2*.sql` | VIP status history (SCD2, gaps-and-islands) | **not ported**; tier *changes* are day-level events in `sql/gold_features.sql` (`daily` CTE). SCD2 is in the growth catalog |
| `R/05_gold_build.R`, `sql/gold_*.sql` | backward features, state carry, input frames | `R/features.R`, `sql/gold_features.sql`: snapshot design, no state table |
| `R/06_feature_spec_engine.R`, `sql/families/*.sql` | spec → SQL, 13 families, full + daily path each | `R/features.R`: 11 one-line families, one path, 9 feature groups |
| `R/07_labels_forward.R`, `sql/gold_forward.sql` | forward sums, churn labels, censoring | `sql/views.sql` (`labels` view, never materialised) |
| `R/08_quality_checks.R`, `sql/contract_*.sql`, `sql/sanity_counts.sql` | YAML contracts, sanity checks | `R/contracts.R`, `sql/contract_profile.sql` |
| `R/09_reconcile.R`, `sql/reconcile*` | monthly sampled full-vs-incremental check | **not ported**; growth catalog |
| `R/10_pipeline.R` | run modes, step log | `R/pipeline.R` |
| `R/utils_duckdb.R` | connection, SQL helpers | `R/db.R` |
| `R/utils_lake.R`, `sql/lake_*.sql` | day-file writes, meta logs, bloom filters | `R/lake.R` (no bloom filters) |
| `scripts/run_*.R` | full rebuild, daily, reconcile, tests | `scripts/run_rebuild.R`, `run_daily.R`, `run_tests.R` |
| `config/pipeline_config.yml` | config | `config/config.yml` |
| `config/feature_spec.csv` | one row per feature | `config/features.csv` (adds `group`, `expression`) |
| `config/contracts/*.yml` | dataset shapes | `config/contracts/{events,customer_day,features}.yml` |
| `tests/testthat/` | 319 expectations, ~17 min | `tests/testthat/` (new, small, < 1 min) |
| `docs/*.qmd` | 10-page Quarto site | `docs/` (rebuilt, 6 pages) |
| `claude_skills/` | 5 task skills | `.claude/skills/` (rebuilt) |
| `CLAUDE_v1.md` | Phase 2 implementer rules | `CLAUDE.md` (rewritten) |
| `HANDOFF.md`, `ROADMAP.md`, `progress.md` | handoff, roadmap, decision log | `PLAN.md`, `DECISIONS.md` |

The ideas worth reading here before porting anything:
- `docs/05_incremental_logic.qmd`: why lifetime features need a state carry once full recomputation
  gets too slow.
- `progress.md` → "Decisions & findings": DuckDB `COPY … PARTITION_BY` behaviour, bloom filter
  dictionary limits, and duckplyr API details.
