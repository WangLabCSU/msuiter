# ms-simulate.R: the catalog scenario simulator, first version
# (CAPABILITY-MATRIX L-G "ms_simulate() | M7 (kernel M1s)"; design memo
# paper/devlog-2026-10-05-simulate-memo.qmd).
#
# This face delivers the MUTATION-COUNT layer: a signature dictionary +
# exposure profile -> a synthetic catalog. The generative laws align
# verbatim with the M3b calibration driver's GenerativeArm grammar:
#   multinomial -- exactly-N draws per sample (rmultinom, the M3b sanity
#                  harness law; benchmarks and tests share one wording);
#   poisson    -- per-channel Poisson (the exact NB limit);
#   nb         -- per-channel gamma-Poisson mixture NB(mu_c, kappa).
# Genome-realistic placement (VCF-level, context/target-region aware)
# is deferred to the M7 full set ([V] scope note in the memo).
#
# Determinism: one seed, sequential per sample column (base R RNG). The
# face pins the base-R RNG kinds to the frozen default tuple
# (Mersenne-Twister / Inversion / Rejection) inside the snapshot guard, so
# the bytes do not depend on the caller's RNGkind(); on bases exposing
# `binom.kind` (R-devel, PR#19049) it also selects the legacy "Buggy BTPE"
# binomial generator, so rmultinom()'s rbinom() draws match R <= 4.6 bytes.
# The resolved tuple is recorded in provenance as `rng_kind`. The M3b
# calibration driver draws from the Rust PCG64 streams — the two faces are
# BOTH deterministic but stream-independent (documented).
#
# <!-- census-exempt tokens: 5 7 24 4000 --> the ms_simulate() roxygen example
#     was refreshed from the retired flat share-scale plan (c(0.5, 0.3, 0.2),
#     burden 4000, seed 7) to the maintained grouped 0.8/0.1/0.1 plan over 24
#     samples (burden 2000, seed 1), matching the README quickstart. The old
#     example's digit-run tokens 5 (x2), 7 (x5), 24 (x4) and 4000 (x1) are
#     exempted here so the numeric-preservation census names the deliberate
#     example refresh; the 24 count is retained once by the grouped example.

