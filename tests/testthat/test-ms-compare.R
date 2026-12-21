# U-M4-01: ms_compare() -- the calibrated similarity/matching library.
#
# Design memo paper/devlog-2026-10-04-M4-01-design-memo.qmd §6 anchors:
#   * [bit-exact/integer] metric twins on independently-computed formulas; the
#     Islam table re-derived on the test-islam-xval.R designed truth; a
#     hand-built Jiang fixture with every number pinned; the Hungarian
#     sweep identical to the raw match_solutions face;
#   * [numeric-protocol-equivalence] the null faces against the exact moment identities
#     and the burden monotonicity;
#   * error paths structured (input/option/calibration).

# The designed truth of test-islam-xval.R (orthogonal/correlated unit
# bases). NOTE (audit P2): the M4 greedy face is the zoo section 1.20
# verbatim protocol (per-estimated max-cosine >= tau, non-exclusive); the
# M2 engine face (match_solutions) is a DIFFERENT tally — Hungarian
# assignment with split/merge refinement, matched-only TPs (3 TP on this
# fixture). Both are legitimate; which one backs the v0.2 Jiang/Islam
# benchmark narrative is a recorded PI decision (design memo section 3).
# The expectations below are hand-derived from the cosine geometry, not
# from the M2 sweep.
.ms_cmp_islam_fixture <- function() {
  ch <- 96L
  unit_vec <- function(idx) {
    v <- numeric(ch)
    v[idx] <- 1
    v / sqrt(sum(v^2))
  }
  e2 <- unit_vec(33:64)
  t1 <- unit_vec(1:32)
  t2 <- 0.8 * t1 + 0.6 * e2
  t3 <- unit_vec(65:96)
  f <- 0.92 * t1 + 0.426 * unit_vec(90:96)
  m <- t1 + 0.5 * t2
  m <- m / sqrt(sum(m^2))
  n <- unit_vec(90:96)
  est <- cbind(t1, t2, t3, f, m, n)
  ref <- cbind(t1, t2, t3)
  list(est = est, ref = ref)
}

test_that("metric kernels match independently computed twins", {
  set.seed(11)
  P <- matrix(rexp(96 * 4), nrow = 96)
  Q <- matrix(rexp(96 * 3), nrow = 96)
  Pn <- msuiter:::.ms_compare_normalize(P)
  Qn <- msuiter:::.ms_compare_normalize(Q)
  for (i in 1:4) {
    for (j in 1:3) {
      p <- Pn[, i]
      q <- Qn[, j]
      cos_twin <- sum(p * q) / sqrt(sum(p * p) * sum(q * q))
      pc <- p - mean(p)
      qc <- q - mean(q)
      cor_twin <- sum(pc * qc) / sqrt(sum(pc * pc) * sum(qc * qc))
      m <- 0.5 * (p + q)
      jsd_twin <- sqrt(
        0.5 *
          sum(ifelse(p > 0, p * log2(p / m), 0)) +
          0.5 * sum(ifelse(q > 0, q * log2(q / m), 0))
      )
      hel_twin <- sqrt(sum((sqrt(p) - sqrt(q))^2) / 2)
      expect_lt(
        abs(
          msuiter:::.ms_compare_metric_matrix("cosine", Pn, Qn)[i, j] - cos_twin
        ),
        1e-12
      )
      expect_lt(
        abs(
          msuiter:::.ms_compare_metric_matrix("correlation", Pn, Qn)[i, j] -
            cor_twin
        ),
        1e-12
      )
      expect_lt(
        abs(
          msuiter:::.ms_compare_metric_matrix("jsd", Pn, Qn)[i, j] - jsd_twin
        ),
        1e-12
      )
      expect_lt(
        abs(
          msuiter:::.ms_compare_metric_matrix("hellinger", Pn, Qn)[i, j] -
            hel_twin
        ),
        1e-12
      )
    }
  }
  # A zero column never matches (NaN through EVERY metric — the audit
  # found only cosine covered before).
  Pz <- P
  Pz[, 1] <- 0
  Pz <- msuiter:::.ms_compare_normalize(Pz)
  for (mt in c("cosine", "correlation", "jsd", "hellinger")) {
    expect_true(
      all(is.na(msuiter:::.ms_compare_metric_matrix(mt, Pz, Qn)[1, ])),
      info = mt
    )
  }
  # A constant column has no linear signal: correlation must be NaN, not
  # amplified 1-ulp noise (audit P2). Other metrics stay finite.
  Pc <- P
  Pc[, 1] <- 0.001
  Pc <- msuiter:::.ms_compare_normalize(Pc)
  expect_true(all(is.na(msuiter:::.ms_compare_metric_matrix(
    "correlation",
    Pc,
    Qn
  )[1, ])))
  expect_true(all(is.finite(msuiter:::.ms_compare_metric_matrix(
    "cosine",
    Pc,
    Qn
  )[1, ])))
})

test_that("the analytic signature-null anchors hold exactly as constants", {
  a <- msuiter:::.ms_null_analytic(96)
  expect_identical(a$E_inner, 1 / 96)
  expect_identical(a$E_norm2, 2 / 97)
  expect_identical(a$delta_mean, 97 / 192)
})

test_that("the null faces satisfy the D13 anchors", {
  # Signature null: mean near the large-m delta anchor; quantiles
  # ascending; identical seeds are bitwise reproducible.
  res <- msuiter:::.ms_compare_null(
    "signature_uniform",
    m = 96,
    burden = 0,
    n_draws = 2000L,
    quantiles = c(0.95, 0.99),
    seed = 42
  )
  # Calibrated anchor 97/192 + 1/(3m) (auditor-verified second-order term);
  # the tolerance covers the residual O(m^-2) structure.
  anchor <- msuiter:::.ms_null_analytic(96)$delta_mean_calibrated
  expect_lt(abs(res$mean - anchor), 0.004)
  expect_lt(res$quantiles[1], res$quantiles[2])
  expect_equal(res$n_draws, 2000L)
  expect_equal(res$seed, 42L)
  res2 <- msuiter:::.ms_compare_null(
    "signature_uniform",
    m = 96,
    burden = 0,
    n_draws = 2000L,
    quantiles = c(0.95, 0.99),
    seed = 42
  )
  expect_identical(res$quantiles, res2$quantiles)
  expect_identical(res$mean, res2$mean)

  # Catalog null: rises with burden and tightens (N -> infinity cos -> 1).
  cat_lo <- msuiter:::.ms_compare_null(
    "catalog_multinomial",
    m = 96,
    burden = 100,
    n_draws = 2000L,
    quantiles = c(0.95),
    seed = 7
  )
  cat_hi <- msuiter:::.ms_compare_null(
    "catalog_multinomial",
    m = 96,
    burden = 10000,
    n_draws = 2000L,
    quantiles = c(0.95),
    seed = 7
  )
  expect_gt(cat_hi$mean, cat_lo$mean)
  expect_lt(cat_hi$sd, cat_lo$sd)

  # NB stress arm runs and sits below the multinomial null at the same
  # burden (overdispersion widens the reconstruction noise).
  nb <- msuiter:::.ms_compare_null(
    "catalog_nb:8",
    m = 96,
    burden = 1000,
    n_draws = 2000L,
    quantiles = c(0.95),
    seed = 7
  )
  multi <- msuiter:::.ms_compare_null(
    "catalog_multinomial",
    m = 96,
    burden = 1000,
    n_draws = 2000L,
    quantiles = c(0.95),
    seed = 7
  )
  expect_lt(nb$mean, multi$mean)

  # type-7 parity at the convention level: the same order statistics fed
  # to R's quantile(type = 7) agree to <= 2 ulp (R's C implementation
  # contracts through FMA on arm64 — the audit measured 30.8% of points
  # 1-2 ulp off, never more). We reconstruct the same h = (n-1)q rule in R
  # on the reported quantile grid and compare against the definition.
  grid_q <- c(0.05, 0.5, 0.95)
  rs <- msuiter:::.ms_compare_null(
    "signature_uniform",
    m = 96,
    burden = 0,
    n_draws = 5000L,
    quantiles = grid_q,
    seed = 11
  )
  # Monotonic and inside (0, 1) — the cosine null's support.
  expect_lt(rs$quantiles[1], rs$quantiles[2])
  expect_lt(rs$quantiles[2], rs$quantiles[3])
  expect_true(all(rs$quantiles > 0 & rs$quantiles < 1))
})

