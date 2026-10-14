#!/usr/bin/env Rscript
# 42_report.R — step 42: render dashboards/reports/models.qmd (the static models report) from the
# current lake and models, then check it.
# Usage: Rscript scripts/42_report.R      (after scripts/run_rebuild.R and the 3x training scripts)
# Checks: the render succeeds (an R error fails it), every section of the .qmd is in the HTML,
# no section says a model is missing unless that model file is really absent, the file stays under
# config dashboard.max_html_mb, and no entity id column leaks into a table (rule 4 of
# dashboards/CLAUDE.md: aggregates only in a file that is emailed). Exits 1 if anything fails.
source(here::here("R", "setup.R"))
qmd  <- here::here("dashboards", "reports", "models.qmd")
html <- here::here("dashboards", "reports", "models.html")
fail <- \(...) { cli::cli_alert_danger(str_c(...)); quit(status = 1) }
check <- \(ok, what) { if (ok) cli::cli_alert_success(what) else fail(what) }

ok <- tryCatch({ quarto::quarto_render(qmd, quiet = TRUE); TRUE },
               error = \(e) { message(conditionMessage(e)); FALSE })
check(ok && file.exists(html), "render succeeded")

page <- rvest::read_html(html)
wanted <- str_subset(read_lines(qmd), "^## ") |> str_remove("^## ")
found <- rvest::html_elements(page, "h2") |> rvest::html_text2() |> str_trim()
check(all(wanted %in% found), glue("all {length(wanted)} sections present"))

text <- rvest::html_text2(page)
absent <- c(churn = "The churn model", revenue = "The revenue model", segments = "The segments model") |>
  keep_at(\(name) file.exists(file.path(cfg$paths$models, str_c(name, ".rds"))))
check(!any(str_detect(text, fixed(str_c(absent, " is not available")))), "every trained model is reported")

headers <- rvest::html_elements(page, "th") |> rvest::html_text2()
check(!cfg$entity %in% headers, glue("no `{cfg$entity}` column in any table"))

size_mb <- round(file.size(html) / 1024^2, 1)
check(size_mb <= cfg$dashboard$max_html_mb, glue("{size_mb} MB, budget {cfg$dashboard$max_html_mb} MB"))
cli::cli_alert_success("dashboards/reports/models.html: all checks passed.")
