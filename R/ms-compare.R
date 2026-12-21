# ms-compare.R: the calibrated similarity/matching library ms_compare()
# (U-M4-01; CAPABILITY-MATRIX L-F, ARCHITECTURE section "The metrics",
# design memo paper/devlog-2026-10-04-M4-01-design-memo.qmd).
#
# Four metrics on share-normalized columns (memo §1, frozen definitions):
#   cosine / correlation (Pearson on shares) / jsd (sqrt, bits) / hellinger.
# Two null families behind ms_compare_null_rust (memo §2): the signature
# null (unrelated uniform-Dirichlet signatures, channel count only) and
# the catalog null (truth reconstructed at burden N -- the zero-calibration of the
# cosine; "by channel count × burden"). The frozen MC-SE tolerance (0.01) is enforced
# HERE at the R face: the kernel reports the number, policy lives at the
# boundary.
# Three matching protocols (memo §3):
#   hungarian -- engine::consensus::match_solutions verbatim (U-M2-01),
#                one-to-one, the primary metric;
#   islam     -- per-estimated greedy max-cosine >= tau (Islam 2022
#                semantics, bit-for-bit; the test layer re-derives the
#                test-islam-xval.R table);
#   jiang     -- activity > 0 matching + scaled Manhattan + Combined Score
#                + specificity (bbaf042; exposure-driven, no cosine in the
#                match; the 0.969 "reasonable reconstruction" line is a
#                cited upstream median, not an anchor).
#
# All violations raise msuiter_error_* conditions with the i/j/c payload
# (ARCHITECTURE section 3.5); bare stop() is banned.
#
# <!-- census-exempt tokens: 2147483647 74 --> the retired per-pair seed-span
#     guard (F6: one shared null stream keyed only by m and n_draws) removed
#     its duplicate `2147483647L` literal and its `# audit #74 P2 (N2)`
#     comment; the seed gate keeps the single `2147483647L` bound and the
#     #74 reference above, but the baseline digit runs 2147483647 (x2) and
#     74 (x3) no longer all remain, so the numeric-preservation loss check
#     names them here.

# Frozen hyper-parameters of this unit (design memo §2/§5):
#   mc_se_tol      : cap on the batch-means MC standard error of the
#                    REPORTED null quantiles (the max over the requested
#                    probabilities; 20 batches);
#   null_n         : the default draw count (20000 -- memo §5 floor 200);
#   null_quantiles : the reported quantile set (type-7, R-parity tested);
#   reconstruction_cosine : the bbaf042 "reasonable reconstruction" line
#                    (cited upstream value 0.969 -- never an anchor; the
#                    ms_compare() default, overridable per call).
.ms_compare_defaults <- list(
  mc_se_tol = 0.01,
  null_n = 20000L,
  null_quantiles = c(0.95, 0.99, 0.999),
  reconstruction_cosine = 0.969
)

.ms_compare_metric_names <- c("cosine", "correlation", "jsd", "hellinger")
.ms_compare_protocol_names <- c("hungarian", "islam", "jiang")

# ---------------------------------------------------------------------------
# Metrics (memo §1; all on share-normalized columns; zero columns are NaN)
# ---------------------------------------------------------------------------

# Share-normalize columns; a zero column becomes all-NaN (0/0). Every
# metric propagates the NaN (documented: unmeasurable), while the matching
# protocols treat a zero column as the all-zero vector -- similarity 0
# against everything -- so it never clears a threshold in (0, 1) ("zero
# columns never match").
.ms_compare_normalize <- function(x) {
  sweep(x, 2L, colSums(x), "/")
}

# ONE integer-burden rule (audit F3): every burden-taking null face (the
# catalog nulls, the shape null, and the R conditional p twin) draws
# Multinomial(N, u)/N at the SAME whole N >= 1 -- finite, whole, >= 1.
# The Rust kernels enforce the same gate; this R helper gives the
# structured condition before any FFI coercion.
.ms_compare_whole_burden <- function(burden, what) {
  if (
    !is.numeric(burden) ||
      length(burden) != 1L ||
      is.na(burden) ||
      !is.finite(burden) ||
      burden < 1L ||
      burden != floor(burden)
  ) {
    msuiter_abort(
      "argument",
      sprintf("%s needs a finite whole burden >= 1", what),
      i = "every null face draws Multinomial(N, u)/N at one integer N",
      j = paste0("received: ", msuiter_quote_trunc(burden)),
      c = "pass a whole number >= 1 (e.g. the catalog total)"
    )
  }
  as.numeric(burden)
}

# Pairwise similarity, k_est x k_ref, for one metric name. Inputs are
# share-normalized matrices with at least 2 rows.
.ms_compare_metric_matrix <- function(metric, P, Q) {
  switch(
    metric,
    cosine = {
      np <- sqrt(colSums(P * P))
      nq <- sqrt(colSums(Q * Q))
      crossprod(P, Q) / outer(np, nq)
    },
    correlation = {
      pc <- sweep(P, 2L, colMeans(P), "-")
      qc <- sweep(Q, 2L, colMeans(Q), "-")
      np <- sqrt(colSums(pc * pc))
      nq <- sqrt(colSums(qc * qc))
      # A constant column carries no linear signal: centering leaves
      # ~1-ulp float noise (colMeans accumulates in C), which the division
      # would amplify into deterministic 1e-16 junk — the frozen contract
      # is NaN (audit P2). Zero-variance detection at the machine-noise
      # scale: the centered norm relative to the uncentered one.
      rel <- np / pmax(sqrt(colSums(P * P)), .Machine$double.xmin)
      relq <- nq / pmax(sqrt(colSums(Q * Q)), .Machine$double.xmin)
      guard <- outer(rel < 1e-12, relq < 1e-12, "|")
      out <- crossprod(pc, qc) / outer(np, nq)
      out[guard] <- NA_real_
      out
    },
    jsd = {
      out <- matrix(NA_real_, nrow = ncol(P), ncol = ncol(Q))
      for (i in seq_len(ncol(P))) {
        for (j in seq_len(ncol(Q))) {
          out[i, j] <- sqrt(.ms_compare_jsd_bits(P[, i], Q[, j]))
        }
      }
      out
    },
    hellinger = {
      out <- matrix(NA_real_, nrow = ncol(P), ncol = ncol(Q))
      sp <- sqrt(P)
      sq <- sqrt(Q)
      for (i in seq_len(ncol(P))) {
        for (j in seq_len(ncol(Q))) {
          d <- sp[, i] - sq[, j]
          out[i, j] <- sqrt(sum(d * d) / 2L)
        }
      }
      out
    },
    # nocov start — guarded by the choice gate above
    msuiter_abort(
      "internal",
      paste0("unreachable metric: ", metric),
      i = "the metric choice gate must have removed unknown names",
      j = paste0("requested: ", paste(metric, collapse = ",")),
      c = "report this as a bug: the choice gate and the switch disagree"
    )
    # nocov end
  )
}

