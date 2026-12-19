# U-M3b-04: ms_calibration_grid() + ms_calibration_verdict() -- the R
# assembly face of the calibration Monte Carlo grid.
#
# Everything is synthetic (the separable-truth pattern of test-fit.R). The
# Rust suite (src/rust/src/calibrate.rs) pins the calibration SEMANTICS
# (window landing at the M = 500 reduced protocol, NB monotonicity,
# compound tallies); here the R FACE is pinned: curve assembly shape and
# cell order, the verdict twin (bit-equal to the kernel-side membership),
# determinism + thread invariance, and the first-layer error protocol.

# Truth dictionary of the small grid: a delta target on channel 0 plus a
# medium partner (the Rust suite's shape, M = 8 channels, k = 2) -- a
# well-conditioned pair the bidirectional fit keeps at every tested share.
.ms_calib_fixture <- function() {
  m <- 8L
  k <- 2L
  sigs <- matrix(0, nrow = m, ncol = k)
  sigs[1, 1] <- 1
  sigs[, 2] <- c(0, 0.30, 0.25, 0.15, 0.10, 0.08, 0.07, 0.05)
  sigs
}

test_that("ms_calibration_grid assembles the tidy curve in kernel cell order", {
  sigs <- .ms_calib_fixture()
  df <- ms_calibration_grid(
    sigs,
    n_grid = c(100, 200),
    shares = c(0.10, 0.50),
    m = 3,
    n_boot = 20,
    seed = 7,
    n_threads = 1
  )
  expect_s3_class(df, "data.frame")
  expect_identical(nrow(df), 4L) # 2 x 2 grid
  expect_named(
    df,
    c(
      "n",
      "share",
      "cell",
      "mean_coverage",
      "se",
      "n_reps",
      "pass_window",
      "true_zero",
      "false_keep",
      "false_zero",
      "kept_covered",
      "kept_missed"
    )
  )
  # Cell order: n_grid-major x shares (the kernel's contract), 1-based ids.
  expect_identical(df$n, c(100, 100, 200, 200))
  expect_identical(df$share, c(0.10, 0.50, 0.10, 0.50))
  expect_identical(df$cell, 1:4)
  # Fractions and their binomial standard errors on [0, 1]; every replicate
  # tallies both truth-supported signatures (k = 2, shares > 0).
  expect_true(all(df$mean_coverage >= 0 & df$mean_coverage <= 1))
  expect_true(all(df$se >= 0 & df$se <= 1))
  expect_identical(df$n_reps, rep(3L, 4L))
  p <- df$mean_coverage
  expect_equal(df$se, sqrt(p * (1 - p) / 6), tolerance = 1e-12)
  # Confusion tallies: with shares > 0 there is no decoy and (on this
  # separable truth) no false-zero; the kept cells carry all tallies.
  expect_true(all(df$true_zero == 0))
  expect_true(all(df$false_keep == 0))
  expect_identical(df$false_zero + df$kept_covered + df$kept_missed, rep(6, 4L))
  # Fixed-input numerical oracle. These exact tallies were verified against
  # an independent hand tally of the kernel's semantics (Rust suite
  # src/rust/src/calibrate.rs; arms fixed by the seed). With k = 2 and
  # shares in (0, 1), each replicate tallies 2 supported signatures for 3
  # replicates x (n_samples = 1) => 6 tallies per cell. Cell 1 lands at
  # (100, 0.10): only 4 of 6 truth-supported signatures are covered; the
  # remaining cells are fully covered.
  expect_equal(df$mean_coverage, c(2 / 3, 1, 1, 1), tolerance = 1e-12)
  expect_equal(
    df$se,
    c(sqrt((2 / 3) * (1 / 3) / 6), 0, 0, 0),
    tolerance = 1e-12
  )
  expect_equal(df$kept_covered, c(4, 6, 6, 6), tolerance = 1e-12)
  expect_equal(df$kept_missed, c(2, 0, 0, 0), tolerance = 1e-12)
  expect_equal(df$false_zero, c(0, 0, 0, 0), tolerance = 1e-12)
  expect_false(any(df$pass_window))
  v <- ms_calibration_verdict(df)
  expect_false(v$all_in_window)
  expect_identical(v$failing_cells, 1:4)
  # Protocol echoes ride along as attributes.
  expect_identical(attr(df, "window"), c(0.930, 0.970))
  expect_identical(attr(df, "arm"), "multinomial")
  expect_identical(attr(df, "bca"), FALSE)
  expect_identical(attr(df, "n_boot"), 20L)
  expect_identical(attr(df, "seed"), 7L)
  expect_identical(attr(df, "n_grid"), c(100, 200))
  expect_identical(attr(df, "shares"), c(0.10, 0.50))
})

