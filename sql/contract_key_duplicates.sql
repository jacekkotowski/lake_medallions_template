-- contract_key_duplicates.sql — number of key values that occur more than once.
-- Used by R/08_quality_checks.R::contract_check(). Placeholders: key (columns), relation.
SELECT count(*) AS n_duplicate_keys
FROM (
  SELECT {`key`*}
  FROM (
{relation}
  ) AS rel
  GROUP BY ALL
  HAVING count(*) > 1
) AS dup
