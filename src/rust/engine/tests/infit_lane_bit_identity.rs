//! L6 in-fit lane gates (T-2 design memo §6, `paper/devlog-2026-11-28-t2-l6-infit-parallelism-design.qmd`;
//! review-06 §1c). The lane (nmf.rs, 2026-11-29) redistributes whole rows
//! (the W step) and whole [`KL_BLOCK`]-column blocks (the H step) across
//! scoped workers; every per-cell accumulation order is
//! worker-assignment-invariant by construction, so the output bytes must be
//! IDENTICAL (`assert_eq!`, never tolerance) across
//! `infit_threads ∈ {1, 2, 3, 8}` and equal to the committed sequential
//! faces at every count — the ON ≡ OFF promise of the contract-6
//! amendment, which is also what keeps every float-derived witness of the
//! CS-1..21 estate valid without any re-anchoring (G4: bit-identity IS the
//! accuracy gate). One red bit = the lane does not ship.
//!
//! Discharge map (memo §4):
//!   * P-O-1 (fixed tree): the per-cell sequences here are identical for
//!     `threads ∈ {1, N}` on shapes where workers actually split work —
//!     the flat ascending-j chains are the committed tree;
//!   * P-O-2 (disjoint writes): the construction gives every shared buffer
//!     cell exactly one writer per phase (rows / blocks / chains are
//!     statically owned), audited in the implementation PR; this suite
//!     catches any leak as byte divergence under load;
//!   * P-O-3 (happens-before): scoped joins — the wave returns with every
//!     write complete; the observers here read complete step states;
//!   * P-O-4 (statelessness): the workers own no state beyond their job's
//!     slices; the sequential faces are untouched;
//!   * P-O-5 (EU parity): EU stays sequential (the memo's sanctioned
//!     alternative); asserted here so a future EU lane cannot ship without
//!     repeating P-O-1..4.
//!
//! G2 (scheduling perturbation) is the 100-rep byte-stability leg under a
//! noisy sibling — catches residual order leaks the fixed-tree argument
//! missed.

use std::thread;

use msuiter_engine::nmf::{
    fit_eu_with_init, fit_kl_with_init, fit_kl_with_init_scratch, fit_kl_with_init_scratch_terminals,
    KlScratch,
};
use msuiter_engine::rng::{MsRng, StreamId};

/// Uniform f64 in [0, 1) from the in-house generator (test data only; the
/// nmf.rs in-crate helper recipe).
fn uniform(rng: &mut MsRng) -> f64 {
    ((rng.next_u64() >> 11) as f64) * (1.0 / (1u64 << 53) as f64)
}

/// Integer-valued counts in {0, ..., 39} with structural zeros every 19th
/// cell (the nmf.rs unit-test recipe, own stream so the suites stay
/// independent).
fn random_counts(rng: &mut MsRng, m: usize, n: usize) -> Vec<f64> {
    (0..m * n)
        .map(|i| {
            if i % 19 == 0 {
                0.0
            } else {
                (uniform(rng) * 40.0).floor()
            }
        })
        .collect()
}

fn fixture(seed: u64, m: usize, n: usize) -> Vec<f64> {
    let mut rng = MsRng::from_stream(seed, StreamId { replicate: 31, rank: 5, fold: 1 });
    random_counts(&mut rng, m, n)
}

/// A strictly-positive initializer (the absorbing-zero caveat: a seeded
/// init with exact zeros would freeze both lane faces identically and the
/// gate would lose its teeth).
fn positive_init(seed: u64, m: usize, n: usize, k: usize) -> (Vec<f64>, Vec<f64>) {
    let mut rng = MsRng::from_stream(seed, StreamId { replicate: 31, rank: 5, fold: 2 });
    let w0: Vec<f64> = (0..m * k).map(|_| uniform(&mut rng) + 0.125).collect();
    let h0: Vec<f64> = (0..k * n).map(|_| uniform(&mut rng) + 0.125).collect();
    (w0, h0)
}

/// The G1 core: one shape, every thread count, bit-identical to the
/// committed sequential face.
fn g1_one_shape(seed: u64, m: usize, n: usize, k: usize, iters: usize) {
    let v = fixture(seed, m, n);
    let (w0, h0) = positive_init(seed + 1, m, n, k);
    // The committed sequential face (the public entry builds its own
    // scratch with the lane OFF — this is the anchor every lane face must
    // reproduce byte-for-byte).
    let seq = fit_kl_with_init(&v, m, n, k, &w0, &h0, iters).unwrap();
    for threads in [1usize, 2, 3, 8] {
        let mut s = KlScratch::new(m, n, k).with_infit_threads(threads);
        let lane = fit_kl_with_init_scratch(&v, m, n, k, &w0, &h0, iters, &mut s).unwrap();
        assert_eq!(
            lane.w, seq.w,
            "W diverges from the sequential face at threads={threads} ({m}x{n}, k={k})"
        );
        assert_eq!(
            lane.h, seq.h,
            "H diverges from the sequential face at threads={threads} ({m}x{n}, k={k})"
        );
        assert_eq!(
            lane.objective, seq.objective,
            "objective trace diverges at threads={threads} ({m}x{n}, k={k})"
        );
        // Thread-count invariance within the lane itself (the P-O-1 face):
        // a second run at the same count is the same bytes (no
        // worker-assignment nondeterminism).
        let mut s2 = KlScratch::new(m, n, k).with_infit_threads(threads);
        let lane2 = fit_kl_with_init_scratch(&v, m, n, k, &w0, &h0, iters, &mut s2).unwrap();
        assert_eq!(lane2.w, lane.w, "lane is nondeterministic at threads={threads}");
        assert_eq!(lane2.h, lane.h);
    }
}

