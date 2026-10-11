---
name: rd-implement-step
description: Protocol for implementing one Phase 2 step of RD_lake_medallions (plan §11 / HANDOFF.md §3) — read, implement, test, log, document. Use whenever asked to implement, continue or fix a numbered step of this project.
---

# Implementing a Phase 2 step

## When
The user says "do step N", "continue", "execute the plan", or a test for a step is red.

## Inputs (read in this order, every time)
1. `CLAUDE.md` — rules (dependencies, SQL style, engine boundary, determinism).
2. `HANDOFF.md` §2 (traps) and the step's paragraph in §3.
3. The plan section the step names in `docs/00_architecture_plan.qmd`.
4. `progress.md` → "Decisions & findings": earlier decisions override the plan's wording.
5. The stub files for the step (`R/`, `sql/`, `tests/testthat/`, `config/contracts/`).

## Steps
1. **Check the previous step is green:** `Rscript scripts/run_tests.R` exits 0.
2. **SQL first.** Every non-trivial query is a file in `sql/` with named CTEs, one per responsibility,
   and a comment on every `QUALIFY`, `FILTER (WHERE)`, `TRY_CAST`, `RANGE BETWEEN INTERVAL`, `LAG/LEAD`.
   Fill it with `sql_template(name, con, ...)`: identifiers as `` {`col`} `` / `` {`cols`*} ``,
   fragments as `DBI::SQL()`, values plain. No `{` or `}` in SQL comments. No trailing `;`.
3. **R wrapper** in the step's `R/NN_*.R`: roxygen header (`@param`, `@return`), no `library()`,
   every threshold/path/date from `cfg`. Read lake data in SQL through `lake_scan(con, cfg, dataset)`;
   write only through `lake_write_days()` / `lake_write_whole()`. Label writes with `run_sql(..., step =)`.
4. **Tests** in `tests/testthat/`: each test builds its own lake with `fixture_cfg()` + `fixture_con()`,
   or reads the shared simulator lake with `fixture_lake()`. Craft edge-case rows as tibbles instead
   of hoping the simulator produces them.
5. **Run** `Rscript scripts/run_tests.R`. Fix until exit 0. Never skip or weaken a test to get green;
   if the plan cannot be implemented as written, record it and stop (CLAUDE.md rule 10).
6. **Document:** every new user-facing function gets one paragraph + one runnable chunk in the
   step's `docs/0X_*.qmd` (first chunk: `here::i_am("docs/<page>.qmd")`). Render that page:
   `cd docs && quarto render 0X_page.qmd`.
7. **Log in `progress.md`:** tick the step with the date; paste the test summary line and the list of
   created/changed files; append every deviation or API discovery under "Decisions & findings".

## Verify
- `Rscript scripts/run_tests.R` exit code 0, summary pasted.
- The doc page rendered without errors.
- `git diff`-style self-review: no hard-coded dates/thresholds, no `arrow::write_dataset`, no `random()`.

## Traps (from steps 1–3)
- duckplyr (`lake_read()`) runs on its own DuckDB instance: temp tables on `con` are invisible to it.
- Hive keys read as BIGINT unless `hive_types` is given — `lake_scan()` handles it.
- `sum()` of INTEGER returns HUGEINT; `now()` returns TIMESTAMPTZ — cast to the contract type.
- A file-per-day write needs `date_col` if the day column is not `hazard_date` (bronze: `doba_hazardowa`).
- Bronze is append-only: `replace = FALSE`.
- Meta logs are appended from the main process only, never from furrr workers.
- A template must not END with a `--` comment on its last line: callers wrap templates as `(<sql>) AS x`,
  and the closing parenthesis would be commented out. Put comments on their own line above.
