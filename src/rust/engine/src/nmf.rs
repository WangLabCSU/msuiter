//! KL (β=1) and EU (β=2) non-negative matrix factorization via multiplicative
//! updates (MM-MU) — the SigProfiler/MutationalPatterns gold-standard
//! extraction kernel (U-M1s-02; `vignettes/articles/architecture.qmd` §2 `engine/nmf.rs`,
//! decision D6).
//!
//! # Model and notation
//!
//! `V ∈ R_+^{m×n}` (m channels × n samples) is approximated as `V ≈ W H`
//! with `W ∈ R_+^{m×k}` the signature matrix and `H ∈ R_+^{k×n}` the
//! exposure matrix. All matrices are plain `Vec<f64>` in **row-major**
//! order: `V[i*n + j]`, `W[i*k + s]`, `H[s*n + j]`.
//!
//! # Update equations (audit semantics, `paper/research-01-extraction-methods.qmd` §10 a/f)
//!
//! Both kernels are block-coordinate **majorization–minimization** (MM):
//! each step replaces one factor by an elementwise multiplicative update
//! that never increases the objective (Lee & Seung 2001 for β ∈ {1, 2};
//! the unified β-divergence form is Févotte & Idier 2011, Marmin et al.
//! 2023). The implemented equations are verbatim the audited ones:
//!
//! KL (β = 1, generalized KL divergence `D(V‖WH) = Σ [V·ln(V/(WH)) − V + WH]`):
//!
//! ```text
//! H ← H ⊙ (Wᵀ (V ⊘ WH)) ⊘ (Wᵀ 1_m)      // denominator = W column sums
//! W ← W ⊙ ((V ⊘ WH) Hᵀ) ⊘ (1_m Hᵀ)      // denominator = H row sums
//! ```
//!
//! EU (β = 2, squared Frobenius / SSE `‖V − WH‖²_F`):
//!
//! ```text
//! H ← H ⊙ (Wᵀ V) ⊘ (Wᵀ W H)
//! W ← W ⊙ (V Hᵀ) ⊘ (W H Hᵀ)
//! ```
//!
//! Each iteration is one H step followed by one W step (the order listed in
//! `paper/research-01-extraction-methods.qmd` §10; fixed for the whole run). Cost per iteration is a
//! small constant number of dense `m·n·k` passes; nothing else is
//! materialized.
//!
//! For β = 1 the multiplicative update is exactly the soft-EM update of a
//! multinomial (Poisson) likelihood (Cemgil 2009): hidden per-channel
//! attribution counts `c[i,j,s] = v[i,j]·w[i,s]·h[s,j]/(WH)[i,j]` are
//! aggregated in the E step, and the M step renormalizes. **This is why β=1
//! is the default engine (D6): fitting KL-NMF is maximum-likelihood
//! estimation of a multinomial generative model for mutation counts**, not
//! merely "a divergence that happens to work". Precision note (audited): the
//! updates as implemented are exactly the Poisson MLE; the multinomial
//! reading is the Poisson result conditioned on column-normalized W (the
//! multinomial likelihood factors as Poisson × independent multinomials over
//! the column totals), and that normalization lives in the pipeline layer
//! after the fit — the kernel deliberately does not renormalize.
//!
//! # ε policy (numerical hygiene only — NOT a pseudocount)
//!
//! [`KL_EPS`] = 1e-12 enters exactly two places, per the ARCH §2 contract
//! (denominators `max(·, ε)`, logs as `log(ε + ·)`):
//!
//! 1. **Division guards**: every ratio denominator (`WH` in the responsibility
//!    ratios `V ⊘ WH`, and the MU denominators) is floored at `max(·, ε)`.
//! 2. **Objective logs**: `V·ln(V/(WH))` is evaluated as
//!    `V·(ln(ε+V) − ln(ε+WH))`, which is finite for every `V ≥ 0`, `WH ≥ 0`
//!    (at `V = 0` the product is exactly 0 — the correct limit of the KL
//!    term — so structural zero channels never produce NaN/Inf).
//!
//! Statistical meaning (D6 / ARCH §7.4 zero-pseudocount policy): ε never
//! enters the model itself — it does not add mass to V, W or H and does not
//! shift the MLE; it only keeps divisions and logs defined where a factor
//! underflows (dead components are a property of the fit, and exact zeros in
//! V are handled by the limit above). The catalog layer's separate
//! zero-pseudocount policy is untouched. Magnitude: mutational catalogs
//! carry integer counts ≥ 1, so an absolute floor of 1e-12 sits ≥ 12 orders
//! of magnitude below any meaningful model mean while staying far above f64
//! underflow; entries below ε would see an objective perturbation of order
//! O(ε/wh) per log term — negligible precisely when wh ≫ ε, which is the
//! only regime real counts occupy.
//!
//! # Initialization (this unit: fixed deterministic only)
//!
//! [`fit_kl`] / [`fit_eu`] use a **seeded uniform-random init** drawn from
//! the in-house [`crate::rng::MsRng`] (master seed = `seed`, stream
//! `StreamId::ZERO`): open-interval uniforms in (0, 1] (an exact-zero init
//! entry would be absorbing under MU), then both factors are scaled by
//! `(mean(V)/k).sqrt()` so that `E[(WH)[i,j]]` starts on the same order of
//! magnitude as the data (uniforms have mean 1/2, so `E[(WH)] = mean(V)/4`
//! exactly — a deliberate half-scale headroom, not a match).
//!
//! Rationale for random over a constant fill: a constant matrix (e.g. all
//! `1/k`) initializes all k W columns identically, and MU updates are
//! equivariant, so the columns stay clones of each other forever — symmetry
//! is never broken and the model cannot separate signatures. A seeded
//! uniform draw breaks symmetry deterministically. NNDSVDa is deliberately
//! out of scope (U-M1s-03); [`fit_kl_with_init`] / [`fit_eu_with_init`]
//! accept caller-provided factors so that init strategies compose on top of
//! this kernel without touching it.
//!
//! # Trace semantics
//!
//! `NmfFit::objective[0]` is the objective **at the initializer**; entry
//! `t ≥ 1` is the objective after `t` full (H step + W step) iterations.
//! The trace is monotone non-increasing in exact arithmetic (MM property)
//! and monotone up to floating-point roundoff here; tests assert
//! non-increase within a 1e-9 relative slack at the convergence plateau.
//! Faces differ only in witness density ([`TraceMode`]): the full-trace
//! faces carry one witness per iteration, the terminals faces carry the
//! two endpoints of the same walk with bit-identical numbers (the observer
//! never feeds the updates). The iteration count is fixed by the caller
//! (`max_iter`) — no early stopping, so a run is a pure function of
//! `(V, k, max_iter, init)`.
//!
//! # Determinism
//!
//! Fixed loop order everywhere, sequential reductions, no hashing: equal
//! inputs produce bit-identical output regardless of thread count (ARCH §2.6
//! thread-invariance contract). The L6 opt-in in-fit lane parallelizes
//! disjoint column/row blocks inside [`KlScratch`] (`infit_threads`, default
//! 1 = sequential), redistributing work without changing per-cell
//! accumulation order.
//!
//! # Contract notes
//!
//! Pure engine kernel: no FFI face, no `unsafe`, no dependencies; every
//! entry point returns `Result<_, MsError>` (FFI contract 5). The FFI shell
//! (`src/lib.rs`) wraps this kernel along with the sibling modules
//! [`crate::ard`] (ARD-NMF), [`crate::sparse`] (volume / KL-L1L1 sparse NMF),
//! [`crate::extract`] (single-method extraction), consensus, and NNDSVD
//! initialization where applicable.

use crate::detmath::{det_ln};
use crate::error::MsError;
use crate::rng::{MsRng, StreamId};

/// Absolute ε floor for division denominators and log arguments (see the
/// module docs for the exact placement and its statistical reading: a
/// floating-point guard only, never a pseudocount).
pub const KL_EPS: f64 = 1e-12;

/// P11 L2 column-block width: a 96×64 slice of the `wh` row-major buffer
/// is ~49 KB, L1-resident on the 128 KB M-series L1 (P11 design memo).
const KL_BLOCK: usize = 64;

/// Working set of the certified KL loop (parity plan P3): the per-call
/// temporaries of the certified steps live here instead of on the heap per
/// call, so a batch pays for its buffers once per shape instead of roughly
/// four times per iteration per fit. The scratch is shaped, not seasoned:
/// it stores only buffers sized to one (m, n, k) lattice point (`ensure`
/// retargets them when the shape moves), holds no fit values across calls,
/// and every buffer is fully written before it is read. The reuse leg of
/// `tests/kl_scratch_bit_exact.rs` is the guard that this promise keeps.
///
/// The scratch also carries the **L6 in-fit lane config** (T-2 design memo,
/// 2026-11-28; implemented 2026-11-29): `infit_threads` is the per-call
/// worker budget of the KL step's column-block/row lanes. `1` (the `new()`
/// default) runs the certified sequential walk — the lane is opt-in per
/// call by building the scratch with [`KlScratch::with_infit_threads`];
/// every output byte is thread-count invariant either way (the lane
/// redistributes only *which worker runs which disjoint cell set*, never a
/// per-cell accumulation order — `tests/infit_lane_bit_identity.rs` pins
/// it against the sequential faces at `threads ∈ {1, 2, 3, 8}`).
#[derive(Debug, Clone)]
pub struct KlScratch {
    m: usize,
    n: usize,
    k: usize,
    // The objective observer's GEMM out-buffer (`kl_objective_core` fully
    // rewrites it per call; the certified steps use per-block local buffers
    // since L6 and never carry values through it).
    wh: Vec<f64>,
    num: Vec<f64>,
    lnv: Vec<f64>,
    hrow: Vec<f64>,
    // The W step's per-worker ratio-row pool: worker `t` owns
    // `rrow_pool[t*n .. (t+1)*n]` (at one worker this is the committed
    // single `rrow` reused across rows, same bytes).
    rrow_pool: Vec<f64>,
    // den (length k) carries the H step's hoisted Wᵀ column sums; wparts
    // (m×k) carries the W step's deferred per-(i, s) numerators. `num`
    // holds the H step's scatter temporary in the L3 [j][s] layout.
    den: Vec<f64>,
    wparts: Vec<f64>,
    // The L6 in-fit lane's per-call worker budget (1 = the certified
    // sequential walk; the lane never exceeds the caller's pool cap).
    infit_threads: usize,
}

