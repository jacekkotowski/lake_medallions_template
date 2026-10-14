# =============================================================================
# Step 35 · campaign — an event study: did a campaign change behaviour, and for whom?
#   PRE (two halves) | ACTION (the campaign's dates in config/calendar.csv) | POST
# Groups, among entities active in PRE (the same rule for everyone, or the background would hold
# customers who had already left and their decline would look like an effect):
#   responded · contacted, no response · not contacted
# Effect = difference-in-differences of a KPI per day: (treated ACTION - PRE) - (control ACTION -
# PRE), the same for POST, with a bootstrap over entities. Two comparisons:
#   contacted vs not contacted   — the effect of *sending* the campaign (intent to treat); fair
#                                  when contacts are drawn at random, as in the simulator
#   responded vs not contacted   — the effect on *participants*; self-selected, so read it with the
#                                  placebo (PRE late - PRE early, which should be ~0)
# Reads:   bronze events (contact / response per campaign), silver customer_day, the segments view
# Writes:  nothing to the lake (an analysis); scripts/35_campaign.R writes data/_meta/campaign_effects.csv
# Checks:  a placebo window (PRE late - PRE early) tests the parallel-trends assumption
# Config:  models.campaign.* in config/domain.yml; config/calendar.csv
# Run:     Rscript scripts/35_campaign.R [moment_id]
# Called by: scripts/35_campaign.R; tests; docs
# Ported (cleaned) from RD_churn 07_campaign_event_study (periods, PRE-active eligibility,
# scaffolded KPIs, net effect with bootstrap; its reaction clusters are step 31's segments here).
# =============================================================================

#' Run the whole study for one campaign
#' @param con DBI connection; @param cfg config list
#' @param moment_id a campaign's moment_id in calendar.csv; NULL = models.campaign.campaign
#' @return list(campaign, periods, sizes, timeline, effects, by_segment)
campaign_study <- function(con, cfg, moment_id = NULL) {
  c <- cfg$models$campaign
  withr::local_seed(cfg$models$seed)   # the bootstrap
  campaign <- campaign_pick(con, cfg, moment_id %||% c$campaign)
  periods <- campaign_periods(campaign, c)
  groups <- campaign_groups(con, cfg, campaign, periods)
  rates <- campaign_rates(con, cfg, groups, periods)
  list(campaign = campaign, periods = periods,
       sizes = count(groups, group, name = "entities"),
       timeline = campaign_timeline(con, cfg, groups, periods),
       effects = campaign_effects(rates, c),
       by_segment = campaign_by_segment(con, cfg, rates, campaign, c))
}

#' The campaign to study: a moment_id, or "latest" = the last campaign whose POST is loaded
#' @param con DBI connection; @param cfg config list; @param which moment_id or "latest"
#' @return one-row tibble(moment_id, name, start_date, end_date)
campaign_pick <- function(con, cfg, which) {
  last_day <- max(lake_dates(cfg, "silver", "customer_day", "activity_date"))
  campaigns <- gold_calendar(con, cfg) |> filter(moment_type == "campaign") |> collect() |>
    mutate(complete = end_date + cfg$models$campaign$post_days <= last_day)
  pick <- if (identical(which, "latest")) slice_max(filter(campaigns, complete), start_date, n = 1)
          else filter(campaigns, moment_id == which)
  if (nrow(pick) != 1) cli::cli_abort("No campaign {.val {which}} with its POST period loaded (data end {last_day}).")
  select(pick, moment_id, name, start_date, end_date)
}

#' Every day of the study and its period
#' @param campaign from `campaign_pick()`; @param c models.campaign settings
#' @return tibble(date, period), period in PRE_EARLY, PRE_LATE, ACTION, POST
campaign_periods <- function(campaign, c) {
  pre <- seq(campaign$start_date - c$pre_days, campaign$start_date - 1, by = "day")
  bind_rows(
    tibble(date = pre, period = if_else(seq_along(pre) <= length(pre) / 2, "PRE_EARLY", "PRE_LATE")),
    tibble(date = seq(campaign$start_date, campaign$end_date, by = "day"), period = "ACTION"),
    tibble(date = seq(campaign$end_date + 1, campaign$end_date + c$post_days, by = "day"), period = "POST"))
}

