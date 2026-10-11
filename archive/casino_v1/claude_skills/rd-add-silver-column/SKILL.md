---
name: rd-add-silver-column
description: Add or change a day-level behavioural variable in silver player_day of RD_lake_medallions (a new hourly flag, daily sum/count, end-of-day attribute or day ratio), or change a silver threshold. Use when the user wants a new column "per player per day" that does not look across days.
---

# Adding a silver player_day column

## When
- A new per-day measure: "hours with a bet above X", "max win in an hour", "share of weekend hours"…
- A changed rule or threshold for an existing one.
- NOT for anything that needs other days (lags, rolling windows, lifetime totals, days since X) —
  that is a gold feature: use `rd-add-feature` and, if needed, add only its day-level input here.

## Inputs
- `sql/silver_player_day.sql` — CTE chain `bronze_rows → cleaned → conformed → deduped → player_day → final SELECT`.
- `R/04_silver_build.R::silver_player_day_sql()` — the only place template values are supplied.
- `config/pipeline_config.yml` → `thresholds`, `vip_sort_order`.
- `config/contracts/silver_player_day.yml`, `tests/testthat/test-silver-dedup.R`, `docs/02_silver.qmd`.

## Decide where the column goes (one responsibility per CTE)
| The column is… | Put it in | Example |
|---|---|---|
| a fix of a raw value (type, impossible value, fallback) | `cleaned` | negative count → NULL |
| an hourly 0/1 flag or hourly derived value | `conformed` | `flag_night_hour` |
| a daily sum / count / max / end-of-day value | `player_day` (aggregate the hourly column) | `hours_night = sum(flag_night_hour)` |
| a ratio or flag computed from daily values | final SELECT | `night_activity_share_day` |
Never add a column to `deduped`; never use a window over days anywhere in this file.

## Steps
1. **Threshold first.** Any number in the rule goes to `thresholds:` in the config
   (e.g. `big_win_threshold: 1000`). Never a literal in SQL.
2. **SQL.** Add the expression to the right CTE with a `{placeholder}` for the threshold. Follow the
   file's conventions:
   - hourly flags: `COALESCE(<condition>, FALSE)::INTEGER` (NULL-safe);
   - daily sums: `COALESCE(sum(x), 0)::DOUBLE` for amounts, `::BIGINT` for counts, `sum(flag)::INTEGER` for hour counts;
   - ratios: `COALESCE(num / NULLIF(den, 0), 0)::DOUBLE` (0/0 is 0);
   - a comment for any `TRY_CAST`, `QUALIFY`, `FILTER (WHERE)`; no `{` `}` in comments.
3. **R.** Pass the placeholder in `silver_player_day_sql()`: `new_threshold = th$new_threshold`.
   A code mapping (like VIP ranks) goes through `sql_case_map()` from a config map.
4. **Contract.** Add the column to `silver_player_day.yml` in the position the SQL outputs it, with
   type and `nullable`, plus `min`/`max` (shares 0..1, hour counts 0..24) or `allowed` (flags [0, 1]).
5. **Test** in `test-silver-dedup.R`: craft bronze rows with `fixture_source_rows(...)`, write them with
   `bronze_write_batch()`, build with `silver_build_player_day()`, assert the value; then change the
   threshold in `cfg` and assert the value changes (proves it is config-driven).
6. **Doc.** Mention the column in the matching responsibility section of `docs/02_silver.qmd` (add it
   to the `show(...)` call of that CTE) and render the page.
7. **Log** in `progress.md`; note that existing lakes need a silver + gold full rebuild.

## Verify
- `Rscript scripts/run_tests.R` exit 0 (the silver contract test in `test-contracts.R` covers the
  whole simulator lake, so a wrong type or range shows up there).
- `sql_preview_cte(con, silver_player_day_sql(con, cfg, day), "<cte>")` shows the new column.

## Traps
- `sum()` of INTEGER is HUGEINT and `now()` is TIMESTAMPTZ in DuckDB — always cast to the contract type.
- DuckDB `/` on integers returns DOUBLE (no integer division surprise), but NULL propagates: COALESCE.
- A new raw source column must first exist in bronze (`rd-onboard-source`).
- Silver rules change history: after merging, run a full rebuild (plan §4.1 triggers).
- If a gold feature should use the column, it only becomes visible to the spec engine after the
  silver contract lists it (spec validation checks source columns against silver).
