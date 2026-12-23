# U-M6s-01 -- the HRD reference layer for ms_hrd_report().
#
# Reference ground-truth copy (design memo
# paper/devlog-2026-10-07-m6s-hrd-report-design.qmd section 1). The single
# ground truth is cran/SigMiner R/get_pLOH_score.R and
# R/get_Aneuploidy_score.R -- the pLOH + aneuploidy score implementation
# carried by the SigProfiler-suite SigMiner tool (there is no *hrd* file;
# HRD analysis IS these two scores). Each constant and each expression below
# replays the published expression whose upstream file and function are named
# at the point of use, and the fidelity tests (test-hrd-reference.R) replay
# them against the mirror oracle (tests/testthat/helper-hrd.R) and a second
# independent derivation (tests/testthat/helper-hrd-independent.R). The
# pLOH kernel follows get_pLOH_score() line for line; the aneuploidy kernel
# replays the published per-arm flags on msuiter's documented API contract,
# summed to one chromosome-level flag -- the structural differences from
# SigMiner's output shape are listed in the adjudication devlog (amendment
# 2026-12-22). When upstream drifts, this file and both oracles move together.
#
# This file holds DATA and the two scoring KERNELS only; it never invents a
# biological constant that the tests have not injected. Reference geometry
# (the pLOH denominator, the arm table, ploidy) arrives through the public
# API as an injected argument -- see R/hrd-report.R.

# --- data: the frozen upstream constants (memo section 1) --------------------

# autosome-only filter: upstream `rm_chrs = c("chrX","chrY")`; HRD is defined
# over the autosomes chr1..chr22 only.
.HRD_RM_CHRS <- c("chrX", "chrY")
.HRD_AUTOSOMES <- paste0("chr", 1L:22L)

# the five validated allele-specific callers (memo section 2 gate); the
# whitelist is DATA here, not scattered conditionals (adjudication section 2,
# section 9 -- lowercase labels, caller normalised to lowercase on input).
.HRD_CALLERS <- c("battenberg", "ascat", "facets", "purple", "sequenza")

# blacklisted acrocentric P-ARMS, optional via rm_black_arms (memo section 1;
# adjudication section 7 -- an autosome whose only covered arm is a blacklisted
# p-arm is SKIPPED, not scored). Upstream `rm_black_arms`.
.HRD_BLACKLIST_PARMS <- c(13L, 14L, 15L, 21L, 22L)

# the builds msuiter exposes; the caller names one explicitly (memo section 1
# "msuiter exposes build explicitly, no silent default"). Data, not a
# conditional; anything outside this set is an `msuiter_error_genome`.
.HRD_SUPPORTED_BUILDS <- c("GRCh37", "GRCh38")

# assay modalities accepted by the API; "wes" additionally needs the
# experimental opt-in (memo section 2 WGS-only gate).
.HRD_SUPPORTED_ASSAYS <- c("wgs", "wes")

# The two columns the segment frame must carry for the reference scorers
# (sample/chromosome/start/end/state/minor_cn plus the caller/assay
# provenance columns; adjudication section 1 -- seg_median_ratio/tumor_purity/
# cellularity do NOT feed either score and are neither required nor validated).
.HRD_REQUIRED_COLS <- c(
  "sample",
  "chromosome",
  "start",
  "end",
  "state",
  "minor_cn",
  "caller",
  "assay"
)