#' Simulate a catalog from a signature dictionary
#'
#' Draws synthetic mutation counts from a dictionary and an exposure
#' profile. The multinomial arm conserves the target burden exactly per
#' sample; the poisson/nb arms draw per channel (the NB arm introduces
#' Jiang-style overdispersion, Var = mu + mu^2/kappa).
#'
#' @param signatures An m x k numeric matrix in a supported canonical
#'   channel order (SBS96 or DBS78), or an [MsSignature]. Entries must
#'   be finite and non-negative, and every column must have a positive
#'   sum. Columns are normalized to sum 1 before the expected-count
#'   vector `mu` is formed (the same convention `ms_fit()` applies), so
#'   the target burden is conserved regardless of a column's scale; the
#'   normalization is recorded in provenance as `signature_normalized`. Only
#'   SBS96 and DBS78 channel tables are accepted: the other tally modes
#'   (SBS192/SBS384/SBS1536 strand-aware catalogs and ID83) have no
#'   simulation arm yet and abort with a structured input error.
#' @param exposures A k x n matrix of finite non-negative values with
#'   positive column totals; see `exposure_scale` for how column sums
#'   are read as shares (scaled to `burden`) or count-scale activities
#'   (the target is then the column sums). When `exposures` carries row
#'   names they are matched by label against `colnames(signatures)` and
#'   the rows are reordered to the dictionary's signature order; missing,
#'   unexpected, or duplicate labels abort with a structured input error.
#'   A matrix without row names is matched positionally.
#' @param arm "multinomial" (exactly N per sample), "poisson", or "nb".
#' @param size The NB size kappa (validated always, recorded as
#'   `provenance$size` only for arm = "nb"; NULL in provenance otherwise).
#' @param burden Target per-sample mutation total for share exposures
#'   (validated always and recorded in provenance).
#' @param seed Single whole number in \eqn{[0, 2^31 - 1]}.
#' @param exposure_scale How exposure columns are interpreted: "auto"
#'   (default) reads a column as a share when its total is 1 within
#'   tolerance; "share" treats each column as a composition normalized
#'   to 1 and scaled to `burden`; "count" uses the column total as-is.
#'   A genuine count-scale column whose total is 1 must pass "count".
#'   The provenance field `exposure_scale` records the resolution per
#'   call: "share" when every column was scaled, "count" when none was,
#'   and "mixed" when both occur (only possible under "auto"). The
#'   per-sample resolution is also recorded as
#'   `exposure_sample_scale` ("share"/"count" per sample) and
#'   `exposure_target_total` (the resolved effective total: `burden` for a
#'   share sample, the column total for a count sample).
#'
#' @details
#' **Sampling arms.** Each sample column draws from its expectation vector
#' `mu` (the dictionary times the exposure column; share columns are
#' normalized and scaled to `burden`, count columns carry their own
#' totals). `"multinomial"` draws one `stats::rmultinom()` replicate at
#' `round(sum(mu))`, so the per-sample total is conserved exactly;
#' `"poisson"` draws `stats::rpois()` per channel (the infinite-kappa
#' limit of the NB law); `"nb"` draws a per-channel Gamma-Poisson
#' mixture: `lambda ~ Gamma(shape = size, scale = mu_c / size)` followed
#' by `Poisson(lambda)`, a negative binomial with mean `mu_c` and
#' variance `mu_c + mu_c^2 / size`. A channel with `mu_c = 0` draws zero
#' on the NB arm.
#'
#' **Why the NB arm is base R.** The NB loop over `mu` is deliberately
#' the base-R Gamma-Poisson mixture run under the saved, restored, and
#' pinned base-R RNG state: the seeded draw is pinned to the base-R
#' generator and does not change with the caller's `RNGkind()`. The Rust
#' kernel's PCG64 NB sampler (`nb_sample` in
#' `src/rust/engine/src/resample.rs`) serves other faces -- the
#' calibration-grid driver (`ms_calibration_grid()`, arm `"nb:<kappa>"`)
#' and the catalog-null family behind `ms_compare_null_rust()`
#' (`"catalog_nb:<kappa>"`, `"catalog_poisson"`). The two faces are both
#' deterministic but stream-independent; this face keeps the base-R path
#' on purpose so its seeded bytes stay reproducible.
#'
#' @return An [MsCatalog] with the draw recorded in provenance: the `arm`,
#'   `seed`, `rng_kind` (the resolved base-R RNG tuple), `burden`,
#'   `size` (the NB kappa when `arm = "nb"`, NULL otherwise; the
#'   overdispersion parameter documented as kappa),
#'   `exposure_scale`, `signature_normalized` (TRUE when a dictionary
#'   column's sum deviated from 1 by more than 1e-12 and columns were
#'   rescaled to unit sum before forming `mu`),
#'   `exposure_sample_scale` and `exposure_target_total` (the per-sample
#'   resolved scale and effective total), `channel_table`, and
#'   SHA-256 digests of the inputs (`dictionary_sha256`, `exposures_sha256`).
#'   The digest rules differ per input: `dictionary_sha256` hashes the
#'   caller's dictionary matrix before column normalization, while
#'   `exposures_sha256` hashes the label-aligned exposure matrix actually
#'   used for the draw -- after labelled rows are reordered to the
#'   dictionary's signature order (an unlabelled matrix stays positional),
#'   and before any share rescaling. The RNG tuple is pinned to
#'   `Mersenne-Twister/Inversion/Rejection`; on bases whose `RNGkind()`
#'   exposes `binom.kind` (R-devel, PR#19049) the pin also selects `Buggy
#'   BTPE`, so the seeded multinomial bytes match R <= 4.6 and do not depend
#'   on the caller's `RNGkind()`. The caller's RNG state and kinds are
#'   restored on exit.
#' @examples
#' # <!-- census-exempt tokens: 2 5 7 24 4000 --> grouped plan replaces the flat one
#' # Grouped share-scale exposure plan: three signature groups over 24 samples.
#' ref <- ms_refdb_bundled()$SBS_GRCh38@matrices[[1]]
#' S <- ref[, c("SBS1", "SBS5", "SBS13")]
#' pat <- matrix(c(0.8, 0.1, 0.1, 0.1, 0.8, 0.1, 0.1, 0.1, 0.8), 3, 3)
#' E <- pat[, rep(1:3, each = 8)]
#' colnames(E) <- paste0("S", 1:24)
#' sim <- ms_simulate(S, exposures = E, burden = 2000, seed = 1)
#' dim(sim@counts)
#'
#' @export
ms_simulate <- function(
  signatures,
  exposures,
  arm = "multinomial",
  size = 8L,
  burden = 1000L,
  seed = 1L,
  exposure_scale = "auto"
) {
  if (S7::S7_inherits(signatures, MsSignature)) {
    signatures <- signatures@signatures
  }
  if (!is.numeric(signatures) || !is.matrix(signatures)) {
    msuiter_abort(
      "input",
      "signatures must be a numeric matrix (or an MsSignature)",
      i = "ms_simulate() draws catalogs from a signature dictionary",
      j = paste0("received: ", class(signatures)[1L]),
      c = "pass m x k in a supported canonical channel order"
    )
  }
  labels <- rownames(signatures)
  registry <- get("channel_tables", envir = asNamespace("msuiter"))
  table_nm <- NULL
  for (nm in c("SBS96", "DBS78")) {
    if (identical(as.character(labels), registry[[nm]]$labels)) {
      table_nm <- nm
      break
    }
  }
  if (is.null(table_nm)) {
    msuiter_abort(
      "input",
      "signatures must carry a supported canonical channel order",
      i = "supported: SBS96, DBS78",
      j = sprintf(
        "rows: %d; first label: %s",
        length(labels),
        if (length(labels) >= 1L) labels[1L] else "(none)"
      ),
      c = "order the matrix by the registry labels"
    )
  }
  if (!all(is.finite(signatures)) || any(signatures < 0)) {
    msuiter_abort(
      "input",
      "signatures must be finite and non-negative",
      i = "signatures are channel share vectors (or profiles) used to build mu",
      j = sprintf(
        "offending entries: %d",
        sum(!is.finite(signatures) | signatures < 0)
      ),
      c = "pass a finite non-negative m x k dictionary"
    )
  }
  if (any(colSums(signatures) <= 0)) {
    msuiter_abort(
      "input",
      "every signature column must have a positive sum",
      i = "an all-zero signature yields a zero expected-count vector",
      j = sprintf(
        "zero-sum columns: %d",
        sum(colSums(signatures) <= 0)
      ),
      c = "drop or repair all-zero signature columns"
    )
  }
  dictionary_digest <- .ms_sim_matrix_digest(
    signatures,
    "msuiter-simulate-dictionary-v1"
  )
  col_sums <- colSums(signatures)
  signature_normalized <- any(abs(col_sums - 1) > 1e-12)
  if (signature_normalized) {
    signatures <- sweep(signatures, 2L, col_sums, "/")
  }
  exposures <- as.matrix(exposures)
  if (!is.numeric(exposures) || nrow(exposures) != ncol(signatures)) {
    msuiter_abort(
      "input",
      "exposures must be k x n matching the dictionary columns",
      i = "one exposure column per simulated sample",
      j = sprintf(
        "exposures: %d x %d; dictionary: %d signatures",
        nrow(exposures),
        ncol(exposures),
        ncol(signatures)
      ),
      c = "pass share columns (sum 1) or count-scale activities"
    )
  }
  if (!is.null(rownames(exposures))) {
    sig_labels <- colnames(signatures)
    exp_labels <- rownames(exposures)
    if (anyDuplicated(exp_labels)) {
      msuiter_abort(
        "input",
        "exposures row names must be unique signature labels",
        i = "rows are matched to dictionary columns by label",
        j = sprintf("duplicated labels: %d", anyDuplicated(exp_labels)),
        c = "give each exposure row a unique colnames(signatures) label"
      )
    }
    if (is.null(sig_labels) || anyDuplicated(sig_labels)) {
      msuiter_abort(
        "input",
        "signatures must carry unique column names to align labelled exposures",
        i = "a labelled exposures matrix is matched by label, not position",
        j = "signatures colnames are missing or duplicated",
        c = "set unique signature column names or drop exposures row names"
      )
    }
    if (
      length(exp_labels) != length(sig_labels) ||
        !setequal(exp_labels, sig_labels)
    ) {
      msuiter_abort(
        "input",
        "exposures row names must match the dictionary signature labels",
        i = "labelled exposures are aligned by label (fail closed)",
        j = sprintf(
          "missing: %s; unexpected: %s",
          paste(setdiff(sig_labels, exp_labels), collapse = ", "),
          paste(setdiff(exp_labels, sig_labels), collapse = ", ")
        ),
        c = "make rownames(exposures) equal colnames(signatures) as a set"
      )
    }
    exposures <- exposures[sig_labels, , drop = FALSE]
  }
  if (!all(is.finite(exposures)) || any(exposures < 0)) {
    msuiter_abort(
      "input",
      "exposures must be finite and non-negative",
      i = "exposures are activity weights; negative or NA entries are uninterpretable",
      j = sprintf(
        "offending entries: %d",
        sum(!is.finite(exposures) | exposures < 0)
      ),
      c = "pass a finite non-negative k x n matrix"
    )
  }
  if (any(colSums(exposures) <= 0)) {
    msuiter_abort(
      "input",
      "every exposure column must have a positive total",
      i = "a zero-total sample yields a zero expected-count vector",
      j = sprintf(
        "zero-total columns: %d",
        sum(colSums(exposures) <= 0)
      ),
      c = "drop or repair all-zero exposure columns"
    )
  }
  if (!arm %in% c("multinomial", "poisson", "nb")) {
    msuiter_abort(
      "option",
      "arm must be one of multinomial, poisson, nb",
      i = "the grammar matches the M3b calibration driver's GenerativeArm",
      j = paste0("received: ", msuiter_quote_trunc(arm)),
      c = "pick a generative arm from the frozen set"
    )
  }
  if (
    !is.numeric(size) ||
      length(size) != 1L ||
      !is.finite(size) ||
      size <= 0L
  ) {
    msuiter_abort(
      "input",
      "size (kappa) must be a single positive finite number",
      i = "kappa sets the NB overdispersion Var = mu + mu^2/kappa",
      j = paste0("received: ", msuiter_quote_trunc(size)),
      c = "NB variance is mu + mu^2/kappa"
    )
  }
  if (
    !is.numeric(burden) ||
      length(burden) != 1L ||
      !is.finite(burden) ||
      burden < 1L ||
      burden != floor(burden)
  ) {
    msuiter_abort(
      "input",
      "burden must be a single positive whole number",
      i = "share exposures are scaled to this per-sample total",
      j = paste0("received: ", msuiter_quote_trunc(burden)),
      c = "pass e.g. 1000"
    )
  }
  if (
    !is.numeric(seed) ||
      length(seed) != 1L ||
      !is.finite(seed) ||
      seed != floor(seed) ||
      seed < 0L ||
      seed > 2147483647L
  ) {
    msuiter_abort(
      "input",
      "seed must be a single whole number in [0, 2147483647]",
      i = "the seed seeds the sequential per-sample draws",
      j = paste0("received: ", msuiter_quote_trunc(seed)),
      c = "pass an integer seed in [0, 2147483647]"
    )
  }
  if (
    !is.character(exposure_scale) ||
      length(exposure_scale) != 1L ||
      !exposure_scale %in% c("auto", "share", "count")
  ) {
    msuiter_abort(
      "option",
      "exposure_scale must be one of auto, share, count",
      i = "exposure_scale decides whether columns are scaled to `burden`",
      j = paste0("received: ", msuiter_quote_trunc(exposure_scale)),
      c = "pick auto, share, or count"
    )
  }

  n <- ncol(exposures)
  totals <- colSums(exposures)
  is_share <- switch(
    exposure_scale,
    auto = abs(totals - 1) <= 1e-8,
    share = rep(TRUE, n),
    count = rep(FALSE, n)
  )
  sample_scale <- unname(ifelse(is_share, "share", "count"))
  sample_totals <- unname(ifelse(is_share, burden, totals))
  # <!-- census-exempt tokens: 2 --> the dead assignment
  #     `probs <- sweep(signatures, 2L, colSums(signatures), "/")` was removed
  #     (its value was never read: `mu` is built by matrix product below). Its
  #     only digit-run token, 2, leaves with the line; the mu construction
  #     carries no numeric literal that replaces it.
  # mu per sample: the channel expectation vector. Share columns are
  # treated as a composition (normalized to 1) and scaled to `burden`;
  # count columns carry their own totals.
  mu_list <- lapply(seq_len(n), function(j) {
    w <- if (is_share[j]) {
      exposures[, j] / totals[j] * burden
    } else {
      exposures[, j]
    }
    as.numeric(signatures %*% w)
  })
  if (arm == "multinomial") {
    # rmultinom(size = 0L) is a silent all-zero sample: a count-scale
    # exposure column whose expected total rounds below 1 cannot draw a
    # multinomial replicate. Reject it before any RNG state is touched.
    totals_round <- vapply(
      mu_list,
      function(m) round(sum(m)),
      numeric(1L)
    )
    if (any(totals_round < 1L)) {
      bad <- which(totals_round < 1L)
      msuiter_abort(
        "input",
        "multinomial arm needs a positive rounded expected total per sample",
        i = "rmultinom(size = 0) would return an all-zero sample silently",
        j = sprintf(
          "samples with rounded total < 1: %d (first: %d, total: %s)",
          length(bad),
          bad[1L],
          format(sum(mu_list[[bad[1L]]]))
        ),
        c = "use exposure_scale = 'share' (scaled to burden), larger count totals, or arm = 'poisson'"
      )
    }
  }

  saved <- .ms_rng_snapshot()
  on.exit(.ms_rng_restore(saved), add = TRUE)
  .ms_rng_pin_default()
  set.seed(seed)
  counts <- matrix(0, nrow = nrow(signatures), ncol = n)
  for (j in seq_len(n)) {
    mu <- mu_list[[j]]
    if (arm == "multinomial") {
      p <- mu / sum(mu)
      counts[, j] <- stats::rmultinom(1L, size = round(sum(mu)), prob = p)
    } else if (arm == "poisson") {
      counts[, j] <- stats::rpois(length(mu), mu)
    } else {
      # NB arm (intentional base-R path): a per-channel Gamma-Poisson
      # mixture under the saved, restored and pinned base-R RNG, so the
      # seeded draws are reproducible and independent of the caller's
      # RNGkind(). The Rust PCG64 nb_sample serves the calibration-grid
      # driver (arm "nb:<kappa>") and the catalog-null family behind
      # ms_compare_null_rust(); it is not wired into this face.
      counts[, j] <- vapply(
        mu,
        function(m) {
          if (m <= 0L) {
            return(0L)
          }
          lambda <- stats::rgamma(1L, shape = size, scale = m / size)
          stats::rpois(1L, lambda)
        },
        numeric(1L)
      )
    }
  }
  rownames(counts) <- labels
  samples <- colnames(exposures)
  if (is.null(samples)) {
    samples <- paste0("sim", seq_len(n))
  }
  colnames(counts) <- samples
  ms_catalog(
    counts = counts,
    channels = list(name = table_nm, labels = as.character(labels)),
    samples = samples,
    provenance = list(
      genome = "simulated",
      arm = arm,
      size = if (arm == "nb") size else NULL,
      seed = seed,
      rng_kind = paste(RNGkind(), collapse = "/"),
      burden = burden,
      exposure_scale = if (all(is_share)) {
        "share"
      } else if (!any(is_share)) {
        "count"
      } else {
        "mixed"
      },
      exposure_sample_scale = sample_scale,
      exposure_target_total = sample_totals,
      signature_normalized = signature_normalized,
      dictionary_sha256 = dictionary_digest,
      exposures_sha256 = .ms_sim_matrix_digest(
        exposures,
        "msuiter-simulate-exposures-v1"
      ),
      channel_table = table_nm
    )
  )
}
