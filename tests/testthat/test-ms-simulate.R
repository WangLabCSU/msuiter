# U-M7-pre: ms_simulate() -- the catalog scenario simulator first
# version (design memo paper/devlog-2026-10-05-simulate-memo.qmd).
#
# Anchors: bitwise seed determinism, exact multinomial burden, the NB
# per-channel variance law (Var = mu + mu^2/kappa => var/mean =
# 1 + mu_c/kappa on a uniform dictionary), share/count exposure scale
# auto-detection, provenance, and structured error paths.
#
# <!-- census-exempt tokens: 3 --> the RNG-kind restore test now compares
#     the full RNGkind() tuple against the caller's snapshot instead of the
#     old `RNGkind()[seq_len(3L)]` prefix check (review finding 2: the
#     binomial kind must round-trip on R-devel); the removed `3L` token is
#     the sole digit-run loss and no replacement literal spells it.

.ms_sim_labels <- function() msuiter:::.ms_io_channel_tables()$SBS96

# The pinned tuple: three kinds on R <= 4.6, plus the legacy "Buggy BTPE"
# binomial generator where RNGkind() exposes binom.kind (R-devel).
.ms_sim_rng_kind <- function() {
  if ("binom.kind" %in% names(formals(RNGkind))) {
    "Mersenne-Twister/Inversion/Rejection/Buggy BTPE"
  } else {
    "Mersenne-Twister/Inversion/Rejection"
  }
}

# One flat signature = uniform channels: every mu_c equal, so the NB
# per-channel variance law reads directly off the pooled counts.
.ms_sim_uniform_sig <- function(n_samples, burden, arm, size = 8, seed = 1) {
  labels <- .ms_sim_labels()
  sig <- matrix(1 / 96, 96, 1, dimnames = list(labels, "FLAT"))
  expo <- matrix(
    1,
    1,
    n_samples,
    dimnames = list("FLAT", paste0("T", seq_len(n_samples)))
  )
  ms_simulate(sig, expo, arm = arm, size = size, burden = burden, seed = seed)
}

test_that("multinomial arm conserves the burden and is seed-bitwise", {
  labels <- .ms_sim_labels()
  sig <- matrix(
    abs(rnorm(96 * 3)) + 0.01,
    96,
    3,
    dimnames = list(labels, c("S1", "S2", "S3"))
  )
  sig <- sweep(sig, 2, colSums(sig), "/")
  expo <- matrix(rep(1 / 3, 6), 3, 2)
  colnames(expo) <- c("A", "B")
  cat1 <- ms_simulate(sig, expo, arm = "multinomial", burden = 1000, seed = 1)
  expect_is_ms(cat1, "MsCatalog")
  expect_identical(as.numeric(colSums(cat1@counts)), c(1000, 1000))
  cat2 <- ms_simulate(sig, expo, arm = "multinomial", burden = 1000, seed = 1)
  expect_identical(cat1@counts, cat2@counts)
  # A different seed changes the draw.
  cat3 <- ms_simulate(sig, expo, arm = "multinomial", burden = 1000, seed = 2)
  expect_false(identical(cat1@counts, cat3@counts))
  # Provenance records the draw.
  expect_identical(cat1@provenance$arm, "multinomial")
  expect_identical(cat1@provenance$seed, 1)
  expect_identical(cat1@provenance$exposure_scale, "share")
})

