-- counter_since_event which = last, DAILY mode — today if the trigger fires today, else the stored
-- last event date; NULL if the event never happened.
-- Placeholders: trigger (column), state_event (state__last_event_date__<trigger>).
date_diff('day', CASE WHEN {`trigger`} = 1 THEN hazard_date ELSE {`state_event`} END, hazard_date)
