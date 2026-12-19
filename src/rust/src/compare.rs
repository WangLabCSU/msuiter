//! Null-distribution faces for the M4 `ms_compare()` calibration library
//! (U-M4-01; design memo `paper/devlog-2026-10-04-M4-01-design-memo.qmd`
//! §2/§5) — the pure (R-type-free) heart of `ms_compare_null_rust`.
//!
//! # The two frozen null families (D13: estimation object = null quantiles;
//! generative model = these families; calibration protocol = MC; failure
//! condition = the frozen MC-SE tolerance, enforced at the R face)
//!
//! * [`NullFamily::SignatureUniform`] — the "unrelated signatures at
//!   channel count m" null: one draw = cosine between two independent
//!   uniform `Dirichlet(1, …, 1)` signatures over m channels
//!   (`engine::resample::dirichlet_uniform`). The closed-form anchors are the
//!   exact moment identities `E⟨x,y⟩ = 1/m`, `E‖x‖² = 2/(m+1)` and the
//!   large-m delta approximation `E[cos] ≈ (m+1)/(2m)` — the test layer
//!   pins the MC against all three. Islam 2022's "random 96-vector chance
//!   baseline ≈ 0.75" is a DIFFERENT family construction and is explicitly
//!   not an anchor here (memo §2).
//! * [`NullFamily::Catalog`] — the "reconstruction at this burden" null
//!   (the null-calibration semantics of the capability matrix's "by channel count × burden"): a
//!   truth μ is drawn once per call from the same uniform family and held
//!   fixed, then each draw reconstructs it at burden N —
//!   `Multinomial(N, μ)` (exact-N main arm) or the NB(μ, κ) stress arm
//!   ([`GenerativeArm`] string grammar shared with the calibration driver)
//!   — and the draw's cosine is `cos(counts/N, μ)`. The (m, N)
//!   parameterization is deliberately marginal over μ (uniform): the
//!   per-signature entropy-matched null is the recorded upgrade arm, not
//!   this face.
//!
//! # Stream layout (PCG64 canonical layout v1)
//!
//! `StreamId { replicate: COMPARE_NULL_REPLICATE + family_band, rank:
//! family_band, fold: 0 }` with family bands 1/2/3 (signature /
//! multinomial / NB) and band 4 for the shape-conditional null. The
//! U-M4-01 audit found the first sketch's
//! `replicate: 0` band colliding with the M3b MC calibration streams
//! (replicate 0, rank = 1-based cell id), the thread probe and the
//! consensus restarts — the nulls now live on an exclusive high
//! replicate band (`u64::MAX − 4 + band`) that no real face can reach
//! (bootstrap/MC/CV replicate counters are bounded by small budgets), so
//! at one master seed the null keystreams are disjoint from every other
//! face's. The catalog families draw μ first, then the N draws, all from
//! the one stream: the whole result is a bitwise function of `seed`.
//!
//! # Threads / interrupt (contracts 6/7)
//!
//! Bounded sequential loop (`n_draws` draws, each `O(m + expected
//! Poisson walk)`); no thread pool is created and no cancellation flag is
//! taken — the documented "bounded, declared uninterruptible" decision,
//! the same one as `ms_test_presence_rust`. Callers who need interruptible
//! nulls should loop smaller `n_draws` calls from R.

use msuiter_engine::error::MsError;
use msuiter_engine::resample::{dirichlet_uniform, multinomial, nb_sample};
use msuiter_engine::rng::{MsRng, StreamId};

/// The exclusive high replicate band of the null faces (audit fix): the
/// family band (1..=3, plus 4 for the shape-conditional null) is added to
/// this base, so the null streams sit at
/// `replicate = {u64::MAX-3, -2, -1, MAX}` — unreachable by any real
/// face's replicate counter (bootstrap replicates, MC replicates and CV
/// seeds are all bounded by small user budgets).
const COMPARE_NULL_REPLICATE: u64 = u64::MAX - 4;

/// The family band assigned to the shape-conditional null (`shape_null`).
/// It is a fourth member of the exclusive high band, disjoint from the
/// catalog families' bands 1/2/3, so `shape_null`'s stream sits at
/// `replicate = COMPARE_NULL_REPLICATE + 4 = u64::MAX`, still unreachable
/// by any real face (audit N4: this face was left on `replicate: 0` when
/// the catalog families moved off it, colliding with the M3b MC calibration
/// streams / thread probe / consensus restarts).
const SHAPE_NULL_BAND: u64 = 4;

// The MC-SE tolerance for the null quantiles is frozen at the R face
// (`ms_compare_defaults$mc_se_tol` = 0.01): the kernel reports the
// number, policy lives at the boundary (design memo §5).

/// Batch count for the batch-means MC standard error (frozen).
const MC_BATCHES: usize = 20;

/// The null families (memo §2). The catalog arm reuses the calibration
/// driver's [`crate::calibrate::GenerativeArm`] string grammar so the two
/// faces never grow apart.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum NullFamily {
    /// Two independent uniform Dirichlet signatures (channel count only).
    SignatureUniform,
    /// Truth μ reconstructed at burden N (multinomial or NB stress arm).
    Catalog(crate::calibrate::GenerativeArm),
}