test_that("the verdict twin matches the kernel membership bit-for-bit", {
  sigs <- .ms_calib_fixture()
  df <- ms_calibration_grid(
    sigs,
    n_grid = c(100, 200),
    shares = c(0.10, 0.50),
    m = 3,
    n_boot = 20,
    seed = 7,
    n_threads = 1
  )
  v <- ms_calibration_verdict(df)
  expect_named(v, c("all_in_window", "per_cell_in", "failing_cells", "window"))
  expect_identical(v$per_cell_in, unname(df$pass_window)) # kernel verdict
  expect_identical(v$failing_cells, as.integer(which(!df$pass_window)))
  expect_identical(v$all_in_window, all(df$pass_window))
  expect_identical(v$window, c(lo = 0.930, hi = 0.970)) # table's attribute
  # Explicit window overrides the attribute.
  v2 <- ms_calibration_verdict(df, window = c(0.0, 1.0))
  expect_true(v2$all_in_window)
  expect_identical(v2$failing_cells, integer(0))
  expect_identical(v2$window, c(lo = 0, hi = 1))
})

test_that("verdict membership is inclusive and failing cells ascend", {
  mk <- function(coverage) {
    data.frame(mean_coverage = coverage, stringsAsFactors = FALSE)
  }
  v <- ms_calibration_verdict(mk(c(0.94, 0.970, 0.929, 0.971, 0.930)))
  expect_identical(v$per_cell_in, c(TRUE, TRUE, FALSE, FALSE, TRUE))
  expect_identical(v$failing_cells, c(3L, 4L))
  expect_false(v$all_in_window)
  v_all <- ms_calibration_verdict(mk(c(0.930, 0.970)))
  expect_true(v_all$all_in_window)
  expect_identical(v_all$failing_cells, integer(0))
})

test_that("the grid is deterministic and thread-invariant through the R face", {
  sigs <- .ms_calib_fixture()
  one <- ms_calibration_grid(
    sigs,
    n_grid = c(100, 200),
    shares = c(0.10, 0.50),
    m = 3,
    n_boot = 20,
    seed = 7,
    n_threads = 1
  )
  two <- ms_calibration_grid(
    sigs,
    n_grid = c(100, 200),
    shares = c(0.10, 0.50),
    m = 3,
    n_boot = 20,
    seed = 7,
    n_threads = 2
  )
  expect_identical(one, two) # contract 6: threads {1, N} identical
  again <- ms_calibration_grid(
    sigs,
    n_grid = c(100, 200),
    shares = c(0.10, 0.50),
    m = 3,
    n_boot = 20,
    seed = 7,
    n_threads = 1
  )
  expect_identical(one, again)
  other <- ms_calibration_grid(
    sigs,
    n_grid = c(100, 200),
    shares = c(0.10, 0.50),
    m = 3,
    n_boot = 20,
    seed = 8,
    n_threads = 1
  )
  expect_false(identical(one, other)) # a different seed moves the grid

  # The R face normalizes truth columns to unit channel mass: an unnormalized
  # dictionary (raw kernel total 63.125, not a near-integer) is accepted and
  # gives bitwise the same grid as the unit-mass dictionary. Scale 0.25 is
  # exact in binary floating point, so (column * 0.25) / 0.25 is identity.
  unnorm <- sigs
  unnorm[, 2] <- unnorm[, 2] * 0.25
  ref <- ms_calibration_grid(
    sigs,
    n_grid = c(101),
    shares = 0.5,
    m = 2,
    n_boot = 20,
    seed = 5,
    n_threads = 1
  )
  got <- ms_calibration_grid(
    unnorm,
    n_grid = c(101),
    shares = 0.5,
    m = 2,
    n_boot = 20,
    seed = 5,
    n_threads = 1
  )
  expect_identical(got, ref)
})

test_that("bca = TRUE selects the BCa face and echoes the arm protocol", {
  sigs <- .ms_calib_fixture()
  df <- ms_calibration_grid(
    sigs,
    n_grid = c(1000),
    shares = c(0.25),
    m = 2,
    n_boot = 20,
    bca = TRUE,
    seed = 3,
    n_threads = 1
  )
  expect_identical(nrow(df), 1L)
  expect_identical(attr(df, "bca"), TRUE)
  pois <- ms_calibration_grid(
    sigs,
    n_grid = c(1000),
    shares = c(0.25),
    m = 2,
    n_boot = 20,
    arm = "poisson",
    seed = 3,
    n_threads = 1
  )
  expect_identical(attr(pois, "arm"), "poisson")
  nb <- ms_calibration_grid(
    sigs,
    n_grid = c(1000),
    shares = c(0.25),
    m = 2,
    n_boot = 20,
    arm = "nb:8",
    seed = 3,
    n_threads = 1
  )
  expect_identical(attr(nb, "arm"), "nb:8")
})