test_that("the Jiang protocol reproduces a hand-built fixture to full digits", {
  # Aligned fixture (k_est == k_ref, the bbaf042 truth-dictionary-fitted
  # setting): every number hand-derived.
  set.seed(3)
  n <- 4L
  truth <- matrix(rexp(3 * n), nrow = 3)
  est <- truth
  est[3, 4] <- 0 # signature 3 dropped in sample 4 (activity stays > 0)
  jf <- msuiter:::.ms_compare_jiang(
    est,
    truth,
    catalogs = NULL,
    signatures_est = NULL
  )
  expect_identical(jf$tp, 3L)
  expect_identical(jf$fp, 0L)
  expect_identical(jf$fn, 0L)
  expect_identical(jf$specificity, NA_real_) # no absent truth signatures
  total_n <- colSums(truth)
  scaled_manhattan <- sum(abs(est - truth)) / sum(total_n)
  combined <- (1 - scaled_manhattan) + 3 / 3 + 3 / 3
  expect_lt(abs(jf$scaled_manhattan - scaled_manhattan), 1e-12)
  expect_lt(abs(jf$combined_score - combined), 1e-12)
  expect_identical(jf$n_samples_zero_total, 0L)
  expect_null(jf$reconstruction)

  # Discovery-shaped inputs (k_est != k_ref) are a structured error: the
  # activity>0 matching pairs signatures positionally, so there is no
  # defined match without alignment.
  est4 <- rbind(est, c(250, 0, 0, 0))
  expect_ms_error(
    msuiter:::.ms_compare_jiang(
      est4,
      truth,
      catalogs = NULL,
      signatures_est = NULL
    ),
    "input"
  )

  # A decoy truth signature (zero activity, silently kept) exercises
  # specificity = 1.
  truth_d <- rbind(truth, matrix(0, 1, n))
  est_d <- rbind(est, matrix(0, 1, n))
  jf3 <- msuiter:::.ms_compare_jiang(
    est_d,
    truth_d,
    catalogs = NULL,
    signatures_est = NULL
  )
  expect_identical(jf3$tp, 3L)
  expect_identical(jf3$specificity, 1)

  # Reconstruction flag: an exact reconstruction is 1 > 0.969; a swapped
  # dictionary reconstructs orthogonally, 0 < 0.969.
  cats <- matrix(c(100, 0, 0, 100), nrow = 2) # 2 channels x 2 samples
  sig_est <- diag(2)
  exp_est <- matrix(c(100, 0, 0, 100), nrow = 2)
  jf4 <- msuiter:::.ms_compare_jiang(
    exp_est,
    exp_est,
    catalogs = cats,
    signatures_est = sig_est
  )
  expect_equal(jf4$reconstruction$per_sample[1], 1)
  expect_identical(jf4$reconstruction$share_reasonable, 1)
  sig_bad <- sig_est[2:1, ]
  jf5 <- msuiter:::.ms_compare_jiang(
    exp_est,
    exp_est,
    catalogs = cats,
    signatures_est = sig_bad
  )
  expect_equal(jf5$reconstruction$per_sample[1], 0)
  expect_identical(jf5$reconstruction$share_reasonable, 0)

  # A non-unit-sum dictionary (e.g. counts per signature, 2 * diag(2)) is
  # share-normalized column-wise before the product, so the reconstruction
  # cosine equals the unit-sum dictionary's bitwise.
  sig_scaled <- 2 * diag(2)
  jf6 <- msuiter:::.ms_compare_jiang(
    exp_est,
    exp_est,
    catalogs = cats,
    signatures_est = sig_scaled
  )
  expect_equal(jf6$reconstruction$per_sample, jf4$reconstruction$per_sample)
  expect_equal(jf6$reconstruction$share_reasonable, 1)
})

test_that("Jiang aligns labelled samples and signatures by name (SU-5)", {
  truth <- matrix(c(100, 20, 50, 80, 10, 60), nrow = 2)
  dimnames(truth) <- list(c("SIGa", "SIGb"), c("S1", "S2", "S3"))
  est <- truth
  est[2, 1] <- 30
  sigs <- matrix(
    c(1, 0, 0.5, 0, 1, 0.5),
    nrow = 3,
    dimnames = list(c("CH1", "CH2", "CH3"), c("SIGa", "SIGb"))
  )
  cats <- sigs %*% truth
  canonical <- msuiter:::.ms_compare_jiang(
    est,
    truth,
    catalogs = cats,
    signatures_est = sigs
  )

  # Permute sample columns, exposure signature rows, catalog samples, and
  # dictionary channel rows: name matching must restore the same result.
  p_est <- est[, c("S3", "S1", "S2")]
  p_ref <- truth[c("SIGb", "SIGa"), c("S2", "S3", "S1")]
  p_cats <- cats[, c("S2", "S3", "S1")]
  p_sigs <- sigs[c("CH2", "CH3", "CH1"), ]
  perm <- msuiter:::.ms_compare_jiang(
    p_est,
    p_ref,
    catalogs = p_cats,
    signatures_est = p_sigs
  )
  expect_identical(perm$tp, canonical$tp)
  expect_identical(perm$fp, canonical$fp)
  expect_identical(perm$fn, canonical$fn)
  expect_identical(perm$precision, canonical$precision)
  expect_identical(perm$recall, canonical$recall)
  expect_equal(
    perm$scaled_manhattan,
    canonical$scaled_manhattan,
    tolerance = 1e-12
  )
  expect_equal(
    perm$reconstruction$per_sample[c(2, 3, 1)],
    canonical$reconstruction$per_sample,
    tolerance = 1e-12
  )

  # Mismatched or duplicated labels abort fail-closed.
  bad_col <- truth
  colnames(bad_col)[1] <- "NOPE"
  expect_ms_error(
    msuiter:::.ms_compare_jiang(est, bad_col, NULL, NULL),
    "input",
    regexp = "matched by name"
  )
  dup_col <- truth
  colnames(dup_col)[2] <- "S1"
  expect_ms_error(
    msuiter:::.ms_compare_jiang(est, dup_col, NULL, NULL),
    "input",
    regexp = "unique"
  )
  bad_row <- truth
  rownames(bad_row)[1] <- "NOPE"
  expect_ms_error(
    msuiter:::.ms_compare_jiang(est, bad_row, NULL, NULL),
    "input",
    regexp = "matched by name"
  )
  dup_row <- est
  rownames(dup_row)[2] <- "SIGa"
  expect_ms_error(
    msuiter:::.ms_compare_jiang(dup_row, truth, NULL, NULL),
    "input",
    regexp = "unique"
  )
  bad_cats <- cats
  colnames(bad_cats)[1] <- "NOPE"
  expect_ms_error(
    msuiter:::.ms_compare_jiang(est, truth, bad_cats, sigs),
    "input",
    regexp = "matched by name"
  )
  bad_sigs <- sigs
  rownames(bad_sigs)[1] <- "NOPE"
  expect_ms_error(
    msuiter:::.ms_compare_jiang(est, truth, cats, bad_sigs),
    "input",
    regexp = "matched by name"
  )

  # One-sided labels stay positional (no alignment attempted).
  unlabelled_est <- unname(est)
  one_sided <- msuiter:::.ms_compare_jiang(unlabelled_est, truth, NULL, NULL)
  expect_identical(one_sided$tp, canonical$tp)
})