impl NullFamily {
    /// Parse the wire name: `"signature_uniform"`, `"catalog_multinomial"`,
    /// `"catalog_poisson"` (the exact NB limit) or `"catalog_nb:<κ>"`.
    /// Errors list the legal names (contract 4).
    pub fn parse(name: &str) -> Result<Self, MsError> {
        let legal = "\"signature_uniform\", \"catalog_multinomial\", \
                     \"catalog_poisson\" or \"catalog_nb:<size>\"";
        match name {
            "signature_uniform" => Ok(NullFamily::SignatureUniform),
            "catalog_multinomial" => Ok(NullFamily::Catalog(
                crate::calibrate::GenerativeArm::Multinomial,
            )),
            "catalog_poisson" => Ok(NullFamily::Catalog(
                crate::calibrate::GenerativeArm::NegativeBinomial(f64::INFINITY),
            )),
            other => {
                if let Some(size) = other.strip_prefix("catalog_nb:") {
                    let arm = crate::calibrate::GenerativeArm::parse(&format!("nb:{size}"))
                        .map_err(|_| {
                            MsError::new(
                                "argument",
                                format!("catalog_nb size \"{size}\" is not a positive number; \
                                         legal families are {legal}"),
                            )
                        })?;
                    return Ok(NullFamily::Catalog(arm));
                }
                Err(MsError::new(
                    "argument",
                    format!("family \"{other}\" is not one of {legal}"),
                ))
            }
        }
    }

    /// Canonical echo name (the input form for the NB arm is preserved at
    /// the FFI layer; this is the family band name for the stream).
    fn band(self) -> u64 {
        match self {
            NullFamily::SignatureUniform => 1,
            NullFamily::Catalog(crate::calibrate::GenerativeArm::Multinomial) => 2,
            NullFamily::Catalog(_) => 3,
        }
    }
}

/// One null evaluation: the mean/sd over all draws, the batch-means MC
/// standard error of the reported quantiles, and the empirical (type-7)
/// quantiles in caller order. The draws themselves are not returned (the
/// quantiles are the estimation object; echoing 20k draws across the FFI
/// buys nothing).
#[derive(Clone, Debug)]
pub struct NullDraw {
    pub mean: f64,
    pub sd: f64,
    /// Batch-means MC standard error of the REPORTED quantiles: over
    /// [`MC_BATCHES`] consecutive near-equal batches, each batch's type-7
    /// quantile is computed for every requested probability, the
    /// batch-to-batch SE for each probability is `sd(batch quantiles)/√B`,
    /// and this scalar is the maximum across the requested quantiles (so
    /// the gate covers every reported product, not the un-reported mean).
    pub mc_se: f64,
    /// Caller-order empirical type-7 quantiles (bitwise `quantile(type=7)`
    /// semantics of R).
    pub quantiles: Vec<f64>,
}

/// audit #74 P1-1 (measured: a burden 1e12 call hung in
/// `resample::multinomial` for >10 min, witness banked). The null faces
/// are declared bounded-duration uninterruptible (vignettes/articles/ffi-surface.qmd
/// contracts 6/7); an uncapped burden makes that declaration a lie.
/// The burden rides an f64 through `as u64`, so the exact-integer domain
/// of an R double is the outer bound (the `fit.rs` / bootstrap precedent:
/// beyond 2^53 the "whole number" gate is vacuous).
pub(crate) const NULL_BURDEN_EXACT_MAX: f64 = (1u64 << 53) as f64;
/// audit #74 P1-1: the multinomial arms burn one stream word per
/// mutation at a measured 2.85e8 words/s on the attested rig; this cap
/// bounds the worst-case single call to ~3 min -- far below a session
/// freeze, far above every legitimate roster scale (<= 1e5 x 200).
pub(crate) const NULL_RESAMPLE_WORD_BUDGET: u128 = 4e10 as u128;

/// Shared burden cap for both multinomial null faces: None = admissible.
fn null_burden_reject(burden: f64, n_draws: usize) -> Option<&'static str> {
    if burden > NULL_BURDEN_EXACT_MAX {
        Some("burden exceeds the 2^53 exact-integer domain of an R double")
    } else if (burden as u128) * (n_draws as u128) > NULL_RESAMPLE_WORD_BUDGET {
        Some("burden x n_draws exceeds the bounded-duration resample budget")
    } else {
        None
    }
}

