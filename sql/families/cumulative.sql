-- cumulative, FULL mode — running sum of the source over the player's whole history.
-- Class B. inclusive = 0: frame ends 1 PRECEDING (e.g. ltv_bet_before); inclusive = 1: ends CURRENT ROW.
-- Days without a visit add 0 (spine / NULL features are ignored by sum). Before any history: 0.
-- Result is DOUBLE in both modes so full and daily outputs have the same type.
-- Placeholders: src (column), frame_end (SQL: 1 PRECEDING or CURRENT ROW).
CAST(COALESCE(sum({`src`}) OVER (w ROWS BETWEEN UNBOUNDED PRECEDING AND {frame_end}), 0) AS DOUBLE)
