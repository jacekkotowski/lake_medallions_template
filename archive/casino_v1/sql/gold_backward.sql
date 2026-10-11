-- gold_backward.sql — assemble gold features_backward from the spec (plan §7.2 steps 3–4).
-- The CTE chain l0 → l1 → … adds features in dependency levels: a feature that reads another feature
-- is computed one level later, so every expression only references columns of the previous CTE.
-- Each level SELECT defines the window w = per player, in date order, over the densified spine.
-- Only visit rows (is_active = 1) are returned; daily mode returns only target_day.
-- Placeholders: level_ctes (list of "lK AS (SELECT …)" fragments), last_level, output_columns,
--               row_filter (SQL), run_id.
WITH {level_ctes*}
-- @final
SELECT {`output_columns`*},
       {run_id} AS _backward_run_id
FROM {`last_level`}
WHERE is_active = 1
  AND {row_filter}