/// Run one null evaluation (memo §5 contract): `m ≥ 2` channels,
/// `n_draws ≥ 200`, a finite whole `burden ≥ 1` for the catalog families
/// (the one integer-burden rule: every arm draws and divides by the same
/// whole N), finite quantiles in (0, 1), any `seed ≥ 0`. Every violation
/// is a structured error with 1-based offender coordinates (contract 5),
/// raised before any draw burns work.
pub fn compare_null(
    family: NullFamily,
    m: usize,
    burden: f64,
    n_draws: usize,
    quantiles: &[f64],
    seed: u64,
) -> Result<NullDraw, MsError> {
    if m < 2 {
        return Err(MsError::new(
            "argument",
            format!("null needs at least 2 channels (m=1 cosine is degenerate), got {m}"),
        )
        .with_i(m as i64));
    }
    if n_draws < 200 {
        return Err(MsError::new(
            "argument",
            format!("null needs n_draws >= 200 for a stable MC, got {n_draws}"),
        )
        .with_i(n_draws as i64));
    }
    if let NullFamily::Catalog(_) = family {
        if !burden.is_finite() || burden < 1.0 || burden != burden.floor() {
            return Err(MsError::new(
                "argument",
                format!("catalog nulls need a finite whole burden >= 1, got {burden}"),
            ));
        }
        if let Some(reason) = null_burden_reject(burden, n_draws) {
            return Err(MsError::new(
                "argument",
                format!("catalog nulls refuse an unbounded draw: {reason} (burden {burden}, n_draws {n_draws})"),
            ));
        }
    }
    if quantiles.is_empty() {
        return Err(MsError::new("argument", "quantiles must be non-empty"));
    }
    for (k, &q) in quantiles.iter().enumerate() {
        if !q.is_finite() || q <= 0.0 || q >= 1.0 {
            return Err(MsError::new("argument", "quantiles must lie strictly in (0, 1)")
                .with_i(k as i64 + 1));
        }
    }

    let mut rng = MsRng::from_stream(
        seed,
        StreamId {
            replicate: COMPARE_NULL_REPLICATE + family.band(),
            rank: family.band(),
            fold: 0,
        },
    );

    // The catalog truth: drawn once per call from the uniform family and
    // held fixed across draws (memo §2 — the (m, N) null is marginal over
    // μ, not conditional on a caller signature).
    let truth: Option<Vec<f64>> = match family {
        NullFamily::Catalog(_) => Some(dirichlet_uniform(&mut rng, m)),
        NullFamily::SignatureUniform => None,
    };
    let truth_norm = truth
        .as_ref()
        .map(|mu| mu.iter().map(|&v| v * v).sum::<f64>().sqrt());

    let mut draws = Vec::with_capacity(n_draws);
    for r in 0..n_draws {
        let c = match family {
            NullFamily::SignatureUniform => {
                let x = dirichlet_uniform(&mut rng, m);
                let y = dirichlet_uniform(&mut rng, m);
                cosine(&x, &y)
            }
            NullFamily::Catalog(crate::calibrate::GenerativeArm::Multinomial) => {
                let mu = truth.as_ref().unwrap();
                // One integer-burden rule: the whole burden N is validated at
                // the face, and every arm draws and divides by that same N.
                let n = burden as u64;
                let counts = multinomial(&mut rng, mu, n);
                let total = n as f64;
                // ‖p̂‖ = ‖counts‖/total: the reconstruction is counts/total,
                // so the norm must live on the same share scale as the dot
                // (audited fix — the first sketch fed ‖counts‖, scaling the
                // cosine by 1/total).
                let norm =
                    counts.iter().map(|&c| (c as f64) * (c as f64)).sum::<f64>().sqrt() / total;
                if norm == 0.0 || truth_norm.unwrap() == 0.0 {
                    return Err(MsError::new("na", "degenerate null draw (zero norm)")
                        .with_i(r as i64 + 1));
                }
                let dot: f64 = mu
                    .iter()
                    .zip(counts.iter())
                    .map(|(&u, &c)| u * (c as f64 / total))
                    .sum();
                dot / (norm * truth_norm.unwrap())
            }
            NullFamily::Catalog(arm_size) => {
                let mu = truth.as_ref().unwrap();
                let size = match arm_size {
                    crate::calibrate::GenerativeArm::NegativeBinomial(s) => s,
                    crate::calibrate::GenerativeArm::Multinomial => unreachable!(),
                };
                // The NB arm takes PER-CHANNEL MEAN COUNTS: the truth is a
                // share vector, so the expected count at burden N is
                // N·μ_c (the multinomial arm gets the same scaling through
                // its N draws — audited fix: the first sketch fed the raw
                // shares and expected a total of 1, making all-zero
                // catalogs likely at every burden).
                let n = burden as u64;
                let mean_c: Vec<f64> = mu.iter().map(|&u| u * n as f64).collect();
                let flat = nb_sample(&mut rng, &mean_c, size, 1);
                let total: f64 = flat.iter().map(|&c| c as f64).sum();
                if total == 0.0 {
                    // The NB stress arm can draw an all-zero catalog at
                    // small burdens: an honest structured failure, not a
                    // silent NaN in the quantiles (contract 4/5).
                    return Err(MsError::new(
                        "na",
                        "NB null draw produced an all-zero catalog (raise the burden)",
                    )
                    .with_i(r as i64 + 1));
                }
                let norm = flat.iter().map(|&c| (c as f64) * (c as f64)).sum::<f64>().sqrt()
                    / total;
                let dot: f64 = mu
                    .iter()
                    .zip(flat.iter())
                    .map(|(&u, &c)| u * (c as f64 / total))
                    .sum();
                dot / (norm * truth_norm.unwrap())
            }
        };
        if !c.is_finite() {
            return Err(MsError::new("na", "null draw produced a non-finite cosine")
                .with_i(r as i64 + 1));
        }
        draws.push(c);
    }

    // Fixed-order reductions: mean/sd over the draws in stream order (no
    // order-sensitive reassociation — the draws are already sequential).
    let n = draws.len() as f64;
    let mean = draws.iter().sum::<f64>() / n;
    let var = draws.iter().map(|&c| (c - mean) * (c - mean)).sum::<f64>() / (n - 1.0);
    let sd = var.sqrt();

    // The reported products are the type-7 quantiles, so the convergence
    // gate is the batch-means SE of those quantiles (max over requested
    // probabilities), not of the un-reported mean.
    let mc_se = quantile_batch_mc_se(&draws, quantiles);

    draws.sort_by(|a, b| a.total_cmp(b));
    let quantile_values = quantiles
        .iter()
        .map(|&q| quantile_type7(&draws, q))
        .collect();

    Ok(NullDraw {
        mean,
        sd,
        mc_se,
        quantiles: quantile_values,
    })
}