impl KlScratch {
    /// A scratch sized for one (m, n, k) lattice point, lane OFF.
    pub fn new(m: usize, n: usize, k: usize) -> Self {
        // Shape fields start as a sentinel so `ensure` cannot mistake a
        // fresh zero-length buffer set for one already sized to (m, n, k).
        let mut s = KlScratch {
            m: 0,
            n: 0,
            k: 0,
            wh: Vec::new(),
            num: Vec::new(),
            lnv: Vec::new(),
            hrow: Vec::new(),
            rrow_pool: Vec::new(),
            den: Vec::new(),
            wparts: Vec::new(),
            infit_threads: 1,
        };
        s.ensure(m, n, k);
        s
    }

    /// Opt in to the L6 in-fit lane with a per-call worker budget. `0` is
    /// read as the sequential face (`1`); the caller's value must respect
    /// its own pool cap (`msuiter.threads`) — the lane never spawns more
    /// workers than it is given, and output bytes are invariant to the
    /// whole range (the lane moves work between workers, never between
    /// accumulation orders).
    pub fn with_infit_threads(mut self, threads: usize) -> Self {
        self.infit_threads = threads.max(1);
        self
    }

    /// The lane's current per-call worker budget (1 = lane OFF).
    pub fn infit_threads(&self) -> usize {
        self.infit_threads
    }

    /// Grow or retarget the buffers for one lattice point. Contents are
    /// never trusted across a move: every buffer is written before read.
    fn ensure(&mut self, m: usize, n: usize, k: usize) {
        let want_pool = self.infit_threads.max(1) * n;
        if (self.m, self.n, self.k) != (m, n, k) || self.rrow_pool.len() != want_pool {
            self.m = m;
            self.n = n;
            self.k = k;
            self.wh = vec![0.0f64; m * n];
            self.num = vec![0.0f64; k * n];
            self.lnv = vec![0.0f64; m * n];
            self.hrow = vec![0.0f64; k];
            self.rrow_pool = vec![0.0f64; want_pool];
            self.den = vec![0.0f64; k];
            self.wparts = vec![0.0f64; m * k];
        }
    }
}

/// Per-call temporaries of the EU steps (P11 L5): same shaped-not-seasoned
/// contract as [`KlScratch`] — buffers sized to one (m, n, k) point, written
/// before read, no fit values across calls. `h_pre`/`w_pre` carry the audited
/// pre-step snapshots; `num` the H step's WᵀV product; `gww`/`ghh` the k×k
/// Gram matrices.
#[derive(Debug, Clone)]
struct EuScratch {
    m: usize,
    n: usize,
    k: usize,
    num: Vec<f64>,
    gww: Vec<f64>,
    ghh: Vec<f64>,
    h_pre: Vec<f64>,
    w_pre: Vec<f64>,
}

impl EuScratch {
    fn ensure(&mut self, m: usize, n: usize, k: usize) {
        if (self.m, self.n, self.k) != (m, n, k) {
            self.m = m;
            self.n = n;
            self.k = k;
            self.num = vec![0.0f64; k * n];
            self.gww = vec![0.0f64; k * k];
            self.ghh = vec![0.0f64; k * k];
            self.h_pre = vec![0.0f64; k * n];
            self.w_pre = vec![0.0f64; m * k];
        }
    }
}

/// Outcome of a fixed-iteration NMF fit.
#[derive(Debug, Clone, PartialEq)]
pub struct NmfFit {
    /// Signature matrix `W`, row-major `m×k`.
    pub w: Vec<f64>,
    /// Exposure matrix `H`, row-major `k×n`.
    pub h: Vec<f64>,
    /// Objective trace: `objective[0]` at the initializer, `objective[t]`
    /// after `t` iterations (KL divergence for [`fit_kl`]/[`fit_kl_with_init`],
    /// squared error for [`fit_eu`]/[`fit_eu_with_init`]). Full-trace faces
    /// ([`TraceMode::Full`]) carry `max_iter + 1` rows; the terminals faces
    /// ([`TraceMode::Endpoints`]) carry the endpoints of the same walk --
    /// `objective[0]`, plus `objective[max_iter]` when `max_iter > 0` --
    /// with bit-identical numbers. Monotone non-increasing up to roundoff
    /// (MM property).
    pub objective: Vec<f64>,
    /// Iterations actually run (equals the requested `max_iter`).
    pub iterations: usize,
}

/// How deep the KL fit records its MM observer ([`NmfFit::objective]). The
/// observer never feeds the updates -- the multiplicative-update property
/// the protocol rests on -- so the faces below differ only in how often the
/// objective GEMM runs, never in a certified byte.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TraceMode {
    /// One witness per iteration: `max_iter + 1` rows (the protocol-1
    /// ceremony, kept for the protocol suite and the frozen-twin gates).
    Full,
    /// Endpoints only: the initializer witness, plus the post-loop witness
    /// when `max_iter > 0` (the production default of the stable entry,
    /// P10-A).
    Endpoints,
}

/// KL-NMF (β = 1, default engine — D6). As written, these multiplicative
/// updates are the Poisson MLE; the D6 "multinomial MLE" reading holds once
/// W columns are normalized onto the simplex, which happens in the pipeline
/// layer after the fit, not inside this kernel.
pub fn fit_kl(
    v: &[f64],
    m: usize,
    n: usize,
    k: usize,
    max_iter: usize,
    seed: u64,
) -> Result<NmfFit, MsError> {
    fit_kl_on_stream(v, m, n, k, max_iter, seed, StreamId::ZERO)
}

/// KL-NMF with the seeded initializer drawn from an **explicit canonical
/// stream** (U-M1s-05): identical to [`fit_kl`] except that the initializer
/// comes from `MsRng::from_stream(seed, stream)` instead of
/// `StreamId::ZERO`. This is the face parallel replicate drivers call:
/// replicate `r` addresses `StreamId { replicate: r, rank: 0, fold: 0 }`, so
/// every replicate of one master seed draws from a frozen, disjoint stream
/// of the canonical layout v1 and no unit ever shares generator state
/// (ARCH §2.6 thread-invariance contract). The kernel loop is untouched —
/// still single-threaded, fixed reduction order.
pub fn fit_kl_on_stream(
    v: &[f64],
    m: usize,
    n: usize,
    k: usize,
    max_iter: usize,
    seed: u64,
    stream: StreamId,
) -> Result<NmfFit, MsError> {
    let (w0, h0) = seeded_init(v, m, n, k, seed, stream)?;
    fit_kl_with_init(v, m, n, k, &w0, &h0, max_iter)
}

/// [`TraceMode::Endpoints`] face of [`fit_kl_on_stream`] (see
/// [`fit_kl_with_init_terminals`]).
pub fn fit_kl_on_stream_terminals(
    v: &[f64],
    m: usize,
    n: usize,
    k: usize,
    max_iter: usize,
    seed: u64,
    stream: StreamId,
) -> Result<NmfFit, MsError> {
    let (w0, h0) = seeded_init(v, m, n, k, seed, stream)?;
    fit_kl_with_init_terminals(v, m, n, k, &w0, &h0, max_iter)
}

/// EU-NMF (β = 2, Frobenius) with the seeded deterministic initialization
/// documented in this module.
pub fn fit_eu(
    v: &[f64],
    m: usize,
    n: usize,
    k: usize,
    max_iter: usize,
    seed: u64,
) -> Result<NmfFit, MsError> {
    let (w0, h0) = seeded_init(v, m, n, k, seed, StreamId::ZERO)?;
    fit_eu_with_init(v, m, n, k, &w0, &h0, max_iter)
}

/// KL-NMF from a caller-provided initializer (`w0`: row-major `m×k`,
/// `h0`: row-major `k×n`). Entries must be finite and non-negative; exact
/// zeros are permitted but are **absorbing** under MU (a zero entry can
/// never become positive again) — init strategies should keep the factors
/// strictly positive.
pub fn fit_kl_with_init(
    v: &[f64],
    m: usize,
    n: usize,
    k: usize,
    w0: &[f64],
    h0: &[f64],
    max_iter: usize,
) -> Result<NmfFit, MsError> {
    let mut s = KlScratch::new(m, n, k);
    fit_kl_with_init_scratch(v, m, n, k, w0, h0, max_iter, &mut s)
}

/// [`TraceMode::Endpoints`] face of [`fit_kl_with_init`] (see
/// [`fit_kl_with_init_scratch_terminals`]).
pub fn fit_kl_with_init_terminals(
    v: &[f64],
    m: usize,
    n: usize,
    k: usize,
    w0: &[f64],
    h0: &[f64],
    max_iter: usize,
) -> Result<NmfFit, MsError> {
    let mut s = KlScratch::new(m, n, k);
    fit_kl_with_init_scratch_terminals(v, m, n, k, w0, h0, max_iter, &mut s)
}

/// The certified KL fit over a reusable working set — the full-trace face
/// of the certified loop, delegating to the single audited body
/// [`fit_kl_core`] ([`fit_kl_with_init`] builds a throwaway scratch and
/// delegates through it), so there is no second implementation and the byte
/// law has one home: `tests/kl_scratch_bit_exact.rs` runs this face, the
/// public face, and a frozen verbatim reference twin side by side at the
/// real certified shapes and length, bit for bit, before this file may move.
///
/// The scratch carries no fit values across calls: the loop-invariant
/// `lnv[i] = ln(KL_EPS + V[i])` is recomputed at every entry (same `crate::detmath::det_ln`
/// call, same argument bits, hence the same returned bits — the memoization
/// removes recomputation, never re-derives a value by another route), and
/// every other buffer is fully written before it is read.
#[allow(clippy::too_many_arguments)] // repo convention: flat certified faces
pub fn fit_kl_with_init_scratch(
    v: &[f64],
    m: usize,
    n: usize,
    k: usize,
    w0: &[f64],
    h0: &[f64],
    max_iter: usize,
    s: &mut KlScratch,
) -> Result<NmfFit, MsError> {
    fit_kl_core(v, m, n, k, w0, h0, max_iter, s, TraceMode::Full)
}

/// The [`TraceMode::Endpoints`] face of the certified KL loop: the same
/// single body [`fit_kl_core`], the same update calls in the same order,
/// the MM observer recorded only at `t = 0` and (for `max_iter > 0`) after
/// the last iteration. `W`, `H` and `iterations` are bit-for-bit the
/// [`fit_kl_with_init_scratch`] results -- the observer never feeds the
/// updates -- pinned by `endpoints_trace_is_the_terminals_of_the_full_trace`
/// below and, across the process boundary, by the cross-mode tests of
/// `tests/kernel_cli_protocol.rs`.
#[allow(clippy::too_many_arguments)] // repo convention: flat certified faces
pub fn fit_kl_with_init_scratch_terminals(
    v: &[f64],
    m: usize,
    n: usize,
    k: usize,
    w0: &[f64],
    h0: &[f64],
    max_iter: usize,
    s: &mut KlScratch,
) -> Result<NmfFit, MsError> {
    fit_kl_core(v, m, n, k, w0, h0, max_iter, s, TraceMode::Endpoints)
}