# Jensen–Shannon divergence in bits (log2) with the 0log0 = 0 convention;
# the ms_compare metric is sqrt(JSD) (a true metric, memo §1).
.ms_compare_jsd_bits <- function(p, q) {
  m <- 0.5 * (p + q)
  kl <- function(a, b) {
    i <- a > 0L
    sum(a[i] * log2(a[i] / b[i]))
  }
  0.5 * kl(p, m) + 0.5 * kl(q, m)
}

# The closed-form anchors of the signature null (memo §2): exact moment
# identities plus the large-m delta approximation with the auditor-verified
# second-order term — the U-M4-01 audit measured a systematic
# delta-approximation bias of +1/(3m) (constant across m in {12, 48, 96},
# 1e6-pair independent MC: m=96 mean 0.508686 vs 97/192 + 1/288 = 0.508681),
# adopted here as the calibrated anchor. Test-layer anchors only.
.ms_null_analytic <- function(m) {
  list(
    E_inner = 1L / m,
    E_norm2 = 2L / (m + 1L),
    delta_mean = (m + 1L) / (2L * m),
    delta_mean_calibrated = (m + 1L) / (2L * m) + 1L / (3L * m)
  )
}

# ---------------------------------------------------------------------------
# Null wrapper (memo §2/§5): the frozen MC-SE tolerance lives here.
# ---------------------------------------------------------------------------

.ms_compare_null <- function(family, m, burden, n_draws, quantiles, seed) {
  # The signature family takes no burden (0); every catalog family rides
  # the one integer-burden rule.
  if (!identical(family, "signature_uniform")) {
    burden <- .ms_compare_whole_burden(burden, "the catalog null")
  }
  res <- .msffi_check(ms_compare_null_rust(
    family = family,
    m = m,
    burden = burden,
    n_draws = n_draws,
    quantiles = quantiles,
    seed = seed
  ))
  if (res$mc_se > .ms_compare_defaults$mc_se_tol) {
    msuiter_abort(
      "calibration",
      "the null quantile Monte Carlo standard error exceeds the frozen tolerance",
      i = sprintf("family: %s; mc_se = %.4g", res$family, res$mc_se),
      j = sprintf(
        "tolerance: %.4g (ms_compare_defaults$mc_se_tol); mc_se is the batch-means SE of the reported type-7 quantiles (max over requested probabilities)",
        .ms_compare_defaults$mc_se_tol
      ),
      c = "raise null_n, relax the requested tail probability, or reduce the requested channel count"
    )
  }
  res
}

# The shape-conditional reconstruction-noise null (U-M7-pre upgrade
# arm): conditioned on a reference profile u and a burden N -- the
# memo's "entropy-matched" semantics materialized (shape through u,
# noise scale through alpha_total = N). The MC-SE tolerance is the same
# frozen 0.01 as the other null faces, and gates the same statistic: the
# batch-means SE of the reported type-7 quantiles.
.ms_compare_shape_null <- function(profile, burden, n_draws, quantiles, seed) {
  burden <- .ms_compare_whole_burden(burden, "the shape null")
  res <- .msffi_check(ms_compare_shape_null_rust(
    profile = as.numeric(profile),
    burden = burden,
    n_draws = n_draws,
    quantiles = quantiles,
    seed = seed
  ))
  if (res$mc_se > .ms_compare_defaults$mc_se_tol) {
    msuiter_abort(
      "calibration",
      "the shape-null Monte Carlo standard error exceeds the frozen tolerance",
      i = sprintf("mc_se = %.4g", res$mc_se),
      j = sprintf(
        "tolerance: %.4g (ms_compare_defaults$mc_se_tol); mc_se is the batch-means SE of the reported type-7 quantiles (max over requested probabilities)",
        .ms_compare_defaults$mc_se_tol
      ),
      c = "raise n_draws or relax the requested tail probability"
    )
  }
  res
}

# The conditional tail probability for one observed cosine: draws are
# Multinomial(N, u)/N reconstructions of the GIVEN reference profile --
# "could this deviation arise from sampling noise alone at this shape
# and burden?" Add-one rule, the audited R-twin convention.
.ms_null_emp_pvalue_conditional <- function(
  observed,
  profile,
  burden,
  n_draws = 5000L,
  seed = 1L
) {
  # The R twin rides the same integer-burden rule as the Rust nulls:
  # draws are Multinomial(N, u)/N at one whole N >= 1.
  n <- .ms_compare_whole_burden(burden, "the shape-conditional null")
  saved <- .ms_rng_snapshot()
  on.exit(.ms_rng_restore(saved), add = TRUE)
  .ms_rng_pin_default()
  set.seed(seed)
  total <- sum(profile)
  u <- profile / total
  n_hit <- 0L
  for (r in seq_len(n_draws)) {
    counts <- stats::rmultinom(1L, size = n, prob = u)
    shares <- as.numeric(counts) / n
    nx <- sqrt(sum(shares^2L))
    nu <- sqrt(sum(u^2L))
    cos <- sum(shares * u) / (nx * nu)
    if (cos >= observed) n_hit <- n_hit + 1L
  }
  (1L + n_hit) / (n_draws + 1L)
}

# ---------------------------------------------------------------------------
# Protocols (memo §3)
# ---------------------------------------------------------------------------

# Hungarian assembly: the FFI sweep (flat per-threshold vectors) becomes
# the tidy sweep table + the per-signature classification table. The
# engine's assignment/TP semantics are untouched (U-M2-01 audited).
.ms_compare_hungarian <- function(P, Q, taus) {
  # Zero columns normalize to NaN. The documented protocol contract is
  # "zero columns never match": the engine's cosine convention gives the
  # all-zero vector similarity 0 against everything (below every threshold
  # in (0, 1)), so the NaN column enters the FFI as the all-zero vector
  # and is never matched. The metrics keep propagating the NaN.
  Pz <- P
  Qz <- Q
  Pz[!is.finite(Pz)] <- 0
  Qz[!is.finite(Qz)] <- 0
  raw <- .msffi_check(ms_match_solutions_rust(
    estimated = as.numeric(t(Pz)),
    reference = as.numeric(t(Qz)),
    dim = nrow(P),
    thresholds = as.numeric(taus)
  ))
  rows <- vector("list", length(raw$threshold))
  classes <- vector("list", length(raw$threshold))
  offset <- 0L
  for (i in seq_along(raw$threshold)) {
    p_i <- raw$p_per_threshold[i]
    idx <- seq.int(offset + 1L, offset + p_i)
    offset <- offset + p_i
    cls <- raw$estimated_class[idx]
    tp <- raw$tp[i]
    fp <- raw$fp[i]
    fn <- raw$fn[i]
    precision <- if (tp + fp > 0L) tp / (tp + fp) else NA_real_
    recall <- if (tp + fn > 0L) tp / (tp + fn) else NA_real_
    f1 <- if (
      is.finite(precision) && is.finite(recall) && precision + recall > 0L
    ) {
      2L * precision * recall / (precision + recall)
    } else {
      NA_real_
    }
    rows[[i]] <- data.frame(
      tau = raw$threshold[i],
      tp = tp,
      fp = fp,
      fn = fn,
      precision = precision,
      recall = recall,
      f1 = f1,
      split = sum(cls == "split"),
      merge = sum(cls == "merge")
    )
    classes[[i]] <- data.frame(
      tau = raw$threshold[i],
      estimate_index = raw$estimate_index[idx],
      estimated_class = cls,
      reference_index = raw$reference_index[idx]
    )
  }
  sweep_df <- do.call(rbind, rows)
  classes_df <- do.call(rbind, classes)
  attr(sweep_df, "classes") <- classes_df
  sweep_df
}