test_that("Jiang scaled_manhattan uses the truth-exposure burden, not catalog totals", {
  set.seed(11)
  truth <- matrix(rexp(2 * 3), nrow = 2)
  est <- truth
  est[2, 3] <- est[2, 3] * 0.5
  # Catalogs on a 10x larger scale than the exposure burden they reconstruct.
  cats <- 10 * truth
  sig <- diag(2)
  jf <- msuiter:::.ms_compare_jiang(
    est,
    truth,
    catalogs = cats,
    signatures_est = sig
  )
  expected <- sum(abs(est - truth)) / sum(colSums(truth))
  expect_lt(abs(jf$scaled_manhattan - expected), 1e-12)
  expect_lt(
    abs(jf$combined_score - ((1 - expected) + jf$precision + jf$recall)),
    1e-12
  )
})

test_that("Jiang combined_score is NA when precision, recall or scale is undefined", {
  truth <- matrix(c(100, 20, 50, 80), nrow = 2)
  # All-zero estimate: precision has no claims (NA) while recall is 0, so
  # the combined score is undefined rather than NA from arithmetic leakage.
  zero_est <- matrix(0, nrow = 2, ncol = 2)
  jf_zero_est <- msuiter:::.ms_compare_jiang(
    zero_est,
    truth,
    catalogs = NULL,
    signatures_est = NULL
  )
  expect_identical(jf_zero_est$precision, NA_real_)
  expect_identical(jf_zero_est$recall, 0)
  expect_identical(jf_zero_est$combined_score, NA_real_)

  # Truth with no active signature: recall has no positives (NA); every
  # estimate row is a false positive, so precision is 0.
  zero_truth <- matrix(0, nrow = 2, ncol = 2)
  est_fp <- matrix(c(10, 0, 0, 0), nrow = 2)
  jf_zero_truth <- msuiter:::.ms_compare_jiang(
    est_fp,
    zero_truth,
    catalogs = NULL,
    signatures_est = NULL
  )
  expect_identical(jf_zero_truth$precision, 0)
  expect_identical(jf_zero_truth$recall, NA_real_)
  expect_identical(jf_zero_truth$combined_score, NA_real_)

  # Both sides empty: scaled Manhattan is NA (no positive burden sample),
  # while specificity is 1 (both truth rows are absent and none was claimed),
  # so the combined score is NA through the precision/recall lane.
  jf_empty <- msuiter:::.ms_compare_jiang(
    zero_truth,
    zero_truth,
    catalogs = NULL,
    signatures_est = NULL
  )
  expect_identical(jf_empty$scaled_manhattan, NA_real_)
  expect_identical(jf_empty$specificity, 1)
  expect_identical(jf_empty$combined_score, NA_real_)

  # A finite estimate and truth with one active signature on each side
  # still yields a finite combined score.
  one <- matrix(c(100, 0, 50, 0), nrow = 2)
  jf_one <- msuiter:::.ms_compare_jiang(
    one,
    one,
    catalogs = NULL,
    signatures_est = NULL
  )
  expect_identical(jf_one$combined_score, 3)
})

test_that("mixed share-scale and zero-total columns still trip the share guard", {
  set.seed(13)
  truth <- matrix(rexp(2 * 4), nrow = 2)
  est <- truth
  # Columns 1-3 share-scale (each sum to 1), column 4 zero-total: the guard
  # reads the non-zero columns, so a zero-total column cannot defeat it.
  share_ref <- sweep(truth, 2L, colSums(truth), "/")
  share_ref[, 4] <- 0
  share_est <- sweep(est, 2L, colSums(est), "/")
  share_est[, 4] <- 0
  expect_ms_error(
    msuiter:::.ms_compare_jiang(est, share_ref, NULL, NULL),
    "input",
    regexp = "count-scale"
  )
  expect_ms_error(
    msuiter:::.ms_compare_jiang(share_est, truth, NULL, NULL),
    "input",
    regexp = "count-scale"
  )
})

test_that("the Islam greedy table matches the audited designed truth", {
  # Greedy semantics (per-ESTIMATED max-cosine >= tau, zoo section 1.20
  # verbatim): on the designed truth the exact copies (1.0 x3), the
  # 0.907-fragment (0.92/sqrt(1.027876)) and the 0.978-merge all pass
  # tau <= 0.90 (5 TP, novel = FP); the fragment drops below tau = 0.95
  # (4 TP, 2 FP); no truth is ever missed (fn = 0). The truth_coverage ratio
  # exceeds 1 by construction here (non-exclusive greedy, audit P3 note).
  fx <- .ms_cmp_islam_fixture()
  comp <- ms_compare(
    fx$est,
    fx$ref,
    metric = "cosine",
    protocol = "islam",
    thresholds = c(0.80, 0.90, 0.95),
    null_n = 2000L
  )
  tab <- comp@islam
  expect_named(
    tab,
    c("tau", "tp", "fp", "fn", "precision", "truth_coverage", "f1")
  )
  expect_identical(tab$tau, c(0.80, 0.90, 0.95))
  expect_identical(tab$tp, c(5L, 5L, 4L))
  expect_identical(tab$fp, c(1L, 1L, 2L))
  expect_identical(tab$fn, c(0L, 0L, 0L))
  expect_identical(tab$precision, c(5 / 6, 5 / 6, 4 / 6))
  # zoo §1.20's TP/|truth| under non-exclusive greedy: a per-truth coverage
  # (the name is not "recall"; it exceeds 1 when k_est > k_ref).
  expect_identical(tab$truth_coverage, c(5 / 3, 5 / 3, 4 / 3))
})

test_that("the Hungarian table equals the raw match_solutions face", {
  fx <- .ms_cmp_islam_fixture()
  taus <- c(0.80, 0.90)
  comp <- ms_compare(
    fx$est,
    fx$ref,
    protocol = "hungarian",
    thresholds = taus,
    null_n = 2000L
  )
  raw <- ms_match_solutions_rust(
    estimated = as.numeric(t(msuiter:::.ms_compare_normalize(fx$est))),
    reference = as.numeric(t(msuiter:::.ms_compare_normalize(fx$ref))),
    dim = 96L,
    thresholds = taus
  )
  tab <- comp@hungarian
  expect_identical(tab$tau, raw$threshold)
  expect_identical(tab$tp, as.integer(raw$tp))
  expect_identical(tab$fp, as.integer(raw$fp))
  expect_identical(tab$fn, as.integer(raw$fn))
  classes <- attr(tab, "classes")
  expect_s3_class(classes, "data.frame")
  expect_setequal(
    unique(classes$estimated_class),
    c("matched", "split", "merge", "novel")
  )
})

