-- frequency_ratio — numerator column / denominator expression of the same row; NULL when the
-- denominator is 0. Current-row only, so the same expression serves full and daily mode.
-- Placeholders: src (numerator column), denominator (validated SQL expression over known columns).
CAST({`src`} AS DOUBLE) / NULLIF({denominator}, 0)