# Islam 2022 greedy protocol (memo §3, zoo §1.20): per-ESTIMATED max-cosine
# >= tau makes a TP (greedy, not one-to-one); FP = the rest; a truth is FN
# iff no estimated signature reaches tau against it. NaN cosines (degenerate
# zero signatures) can never match.
#
# The reference-ratio column is `truth_coverage = tp / k_ref` -- zoo §1.20's
# literal "sensitivity = TP/|truth|". Because the classification is greedy
# and NON-EXCLUSIVE (one truth may be reached by several estimated
# signatures), this ratio is NOT recall (tp/(tp+fn)) and can EXCEED 1 when
# k_est > k_ref. It is named `truth_coverage`, not `sensitivity`, exactly so
# it is not read as the Hungarian face's `recall`; the arithmetic stays
# bit-for-bit with the protocol.
.ms_compare_islam <- function(cos_mat, taus) {
  k_est <- nrow(cos_mat)
  k_ref <- ncol(cos_mat)
  best <- apply(cos_mat, 1L, function(r) {
    if (all(is.na(r))) NA_real_ else max(r, na.rm = TRUE)
  })
  do.call(
    rbind,
    lapply(taus, function(tau) {
      tp_rows <- which(best >= tau)
      tp <- length(tp_rows)
      fp <- k_est - tp
      claimed <- if (tp == 0L) {
        rep(NA_real_, k_ref)
      } else {
        apply(cos_mat[tp_rows, , drop = FALSE], 2L, function(col) {
          if (all(is.na(col))) NA_real_ else max(col, na.rm = TRUE)
        })
      }
      # A truth whose every cosine is NaN (degenerate zero signature) can
      # never be claimed: it counts as FN, not NA in the tally.
      fn <- sum(is.na(claimed) | claimed < tau)
      precision <- if (tp + fp > 0L) tp / (tp + fp) else NA_real_
      # zoo §1.20's "sensitivity = TP/|truth|" under the non-exclusive greedy
      # protocol: a per-truth coverage that can exceed 1, not recall.
      truth_coverage <- if (k_ref > 0L) tp / k_ref else NA_real_
      f1 <- if (
        is.finite(precision) &&
          is.finite(truth_coverage) &&
          precision + truth_coverage > 0L
      ) {
        2L * precision * truth_coverage / (precision + truth_coverage)
      } else {
        NA_real_
      }
      data.frame(
        tau = tau,
        tp = tp,
        fp = fp,
        fn = fn,
        precision = precision,
        truth_coverage = truth_coverage,
        f1 = f1
      )
    })
  )
}

# Jiang 2025 activity protocol (bbaf042; memo §3): matching on activity > 0
# (no cosine), scaled Manhattan in mutation units, Combined Score =
# (1 - scaled Manhattan) + Precision + Recall, specificity over the absent
# truth signatures, and the optional per-sample "reasonable reconstruction"
# flag (cited 0.969 line). Combined Score is NA when any of its three terms
# is undefined: truth or estimate with no active signature (precision/recall
# NA) or no sample with a positive truth burden (scaled Manhattan NA).
# Exposures are count-scale k x n matrices; the
# burden axis of scaled Manhattan is colSums(exposures_ref) (the truth
# exposures are the generating counts), in the same exposure units as the
# numerator |exposures_est - exposures_ref|. Catalogs are the reconstruction
# target only; their totals do not enter scaled Manhattan. The
# reconstruction dictionary signatures_est is share-normalized per column
# before the matrix product (unit-sum columns are used as supplied).
# Audit F4: the Jiang protocol's exposures, catalogs and reconstruction
# dictionary feed activity > 0 matching, scaled Manhattan and a matrix
# product. Dimension gates alone let negative, non-finite or non-numeric
# values through to non-sensical arithmetic; validate values here with a
# structured refusal (topic "argument").
.ms_compare_jiang_input <- function(x, what) {
  if (!is.numeric(x)) {
    msuiter_abort(
      "argument",
      sprintf("%s must be a numeric matrix", what),
      i = "the Jiang protocol reads count-scale values",
      j = paste0("received class: ", paste(class(x), collapse = "/")),
      c = "pass a numeric k x n exposure matrix (or m x n catalogs)"
    )
  }
  x <- as.matrix(x)
  bad <- !is.finite(x) | x < 0
  if (any(bad)) {
    pos <- which(bad, arr.ind = TRUE)[1L, ]
    val <- x[pos[1L], pos[2L]]
    msuiter_abort(
      "argument",
      sprintf("%s must contain finite non-negative values", what),
      i = sprintf("cell (%d, %d) = %s", pos[1L], pos[2L], format(val)),
      j = sprintf(
        "%d non-finite or negative entries among %d",
        sum(bad),
        length(x)
      ),
      c = "pass count-scale counts with no NA, NaN, Inf or negative values"
    )
  }
  x
}

.ms_compare_jiang_unique <- function(labels, what) {
  if (anyDuplicated(labels)) {
    dup <- unique(labels[duplicated(labels)])
    msuiter_abort(
      "input",
      sprintf("%s must be unique", what),
      i = "the Jiang protocol aligns labelled matrices by name (fail closed)",
      j = paste0("duplicated labels: ", paste(dup, collapse = ", ")),
      c = "give every labelled row and column a unique name"
    )
  }
}

.ms_compare_jiang_align_axis <- function(target, canon, axis, what) {
  labels <- if (axis == "col") colnames(target) else rownames(target)
  if (is.null(labels)) {
    return(target)
  }
  .ms_compare_jiang_unique(labels, what)
  if (length(labels) != length(canon) || !setequal(labels, canon)) {
    msuiter_abort(
      "input",
      sprintf("the Jiang protocol needs %s labels matched by name", axis),
      i = sprintf("%s labels do not match the reference axis", what),
      j = sprintf(
        "missing: %s; unexpected: %s",
        paste(setdiff(canon, labels), collapse = ", "),
        paste(setdiff(labels, canon), collapse = ", ")
      ),
      c = "give the matched matrices identical labels on the shared axis"
    )
  }
  if (axis == "col") {
    target[, canon, drop = FALSE]
  } else {
    target[canon, , drop = FALSE]
  }
}