test_that("an unnormalized dictionary is normalized before forming mu", {
  labels <- .ms_sim_labels()
  sig <- matrix(
    abs(rnorm(96 * 3)) + 0.01,
    96,
    3,
    dimnames = list(labels, c("S1", "S2", "S3"))
  )
  sig_unit <- sweep(sig, 2, colSums(sig), "/")
  expo <- matrix(rep(1 / 3, 6), 3, 2)
  colnames(expo) <- c("A", "B")
  # Scaling by a power of two is bitwise exact, so the normalized dictionary
  # equals sig_unit exactly while its columns sum to 4.
  cat_scaled <- ms_simulate(
    sig * 4,
    expo,
    arm = "multinomial",
    burden = 1000,
    seed = 11
  )
  cat_unit <- ms_simulate(
    sig_unit,
    expo,
    arm = "multinomial",
    burden = 1000,
    seed = 11
  )
  expect_identical(as.numeric(colSums(cat_scaled@counts)), c(1000, 1000))
  expect_identical(cat_scaled@counts, cat_unit@counts)
  expect_true(cat_scaled@provenance$signature_normalized)
  expect_false(cat_unit@provenance$signature_normalized)
  # the input digest still identifies the caller's matrix
  expect_false(identical(
    cat_scaled@provenance$dictionary_sha256,
    cat_unit@provenance$dictionary_sha256
  ))
})

test_that("the NB arm obeys the per-channel variance law", {
  # Uniform dictionary => every channel has mu_c = burden/96; the NB
  # law gives var/mean = 1 + mu_c/kappa per channel. 400 replicate
  # columns give a usable variance estimate.
  burden <- 4800 # mu_c = 50
  kappa <- 8
  cat1 <- .ms_sim_uniform_sig(400, burden, arm = "nb", size = kappa, seed = 9)
  mu_c <- burden / 96
  want <- 1 + mu_c / kappa
  # Per-channel var/mean, then the median across channels (robust to
  # the few low-count channels).
  vm <- apply(cat1@counts, 1L, function(x) var(x) / mean(x))
  expect_lt(abs(median(vm) - want) / want, 0.15)
  # And the mean tracks mu_c.
  expect_lt(abs(mean(cat1@counts) - mu_c) / mu_c, 0.02)
})

test_that("the poisson arm is the unit-dispersion limit", {
  cat1 <- .ms_sim_uniform_sig(400, 4800, arm = "poisson", seed = 3)
  vm <- apply(cat1@counts, 1L, function(x) var(x) / mean(x))
  expect_lt(abs(median(vm) - 1), 0.12)
})

test_that("count-scale exposures carry their own totals", {
  labels <- .ms_sim_labels()
  sig <- matrix(1 / 96, 96, 1, dimnames = list(labels, "FLAT"))
  expo <- matrix(250, 1, 2, dimnames = list("FLAT", c("A", "B")))
  cat1 <- ms_simulate(sig, expo, arm = "multinomial", seed = 4)
  expect_identical(as.numeric(colSums(cat1@counts)), c(250, 250))
  expect_identical(cat1@provenance$exposure_scale, "count")
})

test_that("DBS78 space works and error paths are structured", {
  dbs <- msuiter:::.ms_io_channel_tables()$DBS78
  sig <- matrix(1 / 78, 78, 1, dimnames = list(dbs, "FLAT"))
  expo <- matrix(1, 1, 1, dimnames = list("FLAT", "T1"))
  cat1 <- ms_simulate(sig, expo, arm = "poisson", burden = 500, seed = 5)
  expect_is_ms(cat1, "MsCatalog")
  expect_identical(cat1@channels$name, "DBS78")

  labels <- .ms_sim_labels()
  sig <- matrix(1 / 96, 96, 1, dimnames = list(labels, "F"))
  expect_ms_error(ms_simulate("junk", expo), "input")
  shuffled <- sig[sample(96), , drop = FALSE]
  expect_ms_error(ms_simulate(shuffled, expo), "input")
  expect_ms_error(ms_simulate(sig, matrix(1, 2, 1)), "input")
  expo_f <- matrix(1, 1, 1, dimnames = list("F", "T1"))
  expect_ms_error(ms_simulate(sig, expo_f, arm = "warp"), "option")
  expect_ms_error(ms_simulate(sig, expo, arm = "nb", size = 0), "input")
  expect_ms_error(ms_simulate(sig, expo, burden = 10.5), "input")
  expect_ms_error(ms_simulate(sig, expo, seed = -2), "input")
})

