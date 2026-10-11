#!/usr/bin/env Rscript
# render_dashboard.R — render dashboards/dashboard.qmd from the current lake, then verify it.
# Usage: Rscript scripts/render_dashboard.R                  (after scripts/run_rebuild.R or run_daily.R)
#        Rscript scripts/render_dashboard.R path/config.R    (another report from the same template)
# The render's exit code proves little: a dashboard can render with unlinked widgets, Totals that
# are not totals, or every pair stacked full-width. dashboards/check_render.R parses the widgets out
# of the HTML and checks all of that; this script then checks the size against
# config dashboard.max_html_mb. Exits 1 if anything fails.
cfg <- yaml::read_yaml(here::here("config", "config.yml"))
config <- commandArgs(trailingOnly = TRUE)[1]
qmd  <- here::here("dashboards", "dashboard.qmd")
html <- here::here("dashboards", "dashboard.html")
fail <- \(...) { message(...); quit(status = 1) }

ok <- tryCatch({
  quarto::quarto_render(qmd, execute_params = if (!is.na(config)) list(config = normalizePath(config, winslash = "/")),
                        quiet = TRUE)
  TRUE
}, error = \(e) { message(conditionMessage(e)); FALSE })
if (!ok) fail("Render failed.")

check_args <- c(here::here("dashboards", "check_render.R"), qmd, html,
                if (!is.na(config)) paste0("config=", normalizePath(config, winslash = "/")))
if (system2(file.path(R.home("bin"), "Rscript"), shQuote(check_args)) != 0) fail("check_render.R failed.")

size_mb <- round(file.size(html) / 1024^2, 1)
if (size_mb > cfg$dashboard$max_html_mb) {
  fail("dashboard.html is ", size_mb, " MB, over dashboard.max_html_mb = ", cfg$dashboard$max_html_mb, ".")
}
cli::cli_alert_success("dashboards/dashboard.html: {size_mb} MB, all checks passed.")