/// The single certified KL loop body. `trace` chooses the observer density
/// only (see [`TraceMode`]); the update arithmetic and its fixed reduction
/// order are face-invariant.
#[allow(clippy::too_many_arguments)] // repo convention: flat certified faces
fn fit_kl_core(
    v: &[f64],
    m: usize,
    n: usize,
    k: usize,
    w0: &[f64],
    h0: &[f64],
    max_iter: usize,
    s: &mut KlScratch,
    trace: TraceMode,
) -> Result<NmfFit, MsError> {
    validate(v, m, n, k, w0, h0)?;
    s.ensure(m, n, k);
    for (slot, &vv) in s.lnv.iter_mut().zip(v.iter()) {
        *slot = det_ln(KL_EPS + vv);
    }
    let mut w = w0.to_vec();
    let mut h = h0.to_vec();
    let endpoints = match trace {
        TraceMode::Full => false,
        TraceMode::Endpoints => true,
    };
    let mut objective = Vec::with_capacity(if endpoints {
        if max_iter == 0 {
            1
        } else {
            2
        }
    } else {
        max_iter + 1
    });
    objective.push(kl_objective_core(v, &s.lnv, &w, &h, m, n, k, &mut s.wh));
    for _ in 0..max_iter {
        kl_h_step_core(v, &w, &mut h, m, n, k, s);
        kl_w_step_core(v, &mut w, &h, m, n, k, s);
        if !endpoints {
            objective.push(kl_objective_core(v, &s.lnv, &w, &h, m, n, k, &mut s.wh));
        }
    }
    if endpoints && max_iter > 0 {
        objective.push(kl_objective_core(v, &s.lnv, &w, &h, m, n, k, &mut s.wh));
    }
    Ok(NmfFit { w, h, objective, iterations: max_iter })
}

/// EU-NMF from a caller-provided initializer (layout and zero caveat as in
/// [`fit_kl_with_init`]).
pub fn fit_eu_with_init(
    v: &[f64],
    m: usize,
    n: usize,
    k: usize,
    w0: &[f64],
    h0: &[f64],
    max_iter: usize,
) -> Result<NmfFit, MsError> {
    validate(v, m, n, k, w0, h0)?;
    let mut w = w0.to_vec();
    let mut h = h0.to_vec();
    let mut objective = Vec::with_capacity(max_iter + 1);
    objective.push(sse_objective(v, &w, &h, m, n, k));
    let mut eu_scratch = EuScratch { m: 0, n: 0, k: 0, num: Vec::new(), gww: Vec::new(), ghh: Vec::new(), h_pre: Vec::new(), w_pre: Vec::new() };
    for _ in 0..max_iter {
        eu_h_step(v, &w, &mut h, m, n, k, &mut eu_scratch);
        eu_w_step(v, &mut w, &h, m, n, k, &mut eu_scratch);
        objective.push(sse_objective(v, &w, &h, m, n, k));
    }
    Ok(NmfFit { w, h, objective, iterations: max_iter })
}

// ======================================================================
// Kernels
// ======================================================================

/// One KL H step: `H ← H ⊙ (Wᵀ (V ⊘ max(WH, ε))) ⊘ max(Wᵀ 1_m, ε)`.
/// Crate-visible so the SUITOR CV driver (U-M2-02) reuses the audited MU
/// kernel verbatim instead of forking it.
pub(crate) fn kl_h_step(v: &[f64], w: &[f64], h: &mut [f64], m: usize, n: usize, k: usize) {
    let mut s = KlScratch::new(m, n, k);
    kl_h_step_core(v, w, h, m, n, k, &mut s);
}

/// Split a contiguous mutable slice into the consecutive sub-slices named
/// by `bounds` (each `(start, end)` must tile a prefix of the slice in
/// ascending order). The L6 lane's borrow splitter: per-block `num`
/// segments and per-block `h` column pieces, so each worker owns its
/// blocks' pieces outright and the engine never touches `unsafe`.
fn split_contiguous_mut<'a>(slice: &'a mut [f64], bounds: &[(usize, usize)]) -> Vec<&'a mut [f64]> {
    let mut rest: &'a mut [f64] = slice;
    let mut out: Vec<&'a mut [f64]> = Vec::with_capacity(bounds.len());
    let mut cursor = 0usize;
    for &(start, end) in bounds {
        debug_assert_eq!(start, cursor, "bounds must tile the slice in ascending order");
        let (head, tail): (&'a mut [f64], &'a mut [f64]) = rest.split_at_mut(end - start);
        out.push(head);
        rest = tail;
        cursor = end;
    }
    out
}

/// One worker's share of the L6 H-step block wave: a contiguous set of
/// KL_BLOCK blocks. Every buffer cell the body touches is block-disjoint —
/// the per-block `num` segment ([j][s] layout, contiguous), the per-block
/// `h` column piece per s row, and a per-worker stack `wh` buffer (the
/// step's `wh` values are transient: [`kl_objective_core`] recomputes its
/// own GEMM) — so the committed per-cell orders hold under any assignment.
#[allow(clippy::too_many_arguments)] // repo convention: flat certified faces
fn kl_h_block_set_body(
    blocks: &[(usize, usize)],
    mut num_pieces: Vec<&mut [f64]>,
    mut h_pieces: Vec<Vec<&mut [f64]>>,
    v: &[f64],
    w: &[f64],
    den: &[f64],
    m: usize,
    n: usize,
    k: usize,
) {
    let mut wh_local = [0.0f64; KL_BLOCK];
    for (b, &(jb, je)) in blocks.iter().enumerate() {
        let len = je - jb;
        let num_seg: &mut [f64] = num_pieces.get_mut(b).unwrap();
        for i in 0..m {
            let wrow = &w[i * k..i * k + k];
            // Row i of WH restricted to the block columns, in the exact
            // matmul_body per-cell order, then the fused ratio epilogue on
            // the local slice while it is still L1-hot.
            for x in wh_local[..len].iter_mut() {
                *x = 0.0f64;
            }
            for (st, &ws) in wrow.iter().enumerate() {
                if ws == 0.0 {
                    continue;
                }
                let hsub: &[f64] = h_pieces[st][b];
                for (j, &hvj) in hsub.iter().enumerate() {
                    wh_local[j] += ws * hvj;
                }
            }
            // num[j][s] = Σ_i W[i][s] · V[i][j]/max(WH[i][j], ε) — the L3
            // [j][s] layout makes the scatter contiguous in s.
            for j in 0..len {
                let r = v[i * n + jb + j] / wh_local[j].max(KL_EPS);
                if r != 0.0 {
                    for (st, &ws) in wrow.iter().enumerate() {
                        num_seg[j * k + st] += ws * r;
                    }
                }
            }
        }
        // H update for the block's columns only; num/den bits per cell are
        // the committed ones, so the product is too.
        for j in 0..len {
            for st in 0..k {
                h_pieces[st][b][j] *= num_seg[j * k + st] / den[st];
            }
        }
    }
}

/// The certified H step body (see [`kl_h_step`]). The temporaries arrive
/// through a [`KlScratch`]; every value and every per-accumulator
/// accumulation order is the committed one.
///
/// L1 pass fusion: each row's GEMM (zero-fill, ascending s, `ws == 0` skip
/// — the exact [`matmul_body`] per-cell order) is followed immediately by
/// that row's ratio and scatter, so `wh` is consumed L1-hot instead of
/// re-read in a separate full pass. The ratio operands are the same f64s
/// and no per-cell accumulation order changes — pure fusion.
///
/// L2 column blocking: the n axis walks in [`KL_BLOCK`]-column blocks, so
/// the block slice of the (per-worker local) `wh` stays L1-resident across
/// GEMM, ratio, scatter and H update. Safety: the block loop is over j only
/// — every `num` cell still accumulates in ascending i; each block's GEMM
/// reads only that block's h columns, which no earlier block's H update
/// touched; the hoisted `den[s] = (Σ_i w[i*k+s]).max(ε)` has j-independent
/// operands, so its f64s are the committed per-s column sums exactly.
/// L3 `num` layout: the scatter temporary is stored [j][s] (`num[j*k+s]`)
/// instead of the committed [s][j]. It is an internal temporary never
/// visible in any output, so its layout is not part of the certified
/// contract; [j][s] turns the stride-n scatter and the H-update read into
/// contiguous k-wide runs. Per-cell accumulation order (ascending i) and
/// every f64 operand are unchanged — layout only.
///
/// L6 in-fit lane (T-2 memo; implemented 2026-11-29): the blocks are the
/// parallel unit — every buffer cell a block touches is block-disjoint, so
/// worker assignment moves *which worker runs a block*, never a per-cell
/// sequence. One worker runs the exact committed block walk inline; N
/// workers run disjoint contiguous block subsets through a scoped join (no
/// free-running workers: the step returns with every write complete — the
/// step boundary remains the only synchronization the fit loop sees).
#[allow(clippy::too_many_arguments)] // repo convention: flat certified faces
fn kl_h_step_core(
    v: &[f64],
    w: &[f64],
    h: &mut [f64],
    m: usize,
    n: usize,
    k: usize,
    s: &mut KlScratch,
) {
    s.ensure(m, n, k);
    let infit = s.infit_threads.max(1);
    for x in s.num.iter_mut() {
        *x = 0.0f64;
    }
    // den[s] = Σ_i W[i][s] (W column sums — independent of j), hoisted out
    // of the block loop with the committed ascending-i order.
    for st in 0..k {
        let mut col = 0.0f64;
        for i in 0..m {
            col += w[i * k + st];
        }
        s.den[st] = col.max(KL_EPS);
    }
    let bounds: Vec<(usize, usize)> = (0..n)
        .step_by(KL_BLOCK)
        .map(|jb| (jb, (jb + KL_BLOCK).min(n)))
        .collect();
    let workers = infit.min(bounds.len()).max(1);
    // Per-block disjoint pieces: num's block segment is contiguous
    // ([j][s] layout: [jb*k .. je*k]); h's block piece per s row is
    // h[s*n+jb .. s*n+je]. Each piece is drained (std::mem::take) into
    // exactly one worker's job.
    let KlScratch { num, den, .. } = &mut *s;
    let mut num_pieces = split_contiguous_mut(
        num.as_mut_slice(),
        &bounds.iter().map(|&(jb, je)| (jb * k, je * k)).collect::<Vec<_>>(),
    );
    let mut h_pieces: Vec<Vec<&mut [f64]>> = h
        .chunks_mut(n)
        .map(|row| split_contiguous_mut(row, &bounds))
        .collect();
    let den: &[f64] = den;
    let chunk = (bounds.len() + workers - 1) / workers;
    // One worker's H-wave job: its contiguous block bounds, its per-block
    // num segments, its per-(s, block) h column pieces.
    type HBlockJob<'a> = (
        &'a [(usize, usize)],
        Vec<&'a mut [f64]>,
        Vec<Vec<&'a mut [f64]>>,
    );
    let mut jobs: Vec<HBlockJob<'_>> = Vec::with_capacity(workers);
    for wid in 0..workers {
        let start = wid * chunk;
        let end = (start + chunk).min(bounds.len());
        if start >= end {
            break;
        }
        let my_num: Vec<&mut [f64]> = (start..end)
            .map(|b| std::mem::take(&mut num_pieces[b]))
            .collect();
        let my_h: Vec<Vec<&mut [f64]>> = (0..k)
            .map(|st| (start..end).map(|b| std::mem::take(&mut h_pieces[st][b])).collect())
            .collect();
        jobs.push((&bounds[start..end], my_num, my_h));
    }
    if jobs.len() <= 1 {
        // Lane OFF (workers == 1): the committed block walk, inline.
        for (blocks, my_num, my_h) in jobs {
            kl_h_block_set_body(blocks, my_num, my_h, v, w, den, m, n, k);
        }
    } else {
        std::thread::scope(|scope| {
            for (blocks, my_num, my_h) in jobs {
                scope.spawn(move || {
                    kl_h_block_set_body(blocks, my_num, my_h, v, w, den, m, n, k);
                });
            }
        });
    }
}

