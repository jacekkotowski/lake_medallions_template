-- recency_prev_visit, FULL mode — days since the previous visit; 0 on the first visit. Class B.
-- The latest earlier spine row with is_active = 1 is the previous visit (frame ends 1 PRECEDING).
-- Placeholders: none.
COALESCE(date_diff('day',
                   max(CASE WHEN is_active = 1 THEN hazard_date END)
                     OVER (w ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING),
                   hazard_date),
         0)
