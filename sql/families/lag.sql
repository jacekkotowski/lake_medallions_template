-- lag (lag_kind = calendar) — the source value h calendar days earlier, on the densified spine.
-- Class A; same expression in full and daily mode (the daily window covers h <= W_MAX days).
-- LAG over the spine: row h back is exactly the day h back. If that day had no visit (or lies before
-- the player's first visit), the value is the spec's fill_inactive (0 or NULL).
-- Placeholders: src (column), h (integer), fill (SQL literal 0 or NULL).
CASE WHEN lag(is_active, {h}) OVER w = 1 THEN lag({`src`}, {h}) OVER w ELSE {fill} END
