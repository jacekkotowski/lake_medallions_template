-- rolling_count (direction = before) — number of days in the h calendar days before today on which
-- the 0/1 source column was 1 (e.g. flag_any_activity_day = visits). Class A; full = daily.
-- RANGE BETWEEN INTERVAL h DAY PRECEDING AND INTERVAL 1 DAY PRECEDING: calendar frame excluding today.
-- Placeholders: src (column), h (integer), fill (SQL literal 0 or NULL, used when the frame has no visit).
CASE WHEN sum(is_active) OVER (w RANGE BETWEEN INTERVAL {h} DAY PRECEDING AND INTERVAL 1 DAY PRECEDING) > 0
     THEN sum({`src`}) OVER (w RANGE BETWEEN INTERVAL {h} DAY PRECEDING AND INTERVAL 1 DAY PRECEDING)
     ELSE {fill} END
