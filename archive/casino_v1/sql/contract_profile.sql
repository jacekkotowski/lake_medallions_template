-- contract_profile.sql — one pass over a relation counting contract violations per rule.
-- Used by R/08_quality_checks.R::contract_check(); the check list is generated from the YAML contract.
-- Placeholders: checks (list of "count(*) FILTER (WHERE <violation>) AS <rule name>" fragments),
--               relation (the SELECT being checked).
SELECT
  count(*) AS n_rows,
  -- each check uses FILTER (WHERE ...) so all rules are counted in a single scan
  {checks*}
FROM (
{relation}
) AS rel
