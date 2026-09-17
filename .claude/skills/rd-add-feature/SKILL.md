---
name: rd-add-feature
description: Add or change a behavioural feature in gold features_backward of RD_lake_medallions (lags, rolling sums/averages/counts, lifetime totals, days since an event, event flags, ratios) by editing config/feature_spec.csv. Use when the user asks for a new per-player-per-day feature that looks across days, a new horizon, or wants to know why a feature has a value.
---

# Adding a gold feature (a row in config/feature_spec.csv)

## When
- "Add the 14-day average of X", "days since the last big loss", "lag 30 of Y", "lifetime drop".
- A new horizon for an existing feature (edit `horizons`).
- NOT for a per-day measure that needs no other days → `rd-add-silver-column` first; a feature can
  then read that silver column.
- Forward-looking sums (days AFTER the row) are class C rows: `rolling_sum` / `rolling_count` with
  `direction = after`, silver source only; they land in `features_forward`, not backward. Churn labels and
  next visit are not spec rows: horizons are `labels.horizons_days` in the config (`sql/gold_forward.sql`).

## Inputs
- `config/feature_spec.csv` (row order = dependency order), `config/pipeline_config.yml` → `features`.
- `R/06_feature_spec_engine.R` (validation, emitters, assembly), `sql/families/*.sql` (one expression per family).
- `tests/testthat/test-feature-engine.R` (3-player hand fixture), `docs/04_feature_spec_pattern.qmd`.

## Choose the family
| Question the feature answers | family | class | cells to fill |
|---|---|---|---|
| value k calendar days ago | `lag` | A | source_column, horizons, fill_inactive (0 / NA) |
| total / count over the h days before today | `rolling_sum` / `rolling_count` | A | source_column, horizons, direction=before |
| mean per calendar day (tenure-capped) / per visit day | `rolling_avg` / `rolling_avg_active` | A | source_column, horizons |
| running total over all history (before / including today) | `cumulative` | B | source_column, inclusive 0/1 |
| days since the first / last time a 0/1 column was 1 | `counter_since_event` | B | event_trigger, event_which first/last |
| days since the previous visit | `recency_prev_visit` | B | — |
| today's value changed / rose / fell vs previous visit | `event_flag` | B | source_column, event_which change/increase/decrease |
| numerator column / expression of the same row | `frequency_ratio` | B | source_column, denominator |
| total / count over the h days AFTER today (a target, never an input) | `rolling_sum` / `rolling_count` | C | source_column (silver), horizons, direction=after |
Name: `snake_case`; put `{h}` in the name exactly when `horizons` is filled (`1;3;7`).

## Steps
1. Add the row **below** every row whose feature it reads. Fill `description`, `added_on`, `owner`.
2. Validate: `Rscript -e 'source("R/00_setup.R")'` (setup validates the spec). Errors name the row and rule.
3. Inspect the SQL: `emit_feature(spec[spec$feature_name == "<name>", ], "full", cfg, con)` and `"daily"`.
4. Test: add expected values for the new column to the hand fixture in `test-feature-engine.R`
   (compute by hand from the fixture comment block). "daily mode equals full mode" covers daily automatically.
5. `Rscript scripts/run_tests.R` → exit 0.
6. If the feature is interesting for readers, add it to a `select()` in `docs/04_feature_spec_pattern.qmd`.
7. Log in `progress.md`; existing lakes need `Rscript scripts/run_full_rebuild.R` (see Traps).

## Verify
- `spec_load(cfg)` succeeds; `attr(spec, "w_max")` is what you expect.
- Full test suite green (feature-engine, incremental equality, contracts).

## Traps
- **A lag/rolling feature may only read silver columns or other lag/rolling features.** Daily mode
  computes class B values correctly only for day T, so a window over a class B feature would be wrong
  (validation refuses it). Want "30-day sum of upgrades"? Read the silver column the flag is based on,
  or add a silver day-level column (`rd-add-silver-column`).
- **A larger horizon raises W_MAX** → the daily run reads more silver days; no code change.
- **A new class B source/trigger adds a player_state column** (`spec_state_columns()`); existing
  state files lack it → full rebuild required, otherwise the daily run fails on the missing column.
- `counter_since_event` with `first` falls back to the first visit day while the trigger never fired;
  `last` is NA until the first event.
- `fill_inactive = NA` makes lags/rolling sums NULL (not 0) for days/windows without visits.
- `frequency_ratio` denominators allow only column names, numbers and `+ - * / ( )`.
- `lag_kind = visit` is not implemented (validation says so).