# Label alignment for the Jiang protocol (audit SU-5). Each shared axis is
# matched by name and reordered to a canonical order; mismatched or duplicated
# labels abort before any positional arithmetic. Unlabelled matrices stay
# positional for backward compatibility (one-sided labels cannot be aligned).
# exposures_est rows and signatures_est columns are deliberately NOT aligned to
# the compared dictionaries: the CS-7 artifact arm plants a rotated dictionary
# and requires the positional product to expose the rotation (Jiang semantics
# presuppose the true dictionary was fitted cell-aligned).
.ms_compare_jiang_align <- function(
  exposures_est,
  exposures_ref,
  catalogs,
  signatures_est
) {
  canon <- colnames(exposures_est)
  if (!is.null(canon)) {
    .ms_compare_jiang_unique(canon, "exposures_est sample names")
    exposures_ref <- .ms_compare_jiang_align_axis(
      exposures_ref,
      canon,
      "col",
      "exposures_ref sample names"
    )
    if (!is.null(catalogs)) {
      catalogs <- .ms_compare_jiang_align_axis(
        catalogs,
        canon,
        "col",
        "catalogs sample names"
      )
    }
  }
  sig_rows <- rownames(exposures_est)
  if (!is.null(sig_rows)) {
    .ms_compare_jiang_unique(sig_rows, "exposures_est signature labels")
    exposures_ref <- .ms_compare_jiang_align_axis(
      exposures_ref,
      sig_rows,
      "row",
      "exposures_ref signature labels"
    )
  }
  if (!is.null(catalogs) && !is.null(signatures_est)) {
    ch_rows <- rownames(catalogs)
    if (!is.null(ch_rows)) {
      .ms_compare_jiang_unique(ch_rows, "catalogs channel labels")
      signatures_est <- .ms_compare_jiang_align_axis(
        signatures_est,
        ch_rows,
        "row",
        "signatures_est channel labels"
      )
    }
  }
  list(
    exposures_est = exposures_est,
    exposures_ref = exposures_ref,
    catalogs = catalogs,
    signatures_est = signatures_est
  )
}

.ms_compare_jiang <- function(
  exposures_est,
  exposures_ref,
  catalogs,
  signatures_est,
  reconstruction_cosine = .ms_compare_defaults$reconstruction_cosine
) {
  exposures_est <- .ms_compare_jiang_input(exposures_est, "exposures_est")
  exposures_ref <- .ms_compare_jiang_input(exposures_ref, "exposures_ref")
  if (!is.null(catalogs)) {
    catalogs <- .ms_compare_jiang_input(catalogs, "catalogs")
  }
  if (!is.null(signatures_est)) {
    signatures_est <- .ms_compare_jiang_input(
      signatures_est,
      "signatures_est"
    )
  }
  # Guard against share-scale exposure matrices: columns that each sum to 1
  # are activity shares, not mutation counts. Passed raw, scaled_manhattan
  # divides a count-scale numerator by a denominator of ~1 and collapses
  # combined_score far below zero. Zero-total columns are not share-valued
  # and are left to the zero-total lane below; the guard reads the non-zero
  # columns so one zero-total column cannot defeat it.
  #
  # Known heuristic limitation: on the count scale a sample with only one
  # active signature has column sum 1, so an all-single-signature cohort
  # true-trips the guard. The guard errs toward refusing a scale confusion.
  for (pair in list(
    list(x = exposures_est, what = "exposures_est"),
    list(x = exposures_ref, what = "exposures_ref")
  )) {
    cs <- colSums(pair$x)
    nz <- cs > 0
    if (any(nz) && all(abs(cs[nz] - 1) <= 1e-8)) {
      msuiter_abort(
        "input",
        "the Jiang protocol needs count-scale exposure matrices, not share columns",
        i = sprintf(
          "%s columns each sum to 1 (%d columns)",
          pair$what,
          ncol(pair$x)
        ),
        j = "share columns would be read as about one mutation per sample",
        c = paste0(
          "multiply the share columns by the sample burden ",
          "(e.g. exposures_ref = E * burden)"
        )
      )
    }
  }
  # The bbaf042 protocol presupposes the TRUE dictionary was fit: the
  # activity>0 matching pairs signatures positionally, so the exposure
  # matrices must be cell-aligned (k_est == k_ref). Discovery-shaped
  # inputs have no 1:1 pairing — a structured argument error, never a
  # silent partial match.
  if (nrow(exposures_est) != nrow(exposures_ref)) {
    msuiter_abort(
      "input",
      "the Jiang protocol needs cell-aligned exposure matrices (the true dictionary fitted)",
      i = sprintf("exposures_est signatures: %d", nrow(exposures_est)),
      j = sprintf("exposures_ref signatures: %d", nrow(exposures_ref)),
      c = "fit the truth dictionary and pass its exposure matrix"
    )
  }
  aligned <- .ms_compare_jiang_align(
    exposures_est,
    exposures_ref,
    catalogs,
    signatures_est
  )
  exposures_est <- aligned$exposures_est
  exposures_ref <- aligned$exposures_ref
  catalogs <- aligned$catalogs
  signatures_est <- aligned$signatures_est
  a <- rowSums(exposures_ref)
  a_hat <- rowSums(exposures_est)
  truth_pos <- a > 0L
  est_pos <- a_hat > 0L
  tp <- sum(truth_pos & est_pos)
  fp <- sum(!truth_pos & est_pos)
  fn <- sum(truth_pos & !est_pos)
  absent <- sum(!truth_pos)
  specificity <- if (absent > 0L) {
    sum(!truth_pos & !est_pos) / absent
  } else {
    NA_real_
  }
  precision <- if (tp + fp > 0L) tp / (tp + fp) else NA_real_
  recall <- if (tp + fn > 0L) tp / (tp + fn) else NA_real_

  # Denominator in exposure units: the numerator compares exposures_est to
  # exposures_ref, so the burden is the truth exposure total (not catalog
  # totals, which may be on a different scale and would mix units).
  total_n <- colSums(exposures_ref)
  keep <- total_n > 0L
  n_skipped <- sum(!keep)
  scaled_manhattan <- if (sum(keep) > 0L) {
    sum(abs(
      exposures_est[, keep, drop = FALSE] -
        exposures_ref[, keep, drop = FALSE]
    )) /
      sum(total_n[keep])
  } else {
    NA_real_
  }
  # Combined Score is defined only when scale error, precision and recall are
  # all finite: a fit that claims no signatures (tp + fp == 0 -> precision
  # NA) or a truth with no active signature (tp + fn == 0 -> recall NA) has
  # no defined score, and returning NA_real_ keeps that missingness explicit
  # instead of propagating a bare NA through arithmetic.
  combined_score <- if (
    is.finite(scaled_manhattan) &&
      is.finite(precision) &&
      is.finite(recall)
  ) {
    (1L - scaled_manhattan) + precision + recall
  } else {
    NA_real_
  }

  reconstruction <- NULL
  if (!is.null(catalogs) && !is.null(signatures_est)) {
    # Share-normalize the dictionary columns before the product: the count
    # -scale exposures multiply signature shares, and unit-sum columns are
    # kept bitwise untouched. A zero column contributes nothing (its fitted
    # column is zero, handled by the finite-cosine gate below).
    sig_norm <- signatures_est
    scs <- colSums(sig_norm)
    rescale <- scs > 0L & abs(scs - 1) > 1e-8
    if (any(rescale)) {
      sig_norm[, rescale] <- sweep(
        sig_norm[, rescale, drop = FALSE],
        2L,
        scs[rescale],
        "/"
      )
    }
    fitted <- sig_norm %*% exposures_est
    per_sample <- vapply(
      seq_len(ncol(catalogs)),
      function(j) {
        .ms_compare_cosine_scalar(catalogs[, j], fitted[, j])
      },
      numeric(1L)
    )
    # Audit F4: an all-zero catalog or fitted column yields a non-finite
    # cosine; a full column of NaNs would silently report median = NA and
    # share_reasonable = NaN. Refuse explicitly when NO sample has a finite
    # reconstruction cosine (a partially finite vector still reports the
    # defined values over its finite entries).
    if (!any(is.finite(per_sample))) {
      msuiter_abort(
        "na",
        "no sample yields a finite Jiang reconstruction cosine",
        i = sprintf(
          "catalogs: %d samples; all fitted/catalog columns are zero or non-finite",
          ncol(catalogs)
        ),
        j = "median_cosine and share_reasonable have no finite support",
        c = "check zero-total fitted or catalog samples before reading the reconstruction flag"
      )
    }
    reconstruction <- list(
      cosine_line = reconstruction_cosine,
      median_cosine = stats::median(per_sample, na.rm = TRUE),
      share_reasonable = mean(
        per_sample > reconstruction_cosine,
        na.rm = TRUE
      ),
      per_sample = per_sample
    )
  }
  list(
    tp = tp,
    fp = fp,
    fn = fn,
    specificity = specificity,
    precision = precision,
    recall = recall,
    scaled_manhattan = scaled_manhattan,
    combined_score = combined_score,
    n_samples_zero_total = n_skipped,
    reconstruction = reconstruction
  )
}

