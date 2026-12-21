# ms_stratify_hypermutants: GMM hypermutant stratification (U-M1c-02).
#
# Upstream rule pinned to SigProfilerExtractor master cc6bf5ef (tag v1.5.0):
# cutoff = trunc(mean + 2*sd) of the majority-cluster-pruned sample totals
# (GaussianMixture(n_components=2) labels; population mean/sd; floor at
# 100 x channels), classification = total > cutoff. See
# paper/devlog-2026-09-30-GMM-stratify-memo.qmd (source line numbers there).
#
# The FFI is wired (M2 pipeline plan slot, executed early): the MAIN path of
# ms_stratify_hypermutants() goes through ms_stratify_rust
# (src/rust/src/stratify.rs) -- the engine kernel
# (src/rust/engine/src/stats.rs) with zero semantic change. This file keeps
# the pure-R PROTOCOL TWIN as the reference implementation
# (msuiter_stratify_twin(), internal): identical EM, identical prune loop,
# and a bit-exact pure-R replication of the canonical MsRng stream (PCG64 +
# SplitMix64, 16-bit limbs on doubles -- every intermediate value stays
# below 2^53, so all limb arithmetic is exact). The KAT test pins this
# replication to the frozen rng.rs goldens; the test battery pins twin and
# FFI to identical integer outcomes (cutoff, group rosters) on the shared
# fixtures.
#
# Policy divergence (ARCHITECTURE section 5, deliberate): upstream rescales
# flagged columns down to the cutoff ("normalization"); msuiter EXCLUDES
# the flagged samples from de novo extraction and refits them afterwards
# (M2). The returned object is the decision record both stages consume.

#' MsStratification: hypermutant stratification decision
#'
#' The decision record produced by [ms_stratify_hypermutants()]: the GMM
#' cutoff in mutations per sample, the per-sample totals, the hypermutant /
#' non-hypermutant sample lists and counts, the cutoff diagnostics, and the
#' pipeline policy this decision feeds. Violations raise
#' `msuiter_error_stratify`.
#'
#' @param cutoff single whole number: the cutoff (mutations per sample).
#' @param totals named numeric vector of per-sample mutation totals.
#' @param hyper character vector: sample ids with `total > cutoff` (the
#'   samples M2 excludes from de novo extraction).
#' @param nonhyper character vector: the remaining sample ids (the de novo
#'   extraction input).
#' @param n_hyper,n_nonhyper single whole numbers: group sizes.
#' @param gmm named list of cutoff diagnostics: `retained_mean`,
#'   `retained_sd`, `retained_n`, `n_fits`, `converged` (feeds the
#'   load-distribution / cutoff plot).
#' @param policy single string: the downstream pipeline semantics this
#'   decision feeds (`"exclude_de_novo_then_refit"`; upstream rescales
#'   instead -- declared divergence, memo section 1.4).
#' @param seed single whole number: the seed behind the GMM initialization.
#'
#' @return An object of class `MsStratification` (an S7 object) whose
#'   validated properties are the cutoff, the per-sample totals, the group
#'   rosters/counts, the GMM diagnostics, the policy label and the seed.
#' @examples
#' labels <- paste0("CH", 1:3)
#' counts <- matrix(1:12, 3, 4, dimnames = list(labels, paste0("S", 1:4)))
#' counts[1, 4] <- 9500 # a hypermutated sample
#' cat1 <- ms_catalog(counts, list(name = "SYN3", labels = labels),
#'   colnames(counts), provenance = list(genome = "GRCh38"))
#' ms_stratify_hypermutants(cat1, seed = 1)
#'
#' @export
MsStratification <- S7::new_class(
  "MsStratification",
  package = "msuiter",
  properties = list(
    cutoff = S7::new_property(S7::class_numeric),
    totals = S7::new_property(S7::class_numeric),
    hyper = S7::new_property(S7::class_character),
    nonhyper = S7::new_property(S7::class_character),
    n_hyper = S7::new_property(S7::class_numeric),
    n_nonhyper = S7::new_property(S7::class_numeric),
    gmm = S7::new_property(S7::class_list),
    policy = S7::new_property(S7::class_character),
    seed = S7::new_property(S7::class_numeric)
  ),
  validator = function(self) msuiter_validate_stratification(self)
)