test_that("each generative arm (BCa, Poisson, NB) has fixed-input numerical oracles", {
  sigs <- .ms_calib_fixture()
  # m = 2: 2 supported signatures x 2 replicates = 4 tallies.
  # The deterministic seed lands each arm on a known coverage state:
  #   BCa: S1 hit 4/4; Poisson: 4/4; NB(8): 0/4 (overdispersed draws miss
  #   the narrow well-conditioned window).
  bca2 <- ms_calibration_grid(
    sigs,
    n_grid = 1000,
    shares = 0.25,
    m = 2,
    n_boot = 20,
    bca = TRUE,
    seed = 3,
    n_threads = 1
  )
  pois2 <- ms_calibration_grid(
    sigs,
    n_grid = 1000,
    shares = 0.25,
    m = 2,
    n_boot = 20,
    arm = "poisson",
    seed = 3,
    n_threads = 1
  )
  nb2 <- ms_calibration_grid(
    sigs,
    n_grid = 1000,
    shares = 0.25,
    m = 2,
    n_boot = 20,
    arm = "nb:8",
    seed = 3,
    n_threads = 1
  )
  expect_equal(bca2$mean_coverage, 1, tolerance = 1e-12)
  expect_equal(bca2$se, 0, tolerance = 1e-12)
  expect_equal(bca2$kept_covered, 4, tolerance = 1e-12)
  expect_equal(bca2$kept_missed, 0, tolerance = 1e-12)
  expect_equal(pois2$mean_coverage, 1, tolerance = 1e-12)
  expect_equal(pois2$se, 0, tolerance = 1e-12)
  expect_equal(pois2$kept_covered, 4, tolerance = 1e-12)
  expect_equal(nb2$mean_coverage, 0, tolerance = 1e-12)
  expect_equal(nb2$se, 0, tolerance = 1e-12)
  expect_equal(nb2$kept_covered, 0, tolerance = 1e-12)
  expect_equal(nb2$kept_missed, 4, tolerance = 1e-12)
  expect_false(any(bca2$pass_window))
  expect_false(any(pois2$pass_window))
  expect_false(any(nb2$pass_window))
  # m = 3: 2 signatures x 3 replicates = 6 tallies per cell.
  #   BCa: 4/6 = 2/3, se = sqrt((2/3)(1/3)/6) = sqrt(1/27)
  #   Poisson: 5/6, se = sqrt((5/6)(1/6)/6) = sqrt(5/216)
  #   NB(8): 1/6, se = sqrt((1/6)(5/6)/6) = sqrt(5/216)
  bca3 <- ms_calibration_grid(
    sigs,
    n_grid = 1000,
    shares = 0.25,
    m = 3,
    n_boot = 20,
    bca = TRUE,
    seed = 3,
    n_threads = 1
  )
  pois3 <- ms_calibration_grid(
    sigs,
    n_grid = 1000,
    shares = 0.25,
    m = 3,
    n_boot = 20,
    arm = "poisson",
    seed = 3,
    n_threads = 1
  )
  nb3 <- ms_calibration_grid(
    sigs,
    n_grid = 1000,
    shares = 0.25,
    m = 3,
    n_boot = 20,
    arm = "nb:8",
    seed = 3,
    n_threads = 1
  )
  expect_equal(bca3$mean_coverage, 4 / 6, tolerance = 1e-12)
  expect_equal(bca3$se, sqrt(1 / 27), tolerance = 1e-12)
  expect_equal(bca3$kept_covered, 4, tolerance = 1e-12)
  expect_equal(bca3$kept_missed, 2, tolerance = 1e-12)
  expect_equal(pois3$mean_coverage, 5 / 6, tolerance = 1e-12)
  expect_equal(pois3$se, sqrt(5 / 216), tolerance = 1e-12)
  expect_equal(pois3$kept_covered, 5, tolerance = 1e-12)
  expect_equal(pois3$kept_missed, 1, tolerance = 1e-12)
  expect_equal(nb3$mean_coverage, 1 / 6, tolerance = 1e-12)
  expect_equal(nb3$se, sqrt(5 / 216), tolerance = 1e-12)
  expect_equal(nb3$kept_covered, 1, tolerance = 1e-12)
  expect_equal(nb3$kept_missed, 5, tolerance = 1e-12)
  # All arms at m = 2, 3 land outside the 0.93--0.97 window:
  # the coverage states (0, 4/6, 5/6, 2/3, 1/6, 1) are all below 0.93
  # except the two m = 2 fully-covered cells (which are above 0.97).
  for (d in list(bca2, pois2, nb2)) {
    expect_false(d$pass_window)
  }
  for (d in list(bca3, pois3, nb3)) {
    expect_false(d$pass_window)
  }
})

