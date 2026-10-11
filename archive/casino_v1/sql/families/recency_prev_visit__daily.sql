-- recency_prev_visit, DAILY mode — days since the stored last visit; 0 for a new player.
-- Placeholders: state_last_active (state__last_active_date).
COALESCE(date_diff('day', {`state_last_active`}, hazard_date), 0)