/// The shape-conditional reconstruction-noise null (U-M7-pre upgrade
/// arm; the memo's "entropy-matched Dirichlet(alpha*u)" materialized):
/// given a reference profile u (share vector, length m) and a mutation
/// burden N, each draw is `x ~ Multinomial(N, u)/N` and the statistic
/// is `cos(x, u)` -- "could this deviation from the reference arise
/// from sampling noise alone at this shape and burden?" The burden rides
/// the one integer-burden rule: N is a finite whole number >= 1, and the
/// draw and its divisor are that same N. The entropy
/// semantics enter naturally (the shape through u, the noise scale
/// through alpha_total = N, the continuous limit of the multinomial),
/// so no alpha bisection is needed; flat references produce their own
/// tighter nulls automatically.
///
/// Stream layout: `StreamId { replicate: COMPARE_NULL_REPLICATE + 4,
/// rank: 4, fold: 0 }` -- the exclusive high band of the null faces, with
/// band 4 reserved for this shape family (bands 1/2/3 are the
/// signature/catalog families). Audit N4: this face was left on the old
/// `replicate: 0` slot when the catalog families moved off it, colliding
/// with the M3b MC calibration streams / thread probe / consensus restarts.
pub fn shape_null(
    profile: &[f64],
    burden: f64,
    n_draws: usize,
    quantiles: &[f64],
    seed: u64,
) -> Result<NullDraw, MsError> {
    let m = profile.len();
    if m < 2 {
        return Err(MsError::new(
            "argument",
            format!("the shape null needs at least 2 channels, got {m}"),
        )
        .with_i(m as i64));
    }
    // Validate every component BEFORE summing/normalizing: a negative
    // component would reach multinomial() and trip its weights >= 0
    // assertion as a panic across the FFI; NaN/Inf components would poison
    // the normalization silently. Both are structured errors at this face.
    for (i, &v) in profile.iter().enumerate() {
        if !v.is_finite() {
            return Err(MsError::new(
                "na",
                format!("profile component must be finite, got {v}"),
            )
            .with_i(i as i64 + 1));
        }
        if v < 0.0 {
            return Err(MsError::new(
                "argument",
                format!("profile components must be non-negative, got {v}"),
            )
            .with_i(i as i64 + 1));
        }
    }
    let total: f64 = profile.iter().sum();
    if !total.is_finite() || total <= 0.0 {
        return Err(MsError::new(
            "na",
            "profile must be a finite positive share vector",
        ));
    }
    let u: Vec<f64> = profile.iter().map(|&v| v / total).collect();
    if n_draws < 200 {
        return Err(MsError::new(
            "argument",
            format!("null needs n_draws >= 200 for a stable MC, got {n_draws}"),
        )
        .with_i(n_draws as i64));
    }
    if !burden.is_finite() || burden < 1.0 || burden != burden.floor() {
        return Err(MsError::new(
            "argument",
            format!("the shape null needs a finite whole burden >= 1, got {burden}"),
        ));
    }
    if let Some(reason) = null_burden_reject(burden, n_draws) {
        return Err(MsError::new(
            "argument",
            format!("the shape null refuses an unbounded draw: {reason} (burden {burden}, n_draws {n_draws})"),
        ));
    }
    if quantiles.is_empty() {
        return Err(MsError::new("argument", "quantiles must be non-empty"));
    }
    for (k, &q) in quantiles.iter().enumerate() {
        if !q.is_finite() || q <= 0.0 || q >= 1.0 {
            return Err(MsError::new("argument", "quantiles must lie strictly in (0, 1)")
                .with_i(k as i64 + 1));
        }
    }
    let mut rng = MsRng::from_stream(
        seed,
        StreamId {
            replicate: COMPARE_NULL_REPLICATE + SHAPE_NULL_BAND,
            rank: SHAPE_NULL_BAND,
            fold: 0,
        },
    );
    let mut draws = Vec::with_capacity(n_draws);
    let mut shares = vec![0.0f64; m];
    for _ in 0..n_draws {
        let n = burden as u64;
        let counts = multinomial(&mut rng, &u, n);
        for (i, &c) in counts.iter().enumerate() {
            shares[i] = c as f64 / n as f64;
        }
        // u is a share vector with strictly positive entries and the
        // multinomial conserves the burden, so both norms are > 0.
        let c = cosine(&shares, &u);
        if !c.is_finite() {
            return Err(MsError::new("na", "null draw produced a non-finite cosine")
                .with_i(draws.len() as i64 + 1));
        }
        draws.push(c);
    }
    let n = draws.len() as f64;
    let mean = draws.iter().sum::<f64>() / n;
    let var = draws.iter().map(|&c| (c - mean) * (c - mean)).sum::<f64>() / (n - 1.0);
    let sd = var.sqrt();
    let mc_se = quantile_batch_mc_se(&draws, quantiles);
    draws.sort_by(|a, b| a.total_cmp(b));
    let quantile_values = quantiles.iter().map(|&q| quantile_type7(&draws, q)).collect();
    Ok(NullDraw { mean, sd, mc_se, quantiles: quantile_values })
}

