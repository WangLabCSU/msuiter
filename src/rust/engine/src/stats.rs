//! One-dimensional two-component Gaussian mixture and the SigProfiler
//! hypermutant normalization cutoff (U-M1c-02; `vignettes/articles/architecture.qmd` §2
//! `engine/stats.rs`, §5 consensus-extraction pipeline).
//!
//! # Upstream semantics (pinned to source, D11/D13)
//!
//! SigProfilerExtractor handles hypermutated cohorts through a GMM-derived
//! "normalization cutoff". The design memo
//! `paper/devlog-2026-09-30-GMM-stratify-memo.qmd` pins the rule to upstream
//! master `cc6bf5ef` (tag v1.5.0; line numbers below refer to
//! `SigProfilerExtractor/subroutines.py` = Sub and `sigpro.py` = Sig):
//!
//! * **Statistic** — the raw per-sample mutation total (catalog column
//!   sums; Sub:154). No log transform and no opportunity normalization:
//!   the mixture is fitted directly on raw counts (Sub:156-157).
//! * **Mixture** — `GaussianMixture(n_components=2, covariance_type="full")`
//!   (Sub:163-167); on 1-D data "full" is a scalar variance. Upstream seeds
//!   it from the run root seed since b71b6cd (v1.5.0); before that it was
//!   unseeded. sklearn's `reg_covar = 1e-6` additive variance floor is kept
//!   here ([`GMM_VAR_REG`]).
//! * **Cutoff rule** — NOT a posterior-0.5 crossing and NOT a component-mean
//!   ordering. Starting from all totals, fit k = 2, then repeatedly keep
//!   only the **majority cluster** (argmax count, first-max tie-break on
//!   ascending labels) while the cluster means differ by at least
//!   `4 × sd` of the majority cluster (population sd; Sub:154-194), then
//!   `cutoff = trunc(mean + 2·sd)` over the retained values
//!   (Sub:195-200), floored at `manual_cutoff = 100 × channels`
//!   (Sig:918-919). The mixture only supplies the labels; the cutoff is a
//!   population statistic of the retained subset.
//! * **Classification** — a sample is hypermutated iff
//!   `total > cutoff` (Sub:236, strict inequality). Upstream then rescales
//!   flagged columns down to the cutoff; msuiter's pipeline deliberately
//!   diverges (exclude from de novo extraction + forced refit,
//!   ARCHITECTURE §5 "non-normalized"). That downstream policy belongs to the M2
//!   pipeline layer: this kernel ships the frozen cutoff rule, the
//!   classification predicate, and nothing more.
//!
//! # Determinism contract
//!
//! sklearn's GMM (kmeans initialization, version-dependent) is replaced by
//! an in-house EM with a frozen seeded initialization drawn from [`MsRng`]
//! (canonical stream layout v1): [`StreamId::ZERO`], one stream threaded
//! through every prune iteration of [`normalization_cutoff`]. Same input +
//! same seed produces bit-identical output on a given toolchain (single
//! thread, fixed reduction order). Golden tests pin integer outcomes
//! (cutoff, cluster sizes) that are robust to libm ulp drift, plus model
//! parameters under a 1e-9 relative tolerance. The convergence criterion
//! (frozen mean-log-likelihood tolerance) is a declared implementation
//! divergence from sklearn's lower-bound tolerance (memo §2.1/§4).

use crate::detmath::{det_exp, det_ln};
use crate::error::MsError;
use crate::rng::{MsRng, StreamId};

/// Additive variance floor applied in every M step (`1e-6`), mirroring
/// sklearn's `GaussianMixture(reg_covar=1e-6)` default: a degenerate
/// (all-identical) input collapses towards zero variance, and the additive
/// term keeps the model positive definite instead of singular.
pub const GMM_VAR_REG: f64 = 1e-6;

/// Frozen convergence tolerance on the absolute change of the mean
/// log-likelihood between EM iterations (memo §2.1). Deliberately our own
/// constant: upstream inherits sklearn's lower-bound tolerance, which is a
/// moving target across sklearn releases.
pub const GMM_TOL: f64 = 1e-8;

/// Hard EM iteration cap. A run that stops here reports
/// [`Gmm1DFit::converged == false`] instead of erroring (mirrors upstream,
/// where a non-converged fit still yields labels).
pub const GMM_MAX_ITER: usize = 200;

/// Fitted 1-D Gaussian mixture with k = 2 components, canonicalized to
/// ascending component mean (`means[0] <= means[1]`).
#[derive(Debug, Clone, PartialEq)]
pub struct Gmm1D {
    /// Component means, ascending.
    pub means: [f64; 2],
    /// Component variances (positive; `>=` [`GMM_VAR_REG`]).
    pub vars: [f64; 2],
    /// Mixture weights, summing to 1.
    pub weights: [f64; 2],
}

/// Result of [`fit_gmm1d`]: the canonicalized mixture plus hard
/// assignments under the final model.
#[derive(Debug, Clone, PartialEq)]
pub struct Gmm1DFit {
    /// Canonicalized mixture (component 0 = lower mean).
    pub model: Gmm1D,
    /// Hard assignment per input point under the final model
    /// (posterior argmax; exact ties go to component 0). Indices follow the
    /// *canonical* components.
    pub labels: Vec<u8>,
    /// Mean per-point log-likelihood under the final model.
    pub mean_loglik: f64,
    /// Whether EM met [`GMM_TOL`] before the iteration cap.
    pub converged: bool,
    /// Number of EM iterations performed (E+M pairs).
    pub n_iter: usize,
}