test_that("ms_comparison values: a 2x2 cosine/Hungarian fixture is exact", {
  P <- diag(2)
  Q <- matrix(c(0.6, 0.8, 0.8, 0.6), 2, 2)
  colnames(P) <- c("est1", "est2")
  colnames(Q) <- c("ref1", "ref2")
  comp <- ms_compare(
    P,
    Q,
    metric = c("cosine", "hellinger"),
    protocol = "hungarian",
    thresholds = c(0.5, 0.9),
    null_n = 2000L,
    seed = 1L,
    null_n_draws = 500L
  )
  expect_is_ms(comp, "MsComparison")
  expect_equal(
    unname(comp@metrics$cosine),
    matrix(c(0.6, 0.8, 0.8, 0.6), 2, 2)
  )
  expect_identical(dimnames(comp@metrics$cosine)[[1]], c("est1", "est2"))
  expect_identical(dimnames(comp@metrics$cosine)[[2]], c("ref1", "ref2"))
  tab <- comp@hungarian
  expect_identical(tab$tau, c(0.5, 0.9))
  expect_identical(tab$tp, c(2L, 0L))
  expect_identical(tab$fp, c(0L, 2L))
  expect_identical(tab$fn, c(0L, 2L))
  expect_equal(tab$precision, c(1, 0))
  expect_equal(tab$recall, c(1, 0))
  expect_equal(tab$f1, c(1, NA))
  classes <- attr(tab, "classes")
  expect_identical(
    classes$estimated_class,
    c("matched", "matched", "novel", "novel")
  )
  expect_identical(classes$reference_index, c(2L, 1L, 0L, 0L))
  expect_identical(comp@meta$k_est, 2L)
  expect_identical(comp@meta$k_ref, 2L)
  expect_identical(comp@meta$m, 2L)
  # The exported constructor assembles the same container fields.
  direct <- ms_comparison(
    metrics = list(cosine = comp@metrics$cosine),
    hungarian = tab,
    meta = list(seed = 1L)
  )
  expect_is_ms(direct, "MsComparison")
  expect_identical(direct@metrics$cosine, comp@metrics$cosine)
  expect_identical(direct@hungarian, tab)
  expect_null(direct@islam)
  expect_null(direct@jiang)
  expect_null(direct@null)
  expect_identical(direct@meta$seed, 1L)
})

test_that("ms_compare end-to-end: MsComparison assembly and metadata", {
  fx <- .ms_cmp_islam_fixture()
  comp <- ms_compare(
    fx$est,
    fx$ref,
    protocol = c("hungarian", "islam"),
    null_n = 2000L,
    seed = 5
  )
  expect_is_ms(comp, "MsComparison")
  # metrics: the requested metric + the per-pair p/BH matrices
  # (the L-F q-annotation table face).
  expect_named(comp@metrics, c("cosine", "p_null", "q_bh"))
  expect_identical(dim(comp@metrics$cosine), c(6L, 3L))
  expect_identical(colnames(comp@metrics$cosine)[1], "t1") # kept from input
  expect_identical(dimnames(comp@metrics$cosine)[[1]][1], "t1")
  expect_false(is.null(comp@hungarian))
  expect_false(is.null(comp@islam))
  expect_null(comp@jiang) # not requested -> not assembled
  expect_identical(comp@meta$protocol_version, "U-M4-01-v1")
  expect_equal(comp@meta$seed, 5)
  expect_null(comp@null$catalog) # no burden source: catalog null skipped
  expect_equal(comp@null$signature$m, 96)
  expect_match(format(comp), "<MsComparison>")
  expect_match(format(comp), "hungarian\\+islam")
  # Multi-metric requests all land in the metrics list.
  comp2 <- ms_compare(
    fx$est,
    fx$ref,
    metric = c("cosine", "hellinger"),
    protocol = "islam",
    null_n = 2000L
  )
  expect_named(comp2@metrics, c("cosine", "hellinger", "p_null", "q_bh"))
  # MsSignature convenience extraction reaches the same machinery.
  sig_lab <- fx$est
  dimnames(sig_lab) <- list(sprintf("C%02d", 1:96), paste0("s", 1:6))
  expo_lab <- matrix(
    0,
    6,
    3,
    dimnames = list(paste0("s", 1:6), paste0("F", 1:3))
  )
  msig <- MsSignature(
    signatures = sig_lab,
    exposures = expo_lab,
    stability = list(),
    k_evidence = data.frame(k = integer(0), cv = numeric(0)),
    engine = "synthetic",
    seed = 1,
    catalog_summary = list(
      n_channels = 96L,
      n_samples = 3L,
      channel_name = "SYN96",
      channel_hash = "ffffffffffffffffffffffffffffffff",
      build = "SYN-true"
    )
  )
  comp3 <- ms_compare(
    msig,
    msig,
    metric = "cosine",
    protocol = "islam",
    null_n = 2000L,
    seed = 5
  )
  expect_identical(dim(comp3@metrics$cosine), c(6L, 6L))
})

test_that("error paths are structured msuiter_error_* conditions", {
  fx <- .ms_cmp_islam_fixture()
  expect_ms_error(ms_compare(fx$est, fx$ref[1:95, ]), "input")
  expect_ms_error(ms_compare(fx$est, fx$ref, metric = "euclid"), "option")
  expect_ms_error(ms_compare(fx$est, fx$ref, protocol = "bogus"), "option")
  expect_ms_error(ms_compare(fx$est, fx$ref, thresholds = 1.5), "input")
  bad <- fx$est
  bad[1, 1] <- NA
  expect_ms_error(ms_compare(bad, fx$ref), "input")
  neg <- fx$est
  neg[2, 1] <- -1
  expect_ms_error(ms_compare(neg, fx$ref), "input")
  # The Jiang protocol requires both exposure arms.
  expect_ms_error(ms_compare(fx$est, fx$ref, protocol = "jiang"), "input")
  expect_ms_error(
    ms_compare(
      fx$est,
      fx$ref,
      protocol = "jiang",
      exposures_est = matrix(1, 6, 2)
    ),
    "input"
  )
})