msuiter_validate_stratification <- function(self) {
  msuiter_check_whole_number(self@cutoff, "cutoff", "stratify")
  msuiter_check_whole_number(self@seed, "seed", "stratify")

  totals <- self@totals
  if (
    !is.numeric(totals) ||
      is.null(names(totals)) ||
      anyNA(names(totals)) ||
      !all(nzchar(names(totals)))
  ) {
    msuiter_abort(
      "stratify",
      "totals must be a named numeric vector of per-sample mutation totals",
      i = "sample names are the identity key for the two group lists",
      j = paste0(
        "received: ",
        class(totals)[1L],
        " with names present: ",
        !is.null(names(totals))
      ),
      c = "derive totals from an MsCatalog or pass named per-sample totals"
    )
  }
  if (length(totals) == 0L) {
    msuiter_abort(
      "stratify",
      "totals must contain at least one sample",
      i = "the cutoff rule is defined for non-empty cohorts",
      j = "received an empty vector",
      c = "check the catalog or totals vector"
    )
  }
  if (anyNA(totals) || !all(is.finite(totals)) || any(totals < 0L)) {
    msuiter_abort(
      "stratify",
      "totals must be finite and non-negative",
      i = "totals are mutation counts",
      j = paste0(
        "offending samples: ",
        msuiter_quote_trunc(names(totals)[
          is.na(totals) | !is.finite(totals) | totals < 0L
        ])
      ),
      c = "fix the upstream tally output"
    )
  }

  if (
    !setequal(self@hyper, names(totals)[totals > self@cutoff]) ||
      !setequal(self@nonhyper, names(totals)[totals <= self@cutoff]) ||
      length(intersect(self@hyper, self@nonhyper)) != 0L
  ) {
    msuiter_abort(
      "stratify",
      "hyper/nonhyper must partition the sample names by the strict cutoff",
      i = "classification is total > cutoff (upstream SigProfilerExtractor",
      j = paste0(
        "n_hyper = ",
        self@n_hyper,
        ", n_nonhyper = ",
        self@n_nonhyper,
        ", n_samples = ",
        length(totals)
      ),
      c = "build the object through ms_stratify_hypermutants()"
    )
  }
  msuiter_check_whole_number(self@n_hyper, "n_hyper", "stratify")
  msuiter_check_whole_number(self@n_nonhyper, "n_nonhyper", "stratify")
  if (
    self@n_hyper != length(self@hyper) ||
      self@n_nonhyper != length(self@nonhyper) ||
      self@n_hyper + self@n_nonhyper != length(totals)
  ) {
    msuiter_abort(
      "stratify",
      "group counts must agree with the group lists and the totals",
      i = "counts are derived, not asserted",
      j = paste0(
        "n_hyper = ",
        self@n_hyper,
        " vs ",
        length(self@hyper),
        "; n_nonhyper = ",
        self@n_nonhyper,
        " vs ",
        length(self@nonhyper)
      ),
      c = "build the object through ms_stratify_hypermutants()"
    )
  }

  gmm <- self@gmm
  if (
    !is.list(gmm) ||
      !setequal(
        names(gmm),
        c("retained_mean", "retained_sd", "retained_n", "n_fits", "converged")
      )
  ) {
    msuiter_abort(
      "stratify",
      "gmm must be the cutoff diagnostics list (retained_mean, retained_sd, retained_n, n_fits, converged)",
      i = "the diagnostics feed the load-distribution and cutoff plots",
      j = paste0("received fields: ", msuiter_quote_trunc(names(gmm))),
      c = "build the object through ms_stratify_hypermutants()"
    )
  }
  if (!isTRUE(self@policy == "exclude_de_novo_then_refit")) {
    msuiter_abort(
      "stratify",
      "policy must be 'exclude_de_novo_then_refit'",
      i = "msuiter diverges from upstream rescaling on purpose (ARCHITECTURE section 5)",
      j = paste0("received: ", msuiter_quote_trunc(self@policy)),
      c = "build the object through ms_stratify_hypermutants()"
    )
  }
  NULL
}

# Shared whole-number check for stratification fields. `max` bounds the
# value on the upper side when supplied (seed / manual_cutoff must fit the
# kernel's 32-bit integer domain).
msuiter_check_whole_number <- function(x, what, topic, max = NULL) {
  upper <- if (is.null(max)) {
    Inf
  } else {
    max
  }
  if (
    !is.numeric(x) ||
      length(x) != 1L ||
      is.na(x) ||
      !is.finite(x) ||
      x < 0L ||
      x > upper ||
      x != floor(x)
  ) {
    msuiter_abort(
      topic,
      sprintf("%s must be a single non-negative whole number", what),
      i = "stratification fields are integer-valued by construction",
      j = paste0("received: ", msuiter_quote_trunc(x)),
      c = if (is.null(max)) {
        sprintf("pass %s as a whole number", what)
      } else {
        sprintf("pass %s as a whole number in [0, %s]", what, upper)
      }
    )
  }
  NULL
}