/// One KL W step: `W ← W ⊙ ((V ⊘ max(WH, ε)) Hᵀ) ⊘ max(1_m Hᵀ, ε)`.
/// Crate-visible for the SUITOR CV driver (see [`kl_h_step`]).
pub(crate) fn kl_w_step(v: &[f64], w: &mut [f64], h: &[f64], m: usize, n: usize, k: usize) {
    let mut s = KlScratch::new(m, n, k);
    kl_w_step_core(v, w, h, m, n, k, &mut s);
}

/// Scratch-reusing H step for the CV driver's per-fit loop (P11 L4): the
/// certified body on a caller-owned [`KlScratch`], so one `ecm_fit` call
/// pays for its buffers once instead of once per iteration. The scratch is
/// shaped, not seasoned — every buffer is fully written before it is read.
pub(crate) fn kl_h_step_scratch(
    v: &[f64],
    w: &[f64],
    h: &mut [f64],
    m: usize,
    n: usize,
    k: usize,
    s: &mut KlScratch,
) {
    kl_h_step_core(v, w, h, m, n, k, s);
}

/// Scratch-reusing W step; see [`kl_h_step_scratch`].
pub(crate) fn kl_w_step_scratch(
    v: &[f64],
    w: &mut [f64],
    h: &[f64],
    m: usize,
    n: usize,
    k: usize,
    s: &mut KlScratch,
) {
    kl_w_step_core(v, w, h, m, n, k, s);
}

/// One worker's share of the L6 W-step row wave: whole rows i. Every
/// buffer cell the body touches is row-disjoint — the `wparts` chain of
/// (i, s) accumulates ascending-j wholly inside its owning row, the
/// worker's `rrow` pool slice is private, the deferred `w` update writes
/// only its rows — and the `hrow[s]` chains (j-ascending, i-independent)
/// ride the same wave as extra chains. The committed per-cell orders hold
/// under any assignment; one worker reproduces the committed walk exactly.
#[allow(clippy::too_many_arguments)] // repo convention: flat certified faces
fn kl_w_row_set_body(
    rows: &[usize],
    mut wparts_rows: Vec<&mut [f64]>,
    rrow_own: &mut [f64],
    hrow_chains: Vec<(usize, &mut [f64])>,
    v: &[f64],
    w: &[f64],
    h: &[f64],
    n: usize,
    k: usize,
) {
    let mut wh_local = [0.0f64; KL_BLOCK];
    for (r, &i) in rows.iter().enumerate() {
        let wrow = &w[i * k..i * k + k];
        let wpr: &mut [f64] = wparts_rows.get_mut(r).unwrap();
        for jb in (0..n).step_by(KL_BLOCK) {
            let je = (jb + KL_BLOCK).min(n);
            // Row i of WH restricted to the block columns, in the exact
            // matmul_body per-cell order over the post-H-update h, then the
            // fused ratio epilogue on the local slice while it is still
            // L1-hot.
            for x in wh_local[..je - jb].iter_mut() {
                *x = 0.0f64;
            }
            for s in 0..k {
                let ws = wrow[s];
                if ws == 0.0 {
                    continue;
                }
                let hsub: &[f64] = &h[s * n + jb..s * n + je];
                for (j, &hvj) in hsub.iter().enumerate() {
                    wh_local[j] += ws * hvj;
                }
            }
            for j in jb..je {
                rrow_own[j] = v[i * n + j] / wh_local[j - jb].max(KL_EPS);
            }
            // Per-(i, s) numerators land directly in the persistent
            // wparts accumulator in ascending-j order — the committed
            // sequence of every (i, s) chain, worker assignment aside.
            for j in jb..je {
                let rj = rrow_own[j];
                for s in 0..k {
                    wpr[s] += rj * h[s * n + j];
                }
            }
        }
    }
    // The H row sums: raw ascending-j sums, the ε floor applied only at
    // final use — the committed per-s sequence exactly (i-independent
    // chains, so they ride the same wave as extra chains).
    for (st, chain) in hrow_chains {
        for j in 0..n {
            chain[0] += h[st * n + j];
        }
    }
}

/// The certified W step body (see [`kl_w_step`]). Two recomputations of the
/// committed code become hoists WITHOUT any value change, and that is the
/// whole safety argument:
///   * `hrow` (the H row sum, ascending j) was recomputed for every (i, s)
///     pair with identical operands — it depends only on s, so one pass per
///     call yields exactly the same f64s;
///   * the ratio row rrow[j] = V/max(WH, ε) was recomputed inside the s
///     loop for every s with identical div operands — one pass per row
///     yields exactly the same f64s for all s;
///
/// the per-(i, s) `num` accumulation keeps its committed ascending-j order,
/// so every product enters each accumulator in the same sequence with the
/// same values.
///
/// L1 pass fusion: row i of WH is produced in the exact [`matmul_body`]
/// per-cell order (zero-fill, ascending s, `ws == 0` skip) and the ratio
/// `rrow` epilogue for row i follows it while the row is still L1-hot —
/// the same f64 operands and the same order, one full `wh` re-read per
/// step saved.
///
/// L2 column blocking: the n axis walks in [`KL_BLOCK`]-column blocks and
/// the W update is DEFERRED: `wparts[i*k+s]` accumulates each product
/// `rrow[j]·h[s*n+j]` directly (ascending j within a block, blocks in
/// ascending order), so the per-(i, s) add sequence is the committed
/// ascending-j sequence exactly — no per-block partials are re-added, which
/// would regroup FP additions and change rounding. `hrow[s]` accumulates
/// its raw ascending-j sum across blocks with `.max(ε)` applied only at
/// final use, matching the committed f64s. The deferred update
/// `w[i*k+s] *= wparts[i*k+s] / hrow[s]` then runs once per (i, s) as the
/// committed single pass did.
///
/// L6 in-fit lane (T-2 memo; implemented 2026-11-29): the parallel unit is
/// the ROW i — a row's whole work (its per-block wh GEMMs, its ratio row,
/// its `wparts` chains, its deferred update) is self-contained, so worker
/// assignment moves *which worker runs which rows*, never a per-cell
/// sequence: the flat ascending-j accumulation tree of every (i, s) chain
/// and every `hrow[s]` chain is the committed tree for every worker count —
/// which is what keeps the lane bit-identical to the sequential face
/// (`tests/infit_lane_bit_identity.rs`, gate G1) without any re-anchoring.
/// The wave is one scoped join (rows + the `hrow` chains), then the
/// deferred update runs as its own elementwise pass — no free-running
/// workers, and the step boundary remains the only synchronization the fit
/// loop sees.
#[allow(clippy::too_many_arguments)] // repo convention: flat certified faces
fn kl_w_step_core(
    v: &[f64],
    w: &mut [f64],
    h: &[f64],
    m: usize,
    n: usize,
    k: usize,
    s: &mut KlScratch,
) {
    s.ensure(m, n, k);
    let infit = s.infit_threads.max(1);
    for x in s.hrow.iter_mut() {
        *x = 0.0f64;
    }
    for x in s.wparts.iter_mut() {
        *x = 0.0f64;
    }
    let workers = infit.min(m).max(1);
    let KlScratch { rrow_pool, wparts, hrow, .. } = &mut *s;
    let mut rrow_slices: Vec<&mut [f64]> = rrow_pool.chunks_mut(n).collect();
    let mut wparts_rows: Vec<&mut [f64]> = wparts.chunks_mut(k).collect();
    let mut hrow_chains: Vec<(usize, &mut [f64])> =
        hrow.chunks_mut(1).enumerate().collect();
    // Per-worker jobs: disjoint rows (round-robin), each with its own
    // wparts row slices and its own rrow pool slice; the hrow chains spread
    // round-robin as extra chains on the same wave.
    // One worker's W-wave job: its rows, their wparts row slices, its
    // (s, chain-slice) hrow chains.
    type WRowJob<'a> = (
        Vec<usize>,
        Vec<&'a mut [f64]>,
        Vec<(usize, &'a mut [f64])>,
    );
    let mut jobs: Vec<WRowJob<'_>> = Vec::with_capacity(workers);
    for wid in 0..workers {
        let rows: Vec<usize> = (wid..m).step_by(workers).collect();
        let my_wparts: Vec<&mut [f64]> = rows
            .iter()
            .map(|&i| std::mem::take(&mut wparts_rows[i]))
            .collect();
        let my_chains: Vec<(usize, &mut [f64])> = (wid..k)
            .step_by(workers)
            .map(|st| std::mem::take(&mut hrow_chains[st]))
            .collect();
        jobs.push((rows, my_wparts, my_chains));
    }
    // Wave A: rows + hrow chains, one scoped join. workers == 1 runs the
    // committed walk inline (no thread machinery on the default face). The
    // wave reads w only — the deferred update below owns the write.
    let w_ro: &[f64] = w;
    if workers <= 1 {
        let (rows, my_wparts, my_chains) = jobs.remove(0);
        let rrow_own: &mut [f64] = std::mem::take(&mut rrow_slices[0]);
        kl_w_row_set_body(&rows, my_wparts, rrow_own, my_chains, v, w_ro, h, n, k);
    } else {
        std::thread::scope(|scope| {
            for (wid, (rows, my_wparts, my_chains)) in jobs.into_iter().enumerate() {
                let rrow_own: &mut [f64] = std::mem::take(&mut rrow_slices[wid]);
                scope.spawn(move || {
                    kl_w_row_set_body(&rows, my_wparts, rrow_own, my_chains, v, w_ro, h, n, k);
                });
            }
        });
    }
    // Wave B: the deferred update — elementwise, order-free, exactly the
    // committed final pass (hrow is complete after wave A's join).
    for i in 0..m {
        for st in 0..k {
            w[i * k + st] *= wparts[i * k + st] / hrow[st].max(KL_EPS);
        }
    }
}

