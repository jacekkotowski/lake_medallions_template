# helper-shaper.R — loaded by testthat before test-shaper.R: the core test helpers (helper.R loads
# the pipeline and attaches the tidyverse), then the Shaper extra and its settings.
source(here::here("tests", "testthat", "helper.R"), encoding = "UTF-8", local = environment())
source(here::here("tests", "testthat", "helper-fixture.R"), encoding = "UTF-8", local = environment())
source(here::here("archive", "shaper", "R", "shaper.R"), encoding = "UTF-8", local = environment())
cfg <- shaper_cfg(cfg)
