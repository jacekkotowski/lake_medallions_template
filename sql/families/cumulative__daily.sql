-- cumulative, DAILY mode — the stored running total up to yesterday (player_state) plus, when
-- inclusive = 1, today's value. Only correct on the target-day row, which is the only row written.
-- Placeholders: state_sum (state__sum_incl__<src> column), today (SQL: COALESCE(src, 0) or 0).
CAST(COALESCE({`state_sum`}, 0) + {today} AS DOUBLE)