/// One EU H step: `H ← H ⊙ (WᵀV) ⊘ max(WᵀW H, ε)`. The per-call temporaries
/// live in the caller-owned [`EuScratch`] (P11 L5): the buffers are hoisted
/// out of the per-iteration heap allocations of the certified loop; every
/// value and every accumulation order is the committed one.
fn eu_h_step(v: &[f64], w: &[f64], h: &mut [f64], m: usize, n: usize, k: usize, e: &mut EuScratch) {
    e.ensure(m, n, k);
    // num = WᵀV (k×n), gww = WᵀW (k×k), den = gww·H (k×n).
    let EuScratch { num, gww, h_pre, .. } = e;
    for x in num.iter_mut() {
        *x = 0.0f64;
    }
    for i in 0..m {
        let wrow = &w[i * k..i * k + k];
        for j in 0..n {
            let vv = v[i * n + j];
            if vv != 0.0 {
                for (s, &ws) in wrow.iter().enumerate() {
                    num[s * n + j] += ws * vv;
                }
            }
        }
    }
    for x in gww.iter_mut() {
        *x = 0.0f64;
    }
    for i in 0..m {
        for s in 0..k {
            let wis = w[i * k + s];
            if wis == 0.0 {
                continue;
            }
            for t in s..k {
                let wit = w[i * k + t];
                gww[s * k + t] += wis * wit;
            }
        }
    }
    for s in 0..k {
        for t in 0..s {
            gww[s * k + t] = gww[t * k + s];
        }
    }
    // The audited equation's right-hand side uses the PRE-step H; snapshot so
    // the denominator never sees rows already rewritten this step (audited
    // P1: in-place accumulation is a "half new, half old" hybrid that breaks
    // the MM guarantee for k >= 2).
    h_pre.copy_from_slice(h);
    for s in 0..k {
        for j in 0..n {
            let mut den = 0.0f64;
            for t in 0..k {
                den += gww[s * k + t] * h_pre[t * n + j];
            }
            h[s * n + j] *= num[s * n + j] / den.max(KL_EPS);
        }
    }
}

/// One EU W step: `W ← W ⊙ (V Hᵀ) ⊘ max(W H Hᵀ, ε)`. Scratch-reused like
/// [`eu_h_step`] (P11 L5).
fn eu_w_step(v: &[f64], w: &mut [f64], h: &[f64], m: usize, n: usize, k: usize, e: &mut EuScratch) {
    e.ensure(m, n, k);
    // ghh = H Hᵀ (k×k), then den[i][s] = Σ_t W[i][t]·ghh[t][s];
    // num[i][s] = Σ_j V[i][j]·H[s][j].
    let EuScratch { ghh, w_pre, .. } = e;
    for x in ghh.iter_mut() {
        *x = 0.0f64;
    }
    for j in 0..n {
        for s in 0..k {
            let hsj = h[s * n + j];
            if hsj == 0.0 {
                continue;
            }
            for t in s..k {
                ghh[s * k + t] += hsj * h[t * n + j];
            }
        }
    }
    for s in 0..k {
        for t in 0..s {
            ghh[s * k + t] = ghh[t * k + s];
        }
    }
    // Snapshot for the same pre-step semantics as `eu_h_step` (see note
    // there): the denominator must read the W that the numerator equation
    // was written against, not partially rewritten entries.
    w_pre.copy_from_slice(w);
    for i in 0..m {
        for s in 0..k {
            let mut num = 0.0f64;
            for j in 0..n {
                num += v[i * n + j] * h[s * n + j];
            }
            let mut den = 0.0f64;
            for t in 0..k {
                den += w_pre[i * k + t] * ghh[t * k + s];
            }
            w[i * k + s] *= num / den.max(KL_EPS);
        }
    }
}

/// Row-major `W (m×k) · H (k×n)`. Crate-visible for the SUITOR CV driver
/// (see [`kl_h_step`]).
pub(crate) fn matmul(w: &[f64], h: &[f64], m: usize, n: usize, k: usize) -> Vec<f64> {
    let mut out = vec![0.0f64; m * n];
    matmul_body(w, h, m, n, k, &mut out);
    out
}

/// The certified GEMM body: zero-fill, then the i/s/j accumulation with the
/// committed skip-a-zero-scaled-row law. The OUT buffer is reused by the
/// scratch faces: the zero-fill writes exact 0.0 per cell (bit-identical to
/// a fresh `vec![0.0; m * n]`) and the accumulation order per output cell is
/// the committed ascending s.
fn matmul_body(w: &[f64], h: &[f64], m: usize, n: usize, k: usize, out: &mut [f64]) {
    for x in out.iter_mut() {
        *x = 0.0f64;
    }
    for i in 0..m {
        let wrow = &w[i * k..i * k + k];
        for (s, &ws) in wrow.iter().enumerate() {
            if ws == 0.0 {
                continue;
            }
            let hrow = &h[s * n..s * n + n];
            for (j, &hvj) in hrow.iter().enumerate() {
                out[i * n + j] += ws * hvj;
            }
        }
    }
}

/// Generalized KL divergence `D(V‖WH) = Σ [V·ln(V/(WH)) − V + WH]`, with
/// the `log(ε + ·)` evaluation path (module docs, ε policy): finite for all
/// non-negative inputs, and exactly `WH[i,j]` at `V[i,j] = 0`. `lnv` must be
/// the elementwise `ln(KL_EPS + V[i])` produced by the fit face (same `crate::detmath::det_ln` call on the same argument bits); the shared product `WH` is written into
/// `wh` by this call.
#[allow(clippy::too_many_arguments)] // repo convention: flat certified faces
fn kl_objective_core(
    v: &[f64],
    lnv: &[f64],
    w: &[f64],
    h: &[f64],
    m: usize,
    n: usize,
    k: usize,
    wh: &mut [f64],
) -> f64 {
    matmul_body(w, h, m, n, k, wh);
    let mut acc = 0.0f64;
    for i in 0..m * n {
        let vv = v[i];
        let mm = wh[i];
        acc += vv * (lnv[i] - det_ln(KL_EPS + mm)) - vv + mm;
    }
    acc
}

/// Squared Frobenius objective `‖V − WH‖²_F`.
fn sse_objective(v: &[f64], w: &[f64], h: &[f64], m: usize, n: usize, k: usize) -> f64 {
    let wh = matmul(w, h, m, n, k);
    let mut acc = 0.0f64;
    for (&vv, &mm) in v.iter().zip(wh.iter()) {
        let d = vv - mm;
        acc += d * d;
    }
    acc
}

/// Seeded deterministic initializer (module docs "Initialization"):
/// open-interval uniforms in (0, 1] from `MsRng` on the given canonical
/// stream (W row-major first, then H row-major), both factors scaled by
/// `(mean(V)/k).sqrt()` (scale 1.0 for all-zero input). [`fit_kl`] passes
/// `StreamId::ZERO`; [`fit_kl_on_stream`] forwards the caller's stream.
fn seeded_init(
    v: &[f64],
    m: usize,
    n: usize,
    k: usize,
    seed: u64,
    stream: StreamId,
) -> Result<(Vec<f64>, Vec<f64>), MsError> {
    validate_shape(v, m, n, k)?;
    let mut rng = MsRng::from_stream(seed, stream);
    let scale = {
        let mut mean = 0.0f64;
        for &x in v {
            mean += x;
        }
        mean /= (m * n) as f64;
        if mean > 0.0 {
            (mean / k as f64).sqrt()
        } else {
            1.0
        }
    };
    let mut w = vec![0.0f64; m * k];
    for x in w.iter_mut() {
        *x = scale * open_unit(&mut rng);
    }
    let mut h = vec![0.0f64; k * n];
    for x in h.iter_mut() {
        *x = scale * open_unit(&mut rng);
    }
    Ok((w, h))
}

/// Uniform draw on the open-at-zero, closed-at-one interval (0, 1]: the
/// 53-bit uniform in [0, 1) shifted up by one ulp of 1.0 — strictly
/// positive, so the MU zero-absorbing property is never triggered at init.
fn open_unit(rng: &mut MsRng) -> f64 {
    ((rng.next_u64() >> 11) as f64 + 1.0) * (1.0 / (1u64 << 53) as f64)
}

pub(crate) fn validate_shape(v: &[f64], m: usize, n: usize, k: usize) -> Result<(), MsError> {
    if m == 0 || n == 0 || k == 0 {
        return Err(
            MsError::new("argument", "matrix dimensions must be positive")
                .with_i(m as i64)
                .with_j(n as i64),
        );
    }
    if v.len() != m * n {
        return Err(
            MsError::new("argument", "counts storage must be m*n elements").with_i(v.len() as i64),
        );
    }
    for (idx, &x) in v.iter().enumerate() {
        if !x.is_finite() {
            return Err(MsError::new("na", "non-finite entry in counts")
                .with_i((idx / n + 1) as i64)
                .with_j((idx % n + 1) as i64));
        }
        if x < 0.0 {
            return Err(MsError::new("argument", "negative entry in counts")
                .with_i((idx / n + 1) as i64)
                .with_j((idx % n + 1) as i64));
        }
    }
    Ok(())
}