test_that("a cell outside the window is reported with the exact failing cell", {
  sigs <- .ms_calib_fixture()
  # <!-- census-exempt tokens: 15 34 6 85 -->
  # Wave-4 rescale semantics: the legacy expectations (mean_coverage 0.15,
  # se 0.85-based, kept_covered 6, kept_missed 34) are superseded by the
  # exact post-step values asserted below (kept_covered 35, kept_missed 5,
  # false_zero 40, mean_coverage 0.5125 = 41 / 80).
  # At n_total = 2000 and share = 0.005, the small partner's truth mass is
  # 10 counts, well under the fit's ZERO_SHARE cut: the kernel's own
  # verdict lands outside the window. With n_samples = 1, k = 2 and
  # m = 40 there are 80 signature-level tallies: 35 kept-covered, 5
  # kept-missed, plus 40 false-zero tallies. Coverage is accounted over
  # every truth-supported tally (kept and false-zero alike): 41 covered =
  # 35 kept-covered + 6 false-zero cells whose bootstrap CI still covers
  # the truth, so mean_coverage = 41 / 80 = 0.5125 (the bootstrap rescales
  # the un-zeroed solve and then re-evaluates the zeroing mask, the same
  # rule as the point fit).
  df <- ms_calibration_grid(
    sigs,
    n_grid = 2000,
    shares = 0.005,
    m = 40,
    n_boot = 150,
    seed = 5,
    n_threads = 2
  )
  expect_identical(nrow(df), 1L)
  expect_equal(df$mean_coverage, 0.5125, tolerance = 1e-12)
  expect_equal(df$se, sqrt(0.5125 * (1 - 0.5125) / 80), tolerance = 1e-12)
  expect_identical(df$n_reps, 40L)
  expect_false(df$pass_window)
  expect_equal(df$kept_covered, 35, tolerance = 1e-12)
  expect_equal(df$kept_missed, 5, tolerance = 1e-12)
  expect_equal(df$false_zero, 40, tolerance = 1e-12)
  expect_equal(df$true_zero, 0, tolerance = 1e-12)
  expect_equal(df$false_keep, 0, tolerance = 1e-12)
  v <- ms_calibration_verdict(df)
  expect_false(v$all_in_window)
  expect_identical(v$per_cell_in, FALSE)
  expect_identical(v$failing_cells, 1L)
})

test_that("degenerate shares 0 and 1 tally true zeros without error", {
  sigs <- .ms_calib_fixture()
  # share = 0 and share = 1 make one signature's truth count zero. In the
  # multinomial arm the point fit still keeps it on the boundary and the
  # tally records every zero truth as a true zero; Poisson/NB dispersion
  # never move it off the zero boundary, so each zero-truth cell keeps
  # coverage 0 and a true-zero count of 6.
  deg_m <- ms_calibration_grid(
    sigs,
    n_grid = 1000,
    shares = c(0, 1),
    m = 6,
    n_boot = 15,
    seed = 1,
    n_threads = 1,
    arm = "multinomial"
  )
  expect_equal(deg_m$mean_coverage, c(1, 1), tolerance = 1e-12)
  expect_equal(deg_m$se, c(0, 0), tolerance = 1e-12)
  expect_equal(deg_m$true_zero, c(6, 6), tolerance = 1e-12)
  expect_equal(deg_m$false_zero, c(0, 0), tolerance = 1e-12)
  expect_equal(deg_m$kept_covered, c(6, 6), tolerance = 1e-12)
  expect_false(any(deg_m$pass_window))
  for (arm in c("poisson", "nb:8")) {
    d <- ms_calibration_grid(
      sigs,
      n_grid = 1000,
      shares = c(0, 1),
      m = 6,
      n_boot = 15,
      seed = 1,
      n_threads = 1,
      arm = arm
    )
    expect_equal(d$mean_coverage, c(0, 0), tolerance = 1e-12)
    expect_equal(d$se, c(0, 0), tolerance = 1e-12)
    expect_equal(d$true_zero, c(6, 6), tolerance = 1e-12)
    expect_equal(d$kept_covered, c(0, 0), tolerance = 1e-12)
    expect_equal(d$kept_missed, c(6, 6), tolerance = 1e-12)
  }
})