/// Result of [`normalization_cutoff`]: the frozen SigProfiler cutoff rule
/// applied to per-sample mutation totals.
#[derive(Debug, Clone, PartialEq)]
pub struct CutoffFit {
    /// The cutoff in mutations per sample (integer, as upstream's
    /// `int(mean + 2·sd)` with the `manual_cutoff` floor applied).
    pub cutoff: u64,
    /// Number of samples surviving the majority-cluster pruning (the
    /// "bulk" population the cutoff is derived from).
    pub retained_n: usize,
    /// Population mean of the retained totals.
    pub retained_mean: f64,
    /// Population standard deviation (ddof = 0) of the retained totals.
    pub retained_sd: f64,
    /// Number of GMM fits executed inside the prune loop (0 for degenerate
    /// inputs where the loop never runs).
    pub n_fits: usize,
    /// True when every executed EM run converged (vacuously true when none
    /// ran; false when a fit hit the iteration cap or failed).
    pub converged: bool,
}

/// Natural log of the N(x | mean, var) density. `var > 0` is guaranteed by
/// the additive [`GMM_VAR_REG`] floor, so no extra guard is needed.
fn log_normal_pdf(x: f64, mean: f64, var: f64) -> f64 {
    -0.5 * (det_ln(std::f64::consts::TAU) + det_ln(var) + (x - mean) * (x - mean) / var)
}

/// Population mean and standard deviation (ddof = 0) over all elements.
///
/// A derived mean, variance or standard deviation leaving the finite domain
/// (finite totals near `f64::MAX` overflow the sums) is a structured `"na"`
/// failure, never a silent NaN/∞ that downstream casts would saturate.
fn population_mean_sd(values: &[f64]) -> Result<(f64, f64), MsError> {
    let n = values.len() as f64;
    let sum = values.iter().sum::<f64>();
    let mean = sum / n;
    if !sum.is_finite() || !mean.is_finite() {
        return Err(MsError::new(
            "na",
            "population mean left the finite domain; totals overflow the certifiable range",
        ));
    }
    let var = values.iter().map(|&v| (v - mean) * (v - mean)).sum::<f64>() / n;
    let sd = var.sqrt();
    if !var.is_finite() || !sd.is_finite() {
        return Err(MsError::new(
            "na",
            "population sd left the finite domain; totals overflow the certifiable range",
        ));
    }
    Ok((mean, sd))
}

/// Validate a sample-value slice for the mixture: non-empty and finite.
fn validate_values(x: &[f64]) -> Result<usize, MsError> {
    if x.is_empty() {
        return Err(MsError::new("argument", "sample values must not be empty"));
    }
    if let Some(pos) = x.iter().position(|v| !v.is_finite()) {
        return Err(
            MsError::new("argument", "sample values must be finite (no NaN/Inf)")
                .with_i(pos as i64 + 1),
        );
    }
    Ok(x.len())
}

/// Validate per-sample mutation totals for the cutoff rule: finite and
/// non-negative (counts semantics; upstream receives integer count matrices).
fn validate_totals(totals: &[f64]) -> Result<usize, MsError> {
    let n = validate_values(totals)?;
    if let Some(pos) = totals.iter().position(|&v| v < 0.0) {
        return Err(
            MsError::new("argument", "mutation totals must be non-negative").with_i(pos as i64 + 1),
        );
    }
    Ok(n)
}

/// Fit a 1-D two-component Gaussian mixture by Expectation-Maximization
/// with a frozen MsRng-seeded initialization (canonical stream layout v1,
/// `StreamId::ZERO`).
///
/// Initialization: two distinct data points drawn with the seeded stream
/// become the initial means (ascending), the population variance of all
/// points plus [`GMM_VAR_REG`] seeds both variances, weights start at
/// 1/2 each. Each EM iteration is one E step (log-space responsibilities
/// via log-sum-exp) followed by one M step (means, then variances with the
/// new means — sklearn's order — plus the additive [`GMM_VAR_REG`]).
///
/// The returned model is canonicalized to ascending means; `labels` are
/// hard assignments under the canonical model. Same input and seed give
/// bit-identical results (single thread, fixed reduction order).
///
/// Errors ([`MsError`] topic `"argument"`): empty input, non-finite values,
/// fewer than two points (a two-component fit is undefined), or an invalid
/// iteration budget/tolerance (`max_iter == 0`, non-finite `tol`, or
/// `tol <= 0`). Topic `"na"` when population moments overflow the finite
/// domain or the EM model leaves the finite domain.
pub fn fit_gmm1d(
    x: &[f64],
    master_seed: u64,
    max_iter: usize,
    tol: f64,
) -> Result<Gmm1DFit, MsError> {
    let mut rng = MsRng::from_stream(master_seed, StreamId::ZERO);
    fit_gmm1d_with_rng(x, &mut rng, max_iter, tol)
}

