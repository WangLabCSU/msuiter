# ms_sparse(): penalized sparse NMF engine specs (U-M2-05; M2 registry
# integration).
#
# MsSparse wraps the engine/sparse.rs kernels: "volume" = KL + lambda *
# log-det volume regularization on W (Leplat-Gillis-Ang; mvnmf.py, MIT)
# and "l1" = KL + lambda * sum(H) + mu * sum(W) (Hoyer/Cichocki KL-L1L1
# MU; SparseSignatures itself is least-squares + LASSO — attribution
# erratum in engine/sparse.rs).
# The l1 variant needs BOTH penalties: with mu = 0 the exposure scale is
# absorbed into W and the sparsity degenerates (documented derivation in
# the kernel module docs).
#
# Registration follows R/engines-nmf.R verbatim (certified row; idempotent
# helper for registry resets).

#' MsSparse: penalized sparse NMF engine specification
#'
#' [MsSparse] is the concrete [MsEngine] spec for penalized sparse NMF
#' extraction (U-M2-05): `"volume"` = KL likelihood with a log-det volume
#' regularizer on W (Leplat-Gillis-Ang), `"l1"` = KL with L1 penalties on
#' both factors (Hoyer/Cichocki KL-L1L1 MU; SparseSignatures itself is
#' least-squares + LASSO — attribution erratum in engine/sparse.rs).
#' The `"l1"` variant needs both penalties: with `mu = 0` the exposure scale
#' is absorbed into W and the sparsity degenerates. Build one with
#' [ms_sparse()]. [format()] and [print()] show the frozen hyper-parameters in
#' one line (mirroring `MsNmf`); like every engine spec, `MsSparse` has no
#' `summary()` method. Violations raise `msuiter_error_engine`.
#'
#' @param name registry key; fixed to `"sparse"`.
#' @param mode spec mode; fixed to `"extract"`.
#' @param params named list of hyper-parameters (empty: the sparse
#'   hyper-parameters live in the dedicated properties below).
#' @param deterministic always TRUE: the kernel is seeded and
#'   deterministic; the concrete validator rejects FALSE.
#' @param packages character vector of required R packages; none.
#' @param label human-readable engine label.
#' @param variant `"volume"` or `"l1"`.
#' @param lambda penalty on the signatures (volume strength / H-row L1).
#' @param mu W-column L1 penalty (l1 variant only; must be > 0 there —
#'   mu = 0 degenerates the exposure scale).
#' @param delta volume regularizer ridge (volume variant only; 0 picks the
#'   kernel default 1).
#' @param tol convergence tolerance on the relative objective change.
#' @param max_iter single positive whole number of update iterations.
#' @param seed single whole number in `[0, 2^31 - 1]`.
#'
#' @return An [MsSparse] object (an [MsEngine] subclass; an S7 object) whose
#'   validated properties are the spec fields plus the sparse hyper-parameters.
#' @examples
#' MsSparse()
#' ms_sparse(variant = "l1", lambda = 0.1, mu = 0.1)
#'
#' @export
MsSparse <- S7::new_class(
  "MsSparse",
  package = "msuiter",
  parent = MsEngine,
  properties = list(
    name = S7::new_property(S7::class_character, default = "sparse"),
    mode = S7::new_property(S7::class_character, default = "extract"),
    params = S7::new_property(S7::class_list, default = list()),
    deterministic = S7::new_property(S7::class_logical, default = TRUE),
    packages = S7::new_property(S7::class_character, default = character(0L)),
    label = S7::new_property(
      S7::class_character,
      default = "penalized sparse NMF"
    ),
    variant = S7::new_property(S7::class_character, default = "volume"),
    lambda = S7::new_property(S7::class_numeric, default = 0L),
    mu = S7::new_property(S7::class_numeric, default = 0L),
    delta = S7::new_property(S7::class_numeric, default = 0L),
    tol = S7::new_property(S7::class_numeric, default = 1e-7),
    max_iter = S7::new_property(S7::class_numeric, default = 2000L),
    seed = S7::new_property(S7::class_numeric, default = 1L)
  ),
  validator = function(self) msuiter_validate_sparse(self)
)

msuiter_validate_sparse <- function(self) {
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
  if (!self@variant %in% c("volume", "l1")) {
    msuiter_abort(
      "engine",
      '`variant` must be "volume" or "l1"',
      i = paste0("got: ", self@variant),
      j = "the MsSparse variant property",
      c = "construct with ms_sparse(variant = ...)"
    )
  }
  for (nm in c("lambda", "mu", "delta", "tol")) {
    v <- switch(
      nm,
      lambda = self@lambda,
      mu = self@mu,
      delta = self@delta,
      tol = self@tol
    )
    if (!is.numeric(v) || length(v) != 1L || !is.finite(v) || v < 0L) {
      msuiter_abort(
        "engine",
        sprintf("`%s` must be a single finite number >= 0", nm),
        i = paste0("got: ", format(v)),
        j = paste0("the sparse penalty/tolerance property `", nm, "`"),
        c = "construct with ms_sparse(...) using non-negative values"
      )
    }
  }
  if (self@variant == "l1" && self@mu <= 0L) {
    msuiter_abort(
      "engine",
      "the l1 variant requires mu > 0 (mu = 0 degenerates the exposure scale)",
      i = paste0("got mu: ", format(self@mu)),
      j = "the MsSparse l1-variant `mu` property",
      c = "use the volume variant for a single-penalty form"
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
      j = "the sparse iteration-cap property `max_iter`",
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
      j = "the sparse initializer-seed property `seed`",
      c = "construct with a whole-number seed in range"
    )
  }
  invisible(NULL)
}

