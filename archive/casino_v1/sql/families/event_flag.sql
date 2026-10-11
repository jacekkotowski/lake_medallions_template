-- event_flag, FULL mode — 1 when today's source value compares to the previous visit's value with op
-- (<> change, > increase, < decrease); 0 on the first visit or when either value is NULL. Class B.
-- last_value(... IGNORE NULLS) over the frame ending 1 PRECEDING = the value on the latest earlier visit.
-- Placeholders: src (column), op (SQL comparison operator).
COALESCE({`src`} {op} last_value(CASE WHEN is_active = 1 THEN {`src`} END IGNORE NULLS)
                        OVER (w ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING),
         FALSE)::INTEGER