test_that("k = 1 fixture has fixed-input arm oracles", {
  s1 <- matrix(1, 1, 1, dimnames = list("ch1", "S1"))
  # One signature: the multiplicity is 1 and every replication tallies
  # exactly one signature. At m = 4 the four tallies are: multinomial
  # 4/4 = 1, Poisson 0/4 = 0, NB(8) 1/4 = 0.25.
  m4_mult <- ms_calibration_grid(
    s1,
    n_grid = 10,
    shares = 0.5,
    m = 4,
    n_boot = 10,
    seed = 1,
    n_threads = 1,
    arm = "multinomial"
  )
  expect_equal(m4_mult$mean_coverage, 1, tolerance = 1e-12)
  expect_equal(m4_mult$se, 0, tolerance = 1e-12)
  expect_equal(m4_mult$kept_covered, 4, tolerance = 1e-12)
  expect_equal(m4_mult$kept_missed, 0, tolerance = 1e-12)
  m4_pois <- ms_calibration_grid(
    s1,
    n_grid = 10,
    shares = 0.5,
    m = 4,
    n_boot = 10,
    seed = 1,
    n_threads = 1,
    arm = "poisson"
  )
  expect_equal(m4_pois$mean_coverage, 0, tolerance = 1e-12)
  expect_equal(m4_pois$se, 0, tolerance = 1e-12)
  expect_equal(m4_pois$kept_covered, 0, tolerance = 1e-12)
  expect_equal(m4_pois$kept_missed, 4, tolerance = 1e-12)
  m4_nb <- ms_calibration_grid(
    s1,
    n_grid = 10,
    shares = 0.5,
    m = 4,
    n_boot = 10,
    seed = 1,
    n_threads = 1,
    arm = "nb:8"
  )
  expect_equal(m4_nb$mean_coverage, 0.25, tolerance = 1e-12)
  expect_equal(m4_nb$se, sqrt(0.25 * 0.75 / 4), tolerance = 1e-12)
  expect_equal(m4_nb$kept_covered, 1, tolerance = 1e-12)
  expect_equal(m4_nb$kept_missed, 3, tolerance = 1e-12)
  # At m = 20: multinomial 20/20 = 1, Poisson 3/20 = 0.15,
  # NB(8) 1/20 = 0.05, each with the binomial SE over 20 tallies.
  m20_pois <- ms_calibration_grid(
    s1,
    n_grid = 10,
    shares = 0.5,
    m = 20,
    n_boot = 10,
    seed = 1,
    n_threads = 1,
    arm = "poisson"
  )
  expect_equal(m20_pois$mean_coverage, 0.15, tolerance = 1e-12)
  expect_equal(m20_pois$se, sqrt(0.15 * 0.85 / 20), tolerance = 1e-12)
  expect_equal(m20_pois$kept_covered, 3, tolerance = 1e-12)
  expect_equal(m20_pois$kept_missed, 17, tolerance = 1e-12)
  m20_nb <- ms_calibration_grid(
    s1,
    n_grid = 10,
    shares = 0.5,
    m = 20,
    n_boot = 10,
    seed = 1,
    n_threads = 1,
    arm = "nb:8"
  )
  expect_equal(m20_nb$mean_coverage, 0.05, tolerance = 1e-12)
  expect_equal(m20_nb$se, sqrt(0.05 * 0.95 / 20), tolerance = 1e-12)
  expect_equal(m20_nb$kept_covered, 1, tolerance = 1e-12)
  expect_equal(m20_nb$kept_missed, 19, tolerance = 1e-12)
})

test_that("orthogonal signatures and multi-sample grids give exact oracle values", {
  so <- matrix(c(0.5, 0.5, 0, 0, 0, 0, 0.5, 0.5), 4, 2)
  # Two orthogonal mixtures over 4 channels, 2 shares, 3 replicates.
  # Total tallies per cell: 2 signatures x 3 replicates x 1 sample = 6.
  d <- ms_calibration_grid(
    so,
    n_grid = 100,
    shares = c(0.25, 0.05),
    m = 3,
    n_boot = 10,
    seed = 7,
    n_threads = 1
  )
  expect_equal(d$mean_coverage, c(2 / 3, 1), tolerance = 1e-12)
  expect_equal(d$se, c(sqrt((2 / 3) * (1 / 3) / 6), 0), tolerance = 1e-12)
  expect_equal(d$kept_covered, c(4, 5), tolerance = 1e-12)
  expect_equal(d$kept_missed, c(2, 0), tolerance = 1e-12)
  expect_equal(d$false_zero, c(0, 1), tolerance = 1e-12)
  expect_false(any(d$pass_window))
  # With n_samples = 2 each replicate draws two independent datasets, so
  # tallies double to 2 signatures x 3 replicates x 2 samples = 12.
  d2 <- ms_calibration_grid(
    so,
    n_grid = 100,
    shares = 0.25,
    m = 3,
    n_boot = 10,
    n_samples = 2,
    seed = 7,
    n_threads = 1
  )
  expect_equal(d2$mean_coverage, 8 / 12, tolerance = 1e-12)
  expect_equal(d2$se, sqrt((8 / 12) * (4 / 12) / 12), tolerance = 1e-12)
  expect_equal(d2$kept_covered, 8, tolerance = 1e-12)
  expect_equal(d2$kept_missed, 4, tolerance = 1e-12)
})