# One-line print/format.
S7::`method<-`(format, MsStratification, function(x, ...) {
  line <- sprintf(
    "<MsStratification> GMM cutoff %d: %d/%d hypermutated",
    as.integer(x@cutoff),
    as.integer(x@n_hyper),
    as.integer(x@n_hyper + x@n_nonhyper)
  )
  if (x@policy == "exclude_de_novo_then_refit") {
    line <- paste0(
      line,
      "; excluded from de novo, refit pending (M2)"
    )
  }
  line
})

S7::`method<-`(print, MsStratification, function(x, ...) {
  cat(format(x, ...), "\n", sep = "")
  invisible(x)
})

# ---------------------------------------------------------------------------
# Pure-R replication of the canonical MsRng stream (PCG64 + SplitMix64).
#
# A 64-bit word is 4 limbs, a 128-bit word 8 limbs, of 16 bits each,
# little-endian, stored as doubles. Every intermediate value stays below
# 2^53 (limb products below 2^32, accumulated products below 2^35), so all
# arithmetic here is EXACT and bit-identical to the Rust kernel on any R
# build. The KAT test pins the frozen rng.rs goldens.
# ---------------------------------------------------------------------------

msuiter_pcg_layout_id <- c(0x5631L, 0x4E47L, 0x5552L, 0x4D53L) # "MSURNGV1"
msuiter_pcg_mult <- c(
  0xF645L,
  0x9FCCL,
  0xDF64L,
  0x4385L,
  0x5DA4L,
  0x1FC6L,
  0xED05L,
  0x2360L
)
msuiter_splitmix_gamma <- c(0x7C15L, 0x7F4AL, 0x79B9L, 0x9E37L) # golden ratio gamma
msuiter_mix_m1 <- c(0xE5B9L, 0x1CE4L, 0x476DL, 0xBF58L)
msuiter_mix_m2 <- c(0x11EBL, 0x1331L, 0x49BBL, 0x94D0L)

# Non-negative double (< 2^53) to a 4-limb 64-bit word.
msuiter_lim_u64 <- function(v) {
  c(
    v %% 65536L,
    (v %/% 65536L) %% 65536L,
    (v %/% 4294967296) %% 65536L,
    (v %/% 281474976710656) %% 65536L
  )
}

msuiter_lim_add <- function(a, b) {
  nl <- length(a)
  out <- numeric(nl)
  carry <- 0L
  for (i in seq_len(nl)) {
    v <- a[i] + b[i] + carry
    out[i] <- v %% 65536L
    carry <- v %/% 65536L
  }
  out # final carry dropped: mod 2^(16*nl)
}

msuiter_lim_mul <- function(a, b) {
  nl <- length(a)
  acc <- numeric(2L * nl)
  for (i in seq_len(nl)) {
    ai <- a[i]
    if (ai == 0L) {
      next
    }
    for (j in seq_len(nl)) {
      acc[i + j - 1L] <- acc[i + j - 1L] + ai * b[j]
    }
  }
  out <- numeric(nl)
  carry <- 0L
  for (k in seq_len(nl)) {
    v <- acc[k] + carry
    out[k] <- v %% 65536L
    carry <- v %/% 65536L
  }
  out # mod 2^(16*nl)
}

msuiter_lim_xor <- function(a, b) {
  as.numeric(bitwXor(as.integer(a), as.integer(b)))
}

msuiter_lim_or <- function(a, b) {
  as.numeric(bitwOr(as.integer(a), as.integer(b)))
}

msuiter_lim_shr <- function(a, s) {
  nl <- length(a)
  full <- as.integer(s %/% 16L)
  rem <- s %% 16L
  out <- numeric(nl)
  if (full >= nl) {
    return(out)
  }
  for (i in seq_len(nl - full)) {
    src <- i + full
    lo <- a[src] %/% 2L^rem
    hi <- if (src < nl) (a[src + 1L] %% 2L^rem) * 2L^(16L - rem) else 0L
    out[i] <- lo + hi
  }
  out
}

msuiter_lim_shl <- function(a, s) {
  nl <- length(a)
  full <- as.integer(s %/% 16L)
  rem <- s %% 16L
  out <- numeric(nl)
  if (full >= nl) {
    return(out)
  }
  carry <- 0L
  for (i in seq_len(nl - full)) {
    v <- a[i] * 2L^rem + carry
    out[i + full] <- v %% 65536L
    carry <- v %/% 65536L
  }
  out
}

