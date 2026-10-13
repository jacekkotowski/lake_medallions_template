---
name: add-feature
description: Add or change a behavioural feature in the gold layer (recency, frequency, intensity, monetary, trend, tier/category shifts, marketing participation, calendar moments, lifecycle) by editing config/features.csv. Use when asked for a new per-customer-per-snapshot variable, a new window, or why a feature has a value.
---

# Add a behavioural feature

Features are **rows in `config/features.csv`**, each compiled to one dplyr expression by
`R/21_features_spec.R` (`feature_families()` holds the templates); `R/21_gold.R` evaluates them
and dbplyr turns them into one DuckDB query. Hand-written per-feature code is never the answer.

## 1. Pick the family (how it is computed)
| question | family | needs |
|---|---|---|
| sum / count of days / max over the last *w* days or lifetime | `sum`, `count_days`, `max` | `column` (not for count_days), optional `windows` `7;30;90`, optional `where` |
| days since the last / first day matching X | `days_since_last`, `days_since_first` | `where` (the event), e.g. `n_responses > 0` |
| active days after the last X | `count_since_last` | `where` |
| value on the last day (state) | `last_value` | `column` |
| calendar: campaign on? days since / until a moment | `moment_active`, `days_since_moment`, `days_to_moment` | `where` on calendar rows, e.g. `moment_type == 'campaign'` |
| ratio, trend, bucket, category of other features | `derived` | `expression` (dplyr over other features) |

`where` and `expression` are **dplyr code**, not SQL: `==` (not `=`), `%in% c(...)` (not `IN`),
`na_if(x, 0)` (not `NULLIF`), `%%` (not `%`), `case_when(... ~ 'x', .default = 'y')` (not `CASE`).
`where` and `column` use silver `customer_day` columns (`config/contracts/customer_day.yml`)
plus `tier_changed`, `tier_up`, `tier_down`, `active_days_so_far`. If the needed day-level measure
does not exist, add it first as one line in `config: silver` (`counts`, `sums`, `distinct`,
`last` or `flags`) and to the silver contract. A derived feature may use every non-derived
feature and the derived features to its left.

## 2. Add the row
`name,group,family,column,windows,where,expression,description`. Put `{w}` in the name when
there are several windows. The group is one of `config: features.groups`. Rates are derived
from additive features, with `na_if(denominator, 0)`.

## 3. Verify
1. `Rscript scripts/run_tests.R features`. Validation names the row if the code does not parse,
   uses `=`, or uses a name that does not exist.
2. If you can compute the value by hand on the fixture (`tests/testthat/fixtures/events_small.csv`),
   add it to `expected_0119` in `tests/testthat/test-features.R`.
3. `Rscript scripts/run_rebuild.R` backfills it. `data/_meta/feature_catalog.csv` shows its
   compiled dplyr `code`; `data/_meta/features_compiled.sql` the SQL DuckDB ran.
4. Never let a feature read days after the snapshot. The only path is the join in
   `gold_aggregate()` (`join_by(snapshot_date >= activity_date)`), and `test-features.R`
   "no leakage" guards it.
