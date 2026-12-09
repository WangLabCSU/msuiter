# test-compat-matrix.R: the reverse-dependency compatibility matrix face
# (ARCHITECTURE 3.4 / A17). Five public surfaces promise a monthly
# reverse-dependency compatibility matrix over the certified engines; this
# tool is the honoured instrument -- a dormant guard reading the MEASURED
# CRAN reverse-dependency set, staying a no-op unless it is non-empty.
#   tools/compat-matrix.R  (--revdeps-json=<fixture> | --live)
#       DORMANT on the empty measured set; ARMED on a non-empty roster;
#       refuses to fabricate a matrix out of an empty or unparseable body.
# Every rule carries a firing control, and a source law forbids the guard
# from ever installing a package. The empty fixture is the verbatim byte
# capture of the crandb probe banked on 2026-12-08 ({} -- 2 bytes).

.cm_root <- function() {
  if (is.na(.ms_root)) {
    skip('repository checkout not locatable (R CMD check context)')
  }
  t <- file.path(.ms_root, 'tools', 'compat-matrix.R')
  if (!file.exists(t)) {
    stop('tools/compat-matrix.R missing (A17 defect)')
  }
  t
}

.cm_run <- function(args) {
  res <- suppressWarnings(system2(
    .ms_rscript(),
    c(.cm_root(), args),
    stdout = TRUE,
    stderr = TRUE
  ))
  st <- attr(res, 'status')
  list(
    status = if (is.null(st)) 0L else as.integer(st),
    out = paste0(as.character(res), collapse = intToUtf8(10L))
  )
}

.cm_fixture <- function(name) {
  f <- testthat::test_path('fixtures', 'compat-matrix', name)
  if (!file.exists(f)) {
    stop('committed revdeps fixture missing: ', name)
  }
  f
}

# --- green halves ---------------------------------------------------------------------

test_that('A17 the empty measured set speaks the dormant proof line', {
  r <- .cm_run(paste0('--revdeps-json=', .cm_fixture('revdeps-empty.json')))
  expect_identical(r$status, 0L, info = r$out)
  expect_true(grepl('COMPAT-MATRIX DORMANT', r$out, fixed = TRUE))
  expect_true(grepl('reverse-dependency set empty', r$out, fixed = TRUE))
  expect_true(grepl('no matrix fabricated', r$out, fixed = TRUE))
})

test_that('A17 the fixture is byte-true: the empty measured set is exactly {}', {
  f <- .cm_fixture('revdeps-empty.json')
  expect_identical(readChar(f, file.info(f)$size, useBytes = TRUE), '{}')
})

test_that('A17 a non-empty measured set arms the matrix and names the roster', {
  r <- .cm_run(paste0('--revdeps-json=', .cm_fixture('revdeps-synthetic.json')))
  expect_identical(r$status, 0L, info = r$out)
  expect_true(grepl('COMPAT-MATRIX ARMED', r$out, fixed = TRUE))
  expect_true(grepl('3 reverse dependencies measured', r$out, fixed = TRUE))
  expect_true(grepl('extengine', r$out, fixed = TRUE))
  expect_true(grepl('controller dispatch', r$out, fixed = TRUE))
})

test_that('A17 the guard self-test proves its predicates fire and never installs', {
  r <- .cm_run(c('--selftest'))
  expect_identical(r$status, 0L, info = r$out)
  expect_true(grepl('COMPAT-MATRIX SELF-TEST OK', r$out, fixed = TRUE))
})

# --- red halves: controls that must fire ----------------------------------------------

test_that('A17 a missing or doubled measurement source is refused (vacuity)', {
  r1 <- .cm_run(c('--bundle-dir=.'))
  expect_identical(r1$status, 2L, info = r1$out)
  expect_true(grepl(
    'no reverse-dependency state supplied',
    r1$out,
    fixed = TRUE
  ))
  r2 <- .cm_run(c(
    paste0('--revdeps-json=', .cm_fixture('revdeps-empty.json')),
    '--live'
  ))
  expect_identical(r2$status, 2L, info = r2$out)
  expect_true(grepl(
    'no reverse-dependency state supplied',
    r2$out,
    fixed = TRUE
  ))
})

test_that('A17 an unreadable state file is refused, never read as an empty set', {
  r <- .cm_run(c('--revdeps-json=/nonexistent-revdeps-state.json'))
  expect_identical(r$status, 2L, info = r$out)
  expect_true(grepl('state file unreadable', r$out, fixed = TRUE))
})

test_that('A17 an unparseable body is refused, never read as an empty set', {
  junk <- tempfile('cm-junk-', fileext = '.json')
  writeLines('this is not json at all', junk)
  on.exit(unlink(junk), add = TRUE)
  r <- .cm_run(c(paste0('--revdeps-json=', junk)))
  expect_identical(r$status, 2L, info = r$out)
  expect_true(grepl('measured state unparseable', r$out, fixed = TRUE))
})