fn validate(
    v: &[f64],
    m: usize,
    n: usize,
    k: usize,
    w0: &[f64],
    h0: &[f64],
) -> Result<(), MsError> {
    validate_shape(v, m, n, k)?;
    if w0.len() != m * k {
        return Err(
            MsError::new("argument", "w0 storage must be m*k elements").with_i(w0.len() as i64)
        );
    }
    if h0.len() != k * n {
        return Err(
            MsError::new("argument", "h0 storage must be k*n elements").with_i(h0.len() as i64)
        );
    }
    for (name, mat) in [("w0", w0), ("h0", h0)] {
        for (idx, &x) in mat.iter().enumerate() {
            if !x.is_finite() {
                return Err(MsError::new("na", format!("non-finite entry in {name}"))
                    .with_i(idx as i64 + 1));
            }
            if x < 0.0 {
                return Err(
                    MsError::new("argument", format!("negative entry in {name}"))
                        .with_i(idx as i64 + 1),
                );
            }
        }
    }
    Ok(())
}

// ======================================================================
// Tests: hand-derived goldens (KL 2 iterations, EU 1 iteration on a 2×2,
// k=1 example), MM monotonicity on seeded random count grids (KL + EU),
// separable synthetic recovery (96×3 · 3×20), ε behavior on structural
// zeros, bit determinism, flat-signature stability smoke, validation, and
// the zero-absorbing property. Fixed seeds only (MsRng, StreamId layout).
// ======================================================================

#[cfg(test)]
mod tests {
    use super::*;

    /// Uniform f64 in [0, 1) from the in-house generator (test data only).
    fn uniform(rng: &mut MsRng) -> f64 {
        ((rng.next_u64() >> 11) as f64) * (1.0 / (1u64 << 53) as f64)
    }

    /// Random integer-valued counts in {0, …, 39} (some structural zeros).
    fn random_counts(rng: &mut MsRng, m: usize, n: usize) -> Vec<f64> {
        (0..m * n).map(|_| (uniform(rng) * 40.0).floor()).collect()
    }

    // ------------------------------------------------------------------
    // Golden (hand-derived, k = 2): an exact-value case that separates the
    // audited pre-step (Jacobi) semantics from an in-place-aliased variant.
    // V = [[3,0],[0,3],[0,0]], unit init. The H step gives
    // num = WᵀV = [[3,3],[3,3]], den = (WᵀW)·H0 = [[6,6],[6,6]], so
    // H1 = [[1/2,1/2],[1/2,1/2]] (the aliased variant provably differs: its
    // row-1 denominator reads the just-updated row 0, 3·(1/2)+3 = 9/2 ≠ 6,
    // giving H1[1][j] = 2/3). The W step gives W1 = [[3/2,3/2],[3/2,3/2],[0,0]]
    // and SSE = 9. Unit init keeps both components identical (the documented
    // symmetry property of MU), so iteration 2 is an exact fixed point:
    // H2 = H1, W2 = W1, SSE2 = 9.
    // ------------------------------------------------------------------
    #[test]
    fn golden_eu_k2_pre_step_semantics() {
        let v = [3.0, 0.0, 0.0, 3.0, 0.0, 0.0];
        let w0 = [1.0, 1.0, 1.0, 1.0, 1.0, 1.0];
        let h0 = [1.0, 1.0, 1.0, 1.0];
        let expect_h = [0.5, 0.5, 0.5, 0.5];
        let expect_w = [1.5, 1.5, 1.5, 1.5, 0.0, 0.0];

        let one = fit_eu_with_init(&v, 3, 2, 2, &w0, &h0, 1).unwrap();
        for (got, want) in one.h.iter().zip(expect_h) {
            assert!((got - want).abs() < 1e-12, "h1 = {:?}", one.h);
        }
        for (got, want) in one.w.iter().zip(expect_w) {
            assert!((got - want).abs() < 1e-12, "w1 = {:?}", one.w);
        }
        assert!((one.objective[1] - 9.0).abs() < 1e-9, "sse1 = {}", one.objective[1]);

        let two = fit_eu_with_init(&v, 3, 2, 2, &w0, &h0, 2).unwrap();
        assert_eq!(two.h, one.h, "iteration 2 is a fixed point");
        assert_eq!(two.w, one.w);
        assert!((two.objective[2] - 9.0).abs() < 1e-9);
    }

    fn cosine(a: &[f64], b: &[f64]) -> f64 {
        let dot: f64 = a.iter().zip(b.iter()).map(|(&x, &y)| x * y).sum();
        let na: f64 = a.iter().map(|x| x * x).sum::<f64>().sqrt();
        let nb: f64 = b.iter().map(|x| x * x).sum::<f64>().sqrt();
        dot / (na * nb)
    }

    /// Assert the MM monotonicity contract: non-increasing within a 1e-9
    /// relative slack (floating point cannot promise strict monotonicity at
    /// the convergence plateau; 1e-9 is ≫ accumulated roundoff and ≪ any
    /// real MM step).
    fn assert_monotone(trace: &[f64]) {
        assert!(trace.len() >= 2, "trace too short");
        for t in 1..trace.len() {
            let slack = 1e-9 * (1.0 + trace[t - 1].abs());
            assert!(
                trace[t] <= trace[t - 1] + slack,
                "objective increased at t={t}: {} -> {}",
                trace[t - 1],
                trace[t]
            );
        }
    }

    fn assert_all_finite(xs: &[f64]) {
        for (idx, &x) in xs.iter().enumerate() {
            assert!(x.is_finite(), "non-finite at {idx}: {x}");
        }
    }

    /// The protocol-2 trace-shape law (P10-A): the terminals face is exactly
    /// the terminals of the full trace. `W`, `H` and `iterations` are
    /// bit-for-bit the full-face results -- the observer never feeds the
    /// updates -- and `objective` carries exactly the full-walk values at
    /// t = 0 and t = max_iter (identical bits, not merely equal numbers).
    /// If this ever breaks, the production default face of the CLI
    /// (`tests/kernel_cli_protocol.rs`) has drifted from the protocol-1
    /// ceremony its cross-mode pins attest.
    #[test]
    fn endpoints_trace_is_the_terminals_of_the_full_trace() {
        let mut rng = MsRng::from_stream(20261029, StreamId { replicate: 5, rank: 1, fold: 0 });
        let (m, n, k, iters) = (9usize, 7usize, 3usize, 25usize);
        let v = random_counts(&mut rng, m, n);
        let w0: Vec<f64> = (0..m * k).map(|_| 0.5 + uniform(&mut rng)).collect();
        let h0: Vec<f64> = (0..k * n).map(|_| 0.5 + uniform(&mut rng)).collect();
        let mut s1 = KlScratch::new(m, n, k);
        let mut s2 = KlScratch::new(m, n, k);
        let full = fit_kl_with_init_scratch(&v, m, n, k, &w0, &h0, iters, &mut s1).unwrap();
        let ends =
            fit_kl_with_init_scratch_terminals(&v, m, n, k, &w0, &h0, iters, &mut s2).unwrap();
        assert_eq!(ends.w, full.w, "the terminals face moved the certified bytes");
        assert_eq!(ends.h, full.h);
        assert_eq!(ends.iterations, full.iterations);
        assert_eq!(ends.objective.len(), 2, "endpoints carry two witnesses at max_iter >= 1");
        assert_eq!(ends.objective[0], full.objective[0], "the t = 0 witness moved");
        assert_eq!(ends.objective[1], full.objective[iters], "the t = max_iter witness moved");
        assert_monotone(&ends.objective);
        // The degenerate length: max_iter = 0 has the init witness alone.
        let one = fit_kl_with_init_terminals(&v, m, n, k, &w0, &h0, 0).unwrap();
        assert_eq!(one.objective.len(), 1);
        let one_full = fit_kl_with_init(&v, m, n, k, &w0, &h0, 0).unwrap();
        assert_eq!(one.objective, one_full.objective, "the zero-length witness moved");
        // The public stream faces keep the full walk (the frozen-twin and
        // thread-invariance contracts): only the terminals faces are thin.
        let stream_full = fit_kl_on_stream(&v, m, n, k, iters, 11, StreamId::ZERO).unwrap();
        assert_eq!(stream_full.objective.len(), iters + 1);
        let stream_ends = fit_kl_on_stream_terminals(&v, m, n, k, iters, 11, StreamId::ZERO).unwrap();
        assert_eq!(stream_ends.w, stream_full.w);
        assert_eq!(stream_ends.h, stream_full.h);
        assert_eq!(stream_ends.objective[1], stream_full.objective[iters]);
    }

    /// Greedy max-cosine one-to-one matching between fitted and true W
    /// columns; returns matched cosines in greedy order.
    fn greedy_match(fitted_cols: &[Vec<f64>], true_cols: &[Vec<f64>]) -> Vec<f64> {
        let mut pairs: Vec<(usize, usize, f64)> = Vec::new();
        for (i, fw) in fitted_cols.iter().enumerate() {
            for (t, tw) in true_cols.iter().enumerate() {
                pairs.push((i, t, cosine(fw, tw)));
            }
        }
        // Stable sort on descending cosine; insertion order fixes ties, so
        // the matching is deterministic.
        pairs.sort_by(|a, b| b.2.partial_cmp(&a.2).unwrap());
        let mut matched = Vec::new();
        let mut used_f = vec![false; fitted_cols.len()];
        let mut used_t = vec![false; true_cols.len()];
        while matched.len() < fitted_cols.len().min(true_cols.len()) {
            let pos = pairs
                .iter()
                .position(|&(i, t, _)| !used_f[i] && !used_t[t])
                .expect("matching impossible");
            let (i, t, c) = pairs[pos];
            used_f[i] = true;
            used_t[t] = true;
            matched.push(c);
        }
        matched
    }

    fn column(mat: &[f64], rows: usize, cols: usize, c: usize) -> Vec<f64> {
        (0..rows).map(|r| mat[r * cols + c]).collect()
    }

    // ------------------------------------------------------------------
    // Golden vectors (hand-derived, 2×2 counts, k = 1)
    //
    // V = [[2, 0], [0, 4]], W0 = [[1], [2]], H0 = [[0.5, 0.5]].
    // With k = 1 the KL H step is the closed-form EM optimum
    // (h_j ← colsum_j / Σ_i w_i) and the W step is (w_i ← rowsum_i / Σ_j h_j),
    // so every number below is exact rational arithmetic plus ln.
    // ------------------------------------------------------------------