/// Cosine of two equal-length, finite vectors. Zero norms propagate as
/// NaN — the caller converts them to structured errors (the uniform
/// Dirichlet cannot produce one, but honesty is cheap here).
fn cosine(x: &[f64], y: &[f64]) -> f64 {
    let dot: f64 = x.iter().zip(y.iter()).map(|(&a, &b)| a * b).sum();
    let nx: f64 = x.iter().map(|&a| a * a).sum::<f64>().sqrt();
    let ny: f64 = y.iter().map(|&a| a * a).sum::<f64>().sqrt();
    dot / (nx * ny)
}

// The duplicated batch-means-of-the-mean
// loop (its `{ 1 }` batch split and `f64` arithmetic) was replaced by the
// quantile batch-means helper below; the numeric claims it carried moved,
// not vanished.
/// Batch-means MC standard error of the reported type-7 quantiles: over
/// [`MC_BATCHES`] consecutive near-equal batches, each batch's type-7
/// quantile is computed for every requested probability, the batch-to-batch
/// SE for each probability is `sd(batch quantiles)/√B`, and the result is
/// the maximum across the requested probabilities.
fn quantile_batch_mc_se(draws: &[f64], quantiles: &[f64]) -> f64 {
    let n_draws = draws.len();
    let per = n_draws / MC_BATCHES;
    let rem = n_draws % MC_BATCHES;
    let mut batches: Vec<Vec<f64>> = Vec::with_capacity(MC_BATCHES);
    let mut start = 0usize;
    for b in 0..MC_BATCHES {
        let len = per + if b < rem { 1 } else { 0 };
        let mut batch = draws[start..start + len].to_vec();
        batch.sort_by(|a, b| a.total_cmp(b));
        batches.push(batch);
        start += len;
    }
    let b = MC_BATCHES as f64;
    let mut worst = 0.0_f64;
    let mut batch_values = Vec::with_capacity(MC_BATCHES);
    for &q in quantiles {
        batch_values.clear();
        for batch in &batches {
            batch_values.push(quantile_type7(batch, q));
        }
        let mean = batch_values.iter().sum::<f64>() / b;
        let var = batch_values
            .iter()
            .map(|&x| (x - mean) * (x - mean))
            .sum::<f64>()
            / (b - 1.0);
        let se = (var / b).sqrt();
        if se > worst {
            worst = se;
        }
    }
    worst
}