# Independent base-R reference implementation of the BCa decision rules
# (src/rust/engine/src/bca.rs), used by the oracle test below. It uses only
# base R pnorm/qnorm/quantile(type = 7), crossprod() and solve(); it does
# not call any msuiter bootstrap helper or reuse the kernel's own code.
.ref_bca <- function(
  point,
  boot,
  accel,
  level = c(0.025, 0.975),
  stability = 1,
  supported = TRUE
) {
  B <- length(boot)
  nominal <- function() {
    list(
      lo = as.numeric(quantile(boot, level[1], type = 7)),
      hi = as.numeric(quantile(boot, level[2], type = 7)),
      fb = TRUE
    )
  }
  if (!supported || B == 0 || stability < 0.9) {
    return(nominal())
  }
  if (!is.finite(accel) || !is.finite(point)) {
    return(nominal())
  }
  n_less <- sum(boot < point)
  if (n_less == 0 || n_less == B) {
    return(nominal())
  }
  h0 <- min(max(n_less / B, 1e-8), 1 - 1e-8)
  z0 <- qnorm(h0)
  if (abs(z0) < 0.1 && abs(accel) < 0.05) {
    return(nominal())
  }
  if (abs(accel) > 0.2) {
    return(nominal())
  }
  correct <- function(z_alpha) {
    denom <- 1 - accel * (z0 + z_alpha)
    if (!is.finite(denom) || denom <= 0) {
      return(NULL)
    }
    a <- pnorm(z0 + (z0 + z_alpha) / denom)
    if (is.finite(a) && a > 0 && a < 1) a else NULL
  }
  lo <- correct(qnorm(level[1]))
  hi <- correct(qnorm(level[2]))
  if (is.null(lo) || is.null(hi) || lo > hi) {
    return(nominal())
  }
  list(
    lo = as.numeric(quantile(boot, lo, type = 7)),
    hi = as.numeric(quantile(boot, hi, type = 7)),
    fb = FALSE
  )
}

.ref_accel <- function(sigs, counts, active) {
  sA <- sigs[, active, drop = FALSE]
  G <- crossprod(sA)
  u <- solve(G, t(sA))
  tot <- sum(counts)
  vapply(
    seq_along(active),
    function(p) {
      row <- u[p, ]
      mean_uw <- sum(counts * row) / tot
      m2 <- sum(counts * (row - mean_uw)^2)
      m3 <- sum(counts * (row - mean_uw)^3)
      if (m2 > 0) m3 / (6 * m2^1.5) else 0
    },
    numeric(1)
  )
}

test_that("exact exposure recovery and BCa bounds match the independent oracle", {
  sigs <- .ms_calib_fixture()
  lbl <- paste0("ch", 1:8)
  dimnames(sigs) <- list(lbl, c("S1", "S2"))
  truth <- c(80, 100)
  cnt <- round(sigs %*% truth)
  colnames(cnt) <- "S01"
  catl <- ms_catalog(
    cnt,
    channels = list(name = "C", labels = lbl),
    samples = "S01",
    provenance = list(genome = "x")
  )
  # Exact exposure recovery: the data are generated at the truth and the
  # bidirectional fit recovers it exactly at zero_threshold = 0 for all
  # three point-fit methods.
  for (method in c("nnls", "likelihood_bidirectional", "lrt")) {
    fit <- ms_fit(catl, sigs, method = method, zero_threshold = 0)
    expect_equal(
      as.vector(fit@exposures),
      truth,
      tolerance = 1e-8,
      info = method
    )
  }
  # BCa bootstrap on the same fixed input (seed 12, 50 draws, level 2.5% /
  # 97.5%). The nominal bootstrap camera is recovered exactly; the BCa
  # bounds are compared to the independent oracle above, so the test pins
  # actual numbers rather than merely echoing the code under test.
  boot <- ms_fit_bootstrap(
    catl,
    sigs,
    method = "likelihood_bidirectional",
    n_boot = 50,
    zero_threshold = 0,
    seed = 12,
    bca = TRUE
  )
  ex <- boot@exposures
  expect_equal(as.vector(ex), truth, tolerance = 1e-8)
  expect_identical(attr(ex, "ci_method"), "bca")
  expect_equal(
    as.vector(attr(ex, "ci_lower")),
    c(64.36650, 84.41393),
    tolerance = 1e-4
  )
  expect_equal(
    as.vector(attr(ex, "ci_upper")),
    c(95.58607, 115.63350),
    tolerance = 1e-4
  )
  expect_equal(
    as.vector(attr(ex, "bca_lower")),
    c(68.65050, 83.63494),
    tolerance = 1e-4
  )
  expect_equal(
    as.vector(attr(ex, "bca_upper")),
    c(96.40706, 111.35812),
    tolerance = 1e-4
  )
  expect_identical(as.vector(attr(ex, "bca_fallback")), c(0L, 0L))
  expect_equal(as.vector(attr(ex, "support_stability")), c(1, 1))
  expect_identical(attr(ex, "ci_level"), c(lower = 0.025, upper = 0.975))
  # Reconstruct the draws with the legacy face and independently compute
  # the acceleration from the signature matrix and counts.
  leg <- ms_fit_bootstrap(
    catl,
    sigs,
    method = "likelihood_bidirectional",
    n_boot = 50,
    zero_threshold = 0,
    seed = 12,
    bca = FALSE,
    return_draws = TRUE
  )
  draws <- attr(leg@exposures, "boot_draws")
  expect_identical(dim(draws), c(2L, 1L, 50L))
  acc <- .ref_accel(sigs, as.vector(cnt), active = c(TRUE, TRUE))
  for (p in 1:2) {
    ref <- .ref_bca(
      point = truth[p],
      boot = as.vector(draws[p, 1, ]),
      accel = acc[p]
    )
    expect_false(ref$fb)
    expect_equal(as.vector(attr(ex, "bca_lower"))[p], ref$lo, tolerance = 1e-8)
    expect_equal(as.vector(attr(ex, "bca_upper"))[p], ref$hi, tolerance = 1e-8)
    # BCa differs from the nominal percentile interval on this fixture.
    expect_false(isTRUE(all.equal(
      as.vector(attr(ex, "bca_lower"))[p],
      as.vector(attr(ex, "ci_lower"))[p]
    )))
  }
})

