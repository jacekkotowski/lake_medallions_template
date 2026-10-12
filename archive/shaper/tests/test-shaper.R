# test-shaper.R — Shaper's init.sql and dashboards, checked without Docker: path mapping, mounts in
# step with docker-compose.yml, and every dashboard dry-run against a small simulated lake.

test_that("shaper_path maps every mounted path into the container and refuses the rest", {
  to_container <- shaper_path(cfg)
  expect_equal(to_container(file.path(cfg$paths$lake, "gold", "features", "*", "*.parquet")),
               "/lake/gold/features/*/*.parquet")
  expect_equal(to_container(file.path(cfg$paths$meta, "runs.csv")), "/meta/runs.csv")
  expect_equal(to_container(cfg$calendar_file), "/config/calendar.csv")
  outside <- "outside\\s+every\\s+Shaper\\s+mount"   # \\s+: cli wraps long messages
  expect_error(to_container(here::here("R", "setup.R")), outside)
  expect_error(to_container(str_c(cfg$paths$lake, "_old/x.parquet")), outside)   # a prefix is not a folder
})

test_that("docker-compose.yml mounts exactly the folders of config.yml mounts", {
  compose <- yaml::read_yaml(here::here("archive", "shaper", "docker-compose.yml"))
  shaper_dir <- here::here("archive", "shaper")
  mounts <- tibble(volume = unlist(compose$services$shaper$volumes)) |>
    separate_wider_delim(volume, ":", names = c("host", "container", "mode"), too_few = "align_start") |>
    filter(str_starts(host, fixed(".")), mode %in% "ro", container != compose$services$shaper$environment$SHAPER_INIT_SQL_FILE) |>
    mutate(host = normalizePath(file.path(shaper_dir, host), winslash = "/", mustWork = FALSE))
  expect_equal(arrange(select(mounts, host, container), container),
               arrange(shaper_mounts(cfg), container))
  expect_equal(str_remove(here::here(cfg$shaper$init_sql), "^.*/shaper/"), "init.sql")   # the file compose mounts
})

test_that("init.sql is the semantic layer with container paths, snapshotted", {
  f <- list(cfg = sim_cfg())
  f$cfg$shaper$mounts <- list("/lake", "/meta", "/config") |>
    set_names(c(f$cfg$paths$lake, f$cfg$paths$meta, dirname(f$cfg$calendar_file)))
  con <- test_con(f$cfg)
  run_rebuild(f$cfg, spec)
  init <- shaper_init_sql(f$cfg, con)
  expect_false(str_detect(init, fixed(f$cfg$paths$lake)))
  expect_match(init, "read_parquet('/lake/gold/features/*/*.parquet'", fixed = TRUE)
  expect_match(init, "read_csv('/meta/runs.csv'", fixed = TRUE)
  # translating the host paths of the R views, then snapshotting, gives exactly the Shaper SQL
  host <- as.character(views_sql(f$cfg, con)) |>
    str_replace_all(fixed(f$cfg$paths$lake), "/lake") |>
    str_replace_all(fixed(f$cfg$paths$meta), "/meta") |>
    str_replace_all(fixed(dirname(f$cfg$calendar_file)), "/config")
  expect_equal(str_remove(init, "^(--[^\n]*\n)+\n"),
               str_c(shaper_snapshot_sql(host, f$cfg$shaper$snapshot_schema, con), "\n"))
})

test_that("the snapshot gives the same rows as the views, and survives a restart", {
  sim <- sim_cfg()
  run_rebuild(sim, spec)
  live <- db_connect(sim)
  withr::defer(DBI::dbDisconnect(live))
  views <- views_register(live, sim)
  # a DuckDB file, as Shaper's: the init SQL runs again at every start on the same catalog
  db_file <- withr::local_tempfile(fileext = ".duckdb")
  snapshot_sql <- shaper_snapshot_sql(views_sql(sim, live), sim$shaper$snapshot_schema, live)
  walk(1:2, \(start) {
    con <- DBI::dbConnect(duckdb::duckdb(), db_file)
    DBI::dbExecute(con, snapshot_sql)
    DBI::dbDisconnect(con, shutdown = TRUE)
  })
  snap <- DBI::dbConnect(duckdb::duckdb(), db_file, read_only = TRUE)
  withr::defer(DBI::dbDisconnect(snap, shutdown = TRUE))
  tables <- DBI::dbGetQuery(snap, glue_sql("SELECT table_name FROM information_schema.tables
                                            WHERE table_schema = {sim$shaper$snapshot_schema}", .con = snap))$table_name
  expect_setequal(tables, c("events", "customer_day", "features", "calendar", "feature_catalog", "runs"))
  walk(views, \(v) {
    n <- \(con) DBI::dbGetQuery(con, glue_sql("SELECT count(*) AS n FROM {`v`}", .con = con))$n
    expect_equal(n(snap), n(live), label = str_c(v, " rows in the snapshot"))
  })
})

test_that("every dashboard runs without error on a simulated lake", {
  sim <- sim_cfg()
  run_rebuild(sim, spec)
  files <- list.files(here::here("archive", "shaper", "dashboards"), "\\.dashboard\\.sql$", full.names = TRUE, recursive = TRUE)
  expect_gte(length(files), 4)
  walk(files, \(file) {
    con <- db_connect(sim)            # a fresh connection per dashboard, as Shaper runs them
    withr::defer(DBI::dbDisconnect(con))
    views_register(con, sim)
    result <- shaper_dry_run(con, file)
    failed <- result |> filter(!is.na(error))
    expect(nrow(failed) == 0,
           str_c(basename(file), ", statement ", failed$statement, ": ", str_trunc(failed$error, 300), collapse = "\n"))
    # a chart or table that comes back empty on a full lake is almost always a wrong filter
    expect(all(result$rows > 0, na.rm = TRUE),
           str_c(basename(file), ": empty result in statement(s) ", str_flatten(result$statement[result$rows %in% 0], ", ")))
  })
})