# Composite classifier cut-offs (adjudication section 4). hrd_score is 1L iff
# the normalised pLOH fraction >= .HRD_PLOH_CUTOFF AND the autosome-level
# aneuploidy count >= .HRD_ANEU_CUTOFF, both comparisons INCLUSIVE.
# Provenance (audited 2026-10-07, local ground truth): the two sub-score
# formulas were verified cell-for-cell against the SigMiner 2.3.1 CRAN
# sources R/get_pLOH_score.R and R/get_Aneuploidy_score.R; neither file
# carries ANY composite threshold -- SigMiner emits the raw scores only.
# These cut-offs are therefore a PROJECT-PROTOCOL choice, not a SigMiner
# default and not a published value.
# ATTRIBUTION CORRECTED (2026-12-12, user-ruled): an earlier version of this
# block credited the cut-offs to "Cortes-Castro et al., Cancer Research 2020".
# That record does not exist. PIN ATTEMPTED (2026-11-28, working
# Crossref/PubMed/Europe PMC access) returned an HONEST NEGATIVE -- Crossref
# author query "Cortes-Castro" returns no Cancer Research 2020 HRD paper (no
# HRD paper at all); PubMed `Cortes-Castro[Author] AND 2020[dp]` has no
# record; Europe PMC returns only an unrelated cancer-psychology author and no
# HRD work. The scores' true anchors are the reference implementation's own
# citations, which upstream carries verbatim: R/get_pLOH_score.R cites Steele
# et al., "Signatures of copy number alterations in human cancer",
# Nature 606:984-991 (2022), DOI 10.1038/s41586-022-04738-6 (the bioRxiv
# 2021 pre-print of that paper); R/get_Aneuploidy_score.R cites
# Cohen-Sharir et al., "Aneuploidy renders cancer cells vulnerable to mitotic
# checkpoint inhibition", Nature 590:486-491 (2021), DOI
# 10.1038/s41586-020-03114-6, the logic reference
# github.com/quevedor2/aneuploidy_score, and Taylor et al., Cancer Cell
# 33.4:676-689 (2018).
# Full evidence: paper/devlog-2026-11-28-t10-submission-citations.qmd section 3.
.HRD_PLOH_CUTOFF <- 0.4
.HRD_ANEU_CUTOFF <- 4L

# --- kernel: pLOH (replays cran/SigMiner R/get_pLOH_score.R) ------------------
# Upstream, over one sample's segments:
#   autosome-only (rm_chrs chrX,chrY);
#   minor_cn <- pmin(segVal - minor_cn, minor_cn)   # the LOH fold
#   LOH when segVal >= 1 & folded minor_cn == 0
#   score = sum(end - start + 1) / chr_size          # closed-interval length
# `chr_size` is the injected pLOH denominator (no genome-derived default is
# invented here -- see R/hrd-report.R geometry resolution).
hrd_ploh_score <- function(segments, chr_size) {
  seg <- segments[segments$chromosome %in% .HRD_AUTOSOMES, , drop = FALSE]
  seg <- seg[
    !(is.na(seg$start) |
      is.na(seg$end) |
      is.na(seg$state) |
      is.na(seg$minor_cn)),
    ,
    drop = FALSE
  ]
  seg$minor_cn <- pmin(seg$state - seg$minor_cn, seg$minor_cn)
  loh <- seg[seg$state >= 1L & seg$minor_cn == 0L, , drop = FALSE]
  sum(loh$end - loh$start + 1L) / chr_size
}

