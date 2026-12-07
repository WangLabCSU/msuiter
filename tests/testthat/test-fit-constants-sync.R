# Sync tests: the R-side frozen fit-protocol constants (R/fit.R) vs the Rust
# sources they mirror (src/rust/src/fit.rs):
#
#   .ms_fit_defaults$eps      <->  FIT_EPS             (MuSiCal LTH epsilon)
#   .ms_fit_defaults$max_iter <->  FIT_MAX_ITER        (anti-cycling round cap)
#   .MS_FIT_CI_LEVELS         <->  BOOTSTRAP_CI_LEVELS (bootstrap percentile CI)
#   .MS_PRESENCE_BH_ALPHA     <->  BH_ALPHA            (presence-test family alpha)
#
# Each R comment promises "a re-freeze moves both sides together", but nothing
# at compile time ties the copies: a re-freeze that updated one side and forgot
# the other would silently falsify the documented claim. These tests fail the
# suite on any drift and skip when the Rust source tree is absent (R CMD check
# of a tarball), exactly as tests/testthat/test-channels-sync.R does.

.ms_rust_fit_consts <- function() {
  path <- testthat::test_path("../../src/rust/src/fit.rs")
  if (!file.exists(path)) {
    skip("Rust source tree not available (R CMD check context)")
  }
  lines <- readLines(path, warn = FALSE)
  one <- function(pat) {
    hit <- grep(pat, lines, fixed = TRUE)
    if (length(hit) != 1L) {
      stop(sprintf("%s declaration not found", pat), call. = FALSE)
    }
    lines[[hit]]
  }
  eps_line <- one("pub const FIT_EPS")
  eps <- as.numeric(regmatches(eps_line,
                               regexpr("[0-9]+[.][0-9]+", eps_line)))
  iter_line <- one("pub const FIT_MAX_ITER")
  iter <- as.integer(regmatches(iter_line, regexpr("[0-9]+", iter_line)))
  ci_line <- one("pub const BOOTSTRAP_CI_LEVELS")
  ci <- as.numeric(regmatches(ci_line,
                              gregexpr("[0-9]+[.][0-9]+", ci_line))[[1L]])
  if (length(ci) != 2L) {
    stop("expected two decimals in BOOTSTRAP_CI_LEVELS", call. = FALSE)
  }
  bh_line <- one("pub const BH_ALPHA")
  bh <- as.numeric(regmatches(bh_line, regexpr("[0-9]+[.][0-9]+", bh_line)))
  list(eps = eps, max_iter = iter, ci = ci, bh = bh)
}

test_that("R .ms_fit_defaults mirrors the Rust FIT_EPS / FIT_MAX_ITER", {
  k <- .ms_rust_fit_consts()
  expect_identical(.ms_fit_defaults$eps, k$eps)
  expect_identical(.ms_fit_defaults$max_iter, k$max_iter)
})

test_that("R .MS_FIT_CI_LEVELS mirrors the Rust BOOTSTRAP_CI_LEVELS", {
  k <- .ms_rust_fit_consts()
  expect_identical(unname(.MS_FIT_CI_LEVELS), k$ci)
})

test_that("R .MS_PRESENCE_BH_ALPHA mirrors the Rust BH_ALPHA", {
  k <- .ms_rust_fit_consts()
  expect_identical(.MS_PRESENCE_BH_ALPHA, k$bh)
})
