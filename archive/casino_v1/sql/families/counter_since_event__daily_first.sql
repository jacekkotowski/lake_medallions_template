-- counter_since_event which = first, DAILY mode — same rule as full mode, from player_state:
-- first trigger date so far (stored, or today) else first visit day (stored, or today for a new player).
-- Placeholders: trigger (column), state_event (state__first_event_date__<trigger>),
--               state_first_active (state__first_active_date).
date_diff('day',
          COALESCE({`state_event`},
                   CASE WHEN {`trigger`} = 1 THEN hazard_date END,
                   {`state_first_active`},
                   hazard_date),
          hazard_date)