# SplitMix64 finalizer (rng.rs mix64).
msuiter_mix64 <- function(z) {
  x <- msuiter_lim_xor(z, msuiter_lim_shr(z, 30L))
  x <- msuiter_lim_mul(x, msuiter_mix_m1)
  x <- msuiter_lim_xor(x, msuiter_lim_shr(x, 27L))
  x <- msuiter_lim_mul(x, msuiter_mix_m2)
  msuiter_lim_xor(x, msuiter_lim_shr(x, 31L))
}

# Canonical stream layout v1 (rng.rs from_stream): returns an ENVIRONMENT
# holding state + inc. R is pass-by-value for lists, so the generator must
# live in an environment for successive next_u64 calls to advance one
# shared state (the R mirror of the Rust `&mut MsRng`).
msuiter_pcg_from_stream <- function(
  master_seed,
  replicate = 0L,
  rank = 0L,
  fold = 0L
) {
  h <- msuiter_mix64(msuiter_pcg_layout_id)
  h <- msuiter_mix64(msuiter_lim_xor(h, msuiter_lim_u64(master_seed)))
  h <- msuiter_mix64(msuiter_lim_xor(h, msuiter_lim_u64(replicate)))
  h <- msuiter_mix64(msuiter_lim_xor(h, msuiter_lim_u64(rank)))
  h <- msuiter_mix64(msuiter_lim_xor(h, msuiter_lim_u64(fold)))

  sm1 <- msuiter_lim_add(h, msuiter_splitmix_gamma)
  initstate <- msuiter_mix64(sm1)
  sm2 <- msuiter_lim_add(sm1, msuiter_splitmix_gamma)
  initseq <- msuiter_mix64(sm2)

  # inc = (initseq << 1) | 1 as a 128-bit word: the shift must run on the
  # zero-extended word so the carry out of bit 63 lands in bit 64 (the
  # Rust kernel shifts in u128).
  inc <- msuiter_lim_shl(c(initseq, 0L, 0L, 0L, 0L), 1L)
  inc[1L] <- msuiter_lim_or(inc[1L], 1L) # odd -> distinct LCG subsequence

  state <- rep(0, 8) # pcg_basic seeding: two forced LCG steps
  state <- msuiter_lim_add(msuiter_lim_mul(state, msuiter_pcg_mult), inc)
  state <- msuiter_lim_add(state, c(initstate, 0L, 0L, 0L, 0L))
  state <- msuiter_lim_add(msuiter_lim_mul(state, msuiter_pcg_mult), inc)

  rng <- new.env(parent = emptyenv())
  rng$state <- state
  rng$inc <- inc
  rng
}

msuiter_pcg_lcg_step <- function(state, inc) {
  msuiter_lim_add(msuiter_lim_mul(state, msuiter_pcg_mult), inc)
}

msuiter_pcg_next_u64 <- function(rng) {
  rng$state <- msuiter_pcg_lcg_step(rng$state, rng$inc)
  st <- rng$state
  rot <- msuiter_lim_shr(st, 122L)[1L] # top 6 bits of the post-step state
  hi <- msuiter_lim_shr(st, 64L)[1L:4L]
  lo <- st[1L:4L]
  xsl <- msuiter_lim_xor(hi, lo)
  if (rot == 0L) {
    return(xsl)
  }
  msuiter_lim_or(msuiter_lim_shr(xsl, rot), msuiter_lim_shl(xsl, 64L - rot))
}

# Exact value of (64-bit word mod n) for small n: high-to-low limb fold;
# every intermediate stays below n * 2^16.
msuiter_lim_mod <- function(word, n) {
  r <- 0L
  for (limb in rev(word)) {
    r <- (r * 65536L + limb) %% n
  }
  r
}

# First `n` words of a stream as hex strings (test/diagnostic helper).
msuiter_rng_words_hex <- function(
  master_seed,
  n,
  replicate = 0L,
  rank = 0L,
  fold = 0L
) {
  rng <- msuiter_pcg_from_stream(master_seed, replicate, rank, fold)
  vapply(
    seq_len(n),
    function(i) {
      w <- msuiter_pcg_next_u64(rng)
      paste(sprintf("%04x", rev(w)), collapse = "")
    },
    character(1L)
  )
}

# ---------------------------------------------------------------------------
# Protocol twin of engine::stats (same EM, same prune loop, same frozen
# constants; operation order mirrors the Rust code line by line).
# ---------------------------------------------------------------------------

msuiter_gmm_var_reg <- 1e-6
msuiter_gmm_tol <- 1e-8
msuiter_gmm_max_iter <- 200L

msuiter_log_normal_pdf <- function(x, mean, var) {
  -0.5 * (log(2L * pi) + log(var) + (x - mean) * (x - mean) / var)
}