# --- kernel: aneuploidy (replays the cran/SigMiner R/get_Aneuploidy_score.R
# per-arm flag rule on the msuiter API contract; structural differences are
# listed in the adjudication devlog, amendment 2026-12-22) ---------------------
# Published per-arm flag, replayed per (segment x scored arm) overlap:
#   whole-chromosome split: when any segment of a chromosome spans p-arm start
#     to q-arm end, fraction = 1.0 / n_scored_arms -- 0.5 per arm when both
#     are scored (adjudication section 6: the two half-weight arms reunite to
#     1.0 per chromosome), and the surviving arm carries the full 1.0 when
#     rm_black_arms skips a blacklisted p-arm (adjudication section 7);
#   else fraction = overlap / arm_length;
#   the per-arm contributions sum to ONE chromosome-level flag:
#     flag = as.integer(round(sum(segVal * fraction) - ploidy[1]));
#   each autosome counts once when its flag != 0;
#   blacklisted acrocentric p-arms {13,14,15,21,22} optional via rm_black_arms
#     -- a skipped p-arm contributes nothing (section 7); a chromosome whose
#     arm rows lack a p or q arm is skipped, not scored; arms/ploidy injected.
#
# Returns a per-sample list aligned to unique(segments$sample): the count of
# non-zero-flag autosomes, the number of covered arm-windows scored, and a
# chrom-level detail table (exposed as the `aneuploidy_detail` attribute).
hrd_aneuploidy <- function(segments, arms, ploidy, rm_black_arms = FALSE) {
  samples <- unique(segments$sample)
  n <- length(samples)
  count <- integer(n)
  windows <- integer(n)
  det_sample <- character(0L)
  det_chrom <- character(0L)
  det_covered <- integer(0L)
  det_fraction <- numeric(0L)
  det_flag <- integer(0L)

  for (idx in seq_len(n)) {
    s <- samples[[idx]]
    segs <- segments[
      segments$sample == s &
        segments$chromosome %in% .HRD_AUTOSOMES,
      ,
      drop = FALSE
    ]
    segs <- segs[
      !(is.na(segs$start) | is.na(segs$end) | is.na(segs$state)),
      ,
      drop = FALSE
    ]
    cnt <- 0L
    win <- 0L
    for (chrom in .HRD_AUTOSOMES) {
      cs <- segs[segs$chromosome == chrom, , drop = FALSE]
      if (nrow(cs) == 0L) {
        next
      }
      ca <- arms[arms$chrom == chrom, , drop = FALSE]
      if (nrow(ca) == 0L) {
        next
      }
      # a chromosome whose arm table lacks a p or q arm cannot be scored:
      # p_start/q_end would collapse to Inf/-Inf and silently score the
      # chromosome, so the kernel skips it (the public API rejects such a
      # table before it reaches here).
      if (!any(ca$location == "p") || !any(ca$location == "q")) {
        next
      }
      # scored arms after the optional acrocentric p-arm blacklist; a
      # whole-chromosome segment distributes fraction 1.0 across them
      # (0.5 per arm when both arms are scored).
      blacklisted <- (rm_black_arms &&
        as.integer(sub("chr", "", chrom)) %in% .HRD_BLACKLIST_PARMS) &
        ca$location == "p"
      scored <- ca[!blacklisted, , drop = FALSE]
      if (nrow(scored) == 0L) {
        next
      }
      p_start <- min(ca$arm_start[ca$location == "p"])
      q_end <- max(ca$arm_end[ca$location == "q"])
      is_whole <- any(cs$start <= p_start & cs$end >= q_end)
      whole_fraction <- 1 / nrow(scored)
      total <- 0L
      covered <- character(0L)
      for (i in seq_len(nrow(cs))) {
        for (j in seq_len(nrow(scored))) {
          loc <- scored$location[[j]]
          ov <- min(cs$end[[i]], scored$arm_end[[j]]) -
            max(cs$start[[i]], scored$arm_start[[j]]) +
            1L
          if (ov <= 0L) {
            next
          }
          fr <- if (is_whole) {
            whole_fraction
          } else {
            ov / (scored$arm_end[[j]] - scored$arm_start[[j]] + 1L)
          }
          total <- total + cs$state[[i]] * fr
          covered <- c(covered, loc)
        }
      }
      if (length(covered) == 0L) {
        next
      }
      win <- win + length(covered)
      flg <- as.integer(round(total - ploidy[[1L]]))
      if (flg != 0L) {
        cnt <- cnt + 1L
      }
      det_sample <- c(det_sample, s)
      det_chrom <- c(det_chrom, chrom)
      det_covered <- c(det_covered, length(covered))
      det_fraction <- c(det_fraction, total)
      det_flag <- c(det_flag, flg)
    }
    count[[idx]] <- cnt
    windows[[idx]] <- win
  }

  detail <- data.frame(
    sample = det_sample,
    chrom = det_chrom,
    arms_covered = det_covered,
    fraction = det_fraction,
    flag = det_flag,
    stringsAsFactors = FALSE
  )
  list(count = unname(count), windows = unname(windows), detail = detail)
}