/// [`fit_gmm1d`] with a caller-owned generator: lets a longer protocol (the
/// [`normalization_cutoff`] prune loop, or future replicate streams in M2)
/// keep one deterministic stream across successive fits.
///
/// Errors ([`MsError`] topic `"argument"`): empty input, non-finite values,
/// fewer than two points (a two-component fit is undefined), or an invalid
/// iteration budget/tolerance (`max_iter == 0`, non-finite `tol`, or
/// `tol <= 0`). Topic `"na"` when population moments overflow the finite
/// domain or the EM model leaves the finite domain.
pub fn fit_gmm1d_with_rng(
    x: &[f64],
    rng: &mut MsRng,
    max_iter: usize,
    tol: f64,
) -> Result<Gmm1DFit, MsError> {
    let n = validate_values(x)?;
    if n < 2 {
        return Err(MsError::new(
            "argument",
            "a two-component mixture needs at least two samples",
        ));
    }
    if max_iter == 0 {
        return Err(MsError::new(
            "argument",
            "max_iter must be at least 1 for the mixture fit",
        ));
    }
    if !tol.is_finite() || tol <= 0.0 {
        return Err(MsError::new(
            "argument",
            format!("tol must be finite and > 0, got {tol}"),
        ));
    }

    // ---- Seeded initialization (frozen; memo §2.1) --------------------
    // Seeded anchor + farthest-point partner: the anchor index is drawn
    // from the seeded stream, the partner is the data point farthest from
    // it (earliest index on ties, hard fallback to the next index for
    // all-identical inputs). This is distance-aware like the upstream
    // sklearn k-means++ seeding — a lone extreme sample always receives a
    // component — while staying fully deterministic.
    let n64 = n as u64;
    let ia = (rng.next_u64() % n64) as usize;
    let mut ib = 0_usize;
    let mut best = -1.0_f64;
    for (j, &v) in x.iter().enumerate() {
        let d = (v - x[ia]).abs();
        if d > best {
            best = d;
            ib = j;
        }
    }
    if ib == ia {
        ib = (ia + 1) % n;
    }
    let (lo, hi) = if x[ia] <= x[ib] {
        (x[ia], x[ib])
    } else {
        (x[ib], x[ia])
    };
    let (_, pop_sd) = population_mean_sd(x)?;
    let pop_var = pop_sd * pop_sd + GMM_VAR_REG;
    let mut means = [lo, hi];
    let mut vars = [pop_var, pop_var];
    let mut weights = [0.5_f64, 0.5_f64];

    // ---- EM ------------------------------------------------------------
    let mut resp = vec![0.0_f64; n];
    let mut prev_ll = f64::NEG_INFINITY;
    let mut converged = false;
    let mut n_iter = 0_usize;
    for it in 0..max_iter {
        // E step: log-space responsibilities + mean log-likelihood under
        // the current parameters.
        let mut ll_sum = 0.0_f64;
        for (k, &v) in x.iter().enumerate() {
            let l0 = log_normal_pdf(v, means[0], vars[0]);
            let l1 = log_normal_pdf(v, means[1], vars[1]);
            let top = l0.max(l1);
            // log-sum-exp of the two component densities (weights enter as
            // additive log terms).
            let mix = top + det_ln(weights[0] * det_exp(l0 - top) + weights[1] * det_exp(l1 - top));
            ll_sum += mix;
            // Clamp into [0, 1]: rounding can push the raw responsibility a
            // few ulp past the boundary, and a >1 responsibility makes
            // r1 = 1 - r0 negative, which can drive a collapsed component's
            // variance below zero (log(var) -> NaN). Standard EM hygiene,
            // mirrored exactly by the R protocol twin.
            let r0 = (weights[0] * det_exp(l0 - mix)).clamp(0.0, 1.0);
            resp[k] = r0; // r1 = 1 - r0 by the two-component identity
        }
        let ll = ll_sum / n as f64;
        if it > 0 && (ll - prev_ll).abs() < tol {
            converged = true;
            n_iter = it;
            break;
        }
        prev_ll = ll;

        // M step: means first, then variances around the new means
        // (sklearn's order), each variance floored additively.
        let mut r0_sum = 0.0_f64;
        let mut m0_num = 0.0_f64;
        let mut m1_num = 0.0_f64;
        for (k, &v) in x.iter().enumerate() {
            let r0 = resp[k];
            let r1 = 1.0 - r0;
            r0_sum += r0;
            m0_num += r0 * v;
            m1_num += r1 * v;
        }
        let r1_sum = n as f64 - r0_sum;
        let n0 = if r0_sum > 0.0 { r0_sum } else { 1.0 };
        let n1 = if r1_sum > 0.0 { r1_sum } else { 1.0 };
        // A component whose responsibility mass underflows to exactly zero
        // is frozen at its previous parameters (dead-component guard).
        let new_means = [
            if r0_sum > 0.0 { m0_num / n0 } else { means[0] },
            if r1_sum > 0.0 { m1_num / n1 } else { means[1] },
        ];
        let mut v0_num = 0.0_f64;
        let mut v1_num = 0.0_f64;
        for (k, &v) in x.iter().enumerate() {
            let r0 = resp[k];
            v0_num += r0 * (v - new_means[0]) * (v - new_means[0]);
            v1_num += (1.0 - r0) * (v - new_means[1]) * (v - new_means[1]);
        }
        let new_vars = [
            if r0_sum > 0.0 {
                v0_num / n0 + GMM_VAR_REG
            } else {
                vars[0]
            },
            if r1_sum > 0.0 {
                v1_num / n1 + GMM_VAR_REG
            } else {
                vars[1]
            },
        ];
        means = new_means;
        vars = new_vars;
        weights = [r0_sum / n as f64, r1_sum / n as f64];
        n_iter = it + 1;
    }

    // Canonicalization: ascending component means (component 0 = low) runs
    // BEFORE hard labeling so the posterior argmax tie-break (`>= 0.5 -> 0`)
    // lands on the canonical lower-mean component, as documented on
    // `Gmm1DFit::labels`. Swapping components leaves the mixture likelihood
    // unchanged (addition is commutative in IEEE arithmetic).
    let (model, labels, mean_loglik) = canonical_model_and_labels(x, means, vars, weights);
    ensure_finite_model(&model, mean_loglik)?;

    Ok(Gmm1DFit {
        model,
        labels,
        mean_loglik,
        converged,
        n_iter,
    })
}