# Sequential left-to-right float64 accumulation lives in the `classes` section
# (R/classes-utils.R): it has callers in two sections, so it is defined there
# rather than duplicated here (ARCHITECTURE 3.1).

msuiter_population_mean_sd <- function(values) {
  n <- length(values)
  mean <- msuiter_seq_sum(values) / n
  var <- 0L
  for (v in values) {
    var <- var + (v - mean) * (v - mean)
  }
  var <- var / n
  c(mean, sqrt(var))
}

# Canonicalize a fitted mixture to ascending means and compute hard labels
# and the mean log-likelihood under that canonical model. Mirror of
# stats::canonical_model_and_labels: labels use the posterior argmax with
# exact ties (>= 0.5) assigned to canonical component 1 (the lower-mean
# component), so canonicalization must run BEFORE labeling (the earlier
# form labeled first and then flipped labels via `3L - labels`, which broke
# the exact-tie rule at the 0.5 boundary).
msuiter_gmm_canonical_model_and_labels <- function(x, means, vars, weights) {
  if (means[1L] > means[2L]) {
    means <- rev(means)
    vars <- rev(vars)
    weights <- rev(weights)
  }
  n <- length(x)
  labels <- integer(n)
  ll_sum <- 0L
  for (k in seq_len(n)) {
    l0 <- msuiter_log_normal_pdf(x[k], means[1L], vars[1L])
    l1 <- msuiter_log_normal_pdf(x[k], means[2L], vars[2L])
    top <- max(l0, l1)
    mix <- top + log(weights[1L] * exp(l0 - top) + weights[2L] * exp(l1 - top))
    ll_sum <- ll_sum + mix
    labels[k] <- if (weights[1L] * exp(l0 - mix) >= 0.5) 1L else 2L
  }
  list(
    means = means,
    vars = vars,
    weights = weights,
    labels = labels,
    mean_loglik = ll_sum / n
  )
}

# 1-D two-component EM, seeded via the MsRng stream. Mirrors
# stats::fit_gmm1d_with_rng (canonical components 1 = low, 2 = high).
# Known divergences from the Rust kernel (kept for golden stability):
# - no max_iter == 0 rejection (Rust raises an "argument" error);
# - no post-fit finite-model "na" check (Rust's ensure_finite_model);
# - base log/exp in the E step vs Rust det_ln/det_exp.
msuiter_gmm_fit_1d <- function(
  x,
  rng,
  max_iter = msuiter_gmm_max_iter,
  tol = msuiter_gmm_tol
) {
  n <- length(x)
  ia <- as.integer(msuiter_lim_mod(msuiter_pcg_next_u64(rng), n)) + 1L
  ib <- 1L
  best <- -1L
  for (j in seq_len(n)) {
    d <- abs(x[j] - x[ia])
    if (d > best) {
      best <- d
      ib <- j
    }
  }
  if (ib == ia) {
    ib <- (ia %% n) + 1L
  }
  lo <- min(x[ia], x[ib])
  hi <- max(x[ia], x[ib])
  pop_sd <- msuiter_population_mean_sd(x)[2L]
  pop_var <- pop_sd * pop_sd + msuiter_gmm_var_reg
  means <- c(lo, hi)
  vars <- c(pop_var, pop_var)
  weights <- c(0.5, 0.5)

  resp <- numeric(n)
  prev_ll <- -Inf
  converged <- FALSE
  n_iter <- 0L
  for (it in seq_len(max_iter)) {
    ll_sum <- 0L
    for (k in seq_len(n)) {
      l0 <- msuiter_log_normal_pdf(x[k], means[1L], vars[1L])
      l1 <- msuiter_log_normal_pdf(x[k], means[2L], vars[2L])
      top <- max(l0, l1)
      mix <- top +
        log(weights[1L] * exp(l0 - top) + weights[2L] * exp(l1 - top))
      ll_sum <- ll_sum + mix
      # Clamp into [0, 1] (mirror of stats.rs): rounding can push the raw
      # responsibility a few ulp past 1, and r1 = 1 - r0 < 0 would drive a
      # collapsed component's variance below zero (log(var) -> NaN).
      resp[k] <- min(1L, max(0L, weights[1L] * exp(l0 - mix)))
    }
    ll <- ll_sum / n
    if (it > 1L && abs(ll - prev_ll) < tol) {
      converged <- TRUE
      n_iter <- it - 1L
      break
    }
    prev_ll <- ll

    r0_sum <- 0L
    m0_num <- 0L
    m1_num <- 0L
    for (k in seq_len(n)) {
      r0 <- resp[k]
      r1 <- 1L - r0
      r0_sum <- r0_sum + r0
      m0_num <- m0_num + r0 * x[k]
      m1_num <- m1_num + r1 * x[k]
    }
    r1_sum <- n - r0_sum
    n0 <- if (r0_sum > 0L) r0_sum else 1L
    n1 <- if (r1_sum > 0L) r1_sum else 1L
    new_means <- c(
      if (r0_sum > 0L) m0_num / n0 else means[1L],
      if (r1_sum > 0L) m1_num / n1 else means[2L]
    )
    v0_num <- 0L
    v1_num <- 0L
    for (k in seq_len(n)) {
      r0 <- resp[k]
      v0_num <- v0_num + r0 * (x[k] - new_means[1L]) * (x[k] - new_means[1L])
      v1_num <- v1_num +
        (1L - r0) * (x[k] - new_means[2L]) * (x[k] - new_means[2L])
    }
    new_vars <- c(
      if (r0_sum > 0L) v0_num / n0 + msuiter_gmm_var_reg else vars[1L],
      if (r1_sum > 0L) v1_num / n1 + msuiter_gmm_var_reg else vars[2L]
    )
    means <- new_means
    vars <- new_vars
    weights <- c(r0_sum / n, r1_sum / n)
    n_iter <- it
  }

  model <- msuiter_gmm_canonical_model_and_labels(x, means, vars, weights)

  list(
    means = model$means,
    vars = model$vars,
    weights = model$weights,
    labels = model$labels,
    mean_loglik = model$mean_loglik,
    converged = converged,
    n_iter = n_iter
  )
}