.ms_compare_cosine_scalar <- function(x, y) {
  nx <- sqrt(sum(x * x))
  ny <- sqrt(sum(y * y))
  if (nx == 0L || ny == 0L) {
    return(NA_real_)
  }
  sum(x * y) / (nx * ny)
}

# The empirical signature-null tail probability for one observed
# cosine: p = (1 + #{null >= observed}) / (n + 1) over n fresh
# Dirichlet(1..1) pairs (the add-one rule -- an unbiased-ish tail
# estimate that never returns 0). D13: estimation object = the empirical
# tail fraction; generative model = the frozen uniform family; failure
# mode = none (the add-one rule is always defined); precision scales as
# 1/sqrt(n) and is reported through n_draws.
# One shared draw of the frozen uniform-null cosines for a fixed
# (m, n_draws, seed): the null family depends only on m and the seed, so
# every (i, j) pair in a comparison reads the SAME vector (audit F6).
.ms_null_emp_cosines <- function(m, n_draws = 5000L, seed = 1L) {
  if (
    !is.numeric(n_draws) ||
      length(n_draws) != 1L ||
      n_draws < 200L ||
      n_draws != floor(n_draws)
  ) {
    msuiter_abort(
      "input",
      "n_draws must be a single whole number >= 200",
      i = "n_draws is the Monte Carlo draw count for the null tail",
      j = paste0("received: ", msuiter_quote_trunc(n_draws)),
      c = "the add-one tail estimate needs a usable denominator"
    )
  }
  saved <- .ms_rng_snapshot()
  on.exit(.ms_rng_restore(saved), add = TRUE)
  .ms_rng_pin_default()
  set.seed(seed)
  # 2 draws per replicate: one pair per row.
  x <- matrix(
    stats::rgamma(2L * n_draws * m, shape = 1L),
    nrow = n_draws,
    ncol = 2L * m
  )
  x <- x / rowSums(x)
  a <- x[, seq_len(m), drop = FALSE]
  b <- x[, m + seq_len(m), drop = FALSE]
  rowSums(a * b) / sqrt(rowSums(a^2L) * rowSums(b^2L))
}

.ms_null_emp_pvalue <- function(observed, m, n_draws = 5000L, seed = 1L) {
  if (!is.numeric(observed) || length(observed) != 1L || !is.finite(observed)) {
    msuiter_abort(
      "input",
      "observed must be a single finite cosine",
      i = "the null p-value annotates one pairwise comparison",
      j = paste0("received: ", msuiter_quote_trunc(observed)),
      c = "pass the cosine between one estimated and one reference signature"
    )
  }
  cosines <- .ms_null_emp_cosines(m = m, n_draws = n_draws, seed = seed)
  (1L + sum(cosines >= observed)) / (n_draws + 1L)
}

# ---------------------------------------------------------------------------
# The entry point
# ---------------------------------------------------------------------------

