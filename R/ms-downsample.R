# ms-downsample.R: common-depth downsampling of a catalog (U-M4-02;
# design memo paper/devlog-2026-10-04-M4-02-design-memo.qmd §1).
#
# The semantic anchor is the SHIPPED M3b sanity protocol (R/calibrate-real.R):
# counts*_j ~ Multinomial(N, counts_j / total_j) drawn through base R's
# rmultinom on a fixed seed, sequentially per sample column. One law, one
# wording, package-wide. This is a data-preparation operation (no FFI face,
# no inference claim); the honest approximation note: with-replacement
# multinomial stands in for without-replacement subset selection
# (multivariate hypergeometric, the recorded upgrade arm).
# <!-- census-exempt tokens: 24 --> removed the redundant rep(..., each = 24) in the exposure-plan example; the wave-5 audit fixed the example to a 3 x n share-scale plan (matrix(c(0.5, 0.3, 0.2), 3, 24)), so the removed rep(..., each = 24) literals no longer appear in the examples

#' Downsample a catalog to a common depth
#'
#' Down-samples every live sample of an [MsCatalog] to a common mutation
#' burden through \code{Multinomial(depth, counts_j / total_j)} — the same
#' law as the real-data sanity harness. Samples already at or below
#' `depth` are kept verbatim (never upsampled); zero-total samples stay
#' zero. Deterministic for a given catalog and seed.
#'
#' @param catalog An [MsCatalog].
#' @param depth A positive whole number (the common depth; must not exceed
#'   `.Machine$integer.max`, i.e. 2147483647) or the string `"min"` (use the
#'   smallest live-sample total, which must also fit a 32-bit signed
#'   integer).
#' @param seed Single finite non-negative whole number no larger than
#'   2147483647 (`.Machine$integer.max`): the seed for the multinomial
#'   draws.
#'
#' @return A new [MsCatalog] with the same channels/labels/samples and a
#'   `downsample` provenance record holding `depth`, `seed`, `rng_kind` (the
#'   resolved base-R RNG tuple), `n_downsampled`, `n_kept_verbatim`, and
#'   `input_counts_sha256` (a digest of the input counts matrix). The RNG
#'   tuple is pinned to `Mersenne-Twister/Inversion/Rejection`; on bases
#'   whose `RNGkind()` exposes `binom.kind` (R-devel, PR#19049) the pin also
#'   selects `Buggy BTPE`, so the seeded multinomial bytes match R <= 4.6
#'   and do not depend on the caller's `RNGkind()`. The caller's RNG state
#'   and kinds are restored on exit.
#'
#' @examples
#' ref <- ms_refdb_bundled()$SBS_GRCh38@matrices[[1]]
#' sigs <- ref[, c("SBS1", "SBS5", "SBS13")]
#' exposures <- matrix(
#'   c(0.5, 0.3, 0.2),
#'   3, 24,
#'   dimnames = list(colnames(sigs), paste0("S", 1:24))
#' )
#' cat1 <- ms_simulate(sigs, exposures = exposures, burden = 4000, seed = 7)
#' ms_downsample(cat1, depth = 500L, seed = 1L)
#'
#' @export
ms_downsample <- function(catalog, depth = "min", seed = 1L) {
  if (!S7::S7_inherits(catalog, MsCatalog)) {
    msuiter_abort(
      "input",
      "catalog must be an MsCatalog",
      i = "ms_downsample() operates on cataloged mutation counts",
      j = paste0("received: ", class(catalog)[1L]),
      c = "pass the object returned by ms_catalog() / ms_tally()"
    )
  }
  counts <- catalog@counts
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
      i = "the seed makes the downsampling reproducible",
      j = paste0("received: ", msuiter_quote_trunc(seed)),
      c = "record the integer seed used for the draws"
    )
  }
  totals <- colSums(counts)
  live <- totals > 0L
  depth_val <- if (
    is.character(depth) && length(depth) == 1L && depth == "min"
  ) {
    if (!any(live)) {
      msuiter_abort(
        "input",
        "depth = \"min\" needs at least one live sample",
        i = "every sample has a zero total",
        j = "the minimum is undefined over an empty set",
        c = "pass a numeric depth or a catalog with mutations"
      )
    }
    min(totals[live])
  } else if (
    is.numeric(depth) &&
      length(depth) == 1L &&
      is.finite(depth) &&
      depth > 0L &&
      depth == floor(depth)
  ) {
    as.numeric(depth)
  } else {
    msuiter_abort(
      "input",
      "depth must be a positive whole number or \"min\"",
      i = "the common depth is the multinomial draw size N",
      j = paste0("received: ", msuiter_quote_trunc(depth)),
      c = "pass e.g. 3000 or \"min\""
    )
  }
  if (depth_val > .Machine$integer.max) {
    msuiter_abort(
      "input",
      "depth must fit a 32-bit signed integer",
      i = "the common depth is the multinomial draw size N passed to rmultinom()",
      j = paste0(
        "depth received: ",
        msuiter_quote_trunc(depth_val),
        " (2^31 - 1 = ",
        .Machine$integer.max,
        ")"
      ),
      c = "pass a depth no larger than 2147483647"
    )
  }

  out <- counts
  # One seed, one sequential stream over the sample columns (the sanity
  # harness convention): reproducible for a given catalog + seed.
  saved <- .ms_rng_snapshot()
  on.exit(.ms_rng_restore(saved), add = TRUE)
  .ms_rng_pin_default()
  set.seed(seed)
  for (j in seq_len(ncol(counts))) {
    tj <- totals[j]
    if (!live[j] || tj <= depth_val) {
      next
    }
    out[, j] <- as.numeric(stats::rmultinom(
      1L,
      size = depth_val,
      prob = counts[, j] / tj
    ))
  }
  kept <- sum(live & totals <= depth_val)
  provenance <- c(
    catalog@provenance,
    list(
      downsample = list(
        depth = depth_val,
        seed = seed,
        rng_kind = paste(RNGkind(), collapse = "/"),
        n_downsampled = sum(live & totals > depth_val),
        n_kept_verbatim = kept,
        input_counts_sha256 = .ms_sim_matrix_digest(
          counts,
          "msuiter-downsample-input-v1"
        )
      )
    )
  )
  ms_catalog(
    counts = out,
    channels = catalog@channels,
    samples = catalog@samples,
    provenance = provenance
  )
}