# The frozen SigProfiler cutoff rule (memo section 1.3), protocol twin of
# stats::normalization_cutoff.
msuiter_normalization_cutoff <- function(totals, manual_cutoff, seed) {
  values <- as.numeric(totals)
  rng <- msuiter_pcg_from_stream(seed)
  n_fits <- 0L
  converged <- TRUE
  repeat {
    if (length(values) < 2L) {
      break
    }
    fit <- tryCatch(
      msuiter_gmm_fit_1d(values, rng),
      error = function(e) NULL
    )
    if (is.null(fit)) {
      converged <- FALSE
      break
    }
    n_fits <- n_fits + 1L
    converged <- converged && isTRUE(fit$converged)
    c1 <- sum(fit$labels == 1L)
    c2 <- length(values) - c1
    if (c1 == 0L || c2 == 0L) {
      break
    }
    bigger <- if (c1 >= c2) 1L else 2L # first-max tie-break, ascending labels
    smaller <- 3L - bigger
    stat_big <- msuiter_subset_mean_sd(values, fit$labels, bigger)
    mean_small <- msuiter_subset_mean_sd(values, fit$labels, smaller)[1L]
    if (abs(stat_big[1L] - mean_small) < 4L * stat_big[2L]) {
      break
    }
    values <- values[fit$labels == bigger]
  }
  stat <- msuiter_population_mean_sd(values)
  cutoff <- trunc(max(0L, stat[1L] + 2L * stat[2L]))
  if (cutoff < manual_cutoff) {
    cutoff <- manual_cutoff
  }
  list(
    cutoff = cutoff,
    retained_n = length(values),
    retained_mean = stat[1L],
    retained_sd = stat[2L],
    n_fits = n_fits,
    converged = converged
  )
}

msuiter_subset_mean_sd <- function(values, labels, label) {
  keep <- which(labels == label)
  if (length(keep) == 0L) {
    return(c(0L, 0L))
  }
  msuiter_population_mean_sd(values[keep])
}

# Reference implementation (kept for testing, internal/noRd): the full
# stratification decision in EXACTLY the wire shape of ms_stratify_rust --
# cutoff (integer-valued double), 0-based ascending hypermutant indices,
# n_hypermutants, and the cluster_stats diagnostics list. The test battery
# pins this twin and the FFI to identical() integer outcomes on the shared
# fixtures; only retained_mean/retained_sd may drift across libm
# implementations (the twin and the kernel share the operation order, so
# they are bit-identical on any single platform).
msuiter_stratify_twin <- function(totals, manual_cutoff = 0L, seed = 1L) {
  fit <- msuiter_normalization_cutoff(totals, manual_cutoff, seed)
  idx <- which(totals > fit$cutoff) - 1L
  list(
    cutoff = as.numeric(fit$cutoff),
    hypermutant_idx = as.integer(idx),
    n_hypermutants = as.numeric(length(idx)),
    cluster_stats = list(
      retained_mean = fit$retained_mean,
      retained_sd = fit$retained_sd,
      retained_n = as.numeric(fit$retained_n),
      n_fits = as.numeric(fit$n_fits),
      converged = isTRUE(fit$converged)
    )
  )
}

