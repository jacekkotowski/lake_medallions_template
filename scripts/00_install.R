#!/usr/bin/env Rscript
# 00_install.R — install the exact package versions of renv.lock into the project library.
# Usage: Rscript scripts/00_install.R      (once per machine, from the project root; R 4.6 or newer)
# .Rprofile activates renv on every R start in this folder, so scripts, tests, docs and the app all
# use this library. Adding a package: install it, use it, then run renv::snapshot() and commit
# renv.lock (and log the dependency in DECISIONS.md, CLAUDE.md rule 9).
if (!requireNamespace("renv", quietly = TRUE)) {
  install.packages("renv", repos = "https://cloud.r-project.org")
}
renv::restore(prompt = FALSE)
status <- renv::status()
if (!isTRUE(status$synchronized)) quit(status = 1)
message("Project library matches renv.lock. Next: Rscript scripts/run_rebuild.R")
