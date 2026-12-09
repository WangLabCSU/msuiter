# Sync tests: the R-side frozen GMM constants (R/stratify.R) vs the Rust
# engine they are a protocol twin of (src/rust/engine/src/stats.rs):
#
#   msuiter_gmm_var_reg  <->  GMM_VAR_REG   (additive variance floor, M step)
#   msuiter_gmm_tol      <->  GMM_TOL       (mean-loglik convergence tol)
#   msuiter_gmm_max_iter <->  GMM_MAX_ITER  (hard EM iteration cap)
#
# R/stratify.R calls itself the "Protocol twin of engine::stats (same EM,
# same prune loop, same frozen constants; operation order mirrors the Rust
# code line by line)", but nothing at compile time ties the copies --
# test-scenario-stratify.R pins the R literals only, so a Rust-side
# re-freeze would drift silently. Same genre as test-channels-sync.R /
# test-fit-constants-sync.R / test-kernel-constants-sync.R: fails on drift,
# skips when the Rust source tree is absent (R CMD check of a tarball).

.ms_rust_gmm_consts <- function() {
  path <- testthat::test_path("../../src/rust/engine/src/stats.rs")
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
  num <- function(pat) {
    line <- one(pat)
    tok <- sub(".*=\\s*([0-9][0-9.eE+-]*)\\s*;.*", "\\1", line)
    if (identical(tok, line)) {
      stop(
        sprintf("could not parse a numeric literal from %s", pat),
        call. = FALSE
      )
    }
    as.numeric(tok)
  }
  list(
    var_reg = num("pub const GMM_VAR_REG: f64 ="),
    tol = num("pub const GMM_TOL: f64 ="),
    max_iter = as.integer(num("pub const GMM_MAX_ITER: usize ="))
  )
}

test_that("R msuiter_gmm_var_reg mirrors the Rust GMM_VAR_REG", {
  k <- .ms_rust_gmm_consts()
  expect_identical(msuiter:::msuiter_gmm_var_reg, k$var_reg)
})

test_that("R msuiter_gmm_tol mirrors the Rust GMM_TOL", {
  k <- .ms_rust_gmm_consts()
  expect_identical(msuiter:::msuiter_gmm_tol, k$tol)
})

test_that("R msuiter_gmm_max_iter mirrors the Rust GMM_MAX_ITER", {
  k <- .ms_rust_gmm_consts()
  expect_identical(msuiter:::msuiter_gmm_max_iter, k$max_iter)
})
