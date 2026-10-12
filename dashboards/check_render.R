# Vendored from the sibling project RD_Quarto_Example, tools/check_render.R (commit e05d323); the only change
# is plain library() calls instead of pacman::p_load(). Run it through scripts/render_dashboard.R.
#
# Verifies a rendered dashboard. The render exits 0 even when linking is broken,
# the Totals are not totals, or every pair has stacked full-width - so the build
# is only trustworthy once this has passed.
#
#   Rscript tools/check_render.R                     # dashboard.qmd / .html
#   Rscript tools/check_render.R my.qmd my.html
#   Rscript tools/check_render.R dashboard.qmd out.html config=path/config.R
#
# Expectations are not hard-coded. The script re-runs the .qmd's own chunks
# (all but the one that knits the generated markup), so it knows the node table,
# the generated markup and the config exactly as the render did, and compares
# them with the widgets actually embedded in the HTML. Exits 1 on any FAIL.
# name=value arguments override the .qmd's params, as -P name:value did for
# the render; pass the same ones or the check compares against another report.

suppressPackageStartupMessages({
  library(dplyr); library(purrr); library(stringr); library(readr); library(tibble)
  library(rvest); library(jsonlite); library(withr); library(rmarkdown)
})

args       <- commandArgs(trailingOnly = TRUE)
overrides  <- str_subset(args, "=")
positional <- setdiff(args, overrides)
qmd  <- if (length(positional) >= 1) positional[1] else "dashboard.qmd"
html <- if (length(positional) >= 2) positional[2] else str_replace(qmd, "\\.qmd$", ".html")

params <- modifyList(
  yaml_front_matter(qmd)$params %||% list(),
  as.list(set_names(str_remove(overrides, "^[^=]*="), str_extract(overrides, "^[^=]*")))
)


# ---- what the render should have produced ------------------------------------

# Every ```{r} chunk of the .qmd except the asis one that knits the markup:
# running that would only print it. Evaluated in a fresh environment, from the
# .qmd's own directory, exactly as knitr would.
qmd_code <- function(path) {
  lines  <- read_lines(path)
  starts <- which(str_detect(lines, "^```\\{r"))
  ends   <- map_int(starts, \(s) s + which(str_detect(lines[-(1:s)], "^```\\s*$"))[1])
  map2(starts, ends, \(s, e) lines[(s + 1):(e - 1)]) |>
    discard(\(chunk) any(str_detect(chunk, "^#\\|\\s*output:\\s*asis")))
}

#
# Every panel warns "Ignoring unknown aesthetics: text": that is how ggplotly's
# tooltip idiom works, not a fault, and the render hides it the same way.
env <- new.env()
env$params <- params
with_dir(dirname(qmd), suppressWarnings(suppressMessages(
  walk(qmd_code(basename(qmd)), \(chunk) eval(parse(text = chunk), envir = env))
)))

nodes      <- env$nodes
categories <- env$categories
y_var      <- env$y_var

# Depth = how many category columns a node is split by: 0 for the grand total.
nodes$.depth <- rowSums(!is.na(nodes[categories]))

# The generated markup lists the widgets in the order they appear on the page,
# which is how HTML widget k is matched back to the node it should show.
page_order <- env$markup |>
  str_subset("^\\w+\\[\\[\\d+\\]\\]$") |>
  str_extract("\\d+") |>
  as.integer()
expected <- nodes[match(page_order, nodes$.node), ]


# ---- what the render did produce ---------------------------------------------

page    <- read_html(html)
widgets <- page |>
  html_elements("script[type='application/json'][data-for^='htmlwidget-']") |>
  html_text() |>
  map(\(json) fromJSON(json, simplifyVector = FALSE))

tables <- keep(widgets, \(w) identical(w$x$tag$name, "Reactable")) |>
  map(\(w) w$x$tag$attribs)
plots  <- keep(widgets, \(w) !is.null(w$x$layout$plot_bgcolor)) |>
  map(\(w) w$x)

table_group <- map_chr(tables, \(t) t$crosstalkGroup %||% NA_character_)
plot_group  <- map_chr(plots,  \(p) p$highlight$ctGroups[[1]] %||% NA_character_)
table_keys  <- map(tables, \(t) unlist(t$crosstalkKey))
plot_keys   <- map(plots,  \(p) unique(unlist(map(p$data, "key"))))
table_y     <- map_dbl(tables, \(t) sum(unlist(t$data[[y_var]])))


# ---- checks ------------------------------------------------------------------

results <- list()
check <- function(name, ok, detail = "") {
  results[[name]] <<- isTRUE(ok)
  cat(sprintf("%s  %s%s\n", if (isTRUE(ok)) "PASS" else "FAIL", name,
              if (nzchar(detail)) paste0("  (", detail, ")") else ""))
}

n <- nrow(nodes)
check("one table and one plot per node",
      length(tables) == n && length(plots) == n && length(page_order) == n,
      sprintf("nodes %d, markup %d, tables %d, plots %d",
              n, length(page_order), length(tables), length(plots)))

# Everything below compares widget k with node k, so it needs equal counts.
if (length(tables) == n && length(plots) == n) {

  check("each pair shares one crosstalk group, no group reused",
        !anyNA(table_group) && all(table_group == plot_group) &&
          !anyDuplicated(table_group))

  # A duplicate key means the aggregation no longer matches the key: reactable
  # resolves a key to a single row, so linking silently half-works.
  check("no duplicate crosstalkKey in any table",
        !any(map_lgl(table_keys, anyDuplicated)))

  # Both directions of brushing work only if the two widgets use one key set.
  check("plot keys match table keys in every pair",
        all(map2_lgl(table_keys, plot_keys, \(t, p) setequal(t, p))))

  # The proof that a Total is a total, not a filtered subset: at every depth
  # the nodes partition the data, so each depth sums to the grand total.
  raw_total <- sum(nodes$.df[[which(nodes$.depth == 0)]][[y_var]])
  by_depth  <- tapply(table_y, expected$.depth, sum)
  check(sprintf("%s summed at every depth equals the raw total", y_var),
        all(abs(by_depth - raw_total) < 1e-6 * max(1, abs(raw_total))),
        sprintf("raw %s; by depth %s", format(raw_total, big.mark = ","),
                paste(format(by_depth, big.mark = ","), collapse = " / ")))

  # Stronger than the depth check: each tab shows its own node's data, which
  # catches a panels/nodes misalignment that still renders perfectly.
  node_y <- map_dbl(expected$.df, \(df) sum(df[[y_var]]))
  check(sprintf("every tab's %s matches its node", y_var),
        all(abs(table_y - node_y) < 1e-6 * pmax(1, abs(node_y))))
}

# One tabset per node that is split further but is not the page level itself.
tabsets <- length(html_elements(page, ".panel-tabset"))
check("one tabset per intermediate node",
      tabsets == sum(nodes$.depth >= 1 & nodes$.depth < length(categories)),
      sprintf("%d tabsets", tabsets))

# Without styles.css Quarto still writes a complete-looking file, with every
# pair stacked full-width. The col-xs-6 rule is the one bscols(c(6, NA)) needs.
check("styles.css Bootstrap 3 shim is inlined",
      str_detect(read_file(html), "crosstalk-bscols\\s*>\\s*\\.row\\s*>\\s*\\.col-xs-6"))

failed <- names(keep(results, isFALSE))
cat(sprintf("\n%d/%d checks passed\n", length(results) - length(failed), length(results)))
if (length(failed)) quit(status = 1)