#' Calibrated comparison of two signature dictionaries
#'
#' `ms_compare()` scores an estimated dictionary against a reference one:
#' the pairwise similarity metrics on share-normalized columns, the
#' matching protocols (Hungarian one-to-one primary, Islam greedy, and
#' Jiang activity when both exposure matrices are supplied) and the
#' null-distribution evaluations that calibrate the cosine. The Rust kernel
#' null faces (`null$signature`, and `null$catalog` when a burden is
#' available) report type-7 quantiles with a batch-means Monte Carlo
#' standard error `mc_se` (the 20-batch batch-means SE of the reported
#' quantiles, maximum over the requested probabilities); the frozen
#' tolerance `mc_se_tol = 0.01` is enforced on that statistic at the R
#' boundary. The `p_null`/`q_bh` metric matrices are separate pairwise
#' empirical tail annotations against the channel-count-only uniform
#' Dirichlet(1,...,1) signature null (independent of burden); use the
#' burden-conditioned `null$catalog` evaluation for burden-aware
#' calibration. With `protocol = NULL` the full family runs when both
#' exposure matrices are given and Hungarian + Islam otherwise. The Jiang
#' protocol additionally needs the exposure matrices (activity > 0 matching
#' has no cosine face).
#'
#' @param estimated m x k_est numeric matrix of signatures (columns sum to
#'   1 after normalization; zero columns never match any protocol
#'   threshold, while the metrics propagate their NaN), or an [MsSignature].
#' @param reference m x k_ref numeric matrix with the same channel count,
#'   or an [MsSignature].
#' @param metric character vector among "cosine", "correlation", "jsd",
#'   "hellinger".
#' @param protocol character vector among "hungarian", "islam", "jiang";
#'   `NULL` (the default) resolves to `c("hungarian", "islam", "jiang")`
#'   when both exposure matrices are supplied and to
#'   `c("hungarian", "islam")` otherwise, because the Jiang protocol needs
#'   both exposure matrices. Naming `"jiang"` explicitly without them is a
#'   structured input error.
#' @param thresholds numeric vector of match thresholds for the
#'   Hungarian/Islam sweeps (default seq(0.80, 0.90, by = 0.01), the
#'   robustness appendix convention).
#' @param exposures_est,exposures_ref optional k x n count-scale activity
#'   matrices (Jiang protocol; required when it is requested). Under the
#'   Jiang protocol, label alignment applies only to shared labelled axes on
#'   the reference/catalog side: the sample columns of `exposures_ref` and
#'   `catalogs`, and the signature rows of `exposures_ref`, are matched by
#'   name against `exposures_est`'s column and row names and reordered to its
#'   order; mismatched or duplicated labels abort. Unlabelled matrices stay
#'   positional (one-sided labels cannot be aligned). `exposures_est` rows
#'   are deliberately taken positionally, never reordered: the CS-7
#'   rotated-dictionary reconstruction contract requires the positional
#'   product `signatures_est %*% exposures_est` to expose a rotation.
#' @param catalogs optional m x n count matrix (Jiang reconstruction flag;
#'   also the default burden source for the catalog null). Under the Jiang
#'   protocol, labelled sample columns and channel rows are matched by name
#'   against `exposures_est`'s sample columns and `signatures_est`'s channel
#'   rows respectively and reordered to that order; unlabelled stays
#'   positional.
#' @param signatures_est optional m x k_est signature dictionary for the
#'   Jiang reconstruction flag (columns are share-normalized internally
#'   before the product when they do not already sum to 1; the
#'   reconstructed catalogs are `signatures_est %*% exposures_est`, so the
#'   columns must be the dictionary the count-scale exposures were fitted
#'   against, in that positional order -- columns are deliberately never
#'   aligned). Labelled rows are matched by name to `catalogs`'s channel
#'   rows when both are labelled.
#' @param burden positive whole burden (one integer rule: finite whole
#'   number >= 1, enough to index `N` in Multinomial(N, u)/N) for the
#'   catalog and shape nulls; default = the mean truth burden (colSums of
#'   the reference exposures or catalogs) rounded half-up to a whole number
#'   (minimum 1), and the catalog null is skipped when neither is
#'   available. The reported `meta$burden` is that same integer N.
#' @param null_n draws per null family (>= 200; default 20000).
#' @param null_quantiles quantiles reported for each null, in (0, 1)
#'   (default `c(0.95, 0.99, 0.999)`; type-7 empirical quantiles, R parity).
#'   The `mc_se` tolerance gates the batch-means SE of these reported
#'   quantiles, taking the maximum across the requested probabilities.
#' @param seed master seed of the null Monte Carlo (`[0, 2^31 - 1]`).
#'   Identical seeds are bitwise-reproducible within each mechanism. The
#'   Rust kernel null faces (`null$signature`, `null$catalog`, and the shape
#'   null) draw from the canonical PCG64 stream layout v1 (SeedSequence +
#'   `StreamId` bands). The R-side empirical p-value draws behind
#'   `p_null`/`q_bh` (`.ms_null_emp_cosines`: `stats::rgamma` Dirichlet
#'   draws) and the conditional p twin (`stats::rmultinom`) use base R's
#'   Mersenne-Twister generator pinned by `.ms_rng_pin_default()` and
#'   `set.seed(seed)`, restoring the caller's RNG state on exit.
#' @param null_n_draws Draws per pairwise empirical null p (>= 200;
#'   default 2000). `p_null` is the add-one tail estimate
#'   `(1 + #{null cosine >= observed}) / (null_n_draws + 1)` under the
#'   channel-count-only uniform Dirichlet(1,...,1) signature null (two
#'   independent signatures, independent of burden and exposures), and
#'   `q_bh` is the BH adjustment of those p-values across all finite pairs.
#'   For a burden-conditioned null see `null$catalog` in the returned
#'   [MsComparison].
#' @param reconstruction_cosine The Jiang reconstruction "reasonable
#'   reconstruction" cosine line used for `jiang$reconstruction$cosine_line`
#'   and `jiang$reconstruction$share_reasonable` (the fraction of finite
#'   sample reconstruct cosines strictly above the line). A single finite
#'   number in (0, 1); default `0.969` (the cited upstream bbaf042 median,
#'   not an anchor).
#'
#' @return An [MsComparison].
#'
#' @examples
#' # <!-- census-exempt tokens: 24 --> share-scale exposure plan (old rep each=24)
#' # Compare estimated signatures against the truth that generated them,
#' # with the Jiang protocol calibrated by a small null Monte Carlo.
#' ref <- ms_refdb_bundled()$SBS_GRCh38@matrices[[1]]
#' S <- ref[, c("SBS1", "SBS5", "SBS13")]
#' colnames(S) <- paste0("CS", 1:3)
#' E <- matrix(c(0.5, 0.3, 0.2), 3, 24)
#' sim <- ms_simulate(S, exposures = E, burden = 4000, seed = 7)
#' ext <- ms_extract(sim, k = 3)
#'
#' # The Jiang protocol reads count-scale activity; E is share-scale (columns
#' # sum to 1), so pass the same exposure plan scaled to the burden.
#' cmp <- ms_compare(ext@signatures, S,
#'   exposures_est = ext@exposures, exposures_ref = E * 4000,
#'   null_n = 200, null_n_draws = 500, seed = 1L)
#' round(cmp@metrics$cosine, 3)
#'
#' @seealso [MsComparison], \code{ms_match_solutions_rust()} for the raw sweep.
#' @export
ms_compare <- S7::new_generic(
  "ms_compare",
  "estimated",
  function(
    estimated,
    reference,
    metric = "cosine",
    protocol = NULL,
    thresholds = seq(0.80, 0.90, by = 0.01),
    exposures_est = NULL,
    exposures_ref = NULL,
    catalogs = NULL,
    signatures_est = NULL,
    burden = NULL,
    null_n = .ms_compare_defaults$null_n,
    null_quantiles = .ms_compare_defaults$null_quantiles,
    seed = 1L,
    null_n_draws = 2000L,
    reconstruction_cosine = .ms_compare_defaults$reconstruction_cosine
  ) {
    S7::S7_dispatch()
  }
)