/// Canonicalize a fitted mixture to ascending means and compute hard labels
/// and the mean log-likelihood under that canonical model. Labels use the
/// posterior argmax with exact ties (`>= 0.5`) assigned to canonical
/// component 0 (the lower-mean component).
fn canonical_model_and_labels(
    x: &[f64],
    mut means: [f64; 2],
    mut vars: [f64; 2],
    mut weights: [f64; 2],
) -> (Gmm1D, Vec<u8>, f64) {
    if means[0] > means[1] {
        means.swap(0, 1);
        vars.swap(0, 1);
        weights.swap(0, 1);
    }
    let n = x.len();
    let mut labels = vec![0_u8; n];
    let mut ll_sum = 0.0_f64;
    for (k, &v) in x.iter().enumerate() {
        let l0 = log_normal_pdf(v, means[0], vars[0]);
        let l1 = log_normal_pdf(v, means[1], vars[1]);
        let top = l0.max(l1);
        let mix = top + det_ln(weights[0] * det_exp(l0 - top) + weights[1] * det_exp(l1 - top));
        ll_sum += mix;
        labels[k] = if weights[0] * det_exp(l0 - mix) >= 0.5 {
            0
        } else {
            1
        };
    }
    (
        Gmm1D {
            means,
            vars,
            weights,
        },
        labels,
        ll_sum / n as f64,
    )
}

/// A dead component whose weight underflows to `0`, paired with an
/// underflowed mixture density, can make `0 * exp(inf)` a NaN in the
/// responsibility/log-likelihood terms. Refuse a non-finite model with a
/// structured `"na"` error rather than returning NaN parameters or a NaN
/// log-likelihood that downstream casts would propagate silently.
fn ensure_finite_model(model: &Gmm1D, mean_loglik: f64) -> Result<(), MsError> {
    if !model.means.iter().all(|v| v.is_finite())
        || !model.vars.iter().all(|v| v.is_finite())
        || !model.weights.iter().all(|v| v.is_finite())
        || !mean_loglik.is_finite()
    {
        return Err(MsError::new(
            "na",
            "mixture fit left the finite domain; totals overflow or the EM model is degenerate",
        ));
    }
    Ok(())
}