#' ms_sparse(): penalized sparse NMF engine factory
#'
#' Build an [MsSparse] spec for [ms_extract()] with method `"sparse"`.
#'
#' @param variant `"volume"` (KL + log-det volume regularizer on W;
#'   default) or `"l1"` (KL + L1 penalties on both factors).
#' @param lambda signatures penalty (volume strength / H-row L1).
#' @param mu W-column L1 penalty (l1 variant; must be > 0).
#' @param delta volume ridge (volume variant; 0 = kernel default 1).
#' @param tol convergence tolerance (relative objective change).
#' @param max_iter iteration cap.
#' @param seed initializer seed (in-house PCG64 stream).
#'
#' @return an [MsSparse] spec object.
#' @examples
#' ms_sparse(variant = "l1", lambda = 0.1, mu = 0.1)
#' @export
ms_sparse <- function(
  variant = "volume",
  lambda = 0L,
  mu = 0L,
  delta = 0L,
  tol = 1e-7,
  max_iter = 2000L,
  seed = 1L
) {
  # No match.arg(): an invalid variant must surface as msuiter_error_engine
  # (the class validator), not base R's selection error (error protocol,
  # ARCHITECTURE section 3.5).
  MsSparse(
    variant = variant,
    lambda = lambda,
    mu = mu,
    delta = delta,
    tol = tol,
    max_iter = max_iter,
    seed = seed
  )
}

# One-line print/format refinement over the MsEngine fallback: show the
# frozen hyper-parameters (print() is inherited from MsEngine and renders
# whatever format() returns).
S7::`method<-`(format, MsSparse, function(x, ...) {
  det <- if (isTRUE(x@deterministic)) "deterministic" else "stochastic"
  sprintf(
    "<MsSparse> %s [%s, lambda: %s, mu: %s, delta: %s, tol: %s] | mode: %s | %s | max_iter: %s, seed: %s",
    x@name,
    x@variant,
    format(x@lambda),
    format(x@mu),
    format(x@delta),
    format(x@tol),
    x@mode,
    det,
    format(x@max_iter),
    format(x@seed)
  )
})

#' Sparse extraction kernel wrapper (internal, U-M2-05 batch C).
#'
#' @param counts channel × sample count matrix (the MsCatalog slot).
#' @param k requested rank.
#' @noRd
.ms_sparse_rust <- function(
  counts,
  k,
  max_iter,
  variant,
  lambda,
  mu,
  delta,
  tol,
  seed
) {
  if (!is.matrix(counts) || !is.numeric(counts)) {
    msuiter_abort(
      "input",
      "counts must be a numeric matrix",
      i = "the sparse kernel consumes the MsCatalog counts slot (transposed to t(counts) for the FFI)",
      j = paste0("received: ", class(counts)[1L]),
      c = "pass a channels x samples numeric matrix"
    )
  }
  if (
    !is.numeric(k) || length(k) != 1L || is.na(k) || k < 1L || k != floor(k)
  ) {
    msuiter_abort(
      "input",
      "`k` must be a single positive whole number",
      i = "k is the number of components the sparse kernel estimates",
      j = paste0("got: ", format(k)),
      c = "pass a whole number k >= 1"
    )
  }
  bound <- min(nrow(counts), ncol(counts))
  if (k > bound) {
    msuiter_abort(
      "input",
      sprintf("k must not exceed min(channels, samples) = %d", bound),
      i = "a rank-k sparse factorization needs k <= min(nrow(counts), ncol(counts))",
      j = sprintf(
        "k = %d, catalog has %d channels x %d samples",
        as.integer(k),
        nrow(counts),
        ncol(counts)
      ),
      c = "choose a smaller k, or extract from a wider catalog"
    )
  }
  .msffi_check(ms_sparse_rust(
    # Layout contract (extract.rs docs): the FFI consumes t(counts) --
    # n_samples x m_channels, whose column-major flat buffer is the kernel's
    # row-major m x n V. Signatures return at m x k.
    counts = t(counts),
    k = as.integer(k),
    max_iter = as.integer(max_iter),
    variant = variant,
    lambda = as.double(lambda),
    mu = as.double(mu),
    delta = as.double(delta),
    tol = as.double(tol),
    seed = as.integer(seed),
    n_threads = 0L
  ))
}

.ms_sparse_fit_fn <- function(engine, catalog, k, ...) {
  if (!S7::S7_inherits(catalog, MsCatalog)) {
    msuiter_abort(
      "input",
      "catalog must be an MsCatalog object",
      i = "the sparse engine factorizes a channel x sample count matrix",
      j = paste0("received: ", class(catalog)[1L]),
      c = "tally variants with ms_tally() first"
    )
  }
  .ms_sparse_rust(
    counts = catalog@counts,
    k = k,
    max_iter = engine@max_iter,
    variant = engine@variant,
    lambda = engine@lambda,
    mu = engine@mu,
    delta = engine@delta,
    tol = engine@tol,
    seed = engine@seed
  )
}

msuiter_register_sparse_engine <- function() {
  if (exists("sparse", envir = .ms_registry, inherits = FALSE)) {
    return(invisible(NULL))
  }
  register_ms_engine(
    name = "sparse",
    mode = "extract",
    engine_class = MsSparse,
    fit_fn = .ms_sparse_fit_fn,
    packages = character(0L),
    tags = c("extract", "sparse", "volume", "l1"),
    engine_version = "0.0.0.9000",
    contract_version = "1",
    certified = "certified"
  )
  invisible("sparse")
}

msuiter_register_sparse_engine()
