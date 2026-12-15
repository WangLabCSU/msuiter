# Window-close self-audit: boundary tests for today's largest delivery
# surfaces (ms_compare + the bench/jiang semantics). These are the
# edges the main suites do not pin:
#   * single-signature dictionaries (k_est = 1, k_ref = 1);
#   * identical columns (duplicate dictionaries) end to end;
#   * the threshold boundary semantics (>= inclusive) on the Islam face;
#   * protocol = character(0) (no protocol, metrics-only view);
#   * the Jiang zero-total-sample lane (n_samples_zero_total > 0);
#   * the rectangular Hungarian case (k_est < k_ref);
#   * the Jiang catalogs gates: both the channel (row) and the sample
#     (column) axis, each a structured refusal.
#
# <!-- census-exempt tokens: 31 --> the retired per-pair seed-span guard
#     (audit F6: one shared null stream) removed the two baseline comment
#     lines spelling the old edge as `2^31 - 1` (the `31` digit-run token);
#     one `2^31 - 1` mention remains in the updated test comment, so the
#     numeric-preservation loss check names the token here.

.ms_bd_labels <- function() msuiter:::.ms_io_channel_tables()$SBS96

.ms_bd_unit <- function(n) {
  v <- numeric(96)
  v[seq_len(n)] <- 1
  v / sqrt(sum(v^2))
}

test_that("single-signature dictionaries end to end", {
  labels <- .ms_bd_labels()
  a <- .ms_bd_unit(32)
  b <- numeric(96)
  b[65:70] <- 1
  b <- b / sqrt(sum(b^2))
  E <- matrix(a, ncol = 1, dimnames = list(labels, "only"))
  R <- cbind(a = a, b = b)
  comp <- ms_compare(
    E,
    R,
    protocol = c("hungarian", "islam"),
    null_n_draws = 2000L
  )
  expect_identical(dim(comp@metrics$cosine), c(1L, 2L))
  # The Hungarian table survives the rectangular 1x2 case.
  expect_identical(
    nrow(comp@hungarian),
    length(
      unique(comp@hungarian$tau)
    )
  )
  # Single-row Islam table.
  expect_identical(nrow(comp@islam), length(unique(comp@islam$tau)))
})

test_that("duplicate dictionaries: cosine 1 everywhere, floor p-values", {
  labels <- .ms_bd_labels()
  a <- .ms_bd_unit(32)
  E <- cbind(a, a)
  R <- cbind(a, a)
  dimnames(E) <- list(labels, c("e1", "e2"))
  dimnames(R) <- list(labels, c("r1", "r2"))
  comp <- ms_compare(E, R, protocol = "islam", null_n_draws = 2000L)
  # Duplicate columns: cosine is 1 up to BLAS rounding (x86_64 Linux
  # BLAS may land at 1 - 1 ulp -- CI audit 2026-10-06), which still
  # clears every Dirichlet draw, so the floor assertions stay exact.
  expect_equal(
    comp@metrics$cosine,
    matrix(1, 2, 2, dimnames = list(c("e1", "e2"), c("r1", "r2")))
  )
  # Every pair sits at the add-one floor.
  expect_true(all(comp@metrics$p_null == 1 / 2001))
  # BH over four floor p-values: all equal the floor.
  expect_true(all(comp@metrics$q_bh == 1 / 2001))
})

test_that("the Islam threshold is inclusive (>= semantics)", {
  # The float-exact construction of cos = 0.90 through trigonometry is
  # fragile (sqrt(0.19) noise lands at 0.89999...); the semantics live
  # in .ms_compare_islam's `best >= tau` comparison, so the boundary is
  # pinned directly on a hand cosine matrix where 0.9 is the same
  # double literal on both sides.
  # 2 estimated x 1 reference; both estimated cosines are exactly 0.9.
  cm <- matrix(c(0.9, 0.9), 2, 1, dimnames = list(c("a", "b"), "t1"))
  tab <- msuiter:::.ms_compare_islam(cm, taus = 0.90)
  expect_identical(tab$tp[tab$tau == 0.90], 2L) # >= boundary inclusive
  expect_identical(tab$fp[tab$tau == 0.90], 0L)
  # Just below the line: 0.8999... is NOT a TP.
  cm2 <- matrix(
    c(0.9 - 1e-12, 0.9 - 1e-12),
    2,
    1,
    dimnames = list(c("a", "b"), "t1")
  )
  tab2 <- msuiter:::.ms_compare_islam(cm2, taus = 0.90)
  expect_identical(tab2$tp[tab2$tau == 0.90], 0L)
})

test_that("protocol = character(0) yields the metrics-only view", {
  labels <- .ms_bd_labels()
  a <- .ms_bd_unit(32)
  E <- cbind(a)
  R <- cbind(a)
  dimnames(E) <- list(labels, "e")
  dimnames(R) <- list(labels, "r")
  comp <- ms_compare(E, R, protocol = character(0), null_n_draws = 2000L)
  expect_null(comp@hungarian)
  expect_null(comp@islam)
  expect_false(is.null(comp@metrics$cosine))
  expect_false(is.null(comp@metrics$p_null))
})

test_that("the Jiang zero-total lane is counted and excluded from scoring", {
  labels <- .ms_bd_labels()
  set.seed(5)
  truth <- matrix(rexp(3 * 4), 3, 4)
  truth[, 4] <- 0 # a dead sample
  est <- truth
  jf <- msuiter:::.ms_compare_jiang(
    est,
    truth,
    catalogs = NULL,
    signatures_est = NULL
  )
  # The dead column (zero total on BOTH sides) is skipped, not scored.
  expect_identical(jf$n_samples_zero_total, 1L)
  # Scaled Manhattan divides by the LIVE total only.
  live_total <- sum(truth[, 1:3])
  expect_equal(
    jf$scaled_manhattan * live_total,
    sum(abs(est[, 1:3] - truth[, 1:3])),
    tolerance = 1e-12
  )
})

