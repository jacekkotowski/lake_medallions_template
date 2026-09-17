-- event_flag, DAILY mode — compares today's value with the stored last non-NULL value.
-- Placeholders: src (column), op (SQL comparison operator), state_last_value (state__last_value__<src>).
COALESCE({`src`} {op} {`state_last_value`}, FALSE)::INTEGER