/// Apply the frozen SigProfiler hypermutant normalization-cutoff rule
/// (`paper/devlog-2026-09-30-GMM-stratify-memo.qmd` §1.3) to per-sample
/// mutation totals.
///
/// Protocol (upstream `cc6bf5ef`, Sub:149-200, Sig:913-921):
/// 1. fit the k = 2 mixture on the current totals (one MsRng stream
///    threaded through every iteration);
/// 2. if the fit fails or all points land in one cluster: stop
///    (upstream's `try/except` break and `len(unique) == 1` break);
/// 3. if the cluster means differ by less than `4 × sd` of the majority
///    cluster (population sd; `np.argmax` first-max tie-break on ascending
///    labels): stop;
/// 4. otherwise keep only the majority cluster's values and refit;
/// 5. `cutoff = trunc(mean + 2·sd)` over the retained values, floored at
///    `manual_cutoff` (call-site convention: `100 × channel count`).
///
/// Classification of a sample against the returned cutoff is
/// [`classify_hypermutants`] (`total > cutoff`, upstream Sub:236).
///
/// Errors ([`MsError`] topic `"argument"`): empty, non-finite or negative
/// totals. Topic `"na"` when cluster moments or the derived cutoff overflow
/// the finite/representable domain.
pub fn normalization_cutoff(
    totals: &[f64],
    manual_cutoff: u64,
    master_seed: u64,
) -> Result<CutoffFit, MsError> {
    validate_totals(totals)?;

    let mut rng = MsRng::from_stream(master_seed, StreamId::ZERO);
    let mut values: Vec<f64> = totals.to_vec();
    let mut n_fits = 0_usize;
    // Vacuously true when no fit runs (degenerate inputs); a failed or
    // non-converged fit marks the whole rule run as not fully converged.
    let mut converged = true;

    loop {
        if values.len() < 2 {
            break;
        }
        let fit = match fit_gmm1d_with_rng(&values, &mut rng, GMM_MAX_ITER, GMM_TOL) {
            Ok(f) => f,
            // Upstream wraps the fit in try/except and breaks on any
            // failure (Sub:190-192); a structured error degrades to the
            // same stop, mirroring the semantics without panicking.
            Err(_) => {
                converged = false;
                break;
            }
        };
        n_fits += 1;
        converged &= fit.converged;

        let c0 = fit.labels.iter().filter(|&&l| l == 0).count();
        let c1 = values.len() - c0;
        if c0 == 0 || c1 == 0 {
            break; // single occupied cluster (Sub:169-170)
        }
        // np.argmax/np.argmin first-extremum tie-break on ascending labels:
        // both ties resolve to label 0.
        let bigger = if c0 >= c1 { 0_usize } else { 1_usize };
        let smaller = 1 - bigger;
        let (mean_big, sd_big) = subset_mean_sd(&values, &fit.labels, bigger)?;
        let (mean_small, _) = subset_mean_sd(&values, &fit.labels, smaller)?;
        if !(mean_big - mean_small).abs().is_finite() || !(4.0 * sd_big).is_finite() {
            return Err(MsError::new(
                "na",
                "cluster separation left the finite domain; totals overflow the certifiable range",
            ));
        }
        if (mean_big - mean_small).abs() < 4.0 * sd_big {
            break; // bulk is homogeneous enough (Sub:186-192)
        }
        let keep = bigger;
        values = values
            .iter()
            .zip(fit.labels.iter())
            .filter(|&(_, &l)| l as usize == keep)
            .map(|(&v, _)| v)
            .collect();
        // The retained subset is a strict subset (both clusters non-empty),
        // so the loop is bounded by the initial sample count.
        debug_assert!(n_fits <= totals.len());
    }

    let (mean, sd) = population_mean_sd(&values)?;
    let derived = mean + 2.0 * sd;
    if !derived.is_finite() || derived >= (u64::MAX as f64) {
        return Err(MsError::new(
            "na",
            "normalization cutoff left the representable finite domain; totals overflow the certifiable range",
        ));
    }
    let mut cutoff = derived.max(0.0) as u64; // trunc toward zero; positive domain => floor
    if cutoff < manual_cutoff {
        cutoff = manual_cutoff;
    }

    Ok(CutoffFit {
        cutoff,
        retained_n: values.len(),
        retained_mean: mean,
        retained_sd: sd,
        n_fits,
        converged,
    })
}

/// Population mean/sd over the subset of `values` whose label equals `label`.
/// Finite inputs can still overflow the sums/variance; that surfaces as a
/// structured `"na"` error rather than a silent NaN/∞.
fn subset_mean_sd(values: &[f64], labels: &[u8], label: usize) -> Result<(f64, f64), MsError> {
    let mut sum = 0.0_f64;
    let mut count = 0_usize;
    for (i, &l) in labels.iter().enumerate() {
        if l as usize == label {
            sum += values[i];
            count += 1;
        }
    }
    if count == 0 {
        return Ok((0.0, 0.0));
    }
    let mean = sum / count as f64;
    if !sum.is_finite() || !mean.is_finite() {
        return Err(MsError::new(
            "na",
            "cluster mean left the finite domain; totals overflow the certifiable range",
        ));
    }
    let mut var = 0.0_f64;
    for (i, &l) in labels.iter().enumerate() {
        if l as usize == label {
            let d = values[i] - mean;
            var += d * d;
        }
    }
    let sd = (var / count as f64).sqrt();
    if !var.is_finite() || !sd.is_finite() {
        return Err(MsError::new(
            "na",
            "cluster sd left the finite domain; totals overflow the certifiable range",
        ));
    }
    Ok((mean, sd))
}

