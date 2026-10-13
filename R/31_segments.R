# =============================================================================
# Step 31 · segments — unsupervised: k-means behaviour segments of the entities.
# Trained once on the latest snapshots (scripts/31_segments.R): a recipe (log of long-tailed
# counts, then z-scores) and k-means via tidyclust, with k chosen by the average silhouette.
# Each segment is named from its strongest features, so names come from the data. Then every
# snapshot, past and future, is assigned to the nearest centre: segment ids are stable over time.
# Reads:   gold features
# Writes:  data/models/segments.rds (training); data/lake/gold/segments/snapshot_date=.../ (step)
# Checks:  config/contracts/segments.yml before every write
# Config:  models.seed, models.segments.* in config/domain.yml
# Adapt:   other behaviour to segment on = models.segments.features (and .log for long tails)
# Run:     Rscript scripts/31_segments.R   (train, then assign every snapshot); afterwards the
#          pipeline step "segments" assigns each new snapshot (skipped while no model exists)
# Called by: step_segments() via the pipeline; scripts/31_segments.R; tests; docs
# Method ported from RD_churn 07 (k-means on scaled features, k by silhouette, data-driven names).
# =============================================================================

#' Pipeline step "segments": assign the snapshots of a range with the trained model
#' @param ctx pipeline context; @param date_from,date_to Date range, inclusive
#' @return tibble(date, rows), or NULL when there is no model or no snapshot in the range
step_segments <- function(ctx, date_from, date_to) {
  model <- model_load(ctx$cfg, "segments")
  snapshots <- snapshot_dates(ctx$cfg, date_from, date_to)
  if (is.null(model) || length(snapshots) == 0) return(NULL)
  segments_assign(ctx$con, ctx$cfg, model, snapshots)
}

#' Train the segments on the latest snapshots and save the model
#' @param con DBI connection; @param cfg config list
#' @return the model (invisibly): fit, k, silhouette by k, profile (names, sizes, centres)
segments_train <- function(con, cfg) {
  models_attach()
  s <- cfg$models$segments
  snapshots <- lake_dates(cfg, "gold", "features", "snapshot_date") |> tail(s$reference_weeks)
  rows <- model_features(con, cfg, snapshots, s$features)
  rec <- segments_recipe(rows, cfg)
  silhouettes <- segments_silhouette(rec, rows, seq(s$k_range[[1]], s$k_range[[2]]), cfg)
  k <- if (identical(s$k, "auto")) silhouettes$k[which.max(silhouettes$silhouette)] else as.integer(s$k)
  fit <- withr::with_seed(cfg$models$seed,
    workflow(rec, k_means(num_clusters = k) |> set_engine("stats", nstart = 25)) |> fit(rows))

  model <- list(fit = fit, k = k, silhouette = silhouettes, features = s$features,
                reference = range(snapshots),
                profile = segments_profile(fit, rows, cfg))
  model_save(cfg, "segments", model,
             tibble(k = k, reference_from = min(snapshots), reference_to = max(snapshots),
                    rows = nrow(rows), silhouette = max(silhouettes$silhouette)))
  invisible(model)
}

#' The segments recipe: log of long tails, then z-scores
#'
#' Built here, apart from the training code: recipe steps keep a reference to the environment they
#' were created in, which is saved with the model, so only a zero-row template may live in it.
#' @param rows feature rows (only their columns are used); @param cfg config list
#' @return unprepared recipe
segments_recipe <- function(rows, cfg) {
  template <- rows[0, ]
  rm(rows)
  recipe(~ ., data = template) |>
    update_role(snapshot_date, all_of(cfg$entity), new_role = "id") |>
    step_log(!!!rlang::syms(unlist(cfg$models$segments$log)), offset = 1) |>   # log(1 + x): one big spender does not set the scale
    step_normalize(all_predictors())               # every feature in standard deviations
}

#' Average silhouette width for each k: how well separated the segments are (higher = better)
#' @param rec unprepared recipe; @param rows training rows; @param ks integer vector; @param cfg config list
#' @return tibble(k, silhouette)
segments_silhouette <- function(rec, rows, ks, cfg) {
  sample <- withr::with_seed(cfg$models$seed, slice_sample(rows, n = min(nrow(rows), cfg$models$segments$silhouette_sample)))
  baked <- prep(rec, sample) |> bake(new_data = NULL, all_predictors())
  distances <- dist(baked)
  tibble(k = ks, silhouette = map_dbl(ks, \(k) {
    clusters <- withr::with_seed(cfg$models$seed, stats::kmeans(baked, centers = k, nstart = 25)$cluster)
    mean(cluster::silhouette(clusters, distances)[, "sil_width"])
  }))
}

#' One row per segment: its id (largest first), size, centre in z-scores and a data-driven name
#'
#' The name lists the two features furthest from the average (in standard deviations), e.g.
#' "high revenue_90d, low days_since_last_active": what sets the segment apart.
#' @param fit fitted tidyclust workflow; @param rows training rows; @param cfg config list
#' @return tibble(cluster, segment, segment_name, entities, share, <feature z-means>)
segments_profile <- function(fit, rows, cfg) {
  baked <- extract_recipe(fit) |> bake(rows, all_predictors())
  baked |>
    mutate(cluster = predict(fit, rows)$.pred_cluster) |>
    group_by(cluster) |>
    summarise(across(everything(), mean), entities = n(), .groups = "drop") |>
    arrange(desc(entities)) |>
    mutate(segment = row_number(), share = entities / sum(entities), .after = cluster) |>
    rowwise() |>
    mutate(segment_name = {
      z <- c_across(all_of(cfg$models$segments$features))
      top <- order(abs(z), decreasing = TRUE)[1:2]
      str_c(if_else(z[top] > 0, "high ", "low "), cfg$models$segments$features[top], collapse = ", ")
    }, .after = segment) |>
    ungroup()
}

#' Assign snapshots to the nearest segment centre and write them to the lake
#' @param con DBI connection; @param cfg config list; @param model from `segments_train()`
#' @param snapshots Date vector
#' @return tibble(date, rows) of the partitions written
segments_assign <- function(con, cfg, model, snapshots) {
  models_attach()
  rows <- model_features(con, cfg, snapshots, model$features)
  if (nrow(rows) == 0) return(tibble(date = as.Date(character()), rows = integer()))
  assigned <- rows |>
    select(snapshot_date, all_of(cfg$entity)) |>
    mutate(cluster = predict(model$fit, rows)$.pred_cluster) |>
    left_join(select(model$profile, cluster, segment, segment_name), by = "cluster") |>
    transmute(snapshot_date, !!rlang::sym(cfg$entity), segment = as.integer(segment), segment_name)
  model_write(con, cfg, assigned, "segments")
}