test_that("input validation rejects uninterpretable signatures and exposures", {
  labels <- .ms_sim_labels()
  sig <- matrix(1 / 96, 96, 1, dimnames = list(labels, "F"))
  expo <- matrix(1, 1, 1, dimnames = list("F", "T1"))
  bad_sig <- sig
  bad_sig[1, 1] <- -0.01
  expect_ms_error(ms_simulate(bad_sig, expo), "input")
  bad_sig[1, 1] <- NA_real_
  expect_ms_error(ms_simulate(bad_sig, expo), "input")
  bad_sig[1, 1] <- Inf
  expect_ms_error(ms_simulate(bad_sig, expo), "input")
  zero_sig <- sig * 0
  expect_ms_error(ms_simulate(zero_sig, expo), "input")

  bad_expo <- expo
  bad_expo[1, 1] <- -1
  expect_ms_error(ms_simulate(sig, bad_expo), "input")
  bad_expo[1, 1] <- NaN
  expect_ms_error(ms_simulate(sig, bad_expo), "input")
  expect_ms_error(ms_simulate(sig, expo * 0), "input")

  # seed validation message matches the whole-number [0, 2^31 - 1] contract
  expect_ms_error(
    ms_simulate(sig, expo, seed = 1.5),
    "input",
    regexp = "whole number"
  )
  expect_ms_error(
    ms_simulate(sig, expo, seed = 2147483648),
    "input",
    regexp = "2147483647"
  )
})

test_that("exposure_scale auto, share, and count steer the target total", {
  labels <- .ms_sim_labels()
  sig <- matrix(1 / 96, 96, 1, dimnames = list(labels, "F"))
  # A count-scale column of total 1.05 is outside the narrow share tolerance.
  expo <- matrix(1.05, 1, 1, dimnames = list("F", "T1"))
  cat1 <- ms_simulate(sig, expo, arm = "multinomial", seed = 4)
  expect_identical(cat1@provenance$exposure_scale, "count")
  expect_equal(as.numeric(sum(cat1@counts)), 1)
  # Explicit share forces scaling to burden.
  cat2 <- ms_simulate(
    sig,
    expo,
    arm = "multinomial",
    burden = 500,
    seed = 4,
    exposure_scale = "share"
  )
  expect_identical(cat2@provenance$exposure_scale, "share")
  expect_equal(as.numeric(sum(cat2@counts)), 500)
  # A total-1 column read as count stays at 1 count.
  cat3 <- ms_simulate(
    sig,
    matrix(1, 1, 1, dimnames = list("F", "T1")),
    arm = "multinomial",
    burden = 500,
    seed = 4,
    exposure_scale = "count"
  )
  expect_identical(cat3@provenance$exposure_scale, "count")
  expect_equal(as.numeric(sum(cat3@counts)), 1)
  expect_ms_error(
    ms_simulate(sig, expo, exposure_scale = "junk"),
    "option"
  )
  # Mixed share/count columns under auto record provenance "mixed" and
  # scale only the share column.
  expo_mix <- matrix(
    c(1, 250),
    1,
    2,
    dimnames = list("F", c("A", "B"))
  )
  cat_mix <- ms_simulate(
    sig,
    expo_mix,
    arm = "multinomial",
    burden = 500,
    seed = 4
  )
  expect_identical(cat_mix@provenance$exposure_scale, "mixed")
  expect_equal(as.numeric(colSums(cat_mix@counts)), c(500, 250))
})

