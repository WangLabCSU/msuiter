# Sync tests: the R-side frozen calibration protocol constants (R/calibrate.R)
# vs the Rust sources they mirror (src/rust/src/calibrate.rs):
#
#   .MS_CALIBRATION_WINDOW           <->  CALIBRATION_WINDOW          (the 4SE band)
#   .MS_CALIBRATION_ARMS             <->  GenerativeArm::parse        (bare arm names)
#   .MS_CALIBRATION_STABILITY_FLOOR  <->  CALIBRATION_STABILITY_FLOOR (zeroing gate)
#
# All three are one frozen protocol family (memo section 1.3; the R/calibrate.R
# comment promises "re-freezing moves both sides together"). The FFI takes the
# window explicitly, so the R side is the live default and the Rust constant is
# the "single source both sides reference" anchor (dead_code in the kernel,
# exercised by the Rust suite). The arm names are the wire labels the kernel's
# parser accepts, echoed verbatim in the R error protocol. Nothing at compile
# time ties the two sides, so a re-freeze that updates one and forgets the
# other would leave the documented claim false. These tests fail the suite on
# any drift (the D5 spirit: one frozen value, no silent diverging copies).

.ms_rust_calibration_window <- function() {
  path <- testthat::test_path("../../src/rust/src/calibrate.rs")
  if (!file.exists(path)) {
    # A repository-drift guard, not an installed-package property: it skips
    # when the Rust source tree is absent (R CMD check of a tarball), exactly
    # as tests/testthat/test-channels-sync.R does.
    skip("Rust source tree not available (R CMD check context)")
  }
  lines <- readLines(path, warn = FALSE)
  decl <- grep("pub const CALIBRATION_WINDOW", lines, fixed = TRUE)
  stopifnot("CALIBRATION_WINDOW declaration not found" = length(decl) == 1L)
  # The declaration is a single line: pull its decimal literals by class,
  # no regex metacharacters needed (avoids backend escaping fragility).
  nums <- regmatches(
    lines[[decl]],
    gregexpr("[0-9]+[.][0-9]+", lines[[decl]])
  )[[1L]]
  stopifnot(
    "expected two decimal literals in CALIBRATION_WINDOW" = length(nums) == 2L
  )
  as.numeric(nums)
}

.ms_rust_calibration_arms <- function() {
  path <- testthat::test_path("../../src/rust/src/calibrate.rs")
  if (!file.exists(path)) {
    skip("Rust source tree not available (R CMD check context)")
  }
  lines <- readLines(path, warn = FALSE)
  # The bare wire names are the match arms of GenerativeArm::parse that
  # resolve to Ok(..) (the "nb:<size>" form is a prefix, not a bare arm, and
  # "nb" alone is an Err arm, so it is correctly excluded).
  hits <- grep(
    '^[[:space:]]*"[a-z]+"[[:space:]]*=>[[:space:]]*Ok\\(',
    lines,
    value = TRUE
  )
  gsub('"', "", regmatches(hits, regexpr('"[a-z]+"', hits)), fixed = TRUE)
}

.ms_rust_calibration_stability_floor <- function() {
  path <- testthat::test_path("../../src/rust/src/calibrate.rs")
  if (!file.exists(path)) {
    skip("Rust source tree not available (R CMD check context)")
  }
  lines <- readLines(path, warn = FALSE)
  decl <- grep("pub const CALIBRATION_STABILITY_FLOOR", lines, fixed = TRUE)
  stopifnot(
    "CALIBRATION_STABILITY_FLOOR declaration not found" = length(decl) == 1L
  )
  nums <- regmatches(
    lines[[decl]],
    gregexpr("[0-9]+[.][0-9]+", lines[[decl]])
  )[[1L]]
  stopifnot(
    "expected one decimal literal in CALIBRATION_STABILITY_FLOOR" = length(
      nums
    ) ==
      1L
  )
  as.numeric(nums)
}

test_that("R .MS_CALIBRATION_WINDOW matches the Rust CALIBRATION_WINDOW", {
  rust <- .ms_rust_calibration_window()
  # The R mirror carries lo/hi names; the Rust tuple does not. Compare the
  # bare numbers the kernel would receive through the FFI default.
  expect_identical(unname(.MS_CALIBRATION_WINDOW), rust)
})

test_that("R .MS_CALIBRATION_ARMS matches the Rust bare wire arm names", {
  expect_identical(.MS_CALIBRATION_ARMS, .ms_rust_calibration_arms())
})

test_that("R .MS_CALIBRATION_STABILITY_FLOOR matches the Rust floor", {
  expect_identical(
    .MS_CALIBRATION_STABILITY_FLOOR,
    .ms_rust_calibration_stability_floor()
  )
})
