-- rolling_avg (direction = before) — calendar-day mean with a tenure-capped denominator (plan D10):
-- sum over the h days before today / LEAST(h, days since first visit). NULL when the denominator is 0
-- (the first visit day). Class A; full = daily (the tenure feature is a current-row value).
-- Placeholders: rolling_sum (the rolling_sum fragment for the same src/h/fill), h, tenure (column).
({rolling_sum}) / NULLIF(LEAST({h}, {`tenure`}), 0)
