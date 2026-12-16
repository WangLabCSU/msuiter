# ms_ard(): the ARD engine spec (U-M2-04; M2 registry integration).
#
# MsArd is an S7 subclass of the abstract MsEngine wrapping the
# SignatureAnalyzer-semantics ARD kernel (engine/ard.rs; semantic source
# pinned at sigminer bayesianNMF.R, line-level — see the kernel module
# docs). Automatic rank determination: the kernel prunes dead components
# (beta_k > beta_cut or a zero column), so the returned k_est may be
# smaller than the requested k0 — the signature/exposure faces come back
# at k_est and `active` records the survival mask.
#
# Registration follows R/engines-nmf.R verbatim (certified row; idempotent
# helper for registry resets).
#
# Budget divergence (D13 discipline, recorded): the upstream ARD driver
# allows n.iter = 2,000,000 with tol = 1e-5; the ms_ard() default cap is
# max_iter = 2000 (reaching upstream-scale iteration counts is a workload
# decision — raise max_iter explicitly). Recorded per the Delta discipline
# (same pattern as replicates = 8).

#' MsArd: ARD engine specification
#'
#' [MsArd] is the concrete [MsEngine] spec for automatic-relevance-
#' determination NMF extraction (U-M2-04; SignatureAnalyzer semantics:
#' KL likelihood with an ARD prior on component precisions, automatic
#' rank pruning). Build one with [ms_ard()]. [format()] and [print()] show the
#' frozen hyper-parameters in one line (mirroring `MsNmf`); like every engine
#' spec, `MsArd` has no `summary()` method. Violations raise
#' `msuiter_error_engine`.
#'
#' @param name registry key; fixed to `"ard"`.
#' @param mode spec mode; fixed to `"extract"`.
#' @param params named list of hyper-parameters (empty: the ARD
#'   hyper-parameters live in the dedicated properties below).
#' @param deterministic always TRUE: the kernel is seeded and
#'   deterministic; the concrete validator rejects FALSE.
#' @param packages character vector of required R packages; none.
#' @param label human-readable engine label.
#' @param a0 ARD prior shape (upstream default 10).
#' @param b0 ARD prior rate (upstream default 5).
#' @param tol convergence tolerance on the max relative beta change
#'   (upstream default 1e-5).
#' @param max_iter single positive whole number of update iterations.
#' @param seed single whole number in `[0, 2^31 - 1]` seeding the in-house
#'   PCG64 stream of the initializer.
#'
#' @return An [MsArd] object (an [MsEngine] subclass; an S7 object) whose
#'   validated properties are the spec fields plus the ARD hyper-parameters.
#' @examples
#' MsArd()
#' ms_ard(a0 = 5L, b0 = 2L, seed = 7L)
#'
#' @export
MsArd <- S7::new_class(
  "MsArd",
  package = "msuiter",
  parent = MsEngine,
  properties = list(
    name = S7::new_property(S7::class_character, default = "ard"),
    mode = S7::new_property(S7::class_character, default = "extract"),
    params = S7::new_property(S7::class_list, default = list()),
    deterministic = S7::new_property(S7::class_logical, default = TRUE),
    packages = S7::new_property(S7::class_character, default = character(0L)),
    label = S7::new_property(
      S7::class_character,
      default = "ARD-NMF (SignatureAnalyzer semantics)"
    ),
    a0 = S7::new_property(S7::class_numeric, default = 10L),
    b0 = S7::new_property(S7::class_numeric, default = 5L),
    tol = S7::new_property(S7::class_numeric, default = 1e-5),
    max_iter = S7::new_property(S7::class_numeric, default = 2000L),
    seed = S7::new_property(S7::class_numeric, default = 1L)
  ),
  validator = function(self) msuiter_validate_ard(self)
)

msuiter_validate_ard <- function(self) {
  msuiter_validate_engine(self)
  if (!isTRUE(self@deterministic)) {
    msuiter_abort(
      "engine",
      "shipped engine specs require deterministic = TRUE",
      i = "the kernel is seeded and deterministic (thread invariant)",
      j = paste0("received: ", msuiter_quote_trunc(self@deterministic)),
      c = "use the default deterministic = TRUE"
    )
  }
  for (nm in c("a0", "b0")) {
    v <- switch(nm, a0 = self@a0, b0 = self@b0)
    if (!is.numeric(v) || length(v) != 1L || !is.finite(v) || v <= 0L) {
      msuiter_abort(
        "engine",
        sprintf("`%s` must be a single finite number > 0", nm),
        i = paste0("got: ", format(v)),
        j = paste0("the ARD prior property `", nm, "`"),
        c = "construct with ms_ard(a0 = , b0 = ) using positive values"
      )
    }
  }
  v <- self@tol
  # tol = 0 would pass the R validator but the KERNEL rejects tol <= 0
  # (upstream semantics: the relative-change criterion must be reachable);
  # align the R surface with the kernel domain (audited P2-b).
  if (!is.numeric(v) || length(v) != 1L || !is.finite(v) || v <= 0L) {
    msuiter_abort(
      "engine",
      "`tol` must be a single finite number > 0",
      i = paste0("got: ", format(v)),
      j = "the ARD convergence-tolerance property `tol`",
      c = "construct with a finite positive tolerance"
    )
  }
  v <- self@max_iter
  if (
    !is.numeric(v) ||
      length(v) != 1L ||
      !is.finite(v) ||
      v < 1L ||
      v != floor(v) ||
      v > 2L^31L - 1L
  ) {
    msuiter_abort(
      "engine",
      "`max_iter` must be a single positive whole number",
      i = paste0("got: ", format(v)),
      j = "the ARD iteration-cap property `max_iter`",
      c = "construct with a positive whole-number max_iter <= 2147483647"
    )
  }
  v <- self@seed
  if (
    !is.numeric(v) ||
      length(v) != 1L ||
      !is.finite(v) ||
      v < 0L ||
      v != floor(v) ||
      v > 2L^31L - 1L
  ) {
    msuiter_abort(
      "engine",
      "`seed` must be a single whole number in [0, 2^31 - 1]",
      i = paste0("got: ", format(v)),
      j = "the ARD initializer-seed property `seed`",
      c = "construct with a whole-number seed in range"
    )
  }
  invisible(NULL)
}

