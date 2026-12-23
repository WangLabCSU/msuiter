# msuiter

<!-- badges: start -->
[![R-CMD-check](https://github.com/WangLabCSU/msuiter/actions/workflows/ci.yml/badge.svg)](https://github.com/WangLabCSU/msuiter/actions/workflows/ci.yml)
[![Docs](https://github.com/WangLabCSU/msuiter/actions/workflows/pkgdown.yaml/badge.svg)](https://wanglabcsu.github.io/msuiter/)
<!-- badges: end -->

**Mutational Signature SUITE in R.**

msuiter is a complete toolkit for **extracting, fitting, and interpreting mutational
signatures**, built as the successor of [sigminer](https://github.com/ShixiangWang/sigminer).
It carries one analysis from raw variant calls to interpreted biology through a single
workflow grammar:

```r
ms_variants() |> ms_tally() |> ms_extract() |> ms_fit() |> ms_compare()
```

What sets it apart:

- **A principled extraction pipeline** — an ensemble-plus-consensus design with an
  adjudicated default rule for the number of signatures, plus cross-validation and
  stability evidence (`ms_select_k()`) so the choice of K is argued, not guessed.
- **Calibrated statistics, not point estimates** — the MSU-Fit family measures the
  *empirical coverage* of exposure intervals and presence calls, giving each verdict
  an explicit, quantified trust level.
- **Reproducibility by construction** — frozen random streams, bit-level thread
  invariance, input digests and RNG metadata in catalog provenance, structured
  errors (`msuiter_error_*` condition classes) at every boundary, and a
  provenance-governed bundled COSMIC reference database.
- **A fast, auditable compute core** — numerical kernels run in Rust behind a
  stateless FFI under a forbid-unsafe engine contract and a frozen dependency
  budget, while the R side keeps the S7 object model, the pluggable engine
  registry, and the tidy `ms_*()` interface.

## Scope

msuiter currently ships extraction and fitting for the small-variant modalities:

- **SBS** catalogs at 96 / 192 / 384 / 1536 channel resolutions
- **DBS** (78 channels)
- **MNV / complex-substitution routing** with an explicit skip ledger

The **ID** (83-channel) SPMG-parity classification is implemented in the Rust
kernel and golden-gated, but the tidy `ms_tally()` face for it arrives in v0.2:
the modes exposed today are SBS96/192/384/1536 and DBS78. The scenario
simulator `ms_simulate()` covers SBS96 and DBS78 only; the other tally modes
have no simulation arm yet and abort with a structured input error.

CNV and SV segment/breakpoint inputs can be constructed and stored, and the RNA-SBS
workflow plus CN/SV *fitting* are planned for later releases — the
[capability matrix](https://wanglabcsu.github.io/msuiter/articles/capability-matrix.html)
is the authoritative coverage checklist.

## Feature highlights

- **Extraction** — `ms_extract()`: ensemble + consensus pipeline with an adjudicated
  default K rule; pluggable engines (NMF / ARD / sparse) selected through the engine
  registry; SUITOR-style CV and stability evidence via `ms_select_k()`.
- **Fitting** — `ms_fit()` with NNLS, bidirectional-likelihood, and LRT methods;
  `ms_test_presence()` for cohort-level presence testing; `ms_fit_bootstrap()` for
  confidence intervals and support stability.
- **Calibrated statistics** — the MSU-Fit family (`ms_calibration_grid()`,
  `ms_calibration_verdict()`, `ms_calibration_sanity()`): coverage-calibrated
  intervals and verdicts for presence calls and exposure uncertainty.
- **Comparison** — `ms_compare()`: multi-metric similarity with a
  signature-uniform null (channel-count-only, with closed-form anchors) and a
  catalog null (the truth reconstructed at burden N), three match protocols,
  and exposure-level testing.
- **Quality control** — `ms_qc_report()` with burden and pseudosignature faces,
  hypermutant stratification, and downsampling tools.
- **Applications** — `ms_hrd_report()` (pLOH fraction, aneuploidy count and
  composite HRD score from allele-specific copy-number segments, WGS-oriented)
  and `ms_treatment_report()`.
- **Interoperability** — COSMIC and SigProfiler text formats in and out
  (`ms_import()` / `ms_export()`), exome↔genome opportunistic conversion
  (`ms_convert()`), and a provenance-governed bundled COSMIC v3.6 reference
  database (`ms_refdb_bundled()`).
- **Reproducibility** — an in-house PCG64 RNG with frozen stream layout for the
  Rust kernels, and base-R drawing faces (`ms_simulate()`, `ms_downsample()`)
  that pin their RNG kinds to `Mersenne-Twister/Inversion/Rejection` inside a
  snapshot/restore guard. On bases whose `RNGkind()` exposes `binom.kind`
  (R-devel, PR#19049) the pin also selects the legacy `Buggy BTPE` binomial
  generator, so the seeded multinomial bytes match R <= 4.6 and do not depend
  on the caller's `RNGkind()`. Both faces record the resolved `rng_kind` and
  SHA-256 input digests in provenance and restore the caller's RNG state and
  kinds on exit. Bit-level thread invariance
  tests and structured errors (`msuiter_error_*` condition classes) cover every
  boundary.

## Installation

The package compiles its Rust core from source at install time: `configure`
resolves the toolchain (floor: `rustc >= 1.71`, see `SystemRequirements`) and
`src/Makevars` drives `cargo build`.

Prerequisites:

- **R >= 4.3** (see `DESCRIPTION`).
- **A Rust toolchain** (`rustc >= 1.71`) — install via [rustup](https://rustup.rs)
  if `cargo --version` fails. The Rust core is compiled during installation.
- A C compiler matching your R installation (standard on Linux and macOS with
  Xcode Command Line Tools; on Windows, [Rtools](https://cran.r-project.org/bin/windows/Rtools/)).

Where the pinned crates come from depends on how the package is fetched:

- **Release source tarballs** (see below) carry the offline vendor archive
  `src/rust/vendor.tar.xz`. When it is present, the build unpacks it to
  `src/vendor/` (so `xz` must be available), points cargo at those crates
  through `src/rust/vendor-config.toml` instead of crates.io, and adds
  `--offline` when `NOT_CRAN` is unset. A pre-extracted `src/vendor/` directory
  is used the same way, without the archive.
- **A git checkout has no vendor archive** (vendor artifacts are not committed
  to git). `remotes::install_github()` and local `R CMD INSTALL` from a checkout
  therefore resolve the pinned crates from crates.io and need network access
  during installation; run `sh tools/vendor.sh` first to generate
  `src/rust/vendor.tar.xz` for an offline build from a checkout.

Install the development build from GitHub:

```r
remotes::install_github("WangLabCSU/msuiter")
```

Prebuilt source and binary packages are attached to the
[v0.1.0 release](https://github.com/WangLabCSU/msuiter/releases/tag/v0.1.0) and can be
installed locally with `install.packages(<file>, repos = NULL, type = "source")`
(`.tar.gz` / `.tgz`) or `type = "binary"` (`.zip` on Windows). The source
tarball ships `src/rust/vendor.tar.xz`, so it builds offline; the binary
packages need no Rust toolchain. There is no CRAN release yet.

## Quick start

A complete round trip in about a dozen lines: simulate a small cohort from three
bundled COSMIC signatures, extract signatures de novo, compare them against the
ground truth, and refit with the known reference.

```r
library(msuiter)

# 1. simulate a small synthetic cohort seeded with three bundled COSMIC signatures
ref <- ms_refdb_bundled()$SBS_GRCh38
S   <- ref@matrices[[1]][, 1:3]            # the first three COSMIC signatures
pat <- matrix(c(0.8, 0.1, 0.1,
                0.1, 0.8, 0.1,
                0.1, 0.1, 0.8), 3, 3)
E   <- pat[, rep(1:3, each = 8)]
colnames(E) <- paste0("S", 1:24)
sim <- ms_simulate(S, exposures = E, burden = 2000, seed = 1)

# 2. extraction: de novo signatures from the simulated catalog
#    (tiny synthetic data: the K adjudication warns that its stability evidence
#     is thin -- real analyses read the ms_select_k() evidence panel)
ext <- suppressWarnings(ms_extract(sim, k = 3))

# 3. comparison: are the extracted signatures the ones we planted?
#    null_n / null_n_draws set the size of the signature-uniform and catalog
#    null simulations (defaults are fine for real data; small here for speed)
cmp <- ms_compare(ext@signatures, S,
                  exposures_est = ext@exposures, exposures_ref = E * 2000,
                  null_n = 200, null_n_draws = 500, seed = 1L)
cmp

# 4. fitting: how much of each known signature is present per sample?
fit <- ms_fit(sim, S, method = "nnls")
fit
```

<!-- census-exempt tokens: 2 5 24 -- the quickstart exposure planting moved from the flat 0.5/0.3/0.2 matrix over twenty-four samples to the grouped 0.8/0.1/0.1 pattern the Get started vignette uses, retiring these baseline digit-run tokens; named here for the numeric-preservation guard. -->

See [Get started](https://wanglabcsu.github.io/msuiter/articles/get-started.html)
for a beginner-friendly five-minute walkthrough that builds the same round trip
step by step, and the tiered task guides for each stage of the grammar.

## Documentation

The full site (tutorials, guides, technical documentation, and the project's
governance corpus) is published at **https://wanglabcsu.github.io/msuiter/**:

| Tier | Contents |
|---|---|
| [Get started](https://wanglabcsu.github.io/msuiter/articles/get-started.html) | install, the beginner walkthrough, output anatomy |
| [Core workflows](https://wanglabcsu.github.io/msuiter/articles/index.html) | import & formats, catalogs, extraction, fitting |
| [Statistics & comparison](https://wanglabcsu.github.io/msuiter/articles/comparing-signatures.html) | similarity comparison, calibration statistics |
| [Applications & QC](https://wanglabcsu.github.io/msuiter/articles/scenarios.html) | scenario atlas, QC faces, visualization gallery |
| [Extending](https://wanglabcsu.github.io/msuiter/articles/extending.html) | register a third-party fitting engine |
| [Reference](https://wanglabcsu.github.io/msuiter/reference/index.html) | every exported function, grouped by topic |
| [Governance corpus](https://wanglabcsu.github.io/msuiter/articles/docs-bridge.html) | architecture, roadmap, performance anchoring, ADRs, research dossiers, devlog |

Key repository documents (rendered on the site): the
[architecture](https://wanglabcsu.github.io/msuiter/articles/architecture.html)
design, the [roadmap](https://wanglabcsu.github.io/msuiter/articles/roadmap.html)
with its organizational gates, the
[capability matrix](https://wanglabcsu.github.io/msuiter/articles/capability-matrix.html),
and the [performance](https://wanglabcsu.github.io/msuiter/articles/performance.html)
anchoring page with its frozen floors and witnesses.

## Status

msuiter is under active development toward a v1.0 CRAN release. The extraction,
fitting, comparison, calibration, QC, HRD, and interoperability surfaces are
delivered and continuously regression-tested; the paper manuscript and the
benchmark campaign are in progress. See the
[roadmap](https://wanglabcsu.github.io/msuiter/articles/roadmap.html) for
milestone status and the [NEWS](https://wanglabcsu.github.io/msuiter/news/index.html)
for changes.

## Citation

If you use msuiter in academic work, please cite the R package:

```r
citation("msuiter")
```

## Contributing

Contributions are welcome. Read
[CONTRIBUTING.md](https://github.com/WangLabCSU/msuiter/blob/main/CONTRIBUTING.md)
for the development workflow, the local acceptance battery, and the engine
onboarding checklist. Please note the project's
[Code of Conduct](https://github.com/WangLabCSU/msuiter/blob/main/CODE_OF_CONDUCT.md).

## License

[Apache-2.0](https://github.com/WangLabCSU/msuiter/blob/main/LICENSE). The bundled COSMIC v3.6 reference data is mirrored from the
Alexandrov-lab BSD-2 distribution (SigProfilerAssignment) with full provenance
governance — see the reference-database faces on the
[MSU map](https://wanglabcsu.github.io/msuiter/articles/msu-map.html) page.

## Author

**Shixiang Wang** — Wang Lab, CSU. Author of
[sigminer](https://github.com/ShixiangWang/sigminer).