/// R's `quantile(type = 7)` on an ascending slice: index `h = (n−1)·q`
/// (1-based), linear interpolation between the floor and ceiling order
/// statistics. Same convention as R; the audit's cross-check measured
/// disagreements of ≤ 2 ulp on arm64 (R's C implementation contracts
/// through FMA), so parity is claimed at the convention level, not
/// bitwise.
fn quantile_type7(sorted: &[f64], q: f64) -> f64 {
    let n = sorted.len();
    let h = (n as f64 - 1.0) * q;
    let lo = (h.floor() as usize).min(n - 1);
    let hi = (lo + 1).min(n - 1);
    let frac = h - lo as f64;
    sorted[lo] + frac * (sorted[hi] - sorted[lo])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn family_parse_round_trip_and_errors() {
        assert_eq!(
            NullFamily::parse("signature_uniform").unwrap(),
            NullFamily::SignatureUniform
        );
        assert_eq!(
            NullFamily::parse("catalog_multinomial").unwrap(),
            NullFamily::Catalog(crate::calibrate::GenerativeArm::Multinomial)
        );
        assert_eq!(
            NullFamily::parse("catalog_poisson").unwrap(),
            NullFamily::Catalog(crate::calibrate::GenerativeArm::NegativeBinomial(
                f64::INFINITY
            ))
        );
        match NullFamily::parse("catalog_nb:8") {
            Ok(NullFamily::Catalog(crate::calibrate::GenerativeArm::NegativeBinomial(s))) => {
                assert_eq!(s, 8.0)
            }
            other => panic!("unexpected parse: {other:?}"),
        }
        let e = NullFamily::parse("cosmic").unwrap_err();
        assert_eq!(e.topic, "argument");
        assert!(e.message.contains("signature_uniform"));
        let e = NullFamily::parse("catalog_nb:0").unwrap_err();
        assert_eq!(e.topic, "argument");
        let e = NullFamily::parse("catalog_nb:x").unwrap_err();
        assert_eq!(e.topic, "argument");
    }

    #[test]
    fn validation_errors_are_structured_and_pre_draw() {
        let q = [0.95];
        let e = compare_null(NullFamily::SignatureUniform, 1, 0.0, 1000, &q, 1).unwrap_err();
        assert_eq!(e.topic, "argument");
        assert_eq!(e.i, Some(1));
        let e = compare_null(NullFamily::SignatureUniform, 96, 0.0, 199, &q, 1).unwrap_err();
        assert_eq!(e.topic, "argument");
        assert_eq!(e.i, Some(199));
        let e = compare_null(
            NullFamily::Catalog(crate::calibrate::GenerativeArm::Multinomial),
            96,
            0.5,
            1000,
            &q,
            1,
        )
        .unwrap_err();
        assert_eq!(e.topic, "argument");
        let e =
            compare_null(NullFamily::SignatureUniform, 96, 0.0, 1000, &[], 1).unwrap_err();
        assert_eq!(e.topic, "argument");
        let e = compare_null(NullFamily::SignatureUniform, 96, 0.0, 1000, &[0.0], 1)
            .unwrap_err();
        assert_eq!(e.topic, "argument");
        assert_eq!(e.i, Some(1));
        let e = compare_null(NullFamily::SignatureUniform, 96, 0.0, 1000, &[1.5], 1)
            .unwrap_err();
        assert_eq!(e.topic, "argument");
        // And a legal call works (so the guards above guard real draws).
        let ok = compare_null(NullFamily::SignatureUniform, 96, 0.0, 200, &q, 1).unwrap();
        assert!(ok.mean.is_finite());
    }

    #[test]
    fn signature_null_matches_the_exact_moment_identities() {
        // The exact anchors: E⟨x,y⟩ = 1/m, E‖x‖² = 2/(m+1) — pinned on the
        // DRAW level (the null face draws the pairs internally, so the
        // identities are verified through the same dirichlet_uniform
        // primitive on an independent stream).
        let m = 96usize;
        let draws = 20_000;
        let mut rng = MsRng::from_stream(1234, StreamId { replicate: 9, rank: 0, fold: 0 });
        let mut acc_inner = 0.0;
        let mut acc_norm2 = 0.0;
        for _ in 0..draws {
            let x = dirichlet_uniform(&mut rng, m);
            let y = dirichlet_uniform(&mut rng, m);
            acc_inner += x.iter().zip(y.iter()).map(|(&a, &b)| a * b).sum::<f64>();
            acc_norm2 += x.iter().map(|&a| a * a).sum::<f64>();
        }
        // 4·SE tolerances with the first-order moments of the uniform
        // simplex: Var(⟨x,y⟩) = m·(E[x_i²y_i²] − E[x_iy_i]²) ≈ 4/m³ (the
        // products concentrate because the components do), and
        // Var(‖x‖²) = O(1/m³) likewise — the audit found the previous
        // sketch's formulas ~80× too wide, which made the "exact moment"
        // pins vacuous.
        let se_inner = (4.0f64 / (m as f64).powi(3) / draws as f64).sqrt();
        assert!(
            (acc_inner / draws as f64 - 1.0 / m as f64).abs() < 4.0 * se_inner,
            "E<x,y> anchor: |{} - {}| vs {}",
            acc_inner / draws as f64,
            1.0 / m as f64,
            4.0 * se_inner
        );
        let want_norm2 = 2.0 / (m as f64 + 1.0);
        let se_norm2 = (8.0f64 / (m as f64).powi(3) / draws as f64).sqrt();
        assert!(
            (acc_norm2 / draws as f64 - want_norm2).abs() < 4.0 * se_norm2,
            "E||x||^2 anchor"
        );
    }

    #[test]
    fn signature_null_mean_near_the_delta_approximation() {
        // Large-m delta approximation E[cos] ≈ (m+1)/(2m): an O(1/m)
        // asymptotic, so the tolerance is loose but not vacuous (m=96 puts
        // the anchor at 97/192 ≈ 0.5052; the MC se is ~1e-3).
        let res =
            compare_null(NullFamily::SignatureUniform, 96, 0.0, 20_000, &[0.5, 0.95, 0.999], 42)
                .unwrap();
        let anchor = 97.0 / 192.0;
        assert!(
            (res.mean - anchor).abs() < 0.02,
            "mean {} vs delta anchor {anchor}",
            res.mean
        );
        // Quantile monotonicity only: the cosine null is skewed, so the
        // mean has no generic bracket between the median and q95.
        assert!(res.quantiles[0] < res.quantiles[1]);
        assert!(res.quantiles[1] < res.quantiles[2]);
    }

    #[test]
    fn catalog_null_rises_with_burden_and_tightens() {
        let q = [0.95];
        let lo = compare_null(
            NullFamily::Catalog(crate::calibrate::GenerativeArm::Multinomial),
            96,
            100.0,
            2_000,
            &q,
            7,
        )
        .unwrap();
        let hi = compare_null(
            NullFamily::Catalog(crate::calibrate::GenerativeArm::Multinomial),
            96,
            10_000.0,
            2_000,
            &q,
            7,
        )
        .unwrap();
        assert!(hi.mean > lo.mean, "burden monotonicity");
        assert!(hi.sd < lo.sd, "burden concentration");
        // A low burden leaves real room below the 0.95 quantile (the null
        // is not degenerate at 1).
        assert!(lo.quantiles[0] < 0.99);
    }

    #[test]
    fn fractional_burden_is_refused_on_every_catalog_arm() {
        // Audit F3: one integer-burden rule -- a fractional N is refused
        // with a structured argument error on every catalog family, never
        // silently truncated or rounded.
        let q = [0.95];
        for fam in [
            NullFamily::Catalog(crate::calibrate::GenerativeArm::Multinomial),
            NullFamily::Catalog(crate::calibrate::GenerativeArm::parse("nb:8").unwrap()),
            NullFamily::Catalog(crate::calibrate::GenerativeArm::parse("poisson").unwrap()),
        ] {
            let e = compare_null(fam, 96, 2.5, 200, &q, 3).unwrap_err();
            assert_eq!(e.topic, "argument");
            assert!(e.message.contains("whole burden"), "{}", e.message);
        }
        let u = vec![1.0f64; 96];
        let e = shape_null(&u, 2.5, 200, &q, 3).unwrap_err();
        assert_eq!(e.topic, "argument");
        assert!(e.message.contains("whole burden"), "{}", e.message);
    }

    #[test]
    fn nb_stress_arm_runs_and_lowers_the_null() {
        // Overdispersion widens the reconstruction noise: at the same
        // burden the NB null mean sits below the multinomial one.
        let q = [0.95];
        let nb = compare_null(
            NullFamily::Catalog(crate::calibrate::GenerativeArm::parse("nb:8").unwrap()),
            96,
            1_000.0,
            2_000,
            &q,
            9,
        )
        .unwrap();
        let multi = compare_null(
            NullFamily::Catalog(crate::calibrate::GenerativeArm::Multinomial),
            96,
            1_000.0,
            2_000,
            &q,
            9,
        )
        .unwrap();
        assert!(nb.mean < multi.mean);
    }

    #[test]
    fn shape_null_runs_and_rises_with_burden() {
        // A steep reference (SBS1-like): low entropy -> the conditional
        // reconstruction null tightens toward 1 as the burden grows.
        let mut u = vec![0.0f64; 96];
        u[0] = 0.6;
        u[40] = 0.4;
        let q = [0.95f64];
        let lo = shape_null(&u, 100.0, 2_000, &q, 13).unwrap();
        let hi = shape_null(&u, 10_000.0, 2_000, &q, 13).unwrap();
        assert!(hi.mean > lo.mean, "burden monotonicity");
        assert!(hi.sd < lo.sd, "burden concentration");
        // Validation errors: bad burden / quantiles / profile.
        assert_eq!(shape_null(&u, 0.5, 2_000, &q, 1).unwrap_err().topic, "argument");
        assert_eq!(shape_null(&u, 100.0, 100, &q, 1).unwrap_err().topic, "argument");
        assert_eq!(shape_null(&u, 100.0, 2_000, &[], 1).unwrap_err().topic, "argument");
        let all_zero = shape_null(&[0.0; 96], 100.0, 2_000, &q, 1).unwrap_err();
        assert_eq!(all_zero.topic, "na");
        assert_eq!(shape_null(&[1.0], 100.0, 2_000, &q, 1).unwrap_err().topic, "argument");
        // F2: negative and non-finite profile components are rejected
        // BEFORE normalization so multinomial() never panics on a negative
        // weight and NaN/Inf never poison the draw silently.
        let mut neg = u.clone();
        neg[3] = -0.25;
        let e = shape_null(&neg, 1000.0, 2_000, &q, 1).unwrap_err();
        assert_eq!(e.topic, "argument");
        assert_eq!(e.i, Some(4));
        let mut nan = u.clone();
        nan[5] = f64::NAN;
        let e = shape_null(&nan, 1000.0, 2_000, &q, 1).unwrap_err();
        assert_eq!(e.topic, "na");
        assert_eq!(e.i, Some(6));
        let mut inf = u.clone();
        inf[7] = f64::INFINITY;
        let e = shape_null(&inf, 1000.0, 2_000, &q, 1).unwrap_err();
        assert_eq!(e.topic, "na");
        assert_eq!(e.i, Some(8));
        // Determinism.
        let a = shape_null(&u, 1000.0, 2_000, &q, 5).unwrap();
        let b = shape_null(&u, 1000.0, 2_000, &q, 5).unwrap();
        assert_eq!(a.mean, b.mean);
    }

    #[test]
    fn shape_null_is_directionally_below_the_catalog_null_on_uniform() {
        // NOT the same law (the audited first draft assumed agreement):
        // the catalog face draws its truth from Dirichlet(1..), which
        // concentrates mass and boosts reconstruction cosines; the
        // uniform-conditional null is the flattest possible profile.
        // Direction (Medo's flatness narrative): uniform <= catalog.
        let q = [0.95f64];
        let u = vec![1.0f64; 96];
        let shape = shape_null(&u, 1000.0, 4_000, &q, 21).unwrap();
        let catalog = compare_null(
            NullFamily::Catalog(crate::calibrate::GenerativeArm::Multinomial),
            96,
            1000.0,
            4_000,
            &q,
            21,
        )
        .unwrap();
        assert!(
            shape.mean < catalog.mean,
            "uniform shape null {} should sit below the concentrated-mu catalog null {}",
            shape.mean,
            catalog.mean
        );
        // Noise scaling in cosine space: for a uniform profile the
        // deviation 1 - cos is the Pearson chi-square statistic over N,
        // so 1 - cos and hence sd(cos) scale as 1/N -- sd(N)/sd(10N)
        // ~= 10 (the audited first draft assumed the 1/sqrt(N) Gaussian
        // rate; the chi-square concentration at m = 96 dominates).
        // 20% window over 2k draws each.
        let lo = shape_null(&u, 1000.0, 2_000, &q, 13).unwrap();
        let hi = shape_null(&u, 10_000.0, 2_000, &q, 13).unwrap();
        let ratio = lo.sd / hi.sd;
        assert!(
            (ratio - 10.0).abs() / 10.0 < 0.20,
            "sd scaling {ratio} vs the chi-square 1/N rate (10)"
        );
        // Caller-passed counts are normalized to shares.
        let mut counts_u = vec![50.0f64; 96];
        counts_u[0] = 50.0;
        let scaled = shape_null(&counts_u, 1000.0, 2_000, &q, 21).unwrap();
        assert!(scaled.mean.is_finite());
    }

    #[test]
    fn deterministic_and_quantile_convention_matches_r_type7() {
        let a = compare_null(NullFamily::SignatureUniform, 24, 0.0, 2_000, &[0.95], 5).unwrap();
        let b = compare_null(NullFamily::SignatureUniform, 24, 0.0, 2_000, &[0.95], 5).unwrap();
        assert!(a.mc_se > 0.0 && a.mc_se.is_finite());
        assert_eq!(a.mean, b.mean);
        assert_eq!(a.quantiles, b.quantiles);
        assert_eq!(a.mc_se, b.mc_se);
        // The convergence statistic tracks the REPORTED quantile: the
        // extreme 0.999 tail is noisier than the median, and requesting
        // only the median reports a smaller batch-quantile SE than
        // requesting only the 0.999 tail.
        let med = compare_null(NullFamily::SignatureUniform, 24, 0.0, 4_000, &[0.5], 5).unwrap();
        let tail = compare_null(NullFamily::SignatureUniform, 24, 0.0, 4_000, &[0.999], 5).unwrap();
        assert!(
            med.mc_se < tail.mc_se,
            "median batch SE {} should be below the 0.999 tail SE {}",
            med.mc_se,
            tail.mc_se
        );
        // The scalar is the maximum over the requested probabilities.
        let both =
            compare_null(NullFamily::SignatureUniform, 24, 0.0, 4_000, &[0.5, 0.999], 5).unwrap();
        assert_eq!(both.mc_se, tail.mc_se);
        // Shape null carries the same quantile-appropriate statistic.
        let u = vec![1.0f64; 24];
        let shape_med = shape_null(&u, 1000.0, 4_000, &[0.5], 5).unwrap();
        let shape_tail = shape_null(&u, 1000.0, 4_000, &[0.999], 5).unwrap();
        assert!(
            shape_med.mc_se < shape_tail.mc_se,
            "shape median batch SE {} should be below the 0.999 tail SE {}",
            shape_med.mc_se,
            shape_tail.mc_se
        );
        // The hand value takes a different arithmetic path than the function;
        // the bitwise R parity is pinned at the R layer by feeding identical
        // order statistics to quantile(type=7).
        let grid: Vec<f64> = (1..=10).map(|i| i as f64).collect();
        let got = quantile_type7(&grid, 0.95);
        assert!((got - 9.55).abs() < 1e-12, "type-7 quantile {got}");
    }

    #[test]
    fn unbounded_burden_and_word_budget_are_refused_before_any_draw() {
        // audit #74 P1-1 (2026-11-04): the multinomial arms burn one stream
        // word per mutation and the null faces are declared bounded-duration
        // uninterruptible (vignettes/articles/ffi-surface.qmd contract 7) -- an uncapped
        // burden is a session freeze, so the burden domain and the
        // n_draws x burden word product must gate BEFORE the first draw.
        let q = [0.95f64];
        let fam = NullFamily::Catalog(crate::calibrate::GenerativeArm::Multinomial);
        let e = compare_null(fam, 96, 1e12, 200, &q, 3).unwrap_err();
        assert_eq!(e.topic, "argument");
        // product attack: individually plausible scalars, jointly over budget
        let e = compare_null(fam, 96, 1e9, 200, &q, 3).unwrap_err();
        assert_eq!(e.topic, "argument");
        // the attested-roster legitimate scale stays admissible
        assert!(compare_null(fam, 96, 1e5, 200, &q, 3).is_ok());
        // shape face carries the same law
        let u = vec![1.0f64; 96];
        let e = shape_null(&u, 1e12, 200, &q, 3).unwrap_err();
        assert_eq!(e.topic, "argument");
    }

    #[test]
    fn over_range_nb_kappa_never_reaches_the_panic_contract() {
        // audit #74 P1-2 (2026-11-04): the catalog_nb arm feeds user kappa
        // straight into nb_sample, whose input contract is panics-on-violation;
        // the NB_RATE_MAX domain must gate at the wire parse as a structured
        // argument error, exactly as the calibration workers prevalidate.
        let e = NullFamily::parse("catalog_nb:1e13").unwrap_err();
        assert_eq!(e.topic, "argument");
        assert!(NullFamily::parse("catalog_nb:8").is_ok());
        assert!(NullFamily::parse("catalog_poisson").is_ok());
    }
}