test_that("multi-sample BCa gracefully falls back to percentile bounds", {
  sigs <- .ms_calib_fixture()
  lbl <- paste0("ch", 1:8)
  dimnames(sigs) <- list(lbl, c("S1", "S2"))
  cnt <- round(sigs %*% c(80, 100))
  # Second sample has counts only in channel 1: it is explained by S1
  # alone, so S2 is inactive with zero exposure in S02.
  cnt2 <- cbind(cnt, c(50, 0, 0, 0, 0, 0, 0, 0))
  dimnames(cnt2) <- list(lbl, c("S01", "S02"))
  catl2 <- ms_catalog(
    cnt2,
    channels = list(name = "C", labels = lbl),
    samples = c("S01", "S02"),
    provenance = list(genome = "x")
  )
  boot <- ms_fit_bootstrap(
    catl2,
    sigs,
    method = "likelihood_bidirectional",
    n_boot = 50,
    zero_threshold = 0.01,
    seed = 12,
    bca = TRUE
  )
  ex <- boot@exposures
  expect_identical(attr(ex, "ci_method"), "bca")
  expect_equal(
    as.vector(ex),
    c(80, 100, 50, 0),
    tolerance = 1e-8
  )
  # Observed exposures and intervals, fixed-input:
  expect_equal(
    as.vector(attr(ex, "ci_lower")),
    c(64.36650, 84.41393, 50, 0),
    tolerance = 1e-4
  )
  expect_equal(
    as.vector(attr(ex, "ci_upper")),
    c(95.58607, 115.63350, 50, 0),
    tolerance = 1e-4
  )
  # The inactive-signature cell (S2 in S02) has support stability 0 and
  # falls back to nominal percentile bounds; S01 keeps BCa bounds.
  expect_equal(
    as.matrix(attr(ex, "support_stability")),
    matrix(c(1, 1, 1, 0), 2, 2, dimnames = list(c("S1", "S2"), c("S01", "S02")))
  )
  expect_identical(
    as.matrix(attr(ex, "bca_fallback")),
    matrix(
      c(0L, 0L, 1L, 1L),
      2,
      2,
      dimnames = list(c("S1", "S2"), c("S01", "S02"))
    )
  )
  expect_equal(
    as.matrix(attr(ex, "bca_lower")),
    matrix(
      c(68.65050, 83.63494, 50, 0),
      2,
      2,
      dimnames = list(c("S1", "S2"), c("S01", "S02"))
    ),
    tolerance = 1e-4
  )
  expect_equal(
    as.matrix(attr(ex, "bca_upper")),
    matrix(
      c(96.40706, 111.35812, 50, 0),
      2,
      2,
      dimnames = list(c("S1", "S2"), c("S01", "S02"))
    ),
    tolerance = 1e-4
  )
  # Fallback cell bounds equal the percentile bounds exactly.
  expect_identical(
    attr(ex, "bca_lower")["S2", "S02"],
    attr(ex, "ci_lower")["S2", "S02"]
  )
  expect_identical(
    attr(ex, "bca_upper")["S2", "S02"],
    attr(ex, "ci_upper")["S2", "S02"]
  )
})