# ---------------------------------------------------------------------------
# FFI wrapper over ms_stratify_rust (the kernel face). Same layering as the
# other kernels (R/ffi-probes.R helpers): .ms_validate_matrix is the anyNA /
# REALSXP first layer (contract 3), the whole-number checks are the
# parameter discipline (msuiter_error_input), and kernel errors surface as
# msuiter_error_rust conditions through .msffi_check(). Layout: the m x n
# counts matrix crosses AS-IS (column-major, no transposition -- the kernel
# sums columns; see vignettes/articles/ffi-surface.qmd, ms_stratify_rust row).
# ---------------------------------------------------------------------------

#' Stratification decision over the FFI (M2 wiring of U-M1c-02).
#'
#' Internal wrapper over the Rust kernel: the frozen SigProfiler cutoff rule
#' on the per-sample totals (column sums of `counts`) plus the
#' strictly-greater classification. Returns the same wire shape the pure-R
#' twin (`msuiter_stratify_twin`) reproduces.
#'
#' @param counts channels x samples double matrix (no NA/NaN; cells must be
#'   non-negative integer-valued counts).
#' @param manual_cutoff,seed Whole numbers (resolved and validated by the
#'   caller `ms_stratify_hypermutants()`, re-checked here as the FFI first
#'   layer).
#' @param threads NULL or a single non-negative integer pool size
#'   (`.ms_resolve_threads()`); the cutoff rule is a fixed-order sequential
#'   computation, so the resolved value only feeds the FFI surface contract.
#' @return Named list: `cutoff` (integer-valued double), `hypermutant_idx`
#'   (0-based ascending integer indices), `n_hypermutants`, `cluster_stats`
#'   (list: retained_mean, retained_sd, retained_n, n_fits, converged).
#' @keywords internal
#' @noRd
.ms_stratify_rust <- function(counts, manual_cutoff, seed, threads = NULL) {
  counts <- .ms_validate_matrix(counts, "counts")
  msuiter_check_whole_number(
    manual_cutoff,
    "manual_cutoff",
    "input",
    max = .Machine$integer.max
  )
  msuiter_check_whole_number(
    seed,
    "seed",
    "input",
    max = .Machine$integer.max
  )
  n_threads <- .ms_resolve_threads(threads)
  .msffi_check(ms_stratify_rust(
    counts,
    as.numeric(manual_cutoff),
    as.numeric(seed),
    n_threads
  ))
}

# ---------------------------------------------------------------------------
# User API
# ---------------------------------------------------------------------------