# Shared gates + assembly for every method (no semantics added beyond the
# error payload; the matrix method is the single kernel caller).
.ms_compare_assemble <- function(
  P,
  Q,
  metric,
  protocol,
  thresholds,
  exposures_est,
  exposures_ref,
  catalogs,
  signatures_est,
  burden,
  null_n,
  null_quantiles,
  seed,
  null_n_draws = 2000L,
  reconstruction_cosine = .ms_compare_defaults$reconstruction_cosine
) {
  if (
    !is.numeric(reconstruction_cosine) ||
      length(reconstruction_cosine) != 1L ||
      is.na(reconstruction_cosine) ||
      !is.finite(reconstruction_cosine) ||
      reconstruction_cosine <= 0 ||
      reconstruction_cosine >= 1
  ) {
    msuiter_abort(
      "input",
      "reconstruction_cosine must be a single finite number in (0, 1)",
      i = paste0("received: ", msuiter_quote_trunc(reconstruction_cosine)),
      j = "the reconstruction flag compares sample cosines against this line",
      c = "pass a proportion in (0, 1), e.g. the default 0.969"
    )
  }
  # --- input gates (structured, before any null draws burn work) ----------
  for (nm in c("estimated", "reference")) {
    x <- if (nm == "estimated") P else Q
    if (!is.numeric(x) || !is.matrix(x)) {
      msuiter_abort(
        "input",
        sprintf("%s must be a numeric matrix", nm),
        i = "ms_compare() compares column signatures of a shared channel space",
        j = paste0("received: ", class(x)[1L]),
        c = "pass m x k matrices with matching row counts"
      )
    }
    if (anyNA(x) || !all(is.finite(x)) || any(x < 0L)) {
      msuiter_abort(
        "input",
        sprintf("%s must be finite and non-negative", nm),
        i = "signatures are share vectors; NaN/negative entries are uninterpretable",
        j = paste0(
          "offending entries: ",
          sum(is.na(x) | !is.finite(x) | x < 0L)
        ),
        c = "re-fit or re-normalize the dictionary before comparing"
      )
    }
  }
  if (nrow(P) != nrow(Q)) {
    msuiter_abort(
      "input",
      "estimated and reference must share the channel count",
      i = sprintf("estimated rows: %d; reference rows: %d", nrow(P), nrow(Q)),
      j = "the metrics compare signatures channel-wise in one space",
      c = "project both dictionaries onto the same channel space"
    )
  }
  m <- nrow(P)
  if (m < 2L) {
    msuiter_abort(
      "input",
      "ms_compare needs at least 2 channels",
      i = paste0("m: ", m),
      j = "the null faces and the metrics are degenerate at m = 1",
      c = "compare dictionaries with at least 2 channels"
    )
  }
  bad_metric <- setdiff(metric, .ms_compare_metric_names)
  if (length(bad_metric) > 0L) {
    msuiter_abort(
      "option",
      "metric must be among the frozen names",
      i = paste0("unknown: ", paste(bad_metric, collapse = ", ")),
      j = paste0("legal: ", paste(.ms_compare_metric_names, collapse = ", ")),
      c = "pick metrics from the frozen design-memo set"
    )
  }
  # NULL (the default) resolves by input: the Jiang protocol needs both
  # exposure matrices, so signatures-only comparisons skip it instead of
  # aborting on a protocol the caller never asked for. Explicit names are
  # validated and obeyed unchanged.
  if (is.null(protocol)) {
    protocol <- if (is.null(exposures_est) || is.null(exposures_ref)) {
      c("hungarian", "islam")
    } else {
      c("hungarian", "islam", "jiang")
    }
  }
  bad_protocol <- setdiff(protocol, .ms_compare_protocol_names)
  if (length(bad_protocol) > 0L) {
    msuiter_abort(
      "option",
      "protocol must be among the frozen names",
      i = paste0("unknown: ", paste(bad_protocol, collapse = ", ")),
      j = paste0("legal: ", paste(.ms_compare_protocol_names, collapse = ", ")),
      c = "pick protocols from the frozen design-memo set"
    )
  }
  if (
    !is.numeric(thresholds) ||
      length(thresholds) == 0L ||
      anyNA(thresholds) ||
      any(thresholds <= 0L | thresholds >= 1L)
  ) {
    msuiter_abort(
      "input",
      "thresholds must be non-empty numeric in (0, 1)",
      i = paste0("received: ", msuiter_quote_trunc(thresholds)),
      j = "the sweep thresholds are match lines on the cosine scale",
      c = "use e.g. the default seq(0.80, 0.90, by = 0.01)"
    )
  }
  # audit #74 P2: ms_compare was the one FFI-facing face without the house
  # seed gate -- an NA/non-finite seed reached the wire coercion or the
  # RNG instead of a structured refusal (cf. the ms_simulate/ms_embed form).
  if (
    !is.numeric(seed) ||
      length(seed) != 1L ||
      is.na(seed) ||
      !is.finite(seed) ||
      seed != floor(seed) ||
      seed < 0L ||
      seed > 2147483647L
  ) {
    msuiter_abort(
      "input",
      "seed must be a single non-negative finite number",
      i = "the seed derives every null Monte Carlo stream",
      j = paste0("received: ", msuiter_quote_trunc(seed)),
      c = "record the integer seed used for the nulls"
    )
  }

  # --- metrics (share-normalized columns) ---------------------------------
  Pn <- .ms_compare_normalize(P)
  Qn <- .ms_compare_normalize(Q)
  metrics <- list()
  for (mt in metric) {
    mat <- .ms_compare_metric_matrix(mt, Pn, Qn)
    est_labels <- if (is.null(colnames(P))) {
      paste0("est", seq_len(ncol(P)))
    } else {
      colnames(P)
    }
    ref_labels <- if (is.null(colnames(Q))) {
      paste0("ref", seq_len(ncol(Q)))
    } else {
      colnames(Q)
    }
    dimnames(mat) <- list(est_labels, ref_labels)
    metrics[[mt]] <- mat
  }

  # --- protocols -----------------------------------------------------------
  hungarian <- if ("hungarian" %in% protocol) {
    .ms_compare_hungarian(Pn, Qn, thresholds)
  } else {
    NULL
  }
  islam <- if ("islam" %in% protocol) {
    # The greedy protocol always reads the COSINE (Islam 2022 semantics),
    # independent of which metrics the user listed.
    .ms_compare_islam(.ms_compare_metric_matrix("cosine", Pn, Qn), thresholds)
  } else {
    NULL
  }
  if ("jiang" %in% protocol) {
    if (is.null(exposures_est) || is.null(exposures_ref)) {
      msuiter_abort(
        "input",
        "the Jiang protocol needs both exposure matrices",
        i = "activity > 0 matching has no cosine face (bbaf042)",
        j = paste0(
          "missing: ",
          paste(
            c("exposures_est", "exposures_ref")[
              c(is.null(exposures_est), is.null(exposures_ref))
            ],
            collapse = ", "
          )
        ),
        c = "pass the k x n count-scale activity matrices"
      )
    }
    exposures_est <- as.matrix(exposures_est)
    exposures_ref <- as.matrix(exposures_ref)
    if (
      ncol(exposures_est) != ncol(exposures_ref) ||
        nrow(exposures_est) != ncol(P) ||
        nrow(exposures_ref) != ncol(Q)
    ) {
      msuiter_abort(
        "input",
        "exposure matrices must be k x n matching the dictionaries",
        i = sprintf(
          "exposures_est: %d x %d; exposures_ref: %d x %d",
          nrow(exposures_est),
          ncol(exposures_est),
          nrow(exposures_ref),
          ncol(exposures_ref)
        ),
        j = sprintf("expected: %d x n and %d x n (shared n)", ncol(P), ncol(Q)),
        c = "pass the fit outputs for the compared dictionaries"
      )
    }
    if (!is.null(catalogs) && nrow(catalogs) != m) {
      msuiter_abort(
        "input",
        "catalogs must have the same channel count",
        i = sprintf("catalog rows: %d; channel count: %d", nrow(catalogs), m),
        j = "the reconstruction flag reads per-sample catalog columns",
        c = "pass the catalog the estimated dictionary was fitted to"
      )
    }
    # audit #74 P2: the nrow gate alone let a mis-columned catalog through
    # (m x wrong_n) and the reconstruction flag then compared fitted[, j]
    # against the wrong catalog columns -- a silent corruption, not a
    # refusal. The column axis is the shared sample axis (exposures_est
    # was already checked to be k x n against this same n).
    if (!is.null(catalogs) && ncol(catalogs) != ncol(exposures_est)) {
      msuiter_abort(
        "input",
        "catalogs must have the same sample count",
        i = sprintf(
          "catalog columns: %d; sample count: %d",
          ncol(catalogs),
          ncol(exposures_est)
        ),
        j = "the reconstruction flag compares per-sample catalog columns",
        c = "pass the catalog the estimated dictionary was fitted to"
      )
    }
    if (
      !is.null(signatures_est) &&
        (nrow(signatures_est) != m ||
          ncol(signatures_est) != ncol(P))
    ) {
      msuiter_abort(
        "input",
        "signatures_est must be m x k_est",
        i = sprintf(
          "received: %d x %d; expected: %d x %d",
          nrow(signatures_est),
          ncol(signatures_est),
          m,
          ncol(P)
        ),
        j = "the reconstruction flag rebuilds catalogs from this dictionary",
        c = "pass the estimated signature matrix alongside its exposures"
      )
    }
    jiang <- .ms_compare_jiang(
      exposures_est,
      exposures_ref,
      catalogs,
      signatures_est,
      reconstruction_cosine = reconstruction_cosine
    )
  } else {
    jiang <- NULL
  }

  # --- per-pair empirical null p + BH (the L-F "q-value annotation" table face [rendered])
  # Every (est, ref) pair gets an add-one empirical tail probability
  # under the frozen signature-null family, then BH across ALL pairs
  # (the conservative whole-grid view). Same sampler as the scatter
  # annotation (the audited R twin of the Rust kernel law).
  if (!is.null(metrics$cosine)) {
    cm <- metrics$cosine
    # Audit F6: every pair reads ONE shared vector of null cosines for the
    # whole grid (same m, null_n_draws and seed), so identical observed
    # cosines always get identical p-values and the per-pair call never
    # redraws the same stream. (The former per-row seed + i - 1L and its
    # pair-span guard were retired once every pair moved onto this one
    # shared draw; the input gate already keeps seed in [0, 2^31 - 1].)
    cosines <- .ms_null_emp_cosines(
      m = m,
      n_draws = null_n_draws,
      seed = seed
    )
    pmat <- matrix(NA_real_, nrow(cm), ncol(cm), dimnames = dimnames(cm))
    for (i in seq_len(nrow(cm))) {
      for (j in seq_len(ncol(cm))) {
        v <- cm[i, j]
        if (is.finite(v)) {
          pmat[i, j] <- (1L + sum(cosines >= v)) / (null_n_draws + 1L)
        }
      }
    }
    qbh <- matrix(NA_real_, nrow(cm), ncol(cm), dimnames = dimnames(cm))
    ok <- is.finite(pmat)
    qbh[ok] <- stats::p.adjust(pmat[ok], method = "BH")
    metrics$p_null <- pmat
    metrics$q_bh <- qbh
  }

  # --- nulls (signature family always; catalog family when a burden exists)
  if (is.null(burden)) {
    truth_n <- if (!is.null(catalogs)) {
      colSums(catalogs)
    } else {
      if (!is.null(exposures_ref)) colSums(exposures_ref) else NULL
    }
    # One integer-burden rule (audit F3): the default burden is the mean
    # positive truth total rounded half-up to a whole number (minimum 1),
    # so every null face draws Multinomial(N, u)/N at the same reported N.
    burden <- if (!is.null(truth_n) && any(truth_n > 0L)) {
      max(1, floor(mean(truth_n[truth_n > 0L]) + 0.5))
    } else {
      NULL
    }
  } else {
    burden <- .ms_compare_whole_burden(burden, "the catalog null")
  }
  null <- list(
    signature = .ms_compare_null(
      family = "signature_uniform",
      m = m,
      burden = 0L,
      n_draws = null_n,
      quantiles = null_quantiles,
      seed = seed
    )
  )
  null$catalog <- if (!is.null(burden)) {
    .ms_compare_null(
      family = "catalog_multinomial",
      m = m,
      burden = burden,
      n_draws = null_n,
      quantiles = null_quantiles,
      seed = seed
    )
  } else {
    NULL
  }

  ms_comparison(
    metrics = metrics,
    hungarian = hungarian,
    islam = islam,
    jiang = jiang,
    null = null,
    meta = list(
      protocol_version = "U-M4-01-v1",
      package_version = as.character(utils::packageVersion("msuiter")),
      metric = metric,
      protocol = protocol,
      thresholds = thresholds,
      k_est = ncol(P),
      k_ref = ncol(Q),
      m = m,
      burden = burden,
      null_n = null_n,
      null_n_draws = null_n_draws,
      null_quantiles = null_quantiles,
      seed = seed,
      reconstruction_cosine = reconstruction_cosine
    )
  )
}

