# audit #74 P1-5: the library RNG-hygiene law. A face that seeds the base
# RNG for its own reproducibility must hand the caller back the very stream
# the caller had -- the face's seed is an argument, not a side effect.
# Four faces of the law: stream continuity at every lightweight face, the
# no-residue rule for a session that never touched the RNG, the same rule in
# a genuinely fresh Rscript child (no `.Random.seed` and no C-global residue,
# including the RNGkind tuple where R exposes binom.kind), and a static
# gate proving every set.seed site in R/ rides the snapshot/restore pair
# (the static face covers the heavyweight calibration/driver sites that
# cannot afford a per-call stream replay here).

.ms_rh_keys <- function() msuiter:::.ms_rng_state_keys

.ms_rh_reseed <- function() {
  set.seed(
    20261105L,
    kind = "Mersenne-Twister",
    normal.kind = "Inversion",
    sample.kind = "Rejection"
  )
}

# The caller's law: two draws before the face, the face, two draws after
# -- the four must read as one uninterrupted stream from one seed.
expect_rh_stream <- function(expr) {
  force(expr)
  .ms_rh_reseed()
  a <- suppressWarnings(rnorm(2L))
  suppressWarnings(suppressMessages(force(expr)))
  b <- suppressWarnings(rnorm(2L))
  .ms_rh_reseed()
  ref <- suppressWarnings(rnorm(4L))
  testthat::expect_identical(a, ref[1:2])
  testthat::expect_identical(
    b,
    ref[3:4],
    info = "the face left its seed on the user's global stream"
  )
}

test_that("seeding faces leave the user stream where the user left it", {
  expo <- matrix(
    c(10, 5, 1, 20, 3, 2, 5, 5, 5, 1, 2, 7),
    nrow = 3,
    ncol = 4,
    dimnames = list(c("S1", "S2", "S3"), paste0("T", 1:4))
  )
  expect_rh_stream(ms_embed(expo, method = "kmeans", clusters = 2L, seed = 41))
  labels <- msuiter:::.ms_io_channel_tables()$SBS96
  sig <- matrix(1 / 96, 96, 1, dimnames = list(labels, "FLAT"))
  expo2 <- matrix(1, 1, 2, dimnames = list("FLAT", c("A", "B")))
  expect_rh_stream(ms_simulate(
    sig,
    expo2,
    arm = "multinomial",
    burden = 500,
    seed = 11
  ))
  expect_rh_stream(msuiter:::.ms_null_emp_pvalue(
    0.5,
    m = 96,
    n_draws = 500,
    seed = 7
  ))
  expect_rh_stream(msuiter:::.ms_null_emp_pvalue_conditional(
    0.5,
    profile = rep(1 / 96, 96),
    burden = 1000,
    n_draws = 500,
    seed = 3
  ))
  cat1 <- ms_catalog(
    matrix(seq_len(96) * 2L, 96, 1, dimnames = list(labels, "S")),
    list(name = "SBS96", labels = labels),
    "S",
    provenance = list(genome = "GRCh37")
  )
  expect_rh_stream(ms_downsample(cat1, depth = 100, seed = 7))
})

test_that("a session that never touched the RNG keeps it untouched", {
  # The restore must REMOVE the state variables a pristine session never
  # had -- re-setting them from a blank snapshot would forge them.
  g <- globalenv()
  keys <- .ms_rh_keys()
  present <- keys[vapply(
    keys,
    function(k) exists(k, envir = g, inherits = FALSE),
    logical(1L)
  )]
  saved <- mget(present, envir = g)
  on.exit(
    {
      for (k in present) {
        assign(k, saved[[k]], envir = g)
      }
    },
    add = TRUE
  )
  rm(list = present, envir = g)
  expo <- matrix(
    c(10, 5, 1, 20, 3, 2, 3, 9, 4),
    nrow = 3,
    ncol = 3,
    dimnames = list(c("S1", "S2", "S3"), c("A", "B", "C"))
  )
  suppressWarnings(suppressMessages(
    ms_embed(expo, method = "kmeans", clusters = 2L, seed = 9)
  ))
  forged <- keys[vapply(
    keys,
    function(k) exists(k, envir = g, inherits = FALSE),
    logical(1L)
  )]
  expect_identical(forged, character())
})

.rh_root <- function(start = testthat::test_path()) {
  d <- normalizePath(start)
  while (nzchar(dirname(d)) != nchar(d)) {
    if (file.exists(file.path(d, "DESCRIPTION"))) {
      desc <- readLines(file.path(d, "DESCRIPTION"), warn = FALSE)
      # The Built: discriminator (helper-check-layout.R's banked pattern):
      # an INSTALLED DESCRIPTION also says `Package: msuiter`, and without
      # this guard covr's installed testthat child resolves the root INTO
      # the install tree -- the scan below then reads zero files and PASSES
      # BLIND (offenders == character(0) on an empty roster), the silent
      # twin of the abort-contract shard-4 death (scheduled run 46012520485,
      # adjudicated in paper/devlog-2026-11-28-t5-covr-shard4-adjudication.qmd).
      if (
        any(grepl("^Package: msuiter", desc)) &&
          !any(grepl("^Built:", desc, useBytes = FALSE))
      ) {
        return(d)
      }
    }
    d <- dirname(d)
  }
  # The simulated check layout runs the copied tests as a sibling of the
  # package dir -- no DESCRIPTION ancestry there. Absent root is then the
  # check-context signal, spoken by the unit's sanctioned skip, not a stop.
  NA_character_
}

