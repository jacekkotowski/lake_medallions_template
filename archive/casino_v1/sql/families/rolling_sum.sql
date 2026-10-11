-- rolling_sum (direction = before) — sum of the source over the h calendar days before today.
-- Class A; same expression in full and daily mode.
-- RANGE BETWEEN INTERVAL h DAY PRECEDING AND INTERVAL 1 DAY PRECEDING: a calendar frame on hazard_date
-- that excludes today. Days without a visit contribute 0 (spine). If none of the h days had a visit,
-- the result is fill_inactive (0 or NULL).
-- Placeholders: src (column), h (integer), fill (SQL literal 0 or NULL).
CASE WHEN sum(is_active) OVER (w RANGE BETWEEN INTERVAL {h} DAY PRECEDING AND INTERVAL 1 DAY PRECEDING) > 0
     THEN sum({`src`}) OVER (w RANGE BETWEEN INTERVAL {h} DAY PRECEDING AND INTERVAL 1 DAY PRECEDING)
     ELSE {fill} END