/// Classification predicate of the cutoff rule: a sample is hypermutated
/// iff its total is strictly greater than the cutoff (upstream Sub:236,
/// `totalMutations > normalization_cutoff`).
///
/// Callers own input hygiene (the MsCatalog validator rejects NA upstream
/// of this point); non-finite totals classify as `false` by IEEE ordering,
/// mirroring numpy's comparison semantics.
pub fn classify_hypermutants(totals: &[f64], cutoff: u64) -> Vec<bool> {
    totals.iter().map(|&t| t > cutoff as f64).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    // ------------------------------------------------------------------
    // Fixtures (deterministic arithmetic formulas; no RNG dependency so
    // the goldens are readable and hand-checkable).
    // ------------------------------------------------------------------

    /// A bimodal cohort in the shape the stratifier targets: 44 bulk
    /// samples in the low thousands and 6 hypermutants two orders of
    /// magnitude above the bulk (the ARCHITECTURE §8 "hypermutant arm"
    /// scenario at 5-10% prevalence).
    fn bimodal_cohort() -> Vec<f64> {
        let mut v = Vec::with_capacity(50);
        for i in 0..44u64 {
            let t = 4200 + 700 * (i % 13) + 130 * (i % 7) + 40 * (i % 3);
            v.push(t as f64);
        }
        v.extend([
            81_000.0, 96_000.0, 120_000.0, 133_000.0, 145_000.0, 158_000.0,
        ]);
        v
    }

    /// 40 samples on a deterministic ramp plus one extreme outlier
    /// (500 000) — the adversarial "lone hypermutant" shape.
    fn ramp_with_outlier() -> Vec<f64> {
        let mut v: Vec<f64> = (0..40u64).map(|i| (4800 + 37 * i) as f64).collect();
        v.push(500_000.0);
        v
    }

    // ------------------------------------------------------------------
    // Golden (frozen at U-M1c-02; values produced by this implementation
    // and cross-checked against the upstream rule by hand:
    // retained bulk = the 44 low samples, cutoff = trunc(mean + 2·sd)
    // over them). Integer outcomes are the D11-stable pins; model
    // parameters are asserted under a 1e-6 relative tolerance so libm ulp
    // drift across platforms cannot flip a golden.
    // ------------------------------------------------------------------

    #[test]
    fn golden_bimodal_cohort_cutoff() {
        let x = bimodal_cohort();
        let c = normalization_cutoff(&x, 0, 1).unwrap();
        assert_eq!(c.cutoff, 13_804);
        assert_eq!(c.retained_n, 44);
        assert_eq!(c.n_fits, 2);
        assert!(c.converged);
        // The 6 injected hypermutants are exactly the flagged samples.
        let hyper = classify_hypermutants(&x, c.cutoff);
        let flagged: Vec<usize> = hyper
            .iter()
            .enumerate()
            .filter(|(_, &b)| b)
            .map(|(i, _)| i)
            .collect();
        assert_eq!(flagged, vec![44, 45, 46, 47, 48, 49]);

        let fit = fit_gmm1d(&x, 1, GMM_MAX_ITER, GMM_TOL).unwrap();
        assert!(fit.converged);
        // Canonical ordering: component 0 = the bulk, component 1 = hyper.
        assert!(
            (fit.model.means[0] - 8_496.129_238).abs() < 1e-6 * 8_496.0,
            "bulk mean = {:?}",
            fit.model.means
        );
        assert!(
            (fit.model.means[1] - 122_163.637_368).abs() < 1e-6 * 122_163.0,
            "hyper mean = {:?}",
            fit.model.means
        );
        assert!(fit.model.means[0] < fit.model.means[1]);
        assert!((fit.model.weights[0] + fit.model.weights[1] - 1.0).abs() < 1e-12);
        let n_hyper = fit.labels.iter().filter(|&&l| l == 1).count();
        assert_eq!(n_hyper, 6);
    }

    #[test]
    fn golden_cutoff_is_seed_robust_on_separated_cohorts() {
        let x = bimodal_cohort();
        for seed in 1..=8u64 {
            let c = normalization_cutoff(&x, 0, seed).unwrap();
            assert_eq!(c.cutoff, 13_804, "seed {seed}");
            assert_eq!(c.retained_n, 44, "seed {seed}");
        }
    }

    #[test]
    fn golden_extreme_outlier_is_pruned() {
        let x = ramp_with_outlier();
        let c = normalization_cutoff(&x, 0, 1).unwrap();
        // The lone 500 000 sample is stripped by the majority-cluster
        // pruning; the cutoff is the bulk statistic (5521.5 + 2·427.1).
        assert_eq!(c.cutoff, 6_375);
        assert_eq!(c.retained_n, 40);
        assert_eq!(c.n_fits, 2);
        assert!((c.retained_mean - 5_521.5).abs() < 1e-9);
        assert!((c.retained_sd - 427.105_7).abs() < 1e-3);
        let hyper = classify_hypermutants(&x, c.cutoff);
        assert!(hyper[40], "the outlier must be flagged");
        assert_eq!(hyper.iter().filter(|&&b| b).count(), 1);
    }

    // ------------------------------------------------------------------
    // Degenerate inputs (upstream parity: sklearn failures degrade to the
    // try/except break, leaving the current values as the bulk).
    // ------------------------------------------------------------------

    #[test]
    fn degenerate_all_identical_values() {
        let x = vec![7_000.0; 30];
        let c = normalization_cutoff(&x, 0, 1).unwrap();
        assert_eq!(c.cutoff, 7_000, "cutoff collapses to the shared value");
        assert_eq!(c.retained_n, 30);
        assert_eq!(c.n_fits, 1);
        assert!(c.converged);
        // No hypermutants: the predicate flags nothing.
        assert!(classify_hypermutants(&x, c.cutoff).iter().all(|b| !b));
        // The mixture itself stays finite (no NaN/inf anywhere).
        let fit = fit_gmm1d(&x, 1, GMM_MAX_ITER, GMM_TOL).unwrap();
        assert!(fit.model.means.iter().all(|m| m.is_finite()));
        assert!(fit
            .model
            .vars
            .iter()
            .all(|v| v.is_finite() && *v >= GMM_VAR_REG));
        assert!(fit.mean_loglik.is_finite());
    }

    #[test]
    fn degenerate_single_sample() {
        let x = [12_345.0];
        let c = normalization_cutoff(&x, 0, 1).unwrap();
        // Upstream: the sklearn fit raises inside try/except -> break, and
        // the cutoff is the single sample's own total (sd of n=1 is 0).
        assert_eq!(c.cutoff, 12_345);
        assert_eq!(c.retained_n, 1);
        assert_eq!(c.n_fits, 0);
        // The bare mixture fit rejects a single point instead.
        assert!(fit_gmm1d(&x, 1, GMM_MAX_ITER, GMM_TOL).is_err());
    }

    #[test]
    fn degenerate_two_sample_tie_break_favors_low_label() {
        // Two clusters of one point each: np.argmax's first-max tie-break
        // on ascending labels picks label 0, which our canonicalization
        // pins to the LOW-mean component — so the low value survives and
        // the cutoff collapses to it. Frozen deterministic behavior on a
        // degenerate shape (memo §4 failure-mode register).
        let x = [100.0, 90_000.0];
        let c = normalization_cutoff(&x, 0, 1).unwrap();
        assert_eq!(c.cutoff, 100);
        assert_eq!(c.retained_n, 1);
        assert_eq!(c.n_fits, 1);
    }

    // ------------------------------------------------------------------
    // Rule mechanics
    // ------------------------------------------------------------------

    #[test]
    fn manual_cutoff_floors_the_derived_value() {
        let x = bimodal_cohort();
        // Derived cutoff 13 804: a smaller manual floor is inert, a larger
        // one wins (upstream Sub:197-199 floor semantics, Sig:919).
        assert_eq!(normalization_cutoff(&x, 9_600, 1).unwrap().cutoff, 13_804);
        assert_eq!(normalization_cutoff(&x, 20_000, 1).unwrap().cutoff, 20_000);
    }

    #[test]
    fn classify_predicate_is_strictly_greater() {
        // Upstream Sub:236 `totalMutations > normalization_cutoff`:
        // equality is NOT hypermutated.
        let flags = classify_hypermutants(&[9_599.0, 9_600.0, 9_601.0], 9_600);
        assert_eq!(flags, vec![false, false, true]);
    }

    #[test]
    fn labels_are_canonical_low_then_high() {
        let x = bimodal_cohort();
        let fit = fit_gmm1d(&x, 1, GMM_MAX_ITER, GMM_TOL).unwrap();
        assert!(fit.labels[..44].iter().all(|&l| l == 0));
        assert!(fit.labels[44..].iter().all(|&l| l == 1));
    }

    #[test]
    fn exact_tie_after_canonical_swap_labels_lower_component() {
        // Raw components are swapped (means[0] > means[1]); the point at the
        // exact midpoint is an exact posterior tie, which must go to canonical
        // component 0 (the lower-mean component), not be flipped to 1.
        let (model, labels, _) =
            canonical_model_and_labels(&[5.0], [10.0, 0.0], [1.0, 1.0], [0.5, 0.5]);
        assert_eq!(model.means, [0.0, 10.0]);
        assert_eq!(labels, vec![0]);
        // Symmetric two-point case: each point is strictly closer to one
        // canonical component; a midpoint tie also stays on 0.
        let x = [0.0, 5.0, 10.0];
        let (_, labels, _) = canonical_model_and_labels(&x, [10.0, 0.0], [1.0, 1.0], [0.5, 0.5]);
        assert_eq!(labels, vec![0, 0, 1]);
    }

    #[test]
    fn overflow_at_f64_boundary_is_structured_error() {
        // Finite totals near f64::MAX overflow summation/variance/cutoff.
        // Entry validation permits them; the derived statistics must refuse
        // with a structured "na" error instead of returning a saturated u64.
        let err = normalization_cutoff(&[1e308, 1e308], 0, 1).unwrap_err();
        assert_eq!(err.topic(), "na");
        let err = normalization_cutoff(&[1e308], 0, 1).unwrap_err();
        assert_eq!(err.topic(), "na");
        let err = fit_gmm1d(&[1e308, 1e308, 1e308], 1, GMM_MAX_ITER, GMM_TOL).unwrap_err();
        assert_eq!(err.topic(), "na");
        // Sum and mean stay finite here; the deviation square overflows the
        // variance/sd guard instead.
        let err = normalization_cutoff(&[0.0, 1e200], 0, 1).unwrap_err();
        assert_eq!(err.topic(), "na");
    }

    // ------------------------------------------------------------------
    // Determinism and input hygiene
    // ------------------------------------------------------------------

    #[test]
    fn determinism_same_seed_is_bit_identical() {
        let x = bimodal_cohort();
        let a = normalization_cutoff(&x, 9_600, 42).unwrap();
        let b = normalization_cutoff(&x, 9_600, 42).unwrap();
        assert_eq!(a, b);
        let fa = fit_gmm1d(&x, 42, GMM_MAX_ITER, GMM_TOL).unwrap();
        let fb = fit_gmm1d(&x, 42, GMM_MAX_ITER, GMM_TOL).unwrap();
        assert_eq!(fa, fb);
    }

    #[test]
    fn argument_errors_are_structured() {
        assert_eq!(
            normalization_cutoff(&[], 0, 1).unwrap_err().topic,
            "argument"
        );
        let with_nan = vec![1.0, f64::NAN, 3.0];
        let err = normalization_cutoff(&with_nan, 0, 1).unwrap_err();
        assert_eq!(err.topic, "argument");
        assert_eq!(err.i, Some(2));
        let negative = vec![1.0, -5.0, 3.0];
        let err = normalization_cutoff(&negative, 0, 1).unwrap_err();
        assert_eq!(err.topic, "argument");
        assert_eq!(err.i, Some(2));
        let err = fit_gmm1d(&[f64::INFINITY, 2.0], 1, GMM_MAX_ITER, GMM_TOL).unwrap_err();
        assert_eq!(err.topic, "argument");
    }

    #[test]
    fn invalid_iteration_budget_and_tolerance_are_argument_errors() {
        let x = [1.0, 2.0, 10.0, 11.0];
        // max_iter = 0: an EM run with no iterations is not a fit.
        let err = fit_gmm1d(&x, 1, 0, GMM_TOL).unwrap_err();
        assert_eq!(err.topic(), "argument");
        assert!(err.message.contains("max_iter"));
        // Non-finite or non-positive tolerance would make convergence
        // undefined or immediately vacuous.
        for bad_tol in [0.0, -1e-8, f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
            let err = fit_gmm1d(&x, 1, GMM_MAX_ITER, bad_tol).unwrap_err();
            assert_eq!(err.topic(), "argument", "tol = {bad_tol}");
            assert!(err.message.contains("tol"), "tol = {bad_tol}");
        }
    }

    #[test]
    fn iteration_cap_reports_not_converged_without_erroring() {
        let x = bimodal_cohort();
        // One EM iteration cannot satisfy the `it > 0` convergence rule
        // (the E step runs once, then the budget is exhausted).
        let fit = fit_gmm1d(&x, 1, 1, GMM_TOL).unwrap();
        assert!(!fit.converged);
        assert_eq!(fit.n_iter, 1);
        // The returned model is still finite and canonical.
        assert!(fit.model.means[0] <= fit.model.means[1]);
        assert!(fit.mean_loglik.is_finite());
        assert_eq!(fit.labels.len(), x.len());
        assert!(fit.labels.iter().all(|&l| l == 0 || l == 1));
        assert_eq!(
            fit.labels,
            canonical_model_and_labels(&x, fit.model.means, fit.model.vars, fit.model.weights).1,
            "labels must match canonical assignments for the returned model"
        );
        // With the default cap the same data converges.
        let full = fit_gmm1d(&x, 1, GMM_MAX_ITER, GMM_TOL).unwrap();
        assert!(full.converged);
        assert_eq!(full.labels.iter().filter(|&&l| l == 1).count(), 6);
    }

    #[test]
    fn converged_fit_is_self_consistent_and_canonical() {
        for x in [bimodal_cohort(), ramp_with_outlier()] {
            for seed in 1..=6u64 {
                let fit = fit_gmm1d(&x, seed, GMM_MAX_ITER, GMM_TOL).unwrap();
                assert!(fit.converged, "seed {seed}");
                assert!(fit.model.means[0] <= fit.model.means[1]);
                assert!(fit
                    .model
                    .vars
                    .iter()
                    .all(|&v| v.is_finite() && v >= GMM_VAR_REG));
                assert!(fit
                    .model
                    .weights
                    .iter()
                    .all(|&w| (0.0..=1.0).contains(&w)));
                assert!((fit.model.weights[0] + fit.model.weights[1] - 1.0).abs() < 1e-12);
                // The returned labels and log-likelihood are exactly the
                // posterior quantities of the returned canonical model.
                let (m2, labels2, ll2) = canonical_model_and_labels(
                    &x,
                    fit.model.means,
                    fit.model.vars,
                    fit.model.weights,
                );
                assert_eq!(m2, fit.model);
                assert_eq!(labels2, fit.labels);
                assert_eq!(ll2.to_bits(), fit.mean_loglik.to_bits());
            }
        }
    }

    #[test]
    fn normalization_cutoff_floor_is_monotone_and_exact() {
        let x = bimodal_cohort();
        let derived = normalization_cutoff(&x, 0, 1).unwrap().cutoff;
        assert_eq!(derived, 13_804);
        for floor in [0u64, 1, 5_000, derived - 1, derived, derived + 1, 1_000_000] {
            let c = normalization_cutoff(&x, floor, 1).unwrap();
            assert_eq!(c.cutoff, derived.max(floor), "floor {floor}");
            // The floor never changes the retained sample statistics.
            assert_eq!(c.retained_n, 44);
            assert!((c.retained_mean - 8_496.0).abs() < 1.0);
        }
    }

    #[test]
    fn normalization_cutoff_is_invariant_to_input_order_modulo_seed() {
        // With a fixed seed the anchor index lands on a different sample
        // after a permutation, but on a well-separated cohort the EM result
        // must still recover the same retained subset and cutoff.
        let x = bimodal_cohort();
        let mut rev = x.clone();
        rev.reverse();
        let mut rot = x.clone();
        rot.rotate_left(17);
        for (label, y) in [("reversed", rev), ("rotated", rot)] {
            let c = normalization_cutoff(&y, 0, 1).unwrap();
            assert_eq!(c.cutoff, 13_804, "{label}");
            assert_eq!(c.retained_n, 44, "{label}");
            assert!(c.converged, "{label}");
        }
    }

    #[test]
    fn classify_hypermutants_is_strict_and_order_preserving() {
        let x = bimodal_cohort();
        let cutoff = normalization_cutoff(&x, 0, 1).unwrap().cutoff;
        let flags = classify_hypermutants(&x, cutoff);
        assert_eq!(flags.len(), x.len());
        assert!(flags.iter().take(44).all(|&b| !b));
        assert!(flags.iter().skip(44).all(|&b| b));
    }
}