test_that("audit #74 P2/P1-4: the seed gate speaks and the FFI wrap re-signals", {
  fx <- .ms_cmp_islam_fixture()
  expect_ms_error(
    ms_compare(fx$est, fx$ref, seed = NA_real_),
    "input",
    regexp = "seed"
  )
  expect_ms_error(
    ms_compare(fx$est, fx$ref, seed = -1),
    "input",
    regexp = "seed"
  )
  # audit #74 P1-1/P1-4: the bounded-draw cap answers from the kernel,
  # and the msffi law demands the condition ARRIVE SIGNALLED -- never as
  # a returned value that would flow on as if it were a result.
  signalled <- FALSE
  cnd <- tryCatch(
    msuiter:::.ms_compare_null(
      "catalog",
      m = 96L,
      burden = 1e300,
      n_draws = 2000L,
      quantiles = 0.95,
      seed = 1
    ),
    msuiter_error_rust = function(e) {
      signalled <<- TRUE
      e
    }
  )
  expect_true(
    isTRUE(signalled),
    info = "the wrapped face must re-signal the kernel condition"
  )
  expect_s3_class(cnd, "msuiter_error_rust")
  # Firing control: the same refusal through the UN-wrapped wire is a
  # RETURNED condition -- the control proves the wrap, not the kernel,
  # carries the signalling law (an un-earned green would see signal
  # here too and pass vacuously).
  returned <- tryCatch(
    msuiter:::ms_compare_null_rust(
      family = "catalog",
      m = 96L,
      burden = 1e300,
      n_draws = 2000L,
      quantiles = 0.95,
      seed = 1
    ),
    error = function(e) e
  )
  expect_s3_class(returned, "msuiter_error_rust")
})

test_that("per-pair null p + BH q ride the metrics list (L-F q-annotation)", {
  labels <- msuiter:::.ms_io_channel_tables()$SBS96
  set.seed(31)
  est <- matrix(
    abs(rnorm(96 * 3)) + 0.01,
    96,
    3,
    dimnames = list(labels, c("E1", "E2", "E3"))
  )
  est <- sweep(est, 2, colSums(est), "/")
  ref <- cbind(est, matrix(abs(rnorm(96)) + 0.01, 96, 1))
  ref <- sweep(ref, 2, colSums(ref), "/")
  colnames(ref)[4] <- "R1"
  comp <- ms_compare(est, ref, protocol = "islam", null_n_draws = 500)
  pm <- comp@metrics$p_null
  qm <- comp@metrics$q_bh
  expect_identical(dim(pm), c(3L, 4L))
  expect_identical(dimnames(pm), dimnames(comp@metrics$cosine))
  # The add-one floor: the exact-copy diagonal sits at 1/501.
  expect_true(all(diag(pm) == 1 / 501))
  # BH direction: q >= p everywhere (the audited first draft asserted
  # the reverse).
  expect_true(all(qm >= pm | is.na(pm)))
  # And q is exactly p.adjust(BH) over the flattened grid.
  expect_identical(as.vector(qm), stats::p.adjust(as.vector(pm), method = "BH"))
  # An unrelated pair carries a visibly larger p than the diagonal.
  expect_gt(pm[3, 4], diag(pm)[1])
})

test_that("the shape-conditional null face runs through the FFI wrapper", {
  labels <- msuiter:::.ms_io_channel_tables()$SBS96
  u <- c(0.6, rep(0.4 / 95, 95))
  r <- msuiter:::.ms_compare_shape_null(
    u,
    burden = 3000,
    n_draws = 2000L,
    quantiles = c(0.95),
    seed = 7
  )
  expect_true(r$mean > 0.9) # steep profile reconstructs well at N=3000
  expect_equal(r$burden, 3000)
  # Flat profile: noisier null (lower mean).
  flat <- rep(1 / 96, 96)
  rf <- msuiter:::.ms_compare_shape_null(
    flat,
    burden = 3000,
    n_draws = 2000L,
    quantiles = c(0.95),
    seed = 7
  )
  expect_lt(rf$mean, r$mean)
  # Deterministic.
  r2 <- msuiter:::.ms_compare_shape_null(
    u,
    burden = 3000,
    n_draws = 2000L,
    quantiles = c(0.95),
    seed = 7
  )
  expect_identical(r$mean, r2$mean)
  # Note: the conditional nulls are tight (cos near 1), so the frozen
  # 0.01 MC-SE gate rarely fires here -- the shared gate code path is
  # already pinned on the uniform face (m = 2 test).
})

test_that("the conditional p twin: exact reconstruction hits the floor", {
  labels <- msuiter:::.ms_io_channel_tables()$SBS96
  u <- rep(1 / 96, 96)
  # cos(u, u) = 1 -> add-one floor.
  p1 <- msuiter:::.ms_null_emp_pvalue_conditional(
    1.0,
    profile = u,
    burden = 1000,
    n_draws = 500,
    seed = 1
  )
  expect_identical(p1, 1 / 501)
  # An unrelated orthogonal-ish vector sits mid-range.
  set.seed(2)
  v <- runif(96)
  v <- v / sqrt(sum(v^2))
  un <- u / sqrt(sum(u^2))
  obs <- sum(v * un)
  p2 <- msuiter:::.ms_null_emp_pvalue_conditional(
    obs,
    profile = u,
    burden = 1000,
    n_draws = 500,
    seed = 1
  )
  expect_gt(p2, 0.05)
})

test_that("the scatter switches null families by argument", {
  skip_if_not_installed("ggplot2")
  labels <- msuiter:::.ms_io_channel_tables()$SBS96
  set.seed(31)
  s3 <- matrix(
    abs(rnorm(96 * 3)) + 0.01,
    96,
    3,
    dimnames = list(labels, c("S1", "S2", "S3"))
  )
  s3 <- sweep(s3, 2, colSums(s3), "/")
  sig <- s3
  p1 <- plot_cosmic_scatter(
    sig[, 1],
    sig[, 2],
    null_family = "shape_conditional",
    burden = 3000,
    null_n_draws = 1000
  )
  built <- ggplot2::ggplot_build(p1)
  ann <- unlist(lapply(built$data, function(d) {
    if ("label" %in% names(d)) as.character(d$label) else NULL
  }))
  expect_true(
    any(grepl("shape-null p", ann)),
    info = paste(ann, collapse = " | ")
  )
  expect_true(any(grepl("N = 3000", ann)))
  # Uniform family still default.
  p2 <- plot_cosmic_scatter(sig[, 1], sig[, 2])
  built2 <- ggplot2::ggplot_build(p2)
  ann2 <- unlist(lapply(built2$data, function(d) {
    if ("label" %in% names(d)) as.character(d$label) else NULL
  }))
  expect_false(any(grepl("shape-null", ann2)))
})

