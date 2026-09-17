-- rolling_avg_active (direction = before) — mean per ACTIVE day over the h days before today:
-- sum / number of visit days in the frame; NULL when there was no visit. Class A; full = daily.
-- RANGE BETWEEN INTERVAL h DAY PRECEDING AND INTERVAL 1 DAY PRECEDING: calendar frame excluding today.
-- Placeholders: src (column), h (integer).
sum({`src`}) OVER (w RANGE BETWEEN INTERVAL {h} DAY PRECEDING AND INTERVAL 1 DAY PRECEDING)
  / NULLIF(sum(is_active) OVER (w RANGE BETWEEN INTERVAL {h} DAY PRECEDING AND INTERVAL 1 DAY PRECEDING), 0)