    #[test]
    fn golden_kl_2x2_k1_two_iterations() {
        let v = [2.0, 0.0, 0.0, 4.0];
        let w0 = [1.0, 2.0];
        let h0 = [0.5, 0.5];
        let fit = fit_kl_with_init(&v, 2, 2, 1, &w0, &h0, 2).unwrap();

        // objective[0] = 2·ln4 − 3/2 + 1/2 + 1 + 4·ln4 − 3 = 6·ln4 − 3.
        assert!((fit.objective[0] - (6.0 * 4.0f64.ln() - 3.0)).abs() < 1e-9);
        // After iteration 1: h = [2/3, 4/3], w = [1, 2] (rowsum/Σh = [2,4]/2).
        // WH = [2/3, 4/3, 4/3, 8/3], so
        // objective[1] = 2·ln3 + 4·ln(3/2)  (zero channels contribute WH).
        assert!((fit.objective[1] - (2.0 * 3.0f64.ln() + 4.0 * (1.5f64).ln())).abs() < 1e-9);
        assert!((fit.w[0] - 1.0).abs() < 1e-12);
        assert!((fit.w[1] - 2.0).abs() < 1e-12);
        assert!((fit.h[0] - 2.0 / 3.0).abs() < 1e-12);
        assert!((fit.h[1] - 4.0 / 3.0).abs() < 1e-12);
        // Iteration 2 is the exact K=1 MLE fixed point: both multiplicative
        // ratios are exactly 1 (up to one ulp of round-to-even), so the
        // state and the trace stay put.
        assert!((fit.objective[2] - fit.objective[1]).abs() < 1e-12);
        assert!((fit.h[0] - 2.0 / 3.0).abs() < 1e-12);
        assert!(fit.iterations == 2 && fit.objective.len() == 3);
    }

    #[test]
    fn golden_eu_2x2_k1_one_iteration() {
        let v = [2.0, 0.0, 0.0, 4.0];
        let w0 = [1.0, 2.0];
        let h0 = [0.5, 0.5];
        let fit = fit_eu_with_init(&v, 2, 2, 1, &w0, &h0, 1).unwrap();

        // SSE at init: (3/2)² + (1/2)² + 1² + 3² = 25/2.
        assert!((fit.objective[0] - 12.5).abs() < 1e-9);
        // H step solves h = WᵀV/‖W‖² = [2, 8]/5 exactly; W step solves
        // w = VHᵀ/‖h‖² = [0.8, 6.4]/2.72 = [5/17, 40/17]. Residuals give
        // SSE = (32² + 8² + 16² + 4²)/17² = 1360/289.
        assert!((fit.objective[1] - 1360.0 / 289.0).abs() < 1e-9);
        assert!((fit.w[0] - 5.0 / 17.0).abs() < 1e-12);
        assert!((fit.w[1] - 40.0 / 17.0).abs() < 1e-12);
        assert!((fit.h[0] - 0.4).abs() < 1e-12);
        assert!((fit.h[1] - 1.6).abs() < 1e-12);
        // Monotone decrease across the single iteration.
        assert!(fit.objective[1] < fit.objective[0]);
    }

    // ------------------------------------------------------------------
    // MM monotonicity (P0 property) on seeded random count grids
    // ------------------------------------------------------------------

    #[test]
    fn kl_trace_monotone_random_count_grid() {
        let master = 2026u64;
        let grid = [
            (5usize, 7usize, 2usize),
            (16, 10, 3),
            (33, 9, 4),
            (7, 25, 3),
            (12, 12, 5),
        ];
        for (case, &(m, n, k)) in grid.iter().enumerate() {
            let mut rng = MsRng::from_stream(
                master,
                StreamId { replicate: case as u64, rank: m as u64, fold: n as u64 },
            );
            let v = random_counts(&mut rng, m, n);
            let fit = fit_kl(&v, m, n, k, 60, master + case as u64).unwrap();
            assert_monotone(&fit.objective);
            assert_all_finite(&fit.objective);
        }
    }

    #[test]
    fn eu_trace_monotone_random_count_grid() {
        let master = 77u64;
        let grid = [
            (5usize, 7usize, 2usize),
            (16, 10, 3),
            (33, 9, 4),
            (7, 25, 3),
            (12, 12, 5),
        ];
        for (case, &(m, n, k)) in grid.iter().enumerate() {
            let mut rng = MsRng::from_stream(
                master,
                StreamId { replicate: 50 + case as u64, rank: m as u64, fold: n as u64 },
            );
            let v = random_counts(&mut rng, m, n);
            let fit = fit_eu(&v, m, n, k, 60, master + case as u64).unwrap();
            assert_monotone(&fit.objective);
            assert_all_finite(&fit.objective);
        }
    }

    // ------------------------------------------------------------------
    // Separable synthetic recovery: W_true(96×3)·H_true(3×20) counts, k=3
    //
    // Construction (see `separable_truth`): separable dictionary (32
    // exclusive anchor channels per signature) + semi-pure exposures.
    // The near-pure sample groups are what pin the dictionary rays: the
    // factorization is then unique up to per-column scale and permutation,
    // which makes the matching tolerance below a test of the kernel, not
    // of identifiability. (A background-leveled or densely mixed truth is
    // NOT recoverable to this tolerance by ANY NMF variant — non-uniqueness,
    // not optimizer quality; see near_flat_signatures_smoke for that
    // regime.)
    //
    // Acceptance (D11 numerical-protocol equivalence, fixed seed + cosine
    // tolerance): reconstruction cosine ≥ 0.999; greedy-matched W columns
    // cosine ≥ 0.99 (scale-free match, per-column permutation resolved by
    // greedy max-cosine with deterministic tie-break).
    // ------------------------------------------------------------------

    /// Separable truth with the sample-purity structure that makes the
    /// dictionary identifiable: each signature owns 32 exclusive anchor
    /// channels (uniform in [0.5, 1.5), exactly 0 elsewhere; columns
    /// normalized to sum 1), and the 20 samples come in four groups of 5 —
    /// near-pure on signature 0/1/2 (cross-exposure ≤ 5%) and one fully
    /// mixed group. Anchor channels alone do NOT pin W: with dense
    /// strictly-positive exposures, `T = I + εS (S ≥ 0)` yields an equally
    /// exact alternative factorization (`W_true·T ≥ 0`, `T⁻¹H_true > 0`),
    /// so near-pure samples are the identifiability carrier — same
    /// mechanism real cohorts rely on (acute/pure tumors).
    fn separable_truth(seed: u64) -> (Vec<f64>, Vec<f64>, Vec<f64>) {
        let (m, n, k) = (96usize, 20usize, 3usize);
        let mut rng = MsRng::from_stream(seed, StreamId { replicate: 1, rank: 2, fold: 3 });
        let mut w = vec![0.0f64; m * k];
        for s in 0..k {
            let mut col: Vec<f64> = (0..m)
                .map(|i| {
                    if i / 32 == s {
                        0.5 + uniform(&mut rng)
                    } else {
                        0.0
                    }
                })
                .collect();
            let sum: f64 = col.iter().sum();
            for x in col.iter_mut() {
                *x /= sum;
            }
            for i in 0..m {
                w[i * k + s] = col[i];
            }
        }
        let mut h = vec![0.0f64; k * n];
        for j in 0..n {
            let dom = j / 5; // 0, 1, 2 near-pure groups; group 3 = mixed
            for s in 0..k {
                h[s * n + j] = if dom == 3 || s == dom {
                    500.0 + 1000.0 * uniform(&mut rng)
                } else {
                    50.0 * uniform(&mut rng) // ≤ 5% cross-exposure
                };
            }
        }
        let v = matmul(&w, &h, m, n, k);
        (v, w, h)
    }

    #[test]
    fn separable_recovery_kl() {
        let (v, w_true, _h_true) = separable_truth(0xBEEF);
        let (m, n, k) = (96usize, 20usize, 3usize);
        let fit = fit_kl(&v, m, n, k, 500, 42).unwrap();
        assert_monotone(&fit.objective);
        let wh = matmul(&fit.w, &fit.h, m, n, k);
        let recon = cosine(&v, &wh);
        assert!(recon >= 0.999, "reconstruction cosine {recon}");
        let true_cols: Vec<Vec<f64>> = (0..k).map(|s| column(&w_true, m, k, s)).collect();
        let fitted_cols: Vec<Vec<f64>> = (0..k).map(|s| column(&fit.w, m, k, s)).collect();
        for c in greedy_match(&fitted_cols, &true_cols) {
            assert!(c >= 0.99, "matched W column cosine {c}");
        }
    }

    #[test]
    fn separable_recovery_eu() {
        let (v, w_true, _h_true) = separable_truth(0xBEEF);
        let (m, n, k) = (96usize, 20usize, 3usize);
        // EU-MU converges more slowly than KL-MU on this scale (linear rate
        // with a worse constant); 2000 fixed iterations buy the same
        // recovery margin at negligible cost for this problem size.
        let fit = fit_eu(&v, m, n, k, 2000, 42).unwrap();
        assert_monotone(&fit.objective);
        let wh = matmul(&fit.w, &fit.h, m, n, k);
        let recon = cosine(&v, &wh);
        assert!(recon >= 0.999, "reconstruction cosine {recon}");
        let true_cols: Vec<Vec<f64>> = (0..k).map(|s| column(&w_true, m, k, s)).collect();
        let fitted_cols: Vec<Vec<f64>> = (0..k).map(|s| column(&fit.w, m, k, s)).collect();
        for c in greedy_match(&fitted_cols, &true_cols) {
            assert!(c >= 0.99, "matched W column cosine {c}");
        }
    }

    // ------------------------------------------------------------------
    // ε behavior: structural zero channels (all-zero rows and a zero
    // column) exercise the max(·, ε) ratio path and the log(ε + ·)
    // objective path; the fit must stay NaN/Inf-free (ARCH §2.3).
    // ------------------------------------------------------------------

    #[test]
    fn zero_channels_stay_finite_kl_and_eu() {
        let (m, n, k) = (12usize, 8usize, 3usize);
        let mut rng = MsRng::from_stream(9, StreamId { replicate: 3, rank: 1, fold: 1 });
        let mut v = random_counts(&mut rng, m, n);
        for j in 0..n {
            v[3 * n + j] = 0.0; // dead channel row
            v[7 * n + j] = 0.0;
            v[j] = 0.0; // zero channel, row 0
        }
        for i in 0..m {
            v[i * n + 5] = 0.0; // dead sample column
        }
        let kl = fit_kl(&v, m, n, k, 100, 7).unwrap();
        assert_all_finite(&kl.w);
        assert_all_finite(&kl.h);
        assert_all_finite(&kl.objective);
        assert_monotone(&kl.objective);
        let eu = fit_eu(&v, m, n, k, 100, 7).unwrap();
        assert_all_finite(&eu.w);
        assert_all_finite(&eu.h);
        assert_all_finite(&eu.objective);
        assert_monotone(&eu.objective);
    }