#' The study population (active in PRE) and its groups
#' @param con DBI connection; @param cfg config list; @param campaign one campaign; @param periods study days
#' @return tibble(<entity>, group)
campaign_groups <- function(con, cfg, campaign, periods) {
  c <- cfg$models$campaign
  e <- rlang::sym(cfg$entity)
  pre <- range(periods$date[str_starts(periods$period, "PRE")])
  active_pre <- lake_tbl(con, cfg, "silver", "customer_day", "activity_date") |>
    filter(between(activity_date, !!pre[1], !!pre[2]), is_active == 1) |>
    distinct(!!e)
  reached <- lake_tbl(con, cfg, "bronze", "events", "event_date") |>
    filter(.data[[c$campaign_column]] == !!campaign$moment_id) |>
    mutate(event_type = str_to_lower(str_trim(event_type))) |>
    summarise(contacted = max(as.integer(!!rlang::parse_expr(c$contacted)), na.rm = TRUE),
              responded = max(as.integer(!!rlang::parse_expr(c$responded)), na.rm = TRUE), .by = !!e)
  active_pre |>
    left_join(reached, by = cfg$entity) |>
    collect() |>
    transmute(!!e, group = case_when(responded == 1 ~ "responded",
                                     contacted == 1 ~ "contacted, no response",
                                     .default = "not contacted")) |>
    arrange(!!e)
}

#' KPI per day for each entity and period, with zeros for days without activity (a scaffold:
#' without it, inactive entities would silently drop out of the averages)
#' @param con DBI connection; @param cfg config list; @param groups from `campaign_groups()`
#' @param periods study days
#' @return tibble(<entity>, group, kpi, PRE, PRE_EARLY, PRE_LATE, ACTION, POST) — values per day
campaign_rates <- function(con, cfg, groups, periods) {
  kpis <- cfg$models$campaign$kpis
  DBI::dbWriteTable(con, "campaign_entities", select(groups, all_of(cfg$entity)), temporary = TRUE, overwrite = TRUE)
  sums <- lake_tbl(con, cfg, "silver", "customer_day", "activity_date") |>
    inner_join(copy_inline(con, periods), by = c(activity_date = "date")) |>
    semi_join(tbl(con, "campaign_entities"), by = cfg$entity) |>
    summarise(!!!map(kpis, \(k) rlang::expr(sum(!!rlang::parse_expr(k), na.rm = TRUE))),
              .by = c(all_of(cfg$entity), period)) |>
    collect()
  days <- count(periods, period, name = "days")
  groups |>
    cross_join(days) |>
    left_join(sums, by = c(cfg$entity, "period")) |>
    pivot_longer(all_of(names(kpis)), names_to = "kpi") |>
    mutate(value = coalesce(as.numeric(value), 0)) |>
    pivot_wider(id_cols = c(all_of(cfg$entity), group, kpi), names_from = period,
                values_from = c(value, days)) |>
    mutate(PRE = (value_PRE_EARLY + value_PRE_LATE) / (days_PRE_EARLY + days_PRE_LATE),
           PRE_EARLY = value_PRE_EARLY / days_PRE_EARLY, PRE_LATE = value_PRE_LATE / days_PRE_LATE,
           ACTION = value_ACTION / days_ACTION, POST = value_POST / days_POST) |>
    select(all_of(cfg$entity), group, kpi, PRE, PRE_EARLY, PRE_LATE, ACTION, POST)
}