#' Stratify hypermutated samples with the SigProfiler GMM cutoff
#'
#' Applies the frozen SigProfilerExtractor hypermutant rule
#' (`paper/devlog-2026-09-30-GMM-stratify-memo.qmd`): a k = 2 Gaussian
#' mixture on the raw per-sample mutation totals (no log transform), an
#' iterative majority-cluster prune until the cluster means differ by less
#' than 4 standard deviations, then `cutoff = trunc(mean + 2 sd)` of the
#' retained bulk, floored at `manual_cutoff` (default 100 x channels,
#' matching the upstream call site). A sample is hypermutated iff its total
#' is strictly greater than the cutoff.
#'
#' msuiter's pipeline policy diverges deliberately from upstream's
#' rescaling: the flagged samples are **excluded from de novo extraction**
#' and refitted afterwards (M2; ARCHITECTURE section 5). This function
#' returns the decision record; the extraction pipeline consumes it.
#'
#' @param catalog an [MsCatalog] (totals are the catalog column sums) or a
#'   named numeric vector of per-sample mutation totals.
#' @param manual_cutoff single whole number: the floor applied to the
#'   derived cutoff. Defaults to `100 * nrow(counts)` for an [MsCatalog]
#'   (the upstream call-site convention; 9600 for SBS96) and to 0 for a
#'   totals vector.
#' @param seed single non-negative whole number seeding the GMM
#'   initialization stream (canonical MsRng layout; same input and seed
#'   give identical results).
#'
#' @return An [MsStratification] object.
#' @examples
#' labels <- paste0("CH", 1:3)
#' counts <- matrix(1:12, 3, 4, dimnames = list(labels, paste0("S", 1:4)))
#' counts[1, 4] <- 9500 # a hypermutated sample
#' cat1 <- ms_catalog(counts, list(name = "SYN3", labels = labels),
#'   colnames(counts), provenance = list(genome = "GRCh38"))
#' ms_stratify_hypermutants(cat1, seed = 1)
#' @export
ms_stratify_hypermutants <- function(catalog, manual_cutoff = NULL, seed = 1L) {
  msuiter_check_whole_number(
    seed,
    "seed",
    "input",
    max = .Machine$integer.max
  )
  if (!is.null(manual_cutoff)) {
    msuiter_check_whole_number(
      manual_cutoff,
      "manual_cutoff",
      "input",
      max = .Machine$integer.max
    )
  }

  if (S7::S7_inherits(catalog, MsCatalog)) {
    counts <- catalog@counts
    if (ncol(counts) == 0L) {
      msuiter_abort(
        "input",
        "the catalog has no samples to stratify",
        i = "stratification needs at least one sample column",
        j = "received a channels x 0 catalog",
        c = "tally variants into the catalog first"
      )
    }
    # Integer-valued count columns: the column sums are exact in any
    # accumulation order, so colSums matches the kernel's sequential sums
    # (the kernel re-derives the same totals on its side of the boundary).
    totals <- colSums(counts)
    if (is.null(manual_cutoff)) {
      manual_cutoff <- 100L * nrow(counts)
    }
    ffi_counts <- counts
  } else if (is.numeric(catalog) && !is.null(names(catalog))) {
    totals <- catalog
    if (is.null(manual_cutoff)) {
      manual_cutoff <- 0L
    }
    # The totals path crosses the FFI as a 1 x n matrix: one "channel",
    # every sample its own column, so the kernel column sums reproduce the
    # totals bit for bit.
    ffi_counts <- matrix(totals, nrow = 1L)
  } else {
    msuiter_abort(
      "input",
      "catalog must be an MsCatalog or a named numeric vector of per-sample totals",
      i = "the stratifier consumes tallied catalogs (or bare totals for diagnostics)",
      j = paste0("received: ", class(catalog)[1L]),
      c = "tally variants with ms_tally() first, or pass named totals"
    )
  }

  # Upfront hygiene (before any computation; the S7 validator alone would
  # only fire at construction, after the kernel has already run):
  # totals must be finite, non-negative, and uniquely named.
  if (length(totals) == 0L) {
    msuiter_abort(
      "input",
      "totals must contain at least one sample",
      i = "the cutoff rule is defined for non-empty cohorts",
      j = "received an empty vector",
      c = "check the catalog or totals vector"
    )
  }
  if (anyNA(totals) || !all(is.finite(totals)) || any(totals < 0L)) {
    msuiter_abort(
      "input",
      "totals must be finite and non-negative mutation counts",
      i = "the cutoff rule consumes raw per-sample totals",
      j = paste0(
        "offending samples: ",
        msuiter_quote_trunc(names(totals)[
          is.na(totals) | !is.finite(totals) | totals < 0L
        ])
      ),
      c = "fix the upstream tally output"
    )
  }
  if (
    anyDuplicated(names(totals)) != 0L ||
      anyNA(names(totals)) ||
      !all(nzchar(names(totals)))
  ) {
    msuiter_abort(
      "input",
      "totals must carry unique, non-empty sample names",
      i = "sample names are the identity key for the two group lists",
      j = paste0(
        "n = ",
        length(totals),
        " totals, ",
        anyDuplicated(names(totals)),
        " duplicated"
      ),
      c = "name each sample uniquely before stratifying"
    )
  }

  # Main path: the Rust kernel (engine::stats semantics, zero change). The
  # pure-R twin (msuiter_stratify_twin) stays as the reference
  # implementation; the test battery pins the two to identical integer
  # outcomes.
  res <- .ms_stratify_rust(ffi_counts, manual_cutoff, seed)

  # 0-based kernel indices -> 1-based sample names. An empty idx1 selects
  # nothing and removes nothing (R treats a length-0 subscript as
  # positive-empty, so the two branches are explicit).
  idx1 <- as.integer(res$hypermutant_idx) + 1L
  hyper <- names(totals)[idx1]
  nonhyper <- if (length(idx1) > 0L) names(totals)[-idx1] else names(totals)

  MsStratification(
    cutoff = res$cutoff,
    totals = totals,
    hyper = hyper,
    nonhyper = nonhyper,
    n_hyper = as.numeric(res$n_hypermutants),
    n_nonhyper = as.numeric(length(totals) - res$n_hypermutants),
    gmm = list(
      retained_mean = res$cluster_stats$retained_mean,
      retained_sd = res$cluster_stats$retained_sd,
      retained_n = as.numeric(res$cluster_stats$retained_n),
      n_fits = as.numeric(res$cluster_stats$n_fits),
      converged = res$cluster_stats$converged
    ),
    policy = "exclude_de_novo_then_refit",
    seed = seed
  )
}