#' ms_ard(): ARD-NMF engine factory
#'
#' Build an [MsArd] spec for [ms_extract()] with method `"ard"`: KL likelihood with an
#' ARD prior over component precisions (SignatureAnalyzer semantics) and
#' automatic rank pruning — the returned fit reports `k_est <= k0` active
#' components.
#'
#' @param a0,b0 ARD prior shape and rate (upstream defaults 10 / 5).
#' @param tol convergence tolerance (max relative beta change).
#' @param max_iter iteration cap.
#' @param seed initializer seed (in-house PCG64 stream).
#'
#' @return an [MsArd] spec object.
#' @examples
#' eng <- ms_ard(a0 = 5L, b0 = 2L, seed = 7L)
#' eng
#' @export
ms_ard <- function(a0 = 10L, b0 = 5L, tol = 1e-5, max_iter = 2000L, seed = 1L) {
  MsArd(a0 = a0, b0 = b0, tol = tol, max_iter = max_iter, seed = seed)
}

# One-line print/format refinement over the MsEngine fallback: show the
# frozen hyper-parameters (print() is inherited from MsEngine and renders
# whatever format() returns).
S7::`method<-`(format, MsArd, function(x, ...) {
  det <- if (isTRUE(x@deterministic)) "deterministic" else "stochastic"
  sprintf(
    "<MsArd> %s [a0: %s, b0: %s, tol: %s] | mode: %s | %s | max_iter: %s, seed: %s",
    x@name,
    format(x@a0),
    format(x@b0),
    format(x@tol),
    x@mode,
    det,
    format(x@max_iter),
    format(x@seed)
  )
})

#' ARD extraction kernel wrapper (internal, U-M2-04 batch C).
#'
#' @param counts channel × sample count matrix (the MsCatalog slot).
#' @param k0 requested rank; the kernel may prune to k_est < k0.
#' @noRd
.ms_ard_rust <- function(counts, k0, max_iter, tol, a0, b0, seed) {
  if (!is.matrix(counts) || !is.numeric(counts)) {
    msuiter_abort(
      "input",
      "counts must be a numeric matrix",
      i = "the ARD kernel consumes the MsCatalog counts slot (transposed to t(counts) for the FFI)",
      j = paste0("received: ", class(counts)[1L]),
      c = "pass a channels x samples numeric matrix"
    )
  }
  if (
    !is.numeric(k0) ||
      length(k0) != 1L ||
      is.na(k0) ||
      k0 < 1L ||
      k0 != floor(k0)
  ) {
    msuiter_abort(
      "input",
      "`k0` must be a single positive whole number",
      i = "k0 is the number of components the ARD kernel estimates",
      j = paste0("got: ", format(k0)),
      c = "pass a whole number k0 >= 1"
    )
  }
  bound <- min(nrow(counts), ncol(counts))
  if (k0 > bound) {
    msuiter_abort(
      "input",
      sprintf("k0 must not exceed min(channels, samples) = %d", bound),
      i = "a rank-k0 ARD factorization needs k0 <= min(nrow(counts), ncol(counts))",
      j = sprintf(
        "k0 = %d, catalog has %d channels x %d samples",
        as.integer(k0),
        nrow(counts),
        ncol(counts)
      ),
      c = "choose a smaller k0, or extract from a wider catalog"
    )
  }
  .msffi_check(ms_ard_rust(
    # Layout contract (extract.rs docs): the FFI consumes t(counts) --
    # n_samples x m_channels, whose column-major flat buffer is the kernel's
    # row-major m x n V. Signatures return at m x k_est.
    counts = t(counts),
    k0 = as.integer(k0),
    max_iter = as.integer(max_iter),
    tol = as.double(tol),
    a0 = as.double(a0),
    b0 = as.double(b0),
    seed = as.integer(seed),
    n_threads = 0L
  ))
}

.ms_ard_fit_fn <- function(engine, catalog, k, ...) {
  if (!S7::S7_inherits(catalog, MsCatalog)) {
    msuiter_abort(
      "input",
      "catalog must be an MsCatalog object",
      i = "the ARD engine factorizes a channel x sample count matrix",
      j = paste0("received: ", class(catalog)[1L]),
      c = "tally variants with ms_tally() first"
    )
  }
  .ms_ard_rust(
    counts = catalog@counts,
    k0 = k,
    max_iter = engine@max_iter,
    tol = engine@tol,
    a0 = engine@a0,
    b0 = engine@b0,
    seed = engine@seed
  )
}

msuiter_register_ard_engine <- function() {
  if (exists("ard", envir = .ms_registry, inherits = FALSE)) {
    return(invisible(NULL))
  }
  register_ms_engine(
    name = "ard",
    mode = "extract",
    engine_class = MsArd,
    fit_fn = .ms_ard_fit_fn,
    packages = character(0L),
    tags = c("extract", "ard", "auto-rank"),
    engine_version = "0.0.0.9000",
    contract_version = "1",
    certified = "certified"
  )
  invisible("ard")
}

msuiter_register_ard_engine()
