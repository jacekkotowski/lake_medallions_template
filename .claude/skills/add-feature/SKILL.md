---
name: add-feature
description: Add or change a behavioural feature in the gold layer (recency, frequency, intensity, monetary, trend, tier/category shifts, marketing participation, calendar moments, lifecycle) by editing config/features.csv. Use when asked for a new per-customer-per-snapshot variable, a new window, or why a feature has a value.
---

# Add a behavioural feature

Features are **rows in `config/features.csv`**, compiled to one SQL aggregate each by
`R/21_features_spec.R`. Hand-written per-feature code is never the answer.

## 1. Pick the family (how it is computed)
| question | family | needs |
|---|---|---|
| sum / count of days / max over the last *w* days or lifetime | `sum`, `count_days`, `max` | `column` (not for count_days), optional `windows` `7;30;90`, optional `where` |
| days since the last / first day matching X | `days_since_last`, `days_since_first` | `where` (the event), e.g. `n_responses > 0` |
| active days after the last X | `count_since_last` | `where` |
| value on the last day (state) | `last_value` | `column` |
| calendar: campaign on? days since / until a moment | `moment_active`, `days_since_moment`, `days_to_moment` | `where` on calendar rows, e.g. `moment_type = 'campaign'` |
| ratio, trend, bucket, CASE of other features | `derived` | `expression` (SQL over features defined above it) |

`where` and `column` use silver `customer_day` columns (`config/contracts/customer_day.yml`)
plus `tier_changed`, `tier_up`, `tier_down`, `active_days_so_far`. If the needed day-level measure
does not exist, add it first as one line in `config: silver` (`counts`, `sums`, `distinct`,
`last` or `flags`) and to the silver contract.

## 2. Add the row
`name,group,family,column,windows,where,expression,description`. Put `{w}` in the name when
there are several windows. The group is one of `config: features.groups`. Rates are derived
from additive features, with `NULLIF(denominator, 0)`.

## 3. Verify
1. `Rscript scripts/run_tests.R features`. Validation names the row if something is wrong.
2. If you can compute the value by hand on the fixture (`tests/testthat/fixtures/events_small.csv`),
   add it to `expected_0119` in `tests/testthat/test-features.R`.
3. `Rscript scripts/run_rebuild.R` backfills it. Read `data/_meta/features_compiled.sql` to see the
   exact SQL.
4. Never let a feature read days after the snapshot. The only path is the join in
   `sql/gold_features.sql`, and `test-features.R` "no leakage" guards it.