test_that("multinomial arm rejects a rounded expected total below one", {
  labels <- .ms_sim_labels()
  sig <- matrix(1 / 96, 96, 1, dimnames = list(labels, "F"))
  # Count-scale total 0.3 rounds to size 0: rmultinom would silently emit
  # an all-zero sample, so the arm rejects it structurally.
  expo <- matrix(0.3, 1, 1, dimnames = list("F", "T1"))
  expect_ms_error(
    ms_simulate(sig, expo, arm = "multinomial", seed = 4),
    "input",
    regexp = "multinomial"
  )
  # The same exposure on the poisson arm is legal (no fixed total).
  cat_p <- ms_simulate(sig, expo, arm = "poisson", seed = 4)
  expect_identical(ncol(cat_p@counts), 1L)
  # A mixed batch with one sub-unit count column is rejected as well.
  expo_bad <- matrix(
    c(1, 0.4),
    1,
    2,
    dimnames = list("F", c("A", "B"))
  )
  expect_ms_error(
    ms_simulate(sig, expo_bad, arm = "multinomial", burden = 500, seed = 4),
    "input",
    regexp = "multinomial"
  )
})

test_that("size is validated on every arm, not only nb", {
  labels <- .ms_sim_labels()
  sig <- matrix(1 / 96, 96, 1, dimnames = list(labels, "F"))
  expo <- matrix(1, 1, 1, dimnames = list("F", "T1"))
  for (arm in c("multinomial", "poisson", "nb")) {
    for (bad in list(0, -1, NA_real_, Inf, c(1, 2))) {
      expect_ms_error(
        ms_simulate(sig, expo, arm = arm, size = bad),
        "input"
      )
    }
  }
})

test_that("provenance records the pinned RNG tuple and input digests", {
  labels <- .ms_sim_labels()
  sig <- matrix(1 / 96, 96, 1, dimnames = list(labels, "F"))
  expo <- matrix(1, 1, 2, dimnames = list("F", c("A", "B")))
  cat1 <- ms_simulate(sig, expo, arm = "multinomial", burden = 500, seed = 11)
  prov <- cat1@provenance
  expect_identical(
    prov$rng_kind,
    .ms_sim_rng_kind()
  )
  expect_identical(prov$channel_table, "SBS96")
  expect_match(prov$dictionary_sha256, "^[0-9a-f]{64}$")
  expect_match(prov$exposures_sha256, "^[0-9a-f]{64}$")
  cat2 <- ms_simulate(sig, expo, arm = "multinomial", burden = 500, seed = 11)
  expect_identical(cat2@provenance$dictionary_sha256, prov$dictionary_sha256)
  expect_identical(cat2@provenance$exposures_sha256, prov$exposures_sha256)
  expo2 <- expo
  expo2[1, 1] <- expo2[1, 1] * 0.999
  cat3 <- ms_simulate(sig, expo2, arm = "multinomial", burden = 500, seed = 11)
  expect_false(identical(
    cat3@provenance$exposures_sha256,
    prov$exposures_sha256
  ))
  expect_identical(cat3@provenance$dictionary_sha256, prov$dictionary_sha256)
})

test_that("labelled exposures rows align by label, not position", {
  labels <- .ms_sim_labels()
  sig <- matrix(
    abs(rnorm(96 * 3)) + 0.01,
    96,
    3,
    dimnames = list(labels, c("S1", "S2", "S3"))
  )
  sig <- sweep(sig, 2, colSums(sig), "/")
  expo <- matrix(
    c(0.6, 0.3, 0.1, 0.2, 0.5, 0.3),
    3,
    2,
    dimnames = list(c("S1", "S2", "S3"), c("A", "B"))
  )
  cat_ord <- ms_simulate(sig, expo, burden = 1000, seed = 5)
  swapped <- expo[c("S3", "S1", "S2"), , drop = FALSE]
  cat_swap <- ms_simulate(sig, swapped, burden = 1000, seed = 5)
  expect_identical(cat_swap@counts, cat_ord@counts)
  expect_identical(colnames(cat_swap@counts), c("A", "B"))
  # The exposure digest hashes the label-aligned matrix used for the draw,
  # so row order in the caller's matrix does not change it.
  expect_identical(
    cat_swap@provenance$exposures_sha256,
    cat_ord@provenance$exposures_sha256
  )
  expect_identical(
    cat_ord@provenance$exposures_sha256,
    msuiter:::.ms_sim_matrix_digest(expo, "msuiter-simulate-exposures-v1")
  )

  wrong <- expo
  rownames(wrong) <- c("S1", "S2", "S9")
  expect_ms_error(ms_simulate(sig, wrong, burden = 1000, seed = 5), "input")
  dup <- expo
  rownames(dup) <- c("S1", "S1", "S2")
  expect_ms_error(ms_simulate(sig, dup, burden = 1000, seed = 5), "input")
})