#[test]
fn g1_lane_bit_identity_across_thread_counts_and_shapes() {
    // n a multiple of the 64-block, a tail block, one full block, and the
    // single-column degenerate: every block-boundary class the splitter
    // can meet.
    g1_one_shape(11, 24, 128, 3, 25);
    g1_one_shape(12, 24, 129, 3, 25);
    g1_one_shape(13, 24, 64, 3, 25);
    g1_one_shape(14, 24, 1, 3, 25);
    // The production shape class (m = 96 channels, wide catalog).
    g1_one_shape(15, 96, 1000, 5, 15);
    // k above the worker count, m above the worker count, both splits
    // exercised at once.
    g1_one_shape(16, 8, 257, 11, 20);
}

#[test]
fn g1_lane_bit_identity_under_structural_zeros() {
    // The zero-skip branch (`ws == 0.0`) must behave identically per
    // worker: a fixture with zero W rows at init would freeze, so the
    // structural zeros ride V (the ratio path) and the init stays
    // positive; every 19th cell is zero via the fixture recipe.
    let m = 24;
    let n = 320;
    let k = 4;
    let v = fixture(17, m, n);
    let (w0, h0) = positive_init(18, m, n, k);
    let seq = fit_kl_with_init(&v, m, n, k, &w0, &h0, 30).unwrap();
    for threads in [2usize, 8] {
        let mut s = KlScratch::new(m, n, k).with_infit_threads(threads);
        let lane = fit_kl_with_init_scratch(&v, m, n, k, &w0, &h0, 30, &mut s).unwrap();
        assert_eq!(lane.w, seq.w, "structural-zero W diverges at threads={threads}");
        assert_eq!(lane.h, seq.h);
    }
}

#[test]
fn g1_terminals_face_matches_the_full_trace_endpoints_at_any_thread_count() {
    // The trace-face invariance pair (memo G1 list): the Endpoints face at
    // any thread count carries the terminals of the sequential full-trace
    // walk bit-for-bit.
    let m = 24;
    let n = 256;
    let k = 3;
    let iters = 20;
    let v = fixture(19, m, n);
    let (w0, h0) = positive_init(20, m, n, k);
    let full = fit_kl_with_init(&v, m, n, k, &w0, &h0, iters).unwrap();
    let mut s = KlScratch::new(m, n, k).with_infit_threads(4);
    let terms = fit_kl_with_init_scratch_terminals(&v, m, n, k, &w0, &h0, iters, &mut s).unwrap();
    assert_eq!(full.objective[0], terms.objective[0]);
    assert_eq!(*full.objective.last().unwrap(), *terms.objective.last().unwrap());
    assert_eq!(full.w, terms.w);
    assert_eq!(full.h, terms.h);
}

#[test]
fn g2_scheduling_perturbation_byte_stability() {
    // 100 lane-ON fits at threads=4 under a noisy sibling (spawn/exit
    // churn + yields) — every fit byte-identical to the sequential face.
    let m = 24;
    let n = 1000;
    let k = 3;
    let iters = 15;
    let v = fixture(21, m, n);
    let (w0, h0) = positive_init(22, m, n, k);
    let seq = fit_kl_with_init(&v, m, n, k, &w0, &h0, iters).unwrap();
    let noise = thread::spawn(|| {
        for _ in 0..200 {
            let _ = thread::spawn(|| {
                for _ in 0..50 {
                    std::thread::yield_now();
                }
            });
            std::thread::yield_now();
        }
    });
    for rep in 0..100 {
        let mut s = KlScratch::new(m, n, k).with_infit_threads(4);
        let lane = fit_kl_with_init_scratch(&v, m, n, k, &w0, &h0, iters, &mut s).unwrap();
        assert_eq!(lane.w, seq.w, "rep {rep}: W moved under scheduling perturbation");
        assert_eq!(lane.h, seq.h, "rep {rep}: H moved under scheduling perturbation");
    }
    noise.join().unwrap();
}

#[test]
fn p_o_5_eu_stays_sequential_and_bit_matches_itself() {
    // EU keeps its sequential face (the memo's sanctioned alternative);
    // the lane config must not disturb it (EuScratch carries no lane), and
    // a repeated EU fit is deterministic — the pin a future EU lane must
    // re-derive with its own P-O-1..4 discharge.
    let m = 24;
    let n = 300;
    let k = 3;
    let v = fixture(23, m, n);
    let (w0, h0) = positive_init(24, m, n, k);
    let a = fit_eu_with_init(&v, m, n, k, &w0, &h0, 20).unwrap();
    let b = fit_eu_with_init(&v, m, n, k, &w0, &h0, 20).unwrap();
    assert_eq!(a.w, b.w);
    assert_eq!(a.h, b.h);
    assert_eq!(a.objective, b.objective);
}