# Method: class_any — the kernel path (numeric matrices), with MsSignature
# convenience extraction. Dispatching on the S3 `matrix` base class is
# deliberately avoided (S7 0.2.x registers it as an S3 class that does not
# fire on raw matrices); the assembly layer's structured input gates are
# the type contract.
S7::`method<-`(
  ms_compare,
  S7::class_any,
  function(
    estimated,
    reference,
    metric = "cosine",
    protocol = NULL,
    thresholds = seq(0.80, 0.90, by = 0.01),
    exposures_est = NULL,
    exposures_ref = NULL,
    catalogs = NULL,
    signatures_est = NULL,
    burden = NULL,
    null_n = .ms_compare_defaults$null_n,
    null_quantiles = .ms_compare_defaults$null_quantiles,
    seed = 1L,
    null_n_draws = 2000L,
    reconstruction_cosine = .ms_compare_defaults$reconstruction_cosine
  ) {
    est <- if (S7::S7_inherits(estimated, MsSignature)) {
      estimated@signatures
    } else {
      estimated
    }
    ref <- if (S7::S7_inherits(reference, MsSignature)) {
      reference@signatures
    } else {
      reference
    }
    .ms_compare_assemble(
      est,
      ref,
      metric,
      protocol,
      thresholds,
      exposures_est,
      exposures_ref,
      catalogs,
      signatures_est,
      burden,
      null_n,
      null_quantiles,
      seed,
      null_n_draws,
      reconstruction_cosine
    )
  }
)