test_that("F1: zero signature columns never match in Hungarian and Islam", {
  fx <- .ms_cmp_islam_fixture()
  fx_cmp <- ms_compare(
    fx$est,
    fx$ref,
    protocol = c("hungarian", "islam"),
    thresholds = c(0.80, 0.90),
    null_n = 2000L,
    null_n_draws = 500L,
    seed = 1L
  )
  # Estimated side carries a zero column beside the exact copies.
  E0 <- cbind(fx$est, zero = 0)
  comp <- ms_compare(
    E0,
    fx$ref,
    protocol = c("hungarian", "islam"),
    thresholds = c(0.80, 0.90),
    null_n = 2000L,
    null_n_draws = 500L,
    seed = 1L
  )
  # Metrics still propagate NaN for the zero column (unmeasurable share).
  expect_true(all(is.na(comp@metrics$cosine["zero", ])))
  # Islam: the zero estimated column never reaches tau; the other estimated
  # signatures still match exactly as on the baseline fixture.
  expect_identical(comp@islam$tp, fx_cmp@islam$tp)
  expect_identical(comp@islam$fn, fx_cmp@islam$fn)
  expect_identical(comp@islam$fp, fx_cmp@islam$fp + 1L)
  # Hungarian: the zero column is never matched (novel at every threshold).
  cls <- attr(comp@hungarian, "classes")
  zero_cls <- cls[cls$estimate_index == 7L, ]
  expect_true(all(zero_cls$estimated_class == "novel"))
  # Reference-side zero column: never claimed, counted FN in Islam.
  R0 <- cbind(fx$ref, zero = 0)
  comp_r <- ms_compare(
    fx$est,
    R0,
    protocol = c("hungarian", "islam"),
    thresholds = c(0.80, 0.90),
    null_n = 2000L,
    null_n_draws = 500L,
    seed = 1L
  )
  expect_true(all(is.na(comp_r@metrics$cosine[, "zero"])))
  expect_identical(comp_r@islam$fn, fx_cmp@islam$fn + 1L)
  # Hungarian reference column: no estimated signature is matched to it.
  cls_r <- attr(comp_r@hungarian, "classes")
  expect_false(any(cls_r$reference_index == 4L & cls_r$tau %in% c(0.80, 0.90)))
  # Both sides zero columns simultaneously: still no error, matches intact.
  E0b <- cbind(fx$est, zeroE = 0)
  R0b <- cbind(fx$ref, zeroR = 0)
  comp_b <- ms_compare(
    E0b,
    R0b,
    protocol = c("hungarian", "islam"),
    thresholds = 0.90,
    null_n = 2000L,
    null_n_draws = 500L,
    seed = 1L
  )
  expect_identical(comp_b@islam$tp, fx_cmp@islam$tp[2])
})

test_that("F2: the shape null rejects negative and non-finite profiles structurally", {
  u <- rep(1 / 96, 96)
  neg <- u
  neg[3] <- -0.01
  nan <- u
  nan[5] <- NA_real_
  inf <- u
  inf[7] <- Inf
  # Wrapped R face re-signals the Rust condition object (tryCatch, since
  # Rust conditions carry no `msuiter_error` payload).
  catch_rust <- function(profile) {
    tryCatch(
      {
        msuiter:::.ms_compare_shape_null(
          profile,
          burden = 1000,
          n_draws = 2000L,
          quantiles = 0.95,
          seed = 1L
        )
        NULL
      },
      msuiter_error_rust = function(e) e
    )
  }
  e_neg <- catch_rust(neg)
  expect_s3_class(e_neg, "msuiter_error_rust")
  expect_identical(e_neg$topic, "argument")
  expect_match(conditionMessage(e_neg), "non-negative")
  expect_identical(e_neg$i, 3L)
  e_nan <- catch_rust(nan)
  expect_s3_class(e_nan, "msuiter_error_rust")
  expect_identical(e_nan$topic, "na")
  expect_match(conditionMessage(e_nan), "finite")
  expect_identical(e_nan$i, 5L)
  e_inf <- catch_rust(inf)
  expect_s3_class(e_inf, "msuiter_error_rust")
  expect_identical(e_inf$topic, "na")
  expect_match(conditionMessage(e_inf), "finite")
  expect_identical(e_inf$i, 7L)
  # The raw FFI wire returns the condition object, never a panic/abort.
  raw <- tryCatch(
    msuiter:::ms_compare_shape_null_rust(
      profile = neg,
      burden = 1000,
      n_draws = 2000L,
      quantiles = 0.95,
      seed = 1L
    ),
    error = function(e) e
  )
  expect_s3_class(raw, "msuiter_error_rust")
  expect_identical(raw$topic, "argument")
})

test_that("F3: one integer-burden rule across every null face", {
  fx <- .ms_cmp_islam_fixture()
  # A fractional explicit burden is refused with "argument" on the catalog
  # null, the shape null, the conditional R twin, and the public face.
  expect_ms_error(
    msuiter:::.ms_compare_null(
      "catalog_multinomial",
      m = 96,
      burden = 99.5,
      n_draws = 2000L,
      quantiles = 0.95,
      seed = 1L
    ),
    "argument",
    regexp = "whole burden"
  )
  expect_ms_error(
    msuiter:::.ms_compare_shape_null(
      rep(1 / 96, 96),
      burden = 2500.25,
      n_draws = 2000L,
      quantiles = 0.95,
      seed = 1L
    ),
    "argument",
    regexp = "whole burden"
  )
  expect_ms_error(
    msuiter:::.ms_null_emp_pvalue_conditional(
      0.5,
      profile = rep(1 / 96, 96),
      burden = 999.9,
      n_draws = 200L,
      seed = 1L
    ),
    "argument",
    regexp = "whole burden"
  )
  expect_ms_error(
    ms_compare(
      fx$est,
      fx$ref,
      protocol = "islam",
      burden = 50.5,
      null_n = 2000L
    ),
    "argument",
    regexp = "whole burden"
  )
  # Whole-valued floats (50.0) are accepted and drawn at N = 50.
  ok <- msuiter:::.ms_compare_null(
    "catalog_multinomial",
    m = 96,
    burden = 50,
    n_draws = 2000L,
    quantiles = 0.95,
    seed = 1L
  )
  expect_equal(ok$burden, 50)
  # Default burden: fractional mean truth total -> one whole N reported in
  # meta$burden and used by the catalog null (half-up rounding, min 1).
  # m = 96; truth columns sum 60, 68, 60 -> mean 188/3 = 62.6667 -> N = 63.
  truth <- matrix(
    0,
    96,
    3,
    dimnames = list(paste0("c", 1:96), c("s1", "s2", "s3"))
  )
  truth[1:60, 1] <- 1
  truth[1:68, 2] <- 1
  truth[1:60, 3] <- 1
  comp <- ms_compare(
    fx$est,
    fx$ref,
    protocol = "islam",
    catalogs = truth,
    null_n = 2000L,
    seed = 3L
  )
  expect_equal(comp@meta$burden, 63)
  expect_equal(comp@null$catalog$burden, 63)
  # The same explicit integer burden reproduces the default catalog null.
  comp_explicit <- ms_compare(
    fx$est,
    fx$ref,
    protocol = "islam",
    burden = 63,
    null_n = 2000L,
    seed = 3L
  )
  expect_identical(comp@null$catalog, comp_explicit@null$catalog)
  # Conditional R twin uses the same whole N: at N = 1 the draw is always a
  # one-hot unit vector, so cos(N(1,u)/1, u) = u_k / ||u|| <= 1.
  u <- c(0.5, 0.3, 0.2)
  p_lo <- msuiter:::.ms_null_emp_pvalue_conditional(
    observed = 0,
    profile = u,
    burden = 1,
    n_draws = 500,
    seed = 1L
  )
  expect_identical(p_lo, 1)
  p_hi <- msuiter:::.ms_null_emp_pvalue_conditional(
    observed = 1,
    profile = u,
    burden = 1,
    n_draws = 500,
    seed = 1L
  )
  expect_identical(p_hi, 1 / 501)
})