test_that("grid error paths are structured msuiter_error_* conditions", {
  sigs <- .ms_calib_fixture()
  run <- function(
    n_grid = c(100, 200),
    shares = c(0.10, 0.50),
    m = 3,
    n_boot = 20,
    seed = 7,
    bca = FALSE,
    n_samples = 1,
    nb_size = 8,
    arm = "multinomial",
    window = .MS_CALIBRATION_WINDOW,
    ...
  ) {
    ms_calibration_grid(
      sigs,
      n_grid = n_grid,
      shares = shares,
      m = m,
      n_boot = n_boot,
      seed = seed,
      bca = bca,
      n_samples = n_samples,
      nb_size = nb_size,
      arm = arm,
      window = window,
      ...
    )
  }
  # sigs shape / domain.
  expect_ms_error(ms_calibration_grid("not-a-matrix", 100, 0.5, m = 2), "input")
  expect_ms_error(
    ms_calibration_grid(matrix(c(0.5, NA)), 100, 0.5, m = 2),
    "na"
  )
  bad <- sigs
  bad[1, 1] <- -1
  expect_ms_error(ms_calibration_grid(bad, 100, 0.5, m = 2), "input")
  # A truth column with zero total mass is not normalizable.
  zero_col <- sigs
  zero_col[, 1] <- 0
  expect_ms_error(ms_calibration_grid(zero_col, 100, 0.5, m = 2), "input")
  inf_sigs <- sigs
  inf_sigs[1, 1] <- Inf
  expect_ms_error(ms_calibration_grid(inf_sigs, 100, 0.5, m = 2), "input")
  expect_ms_error(
    ms_calibration_grid(sigs, n_grid = 0, shares = 0.5, m = 2),
    "input"
  )
  # n_grid axis: whole / range / strictly increasing.
  expect_ms_error(run(n_grid = c(200, 100)), "input")
  expect_ms_error(run(n_grid = c(100.5)), "input")
  expect_ms_error(run(n_grid = c(NA)), "input")
  expect_ms_error(run(n_grid = 2^31), "input")
  expect_ms_error(run(n_grid = integer(0)), "input")
  # shares domain.
  expect_ms_error(run(shares = 1.5), "input")
  expect_ms_error(run(shares = -0.1), "input")
  expect_ms_error(run(shares = NA), "input")
  expect_ms_error(run(shares = numeric(0)), "input")
  # Monte Carlo scalars.
  expect_ms_error(run(m = 0), "input")
  expect_ms_error(run(m = 2.5), "input")
  expect_ms_error(run(n_boot = 0), "input")
  expect_ms_error(run(seed = -1), "input")
  expect_ms_error(run(n_samples = 0), "input")
  expect_ms_error(run(nb_size = 0), "input")
  expect_ms_error(run(bca = NA), "input")
  # Arm selector.
  expect_ms_error(run(arm = "wald"), "input")
  expect_ms_error(run(arm = "nb"), "input")
  expect_ms_error(run(arm = "nb:-1"), "input")
  expect_ms_error(run(arm = "nb:x"), "input")
  # Window domain (grid face and verdict face).
  expect_ms_error(run(window = c(0.97, 0.93)), "input")
  expect_ms_error(run(window = c(-0.1, 0.97)), "input")
  expect_ms_error(run(window = c(0.93, NA)), "input")
  expect_ms_error(run(window = 0.5), "input")
  # Verdict face: table shape.
  expect_ms_error(ms_calibration_verdict("not-a-df"), "input")
  expect_ms_error(ms_calibration_verdict(data.frame(x = 1)), "input")
  expect_ms_error(
    ms_calibration_verdict(data.frame(mean_coverage = NA_real_)),
    "input"
  )
  expect_ms_error(
    ms_calibration_verdict(data.frame(mean_coverage = 0.95), window = c(2, 1)),
    "input"
  )
})

test_that("the FFI wrapper validates the boundary before crossing", {
  sigs <- .ms_calib_fixture()
  # NA matrix at the boundary (contract 3, first layer).
  na_sigs <- sigs
  na_sigs[1, 1] <- NA
  expect_ms_error(
    .ms_calibration_grid_rust(
      na_sigs,
      100,
      0.5,
      1,
      2,
      10,
      8,
      FALSE,
      "multinomial",
      1,
      c(0.93, 0.97)
    ),
    "na"
  )
  # The happy path returns the kernel list the assembly consumes.
  res <- .ms_calibration_grid_rust(
    sigs,
    100,
    0.5,
    1,
    2,
    10,
    8,
    FALSE,
    "multinomial",
    1,
    c(0.93, 0.97)
  )
  expect_type(res, "list")
  expect_named(
    res,
    c(
      "mean_coverage",
      "se",
      "n_reps",
      "n_grid",
      "shares",
      "arm",
      "bca",
      "n_boot",
      "nb_size",
      "seed",
      "true_zero",
      "false_keep",
      "false_zero",
      "kept_covered",
      "kept_missed",
      "window_lo",
      "window_hi",
      "all_in_window",
      "per_cell_in",
      "failing_cells"
    )
  )
  # Fixed-input kernel values for the happy path (m = 2, share = 0.5,
  # n_boot = 10, seed = 1): both truth-supported signatures covered on
  # both replicates => 4/4, one cell, no failure inside the window.
  expect_identical(res$mean_coverage, 1)
  expect_identical(res$se, 0)
  expect_identical(res$n_reps, 2L)
  expect_identical(res$n_grid, 100L)
  expect_identical(res$shares, 0.5)
  expect_identical(res$arm, "multinomial")
  expect_identical(res$bca, FALSE)
  expect_identical(res$n_boot, 10L)
  expect_identical(res$nb_size, 8)
  expect_identical(res$seed, 1L)
  expect_identical(res$true_zero, 0)
  expect_identical(res$false_keep, 0)
  expect_identical(res$false_zero, 0)
  expect_identical(res$kept_covered, 4)
  expect_identical(res$kept_missed, 0)
  expect_identical(res$window_lo, 0.93)
  expect_identical(res$window_hi, 0.97)
  expect_identical(res$all_in_window, FALSE)
  expect_identical(res$per_cell_in, FALSE)
  expect_identical(res$failing_cells, 0L) # 0-based kernel index
})