    // ------------------------------------------------------------------
    // Determinism: the same call twice must be bit-identical (fixed loop
    // order, no parallelism, ARCH §2.6).
    // ------------------------------------------------------------------

    #[test]
    fn seeded_fit_is_bit_identical_across_runs() {
        let mut rng = MsRng::from_stream(5, StreamId { replicate: 8, rank: 8, fold: 8 });
        let v = random_counts(&mut rng, 20, 14);
        for seed in [0u64, 42, 0xDEAD_BEEF] {
            let a = fit_kl(&v, 20, 14, 3, 40, seed).unwrap();
            let b = fit_kl(&v, 20, 14, 3, 40, seed).unwrap();
            assert_eq!(a, b);
            let c = fit_eu(&v, 20, 14, 3, 40, seed).unwrap();
            let d = fit_eu(&v, 20, 14, 3, 40, seed).unwrap();
            assert_eq!(c, d);
        }
    }

    /// Different seeds give different (symmetry-broken) fits; the all-equal
    /// constant fill would clone the W columns forever.
    #[test]
    fn seeded_init_breaks_column_symmetry() {
        let mut rng = MsRng::from_stream(5, StreamId { replicate: 8, rank: 8, fold: 8 });
        let v = random_counts(&mut rng, 20, 14);
        let fit = fit_kl(&v, 20, 14, 3, 30, 11).unwrap();
        let c0 = column(&fit.w, 20, 3, 0);
        let c1 = column(&fit.w, 20, 3, 1);
        assert!(cosine(&c0, &c1) < 0.9999, "W columns stayed clones");
    }

    // ------------------------------------------------------------------
    // Flat-signature stability smoke (same spirit as U-M1s-01's
    // ill-conditioned Gram case): two near-flat, mutually near-parallel
    // signatures plus one spiky one; the kernel must not diverge and must
    // reconstruct the catalog. Recovery quality of the flat pair is NOT
    // asserted — flat-signature resolution is the identifiability problem
    // the later volume/correlation engines exist for.
    // ------------------------------------------------------------------

    #[test]
    fn near_flat_signatures_smoke() {
        let (m, n, k) = (96usize, 12usize, 3usize);
        let mut rng = MsRng::from_stream(0xF1A7, StreamId { replicate: 4, rank: 4, fold: 4 });
        let mut w = vec![0.0f64; m * k];
        for s in 0..k {
            let mut col: Vec<f64> = (0..m)
                .map(|i| match s {
                    // Two near-flat signatures differing only by small noise.
                    0 => 1.0 + 0.05 * uniform(&mut rng),
                    1 => 1.0 + 0.05 * uniform(&mut rng),
                    // One spiky signature concentrated on block 0.
                    _ => {
                        if i < 8 {
                            5.0 + uniform(&mut rng)
                        } else {
                            0.01 * uniform(&mut rng)
                        }
                    }
                })
                .collect();
            let sum: f64 = col.iter().sum();
            for x in col.iter_mut() {
                *x /= sum;
            }
            for i in 0..m {
                w[i * k + s] = col[i];
            }
        }
        let h: Vec<f64> = (0..k * n)
            .map(|_| 400.0 + 800.0 * uniform(&mut rng))
            .collect();
        let v = matmul(&w, &h, m, n, k);

        let fit = fit_kl(&v, m, n, k, 800, 21).unwrap();
        assert_monotone(&fit.objective);
        assert_all_finite(&fit.w);
        assert_all_finite(&fit.h);
        let wh = matmul(&fit.w, &fit.h, m, n, k);
        let recon = cosine(&v, &wh);
        assert!(recon >= 0.99, "flat-case reconstruction cosine {recon}");

        let fit_eu_flat = fit_eu(&v, m, n, k, 400, 21).unwrap();
        assert_monotone(&fit_eu_flat.objective);
        let wh_eu = matmul(&fit_eu_flat.w, &fit_eu_flat.h, m, n, k);
        let recon_eu = cosine(&v, &wh_eu);
        assert!(
            recon_eu >= 0.99,
            "flat-case EU reconstruction cosine {recon_eu}"
        );
    }
    // ------------------------------------------------------------------
    // Stream-addressed init face (U-M1s-05): `fit_kl_on_stream` must agree
    // bit-for-bit with `fit_kl` on the zero stream (the refactor is pure
    // plumbing, the kernel loop is untouched), and distinct canonical
    // streams must break symmetry differently (disjoint generator state).
    // ------------------------------------------------------------------

    #[test]
    fn fit_kl_on_zero_stream_equals_fit_kl() {
        let mut rng = MsRng::from_stream(5, StreamId { replicate: 8, rank: 8, fold: 8 });
        let v = random_counts(&mut rng, 20, 14);
        for seed in [0u64, 42, 0xDEAD_BEEF] {
            let a = fit_kl(&v, 20, 14, 3, 30, seed).unwrap();
            let b = fit_kl_on_stream(&v, 20, 14, 3, 30, seed, StreamId::ZERO).unwrap();
            assert_eq!(a, b);
        }
    }

    #[test]
    fn fit_kl_replicate_streams_are_isolated() {
        let mut rng = MsRng::from_stream(5, StreamId { replicate: 8, rank: 8, fold: 8 });
        let v = random_counts(&mut rng, 20, 14);
        let master = 42u64;
        // Replicate r runs on StreamId { replicate: r, rank: 0, fold: 0 }:
        // the frozen per-replicate layout of the parallel drivers.
        let fits: Vec<NmfFit> = (0..4u64)
            .map(|r| {
                fit_kl_on_stream(
                    &v,
                    20,
                    14,
                    3,
                    30,
                    master,
                    StreamId { replicate: r, rank: 0, fold: 0 },
                )
                .unwrap()
            })
            .collect();
        // Same stream → identical fit; different replicate streams →
        // different symmetry-broken fits (initializers are disjoint).
        for (r, fit) in fits.iter().enumerate() {
            let again = fit_kl_on_stream(
                &v,
                20,
                14,
                3,
                30,
                master,
                StreamId { replicate: r as u64, rank: 0, fold: 0 },
            )
            .unwrap();
            assert_eq!(fit, &again);
        }
        for i in 0..fits.len() {
            for j in (i + 1)..fits.len() {
                assert_ne!(fits[i], fits[j], "replicates {i} and {j} collide");
            }
        }
    }

    // ------------------------------------------------------------------
    // Structural properties and validation
    // ------------------------------------------------------------------

    #[test]
    fn zero_init_entries_are_absorbing() {
        // Documented MU property: an exact-zero init entry stays exactly 0.
        let v = [2.0, 1.0, 3.0, 1.0, 4.0, 0.0, 1.0, 2.0, 5.0];
        let w0 = [1.0, 0.0, 1.0, 1.0, 1.0, 1.0]; // W[0][1] = 0
        let h0 = [1.0, 1.0, 1.0, 1.0, 1.0, 1.0];
        let kl = fit_kl_with_init(&v, 3, 3, 2, &w0, &h0, 5).unwrap();
        assert_eq!(kl.w[1], 0.0);
        let eu = fit_eu_with_init(&v, 3, 3, 2, &w0, &h0, 5).unwrap();
        assert_eq!(eu.w[1], 0.0);
    }

    #[test]
    fn zero_iterations_returns_initializer() {
        let v = [2.0, 0.0, 0.0, 4.0];
        let w0 = [1.0, 2.0];
        let h0 = [0.5, 0.5];
        let fit = fit_kl_with_init(&v, 2, 2, 1, &w0, &h0, 0).unwrap();
        assert_eq!(fit.iterations, 0);
        assert_eq!(fit.objective.len(), 1);
        assert_eq!(fit.w, w0.to_vec());
        assert_eq!(fit.h, h0.to_vec());
        assert!((fit.objective[0] - (6.0 * 4.0f64.ln() - 3.0)).abs() < 1e-9);
    }

    #[test]
    fn input_validation_errors() {
        let v = [1.0, 2.0, 3.0, 4.0];
        // k = 0.
        assert_eq!(fit_kl(&v, 2, 2, 0, 1, 0).unwrap_err().topic(), "argument");
        // Storage mismatch.
        assert_eq!(
            fit_kl(&v[..3], 2, 2, 1, 1, 0).unwrap_err().topic(),
            "argument"
        );
        // NaN / negative counts with 1-based indices attached.
        let err = fit_kl(&[1.0, f64::NAN, 3.0, 4.0], 2, 2, 1, 1, 0).unwrap_err();
        assert_eq!(err.topic(), "na");
        assert_eq!(err.i, Some(1));
        assert_eq!(err.j, Some(2));
        let err = fit_eu(&[1.0, -2.0, 3.0, 4.0], 2, 2, 1, 1, 0).unwrap_err();
        assert_eq!(err.topic(), "argument");
        // Bad initializer shapes / values.
        let err = fit_kl_with_init(&v, 2, 2, 1, &[1.0, 2.0, 3.0], &[0.5, 0.5], 1).unwrap_err();
        assert_eq!(err.topic(), "argument");
        let err = fit_eu_with_init(&v, 2, 2, 1, &[1.0, f64::INFINITY], &[0.5, 0.5], 1).unwrap_err();
        assert_eq!(err.topic(), "na");
        // Negative initializer.
        let err = fit_kl_with_init(&v, 2, 2, 1, &[1.0, -1.0], &[0.5, 0.5], 1).unwrap_err();
        assert_eq!(err.topic(), "argument");
    }

    /// The seeded init contract: with `max_iter = 0` the returned factors
    /// are the raw initializer — strictly positive (open interval, so the
    /// MU zero-absorbing property is never armed) and bounded by the data
    /// scale `(mean(V)/k).sqrt()`.
    #[test]
    fn seeded_init_contract_open_interval_and_scale() {
        let (v, _w, _h) = separable_truth(0xCAFE);
        let (m, n, k) = (96usize, 20usize, 3usize);
        let fit = fit_kl(&v, m, n, k, 0, 1).unwrap();
        let mean: f64 = v.iter().sum::<f64>() / (m * n) as f64;
        let scale = (mean / k as f64).sqrt();
        assert!(fit.w.iter().all(|&x| x > 0.0 && x <= scale));
        assert!(fit.h.iter().all(|&x| x > 0.0 && x <= scale));
        // And the documented draw order: W first, then H, from one stream —
        // same seed therefore reproduces the identical initializer.
        let again = fit_kl(&v, m, n, k, 0, 1).unwrap();
        assert_eq!(fit, again);
    }
}