test_that("every library set.seed site rides the snapshot/restore guard", {
  # Function-level containment: any top-level function in R/ that seeds the
  # base RNG must also carry the snapshot/restore pair -- a 4-line look-behind
  # would miss the driver's loop-seeded face.
  root <- .rh_root()
  if (is.na(root)) {
    skip(paste0(
      "the static scan reads the R/ sources plain text: requires the ",
      "source checkout, which the check layout does not ship ",
      "(R CMD check context)"
    ))
  }
  files <- list.files(
    file.path(root, "R"),
    pattern = "[.]R$",
    full.names = TRUE
  )
  files <- files[basename(files) != "rng-hygiene.R"]
  offenders <- character()
  offenders_pin <- character()
  for (f in files) {
    lines <- readLines(f, warn = FALSE)
    starts <- grep(
      "^[a-zA-Z._][^.]*[[:space:]]*<-[[:space:]]*function[(]",
      lines
    )
    ends <- c(starts[-1L] - 1L, length(lines))
    keeps <- grepl("^[[:space:]]*set[.]seed[(]", lines)
    binoms <- grepl("stats::rmultinom[(]", lines, fixed = FALSE)
    for (b in seq_along(starts)) {
      blk <- starts[b]:ends[b]
      if (
        any(keeps[blk]) &&
          !any(grepl(".ms_rng_snapshot(", lines[blk], fixed = TRUE))
      ) {
        first <- which(keeps[blk])[1L]
        offenders <- c(offenders, sprintf("%s:%d", basename(f), blk[first]))
      }
      # A seeded face that draws through rmultinom()/rbinom() (rmultinom
      # calls rbinom per channel) also needs the default-kind pin: on bases
      # exposing binom.kind (R-devel) the caller's binomial generator would
      # otherwise change the seeded bytes.
      if (
        any(keeps[blk]) &&
          any(binoms[blk]) &&
          !any(grepl(".ms_rng_pin_default(", lines[blk], fixed = TRUE))
      ) {
        first <- which(binoms[blk])[1L]
        offenders_pin <- c(
          offenders_pin,
          sprintf("%s:%d", basename(f), blk[first])
        )
      }
    }
  }
  # Firing control: an un-guarded seeding function must be caught -- the
  # scan is not reading an empty window.
  ctrl <- c("bad_face <- function() {", "  set.seed(42)", "  runif(1)", "}")
  keeps_ctrl <- grepl("^[[:space:]]*set[.]seed[(]", ctrl)
  expect_true(
    any(keeps_ctrl[1:4]) &&
      !any(grepl(".ms_rng_snapshot(", ctrl, fixed = TRUE))
  )
  expect_identical(offenders, character())
  # Firing control for the binomial pin: a seeded rmultinom face without
  # the pin must be caught too.
  ctrl_pin <- c(
    "bad_draw <- function() {",
    "  saved <- .ms_rng_snapshot()",
    "  set.seed(42)",
    "  stats::rmultinom(1L, 10L, c(0.5, 0.5))",
    "}"
  )
  expect_true(
    any(grepl("^[[:space:]]*set[.]seed[(]", ctrl_pin)) &&
      any(grepl("stats::rmultinom[(]", ctrl_pin, fixed = FALSE)) &&
      !any(grepl(".ms_rng_pin_default(", ctrl_pin, fixed = TRUE))
  )
  expect_identical(offenders_pin, character())
})

test_that("a fresh Rscript child sees its RNG state unchanged after a seeding face", {
  # The pristine-session arm in a genuinely fresh process: no .Random.seed
  # exists at startup, so the C RNG-kind globals have no mirror carrying
  # them. On R-devel the pin sets Binom_kind as well; a mirror-only restore
  # would remove .Random.seed and leave the pinned binomial kind behind
  # (GetRNGstate on an unbound .Random.seed reloads only RNG_kind). The
  # child prints its own tuple before and after the call and the existence
  # of .Random.seed; the parent asserts both round-trip identically.
  script <- tempfile("rh-fresh-", fileext = ".R")
  out <- tempfile("rh-fresh-out-")
  err <- tempfile("rh-fresh-err-")
  on.exit(unlink(c(script, out, err)), add = TRUE)
  writeLines(
    c(
      'cat(paste(RNGkind(), collapse = "|"), "\\n", sep = "")',
      'cat(exists(".Random.seed", envir = globalenv(), inherits = FALSE), "\\n", sep = "")',
      "suppressMessages(library(msuiter))",
      'labels <- msuiter:::.ms_io_channel_tables()$SBS96',
      'sig <- matrix(1 / 96, 96, 1, dimnames = list(labels, "FLAT"))',
      'expo <- matrix(1, 1, 2, dimnames = list("FLAT", c("A", "B")))',
      'invisible(ms_simulate(sig, expo, arm = "multinomial", burden = 500, seed = 11))',
      'cat(paste(RNGkind(), collapse = "|"), "\\n", sep = "")',
      'cat(exists(".Random.seed", envir = globalenv(), inherits = FALSE), "\\n", sep = "")'
    ),
    script
  )
  st <- suppressWarnings(system2(
    .ms_rscript(),
    c("--vanilla", script),
    stdout = out,
    stderr = err
  ))
  expect_identical(
    as.integer(st),
    0L,
    info = paste0(readLines(err, warn = FALSE), collapse = " | ")
  )
  lines <- readLines(out, warn = FALSE)
  expect_length(lines, 4L)
  expect_identical(
    lines[3L],
    lines[1L],
    info = "the child's RNGkind() tuple leaked out of the seeding face"
  )
  expect_identical(lines[2L], "FALSE")
  expect_identical(
    lines[4L],
    "FALSE",
    info = "the seeding face forged .Random.seed in a pristine session"
  )
})