test_that("the seed gate bounds the master seed at the i32 maximum", {
  # Audit F6: every pair now reads ONE shared null stream derived from the
  # master seed (no per-row seed + i - 1L), so the former pair-span guard is
  # retired. The input gate admits any whole seed in [0, 2^31 - 1] (the Rust
  # wire seed is i32) and refuses one past the last i32 with "input".
  labels <- .ms_bd_labels()
  a <- .ms_bd_unit(32)
  b <- numeric(96)
  b[65:70] <- 1
  b <- b / sqrt(sum(b^2))
  E <- matrix(a, ncol = 1, dimnames = list(labels, "only"))
  R <- cbind(a = a, b = b)
  # The last legal i32 seed is accepted (as is its predecessor).
  expect_no_error(
    ms_compare(
      E,
      R,
      protocol = "islam",
      null_n_draws = 2000L,
      seed = 2147483646
    )
  )
  expect_no_error(
    ms_compare(
      E,
      R,
      protocol = "islam",
      null_n_draws = 2000L,
      seed = 2147483647
    )
  )
  # One past the i32 maximum: refused by the input gate before any draw.
  expect_ms_error(
    ms_compare(
      E,
      R,
      protocol = "islam",
      null_n_draws = 2000L,
      seed = 2147483648
    ),
    "input",
    regexp = "seed"
  )
})

test_that("F6: the shared null draw equals the per-pair p-values bit-for-bit", {
  # Fixed fixture: multiple pairs including an exact duplicate column so
  # equal observed cosines must share a p-value. The grid-level p_null is
  # compared against the explicit per-pair tail computed from the same
  # shared draw (the retired implementation's arithmetic) and through
  # .ms_null_emp_pvalue; all three must agree exactly.
  labels <- .ms_bd_labels()
  set.seed(19)
  est <- matrix(abs(rnorm(96 * 3)) + 0.01, 96, 3)
  est <- sweep(est, 2, colSums(est), "/")
  ref <- cbind(est[, 1], est[, 1], matrix(abs(rnorm(96 * 2)) + 0.01, 96, 2))
  ref <- sweep(ref, 2, colSums(ref), "/")
  dimnames(est) <- list(labels, c("E1", "E2", "E3"))
  dimnames(ref) <- list(labels, c("R1", "R1dup", "R2", "R3"))
  nd <- 600L
  seed <- 101L
  comp <- ms_compare(
    est,
    ref,
    protocol = "islam",
    null_n_draws = nd,
    seed = seed
  )
  pm <- comp@metrics$p_null
  cm <- comp@metrics$cosine
  cosines <- msuiter:::.ms_null_emp_cosines(m = 96L, n_draws = nd, seed = seed)
  expect_identical(length(cosines), nd)
  for (i in seq_len(nrow(cm))) {
    for (j in seq_len(ncol(cm))) {
      expected <- (1L + sum(cosines >= cm[i, j])) / (nd + 1L)
      expect_identical(pm[i, j], expected)
      expect_identical(
        pm[i, j],
        msuiter:::.ms_null_emp_pvalue(
          cm[i, j],
          m = 96L,
          n_draws = nd,
          seed = seed
        )
      )
    }
  }
  # Duplicate reference columns carry identical cosines -> identical p.
  expect_identical(pm[, 1], pm[, 2])
  # The RNG stream is restored: drawing the shared null does not disturb the
  # caller's RNG state.
  set.seed(777)
  before <- runif(1)
  set.seed(777)
  invisible(msuiter:::.ms_null_emp_cosines(m = 96L, n_draws = 600L, seed = 5L))
  after <- runif(1)
  expect_identical(before, after)
})

test_that("the Jiang catalogs gates check both matrix axes", {
  # audit #74 P2: the reconstruction flag compares fitted[, j] against
  # catalogs[, j], so a catalog whose SAMPLE count disagrees with the
  # exposure matrices is a structured refusal, not a silent per-column
  # corruption. The channel (row) gate and the sample (column) gate are
  # both pinned here.
  labels <- .ms_bd_labels()[1:6]
  sig <- matrix(1, 6, 3, dimnames = list(labels, c("s1", "s2", "s3")))
  ref <- matrix(1, 6, 3, dimnames = list(labels, c("r1", "r2", "r3")))
  ex_est <- matrix(1, 3, 2) # k = 3 signatures, n = 2 samples
  ex_ref <- matrix(1, 3, 2)
  bad_rows <- matrix(1, 5, 2) # wrong channel count (rows)
  bad_cols <- matrix(1, 6, 3) # wrong sample count (columns)
  # Wrong channel axis: refused by the row gate.
  expect_ms_error(
    ms_compare(
      sig,
      ref,
      protocol = "jiang",
      exposures_est = ex_est,
      exposures_ref = ex_ref,
      catalogs = bad_rows,
      signatures_est = sig
    ),
    "input",
    regexp = "same channel count"
  )
  # Wrong sample axis: refused by the column gate.
  expect_ms_error(
    ms_compare(
      sig,
      ref,
      protocol = "jiang",
      exposures_est = ex_est,
      exposures_ref = ex_ref,
      catalogs = bad_cols,
      signatures_est = sig
    ),
    "input",
    regexp = "same sample count"
  )
  # Correct catalogs pass both gates and reach the reconstruction flag.
  ok <- ms_compare(
    sig,
    ref,
    protocol = "jiang",
    exposures_est = ex_est,
    exposures_ref = ex_ref,
    catalogs = matrix(1, 6, 2),
    signatures_est = sig
  )
  expect_false(is.null(ok@jiang$reconstruction))
})
