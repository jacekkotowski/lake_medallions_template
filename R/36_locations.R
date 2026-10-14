# =============================================================================
# Step 36 · locations — where are the customers, and where is the risk? Stores from
# config/locations.csv (the view `locations`) joined to each entity's `store` feature (the store
# of its last own action), summarised per store or city and snapshot, and drawn on a map.
# Measures use whatever the lake holds: features always; scores (step 34) and revenue (step 33)
# when their steps have run.
# Reads:   views features, locations, and scores / revenue when present
# Writes:  nothing to the lake; scripts/36_locations.R writes data/_meta/locations.csv
# Checks:  none (an analysis); model measures appear only when their views exist
# Config:  locations_file in config/domain.yml; the `store` feature in config/features.csv
# Adapt:   other places = another locations.csv (store_id, store_name, city, lat, lon) and a
#          feature naming each entity's store_id; other measures = locations_measures()
# Run:     Rscript scripts/36_locations.R
# Called by: scripts/36_locations.R; tests; docs; apps
# Ported (cleaned) from RD_churn 06_location_map (bubbles per place, a leaflet map, risk by town).
# =============================================================================

#' The measures of a place, as dplyr expressions over its entity rows on one snapshot
#' @param con DBI connection with the views registered
#' @return named list of expressions (model measures only when their view exists)
locations_measures <- function(con) {
  has <- \(view) DBI::dbExistsTable(con, view)
  c(list(customers = rlang::expr(n()),
         active_share = rlang::expr(mean(as.numeric(active_days_30d > 0), na.rm = TRUE)),
         revenue_30d = rlang::expr(sum(revenue_30d, na.rm = TRUE))),
    if (has("scores")) list(mean_p_churn = rlang::expr(mean(p_churn, na.rm = TRUE)),
                            to_contact = rlang::expr(sum(as.integer(contact), na.rm = TRUE))),
    if (has("revenue")) list(predicted_revenue = rlang::expr(sum(predicted_revenue, na.rm = TRUE))),
    if (has("scores") && has("revenue")) list(revenue_at_risk = rlang::expr(sum(p_churn * predicted_revenue, na.rm = TRUE))))
}

#' Measures per place and snapshot
#' @param con DBI connection with the views registered; @param cfg config list
#' @param level "store" or "city"
#' @param snapshots Date vector (NULL = every snapshot)
#' @return tibble(snapshot_date, store_id/store_name or city, lat, lon, <measures>)
locations_summary <- function(con, cfg, level = c("store", "city"), snapshots = NULL) {
  level <- match.arg(level)
  e <- cfg$entity
  rows <- tbl(con, "features") |> select(snapshot_date, all_of(e), store_id = store, active_days_30d, revenue_30d)
  if (!is.null(snapshots)) rows <- filter(rows, snapshot_date %in% !!as.Date(snapshots))
  if (DBI::dbExistsTable(con, "scores")) rows <- left_join(rows, select(tbl(con, "scores"), snapshot_date, all_of(e), p_churn, contact), by = c("snapshot_date", e))
  if (DBI::dbExistsTable(con, "revenue")) rows <- left_join(rows, select(tbl(con, "revenue"), snapshot_date, all_of(e), predicted_revenue), by = c("snapshot_date", e))
  keys <- if (level == "store") c("store_id", "store_name", "city", "lat", "lon") else "city"
  out <- rows |>
    inner_join(tbl(con, "locations"), by = "store_id") |>        # entities without a store yet drop out
    summarise(!!!locations_measures(con), .by = c(snapshot_date, all_of(keys))) |>
    collect()
  if (level == "city") {   # a city sits at the mean position of its stores
    out <- left_join(out, tbl(con, "locations") |> summarise(lat = mean(lat, na.rm = TRUE), lon = mean(lon, na.rm = TRUE), .by = city) |> collect(), by = "city")
  }
  out |> mutate(across(where(is.integer), as.numeric)) |> arrange(snapshot_date, desc(customers))
}

#' The stores as sf points, with the distance to the nearest other store
#' @param con DBI connection with the views registered
#' @return sf data frame (EPSG:4326), with nearest_km
locations_sf <- function(con) {
  points <- tbl(con, "locations") |> collect() |> sf::st_as_sf(coords = c("lon", "lat"), crs = 4326, remove = FALSE)
  d <- sf::st_distance(points)                                 # great-circle metres between every pair
  diag(d) <- NA
  mutate(points, nearest_km = apply(units::drop_units(d), 1, min, na.rm = TRUE) / 1000)
}

#' A leaflet map of one snapshot: a bubble per place, its area the size, its colour the measure
#' @param places rows of `locations_summary()` for one snapshot
#' @param measure column to colour by; @param size column for the bubble area
#' @return leaflet htmlwidget (tiles load from CARTO / OpenStreetMap when viewed)
locations_map <- function(places, measure = "mean_p_churn", size = "customers") {
  pal <- leaflet::colorNumeric("YlOrRd", places[[measure]])
  label <- if ("store_name" %in% names(places)) places$store_name else places$city
  popup <- places |>
    select(where(is.numeric), -any_of(c("lat", "lon"))) |>
    pmap_chr(\(...) { v <- list(...); str_c(str_c(names(v), ": ", map_chr(v, \(x) format(round(x, 3), big.mark = " "))), collapse = "<br>") })
  leaflet::leaflet(places) |>
    leaflet::addProviderTiles(leaflet::providers$CartoDB.Positron) |>
    leaflet::addCircleMarkers(lng = ~lon, lat = ~lat, radius = 6 + 24 * sqrt(places[[size]] / max(places[[size]])),
                              color = "white", weight = 1, fillColor = pal(places[[measure]]), fillOpacity = 0.85,
                              label = label, popup = str_c("<b>", label, "</b><br>", popup)) |>
    leaflet::addLegend("bottomleft", pal = pal, values = places[[measure]], title = measure, opacity = 0.85)
}
