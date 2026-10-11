-- counter_since_event, FULL mode — days between the event and today (0 when it happens today).
-- Class B. which = first: agg = min, fallback = the player's first visit day (used while the trigger has
-- never fired, e.g. no pierwszy_holding flag). which = last: agg = max, fallback = NULL (NA until the
-- first event). Frames run from the first spine row to today (inclusive), so values are point-in-time.
-- Placeholders: trigger (0/1 column), agg (SQL: min or max), fallback (SQL expression or NULL).
date_diff('day',
          COALESCE({agg}(CASE WHEN {`trigger`} = 1 THEN hazard_date END)
                     OVER (w ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW),
                   {fallback}),
          hazard_date)
