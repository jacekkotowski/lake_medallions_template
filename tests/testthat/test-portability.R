# test-portability.R — the project runs on any machine: no absolute paths in code, config or docs.
# Paths come from config/config.yml through here::here(); a drive letter or a home folder in a
# tracked file only works on the machine that wrote it.

test_that("no file of the project hard-codes an absolute path", {
  folders <- c("R", "scripts", "sql", "config", "apps", "dashboards", "docs", "tests")
  files <- here::here(folders) |>
    list.files(pattern = "\\.(R|qmd|sql|yml|csv|md)$", recursive = TRUE, full.names = TRUE) |>
    str_subset("/(_freeze|_site|fixtures)/", negate = TRUE) |>
    setdiff(here::here("tests", "testthat", "test-portability.R"))
  hits <- tibble(file = files, line = map(files, read_lines)) |>
    unnest_longer(line, indices_to = "n") |>
    filter(str_detect(line, "\\b[A-Za-z]:[/\\\\]|/Users/|/home/")) |>
    mutate(file = str_remove(file, str_c(here::here(), "/")))
  expect_equal(nrow(hits), 0, info = str_c(hits$file, ":", hits$n, collapse = "\n"))
})