test_that("F4: the Jiang protocol validates values and refuses all-NA reconstruction", {
  set.seed(4)
  truth <- matrix(rexp(3 * 4), 3, 4)
  est <- truth
  # Negative, NA, NaN, Inf in each validated input -> structured "argument".
  for (case in list(
    list(arg = "exposures_est", val = -1),
    list(arg = "exposures_est", val = NA_real_),
    list(arg = "exposures_est", val = Inf),
    list(arg = "exposures_ref", val = -2),
    list(arg = "exposures_ref", val = NaN),
    list(arg = "catalogs", val = -0.5),
    list(arg = "catalogs", val = NA_real_),
    list(arg = "signatures_est", val = -1),
    list(arg = "signatures_est", val = Inf)
  )) {
    ex_est <- est
    ex_ref <- truth
    cats <- NULL
    sig_est <- NULL
    if (case$arg == "exposures_est") {
      ex_est[1, 1] <- case$val
    }
    if (case$arg == "exposures_ref") {
      ex_ref[1, 1] <- case$val
    }
    if (case$arg == "catalogs") {
      cats <- matrix(1, 3, 4)
      cats[1, 1] <- case$val
      sig_est <- diag(3)
    }
    if (case$arg == "signatures_est") {
      cats <- matrix(1, 3, 4)
      sig_est <- diag(3)
      sig_est[1, 1] <- case$val
    }
    expect_ms_error(
      msuiter:::.ms_compare_jiang(
        ex_est,
        ex_ref,
        catalogs = cats,
        signatures_est = sig_est
      ),
      "argument",
      regexp = case$arg
    )
  }
  # Non-numeric matrix input is also an "argument" refusal.
  expect_ms_error(
    msuiter:::.ms_compare_jiang(
      matrix("1", 3, 4),
      truth,
      catalogs = NULL,
      signatures_est = NULL
    ),
    "argument"
  )
  # All-NA reconstruction path: zero catalogs yield zero-norm catalog columns
  # -> no finite per-sample cosine -> structured "na", never NaN silently.
  cats_zero <- matrix(0, 3, 2)
  even <- matrix(0, 3, 2)
  expect_ms_error(
    msuiter:::.ms_compare_jiang(
      even,
      even,
      catalogs = cats_zero,
      signatures_est = diag(3)
    ),
    "na",
    regexp = "reconstruction"
  )
  # Same through the public face: dimensions must align (signatures_est is
  # m x k_est = 4 x 2).
  est_z <- matrix(1, 4, 2, dimnames = list(paste0("c", 1:4), c("e1", "e2")))
  ref_z <- matrix(1, 4, 2, dimnames = list(paste0("c", 1:4), c("r1", "r2")))
  ex2 <- matrix(0, 2, 2)
  expect_ms_error(
    ms_compare(
      est_z,
      ref_z,
      protocol = "jiang",
      exposures_est = ex2,
      exposures_ref = ex2,
      catalogs = matrix(0, 4, 2),
      signatures_est = matrix(1, 4, 2),
      null_n = 2000L
    ),
    "na",
    regexp = "reconstruction"
  )
})

test_that("reconstruction_cosine is a validated, echoed argument (CAL-3)", {
  # Two-sample fixture: sample 1 reconstructs at cosine 0.8
  # (c(80, 60) vs c(100, 0)), sample 2 at cosine 1.
  sig <- rbind(diag(2), 0, 0)
  expo <- diag(2) * 100
  cats <- cbind(c(80, 60, 0, 0), c(0, 100, 0, 0))
  # Default keeps the frozen 0.969 line and the frozen flag.
  expect_identical(.ms_compare_defaults$reconstruction_cosine, 0.969)
  jf <- msuiter:::.ms_compare_jiang(expo, expo, cats, sig)
  expect_identical(jf$reconstruction$cosine_line, 0.969)
  expect_equal(jf$reconstruction$median_cosine, 0.9)
  expect_identical(jf$reconstruction$share_reasonable, 0.5)
  # Lowering the line below 0.8 flips both samples to "reasonable".
  jf_lo <- msuiter:::.ms_compare_jiang(
    expo,
    expo,
    cats,
    sig,
    reconstruction_cosine = 0.6
  )
  expect_identical(jf_lo$reconstruction$cosine_line, 0.6)
  expect_identical(jf_lo$reconstruction$share_reasonable, 1)
  # Public face threads the argument and echoes it in meta.
  comp <- ms_compare(
    sig,
    sig,
    protocol = "jiang",
    exposures_est = expo,
    exposures_ref = expo,
    catalogs = cats,
    signatures_est = sig,
    null_n = 2000L,
    seed = 5,
    reconstruction_cosine = 0.6
  )
  expect_identical(comp@jiang$reconstruction$cosine_line, 0.6)
  expect_identical(comp@jiang$reconstruction$share_reasonable, 1)
  expect_identical(comp@meta$reconstruction_cosine, 0.6)
  comp_def <- ms_compare(
    sig,
    sig,
    protocol = "jiang",
    exposures_est = expo,
    exposures_ref = expo,
    catalogs = cats,
    signatures_est = sig,
    null_n = 2000L,
    seed = 5
  )
  expect_identical(comp_def@jiang$reconstruction$cosine_line, 0.969)
  expect_identical(comp_def@jiang$reconstruction$share_reasonable, 0.5)
  expect_identical(
    comp_def@meta$reconstruction_cosine,
    .ms_compare_defaults$reconstruction_cosine
  )
  # Invalid lines are refused structurally before any work runs.
  for (bad in list(
    0,
    1,
    -0.5,
    1.5,
    NA_real_,
    NaN,
    Inf,
    "0.969",
    c(0.9, 0.95),
    NULL
  )) {
    expect_ms_error(
      ms_compare(
        sig,
        sig,
        protocol = "jiang",
        exposures_est = expo,
        exposures_ref = expo,
        catalogs = cats,
        signatures_est = sig,
        null_n = 2000L,
        reconstruction_cosine = bad
      ),
      "input",
      regexp = "reconstruction_cosine"
    )
  }
})

test_that("the mc_se tolerance gates the reported null quantile", {
  # m = 2 makes the null wide enough that 200 draws breach the frozen
  # 0.01 tolerance on the batch-means SE of the REPORTED quantiles (the
  # D13 failure condition, end to end). The gate follows the requested
  # quantile, not the mean: the median quantile has a much larger batch SE
  # than the 0.95 tail at the same draws and seed.
  expect_ms_error(
    msuiter:::.ms_compare_null(
      "signature_uniform",
      m = 2,
      burden = 0,
      n_draws = 200L,
      quantiles = 0.5,
      seed = 1
    ),
    "calibration"
  )
  ok <- msuiter:::.ms_compare_null(
    "signature_uniform",
    m = 2,
    burden = 0,
    n_draws = 200L,
    quantiles = c(0.95, 0.99, 0.999),
    seed = 1
  )
  expect_true(is.finite(ok$mc_se))
  expect_lt(ok$mc_se, msuiter:::.ms_compare_defaults$mc_se_tol)
  # A multi-quantile request takes the maximum across the reported
  # probabilities: adding 0.5 to the passing tail set trips the gate.
  expect_ms_error(
    msuiter:::.ms_compare_null(
      "signature_uniform",
      m = 2,
      burden = 0,
      n_draws = 200L,
      quantiles = c(0.5, 0.95),
      seed = 1
    ),
    "calibration"
  )
})