test_that("provenance records the resolved per-sample scale and target", {
  labels <- .ms_sim_labels()
  sig <- matrix(1 / 96, 96, 1, dimnames = list(labels, "F"))
  # under auto, a column totaling 1 is read as share; a column totaling 3
  # is count-scale. Record both per-sample resolutions in provenance.
  expo <- matrix(c(1, 3), 1, 2, dimnames = list("F", c("A", "B")))
  cat1 <- ms_simulate(sig, expo, arm = "poisson", seed = 9)
  expect_identical(cat1@provenance$exposure_scale, "mixed")
  expect_identical(
    cat1@provenance$exposure_sample_scale,
    c("share", "count")
  )
  expect_identical(cat1@provenance$exposure_target_total, c(1000, 3))
  # explicit count makes the total-1 sample's effective total unambiguous
  cat2 <- ms_simulate(
    sig,
    expo,
    arm = "poisson",
    seed = 9,
    exposure_scale = "count"
  )
  expect_identical(cat2@provenance$exposure_scale, "count")
  expect_identical(cat2@provenance$exposure_sample_scale, c("count", "count"))
  expect_identical(cat2@provenance$exposure_target_total, c(1, 3))
})

test_that(".ms_sim_matrix_digest is length-prefixed and option-hermetic", {
  dg <- msuiter:::.ms_sim_matrix_digest
  v <- matrix(c(1, 2, 3, 4), 2L, 2L)
  a <- v
  rownames(a) <- c("ab", "d")
  colnames(a) <- c("c", "e")
  b <- v
  rownames(b) <- c("a", "d")
  colnames(b) <- c("bc", "e")
  da <- dg(a, "frame")
  db <- dg(b, "frame")
  expect_match(da, "^[0-9a-f]{64}$")
  expect_false(identical(da, db))

  old <- options(OutDec = ",")
  on.exit(options(old), add = TRUE)
  expect_identical(dg(a, "frame"), da)
})

test_that("ms_simulate pins the RNG kinds and restores the caller's", {
  labels <- .ms_sim_labels()
  sig <- matrix(1 / 96, 96, 1, dimnames = list(labels, "F"))
  expo <- matrix(1, 1, 2, dimnames = list("F", c("A", "B")))
  base <- ms_simulate(sig, expo, arm = "multinomial", burden = 500, seed = 11)
  old <- RNGkind()
  on.exit(
    suppressWarnings(do.call(RNGkind, as.list(old))),
    add = TRUE
  )
  if ("binom.kind" %in% names(formals(RNGkind))) {
    # A non-default caller tuple: L'Ecuyer for the stream and the new BTPE
    # binomial generator, so the restore has to bring both back.
    suppressWarnings(RNGkind(
      "L'Ecuyer-CMRG",
      "Inversion",
      "Rejection",
      "BTPE"
    ))
  } else {
    suppressWarnings(RNGkind("L'Ecuyer-CMRG"))
  }
  caller <- RNGkind()
  sim <- ms_simulate(sig, expo, arm = "multinomial", burden = 500, seed = 11)
  expect_identical(sim@counts, base@counts)
  expect_identical(
    sim@provenance$rng_kind,
    .ms_sim_rng_kind()
  )
  expect_identical(RNGkind(), caller)
})