#' Daily KPI averages per group over the study window (for the timeline chart)
#' @param con DBI connection; @param cfg config list; @param groups; @param periods study days
#' @return tibble(date, period, group, kpi, value) — the mean per entity of the group
campaign_timeline <- function(con, cfg, groups, periods) {
  kpis <- cfg$models$campaign$kpis
  DBI::dbWriteTable(con, "campaign_entities", groups, temporary = TRUE, overwrite = TRUE)
  lake_tbl(con, cfg, "silver", "customer_day", "activity_date") |>
    filter(between(activity_date, !!min(periods$date), !!max(periods$date))) |>
    inner_join(tbl(con, "campaign_entities"), by = cfg$entity) |>
    summarise(!!!map(kpis, \(k) rlang::expr(sum(!!rlang::parse_expr(k), na.rm = TRUE))),
              .by = c(activity_date, group)) |>
    collect() |>
    right_join(cross_join(rename(periods, activity_date = date), distinct(groups, group)), by = c("activity_date", "group")) |>
    left_join(count(groups, group, name = "entities"), by = "group") |>
    pivot_longer(all_of(names(kpis)), names_to = "kpi") |>
    transmute(date = activity_date, period, group, kpi, value = coalesce(as.numeric(value), 0) / entities) |>
    arrange(kpi, group, date)
}

#' Difference-in-differences with a bootstrap over entities, for both comparisons and every KPI
#' @param rates from `campaign_rates()`; @param c models.campaign settings
#' @return tibble(comparison, kpi, window, effect, lower, upper, treated_pre, relative, treated, control)
campaign_effects <- function(rates, c) {
  comparisons <- tribble(~comparison, ~treated,
                         "contacted vs not contacted", c("responded", "contacted, no response"),
                         "responded vs not contacted", "responded")
  windows <- c(placebo = "PRE_LATE - PRE_EARLY", action = "ACTION - PRE", post = "POST - PRE")
  pmap(comparisons, \(comparison, treated) {
    rates |>
      filter(group %in% c(treated, "not contacted")) |>
      mutate(arm = if_else(group %in% treated, "treated", "control"),
             placebo = PRE_LATE - PRE_EARLY, action = ACTION - PRE, post = POST - PRE) |>
      pivot_longer(names(windows), names_to = "window", values_to = "change") |>
      summarise(campaign_did(change[arm == "treated"], change[arm == "control"], c$bootstrap_reps),
                treated_pre = mean(PRE[arm == "treated"]),
                treated = sum(arm == "treated"), control = sum(arm == "control"), .by = c(kpi, window)) |>
      mutate(comparison = comparison, .before = 1)
  }) |>
    list_rbind() |>
    mutate(relative = effect / treated_pre, window = factor(window, names(windows)), .after = treated_pre) |>
    arrange(comparison, kpi, window)
}

#' One difference of mean changes, with a percentile bootstrap (entities resampled within arms)
#' @param treated,control per-entity changes; @param reps bootstrap replicates
#' @return tibble(effect, lower, upper)
campaign_did <- function(treated, control, reps) {
  if (length(treated) == 0 || length(control) == 0) return(tibble(effect = NA_real_, lower = NA_real_, upper = NA_real_))
  boot <- map_dbl(seq_len(reps), \(i) mean(sample(treated, replace = TRUE)) - mean(sample(control, replace = TRUE)))
  tibble(effect = mean(treated) - mean(control),
         lower = unname(quantile(boot, 0.025)), upper = unname(quantile(boot, 0.975)))
}

#' The "sending" effect during ACTION per behaviour segment (step 31), on the last snapshot
#' before the campaign; NULL while no segments exist
#' @param con DBI connection; @param cfg config list; @param rates; @param campaign; @param c settings
#' @return tibble(segment_name, kpi, effect, lower, upper, treated, control), or NULL
campaign_by_segment <- function(con, cfg, rates, campaign, c) {
  days <- lake_dates(cfg, "gold", "segments", "snapshot_date")
  before <- days[days < campaign$start_date]
  if (length(before) == 0) return(NULL)
  segs <- lake_tbl(con, cfg, "gold", "segments", "snapshot_date") |>
    filter(snapshot_date == !!max(before)) |>
    select(all_of(cfg$entity), segment_name) |>
    collect()
  rates |>
    inner_join(segs, by = cfg$entity) |>
    mutate(sent = group != "not contacted", change = ACTION - PRE) |>
    summarise(campaign_did(change[sent], change[!sent], c$bootstrap_reps),
              treated = sum(sent), control = sum(!sent), .by = c(segment_name, kpi)) |>
    filter(pmin(treated, control) >= c$min_entities) |>   # too few to say anything
    arrange(kpi, desc(effect))
}