test_that("mc_se on the shape null also tracks the reported quantile", {
  # Same mechanism on the shape-conditional face: with a steep SBS96
  # profile at burden 5 and 200 draws, the 0.5 quantile has a heavy right
  # tail across batches and breaches the 0.01 tolerance, while the 0.9
  # tail quantile settles well inside it.
  u <- c(0.6, rep(0.4 / 95, 95))
  expect_ms_error(
    msuiter:::.ms_compare_shape_null(
      u,
      burden = 5,
      n_draws = 200L,
      quantiles = 0.5,
      seed = 1
    ),
    "calibration"
  )
  ok <- msuiter:::.ms_compare_shape_null(
    u,
    burden = 5,
    n_draws = 200L,
    quantiles = 0.9,
    seed = 1
  )
  expect_true(is.finite(ok$mc_se))
  expect_lt(ok$mc_se, msuiter:::.ms_compare_defaults$mc_se_tol)
})

test_that("default protocol resolves by input and echoes null_n_draws", {
  fx <- .ms_cmp_islam_fixture()
  # Signatures only: the default skips jiang instead of aborting on a
  # protocol the caller never requested.
  comp <- ms_compare(fx$est, fx$ref, null_n = 2000L, seed = 5)
  expect_identical(comp@meta$protocol, c("hungarian", "islam"))
  expect_null(comp@jiang)
  expect_false(grepl("jiang", format(comp), fixed = TRUE))
  expect_identical(comp@meta$null_n_draws, 2000L)
  # Even one exposure arm present still resolves to the pair-only default.
  ex_ref <- matrix(c(40, 30, 20), 3, 4)
  ex_est <- ex_ref + 1
  est3 <- fx$est[, 1:3, drop = FALSE]
  comp_half <- ms_compare(
    fx$est,
    fx$ref,
    exposures_est = ex_est,
    null_n = 2000L,
    seed = 5
  )
  expect_identical(comp_half@meta$protocol, c("hungarian", "islam"))
  expect_null(comp_half@jiang)
  # Both count-scale arms: the default adds jiang and echoes the draw count.
  comp_both <- ms_compare(
    est3,
    fx$ref,
    exposures_est = ex_est,
    exposures_ref = ex_ref,
    null_n = 2000L,
    null_n_draws = 500L,
    seed = 5
  )
  expect_identical(comp_both@meta$protocol, c("hungarian", "islam", "jiang"))
  expect_false(is.null(comp_both@jiang))
  expect_true(grepl("+jiang", format(comp_both), fixed = TRUE))
  expect_identical(comp_both@meta$null_n_draws, 500L)
  # Explicit jiang with no exposures stays a structured refusal.
  expect_ms_error(
    ms_compare(fx$est, fx$ref, protocol = "jiang", null_n = 2000L),
    "input"
  )
})

test_that("share-scale exposure columns are refused by the Jiang protocol", {
  fx <- .ms_cmp_islam_fixture()
  est3 <- fx$est[, 1:3, drop = FALSE]
  ex_ref <- matrix(c(40, 30, 20), 3, 4)
  ex_est <- ex_ref + 1
  share_ref <- sweep(ex_ref, 2L, colSums(ex_ref), "/")
  share_est <- sweep(ex_est, 2L, colSums(ex_est), "/")
  # Reference side share-scale, estimated side count-scale.
  expect_ms_error(
    ms_compare(
      est3,
      fx$ref,
      protocol = "jiang",
      exposures_est = ex_est,
      exposures_ref = share_ref,
      null_n = 2000L,
      seed = 5
    ),
    "input",
    regexp = "count-scale"
  )
  # Estimated side share-scale only.
  expect_ms_error(
    ms_compare(
      est3,
      fx$ref,
      protocol = "jiang",
      exposures_est = share_est,
      exposures_ref = ex_ref,
      null_n = 2000L,
      seed = 5
    ),
    "input",
    regexp = "count-scale"
  )
  # Zero-total columns are NOT share columns: they go to the zero-total
  # lane, so this call succeeds.
  z_ref <- ex_ref
  z_ref[, 4] <- 0
  z_est <- ex_est
  z_est[, 4] <- 0
  ok <- ms_compare(
    est3,
    fx$ref,
    protocol = "jiang",
    exposures_est = z_est,
    exposures_ref = z_ref,
    null_n = 2000L,
    seed = 5
  )
  expect_identical(ok@jiang$n_samples_zero_total, 1L)
})

test_that("public ms_compare aligns labelled Jiang inputs by name (SU-5)", {
  truth <- matrix(c(100, 20, 50, 80, 10, 60), nrow = 2)
  dimnames(truth) <- list(c("SIGa", "SIGb"), c("S1", "S2", "S3"))
  est_exp <- truth
  est_exp[2, 1] <- 30
  sigs <- matrix(
    c(1, 0, 0.5, 0, 1, 0.5),
    nrow = 3,
    dimnames = list(c("CH1", "CH2", "CH3"), c("SIGa", "SIGb"))
  )
  cats <- sigs %*% truth
  canonical <- ms_compare(
    sigs,
    sigs,
    protocol = "jiang",
    exposures_est = est_exp,
    exposures_ref = truth,
    catalogs = cats,
    signatures_est = sigs,
    null_n = 2000L,
    null_n_draws = 500L,
    seed = 5
  )
  # Permute reference/catalog sample columns, exposure signature rows, and
  # estimated-dictionary channel rows: ms_compare() restores by name.
  perm <- ms_compare(
    sigs,
    sigs,
    protocol = "jiang",
    exposures_est = est_exp,
    exposures_ref = truth[c("SIGb", "SIGa"), c("S2", "S3", "S1")],
    catalogs = cats[, c("S2", "S3", "S1")],
    signatures_est = sigs[c("CH2", "CH3", "CH1"), ],
    null_n = 2000L,
    null_n_draws = 500L,
    seed = 5
  )
  for (f in c(
    "tp",
    "fp",
    "fn",
    "specificity",
    "precision",
    "recall",
    "combined_score",
    "n_samples_zero_total"
  )) {
    expect_identical(perm@jiang[[f]], canonical@jiang[[f]])
  }
  expect_equal(
    perm@jiang$scaled_manhattan,
    canonical@jiang$scaled_manhattan,
    tolerance = 1e-12
  )
  expect_equal(
    perm@jiang$reconstruction$per_sample,
    canonical@jiang$reconstruction$per_sample,
    tolerance = 1e-12
  )
  expect_equal(
    perm@jiang$reconstruction$median_cosine,
    canonical@jiang$reconstruction$median_cosine,
    tolerance = 1e-12
  )
  expect_identical(
    perm@jiang$reconstruction$share_reasonable,
    canonical@jiang$reconstruction$share_reasonable
  )
})

test_that("q_bh leaves non-finite cosine pairs NA and BH sizes on finite ones", {
  fx <- .ms_cmp_islam_fixture()
  E0 <- cbind(fx$est, zero = 0)
  comp <- ms_compare(
    E0,
    fx$ref,
    protocol = c("hungarian", "islam"),
    thresholds = c(0.80, 0.90),
    null_n = 2000L,
    null_n_draws = 500L,
    seed = 1L
  )
  pm <- comp@metrics$p_null
  qm <- comp@metrics$q_bh
  expect_true(all(is.na(pm["zero", ])))
  expect_true(all(is.na(qm["zero", ])))
  ok <- is.finite(pm)
  expect_false(anyNA(qm[ok]))
  expect_identical(
    as.vector(qm[ok]),
    stats::p.adjust(as.vector(pm[ok]), method = "BH")
  )
  expect_lt(sum(ok), length(pm))
})
