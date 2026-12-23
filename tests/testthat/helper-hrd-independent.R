# helper-hrd-independent.R -- the SECOND, INDEPENDENT derivation of the HRD
# sub-scores for the dual-derivation cross-adjudication (novelty-scan §4 R8).
#
# Provenance: read from the published genomic-scar definitions the reference
# implementation itself cites -- Steele et al., "Signatures of copy number
# alterations in human cancer" (Nature 606:984-991, 2022) for pLOH, and
# Cohen-Sharir et al., "Aneuploidy renders cancer cells vulnerable to mitotic
# checkpoint inhibition" (Nature 590:486-491, 2021) with Taylor et al.
# (Cancer Cell 33.4:676-689, 2018) for aneuploidy: pLOH is
# the fraction of the autosome genome carried in loss-of-heterozygosity, and
# aneuploidy counts the autosomes whose measured copy burden departs from
# the modal ploidy (one flag per chromosome, the published per-arm flags
# summed before rounding). NO file of the implementation lineage behind the shipping
# verbatim face was consulted for this derivation; the independence is also
# enforced mechanically by test-hrd-independent.R, which scans this file for
# any symbol of that lineage (a scan the header itself must survive).
#
# ADJUDICATION TABLE -- the published definitions leave these readings open;
# each choice is made here EXPLICITLY and is probed at its boundary by the
# law test, so the two derivations can never part silently:
#   (1) segment widths are CLOSED intervals: width = end - start + 1.
#   (2) the LOH reading folds the minor copy first: minor' = min(total - minor,
#       minor); a segment is in LOH iff total >= 1 AND minor' == 0.
#   (3) a segment spanning a chromosome's arm table end to end distributes
#       copy burden weight 1.0 over the arms that are scored -- a 0.5/0.5
#       split (0.5 per arm) when both arms are scored, and full weight to the
#       surviving arm when the opt-in blacklist skips the other; otherwise the
#       arm fraction is the closed overlap over the closed arm length.
#   (4) the acrocentric p-arm blacklist (13,14,15,21,22) is consulted ONLY
#       under the explicit opt-in; a chromosome whose only touched arm is a
#       blacklisted p-arm under the opt-in is skipped, not scored.
#   (5) NA handling: pLOH drops rows missing start/end/state/minor (the fold
#       is undefined without any of them); the arm scan drops rows missing
#       start/end/state only (the copy burden needs no minor column).
#   (6) the autosome universe is chr1..chr22 under the "chr" prefix.
#   (7) an arm table lacking a p row or a q row does not describe the
#       chromosome: that chromosome is left unscored (no span to measure).

.HI_AUTOSOMES <- paste0("chr", 1:22)
.HI_BLACKLIST_P_ARMS <- c(13L, 14L, 15L, 21L, 22L)

# Paper definition, adjudications (1), (2), (5-pLOH), (6): the fraction of
# the injected autosome-genome denominator carried in LOH.
.hrd_ind_ploh <- function(segments, chr_size) {
  seg <- segments[segments$chromosome %in% .HI_AUTOSOMES, , drop = FALSE]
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

# Paper definition, adjudications (1), (3), (4), (5-arms), (6), (7): one flag
# per autosome -- the per-arm copy burdens of a chromosome are summed before
# rounding, and the chromosome counts once when its rounded burden departs
# from the modal ploidy. Vectorised over (segment x scored arm) pairs.
.hrd_ind_aneuploidy_count <- function(
  segments,
  arms,
  ploidy,
  rm_black_arms = FALSE
) {
  count_sample <- function(s) {
    segs <- segments[
      segments$sample == s & segments$chromosome %in% .HI_AUTOSOMES,
      ,
      drop = FALSE
    ]
    if (nrow(segs) == 0L) {
      return(0L)
    }
    segs <- segs[
      stats::complete.cases(segs[, c("start", "end", "state")]),
      ,
      drop = FALSE
    ]
    chroms <- intersect(.HI_AUTOSOMES, unique(segs$chromosome))
    n_aneu <- 0L
    for (chrom in chroms) {
      cs <- segs[segs$chromosome == chrom, , drop = FALSE]
      ca <- arms[arms$chrom == chrom, , drop = FALSE]
      # (7): without a p row and a q row the arm table does not describe the
      # chromosome -- there is no span to measure, so it stays unscored.
      if (!all(c("p", "q") %in% ca$location)) {
        next
      }
      spans_all <- any(
        cs$start <= min(ca$arm_start[ca$location == "p"]) &
          cs$end >= max(ca$arm_end[ca$location == "q"])
      )
      if (
        rm_black_arms &&
          as.integer(sub("chr", "", chrom)) %in% .HI_BLACKLIST_P_ARMS
      ) {
        ca <- ca[ca$location != "p", , drop = FALSE]
      }
      if (nrow(ca) == 0L) {
        next
      }
      n_arm <- nrow(ca)
      seg_id <- rep(seq_len(nrow(cs)), each = n_arm)
      arm_id <- rep(seq_len(n_arm), times = nrow(cs))
      ov <- pmin(cs$end[seg_id], ca$arm_end[arm_id]) -
        pmax(cs$start[seg_id], ca$arm_start[arm_id]) +
        1L
      hit <- ov > 0L
      if (sum(hit) == 0L) {
        next
      }
      arm_width <- ca$arm_end - ca$arm_start + 1L
      weight <- if (spans_all) {
        rep(1 / n_arm, sum(hit))
      } else {
        ov[hit] / arm_width[arm_id[hit]]
      }
      burden <- sum(cs$state[seg_id[hit]] * weight)
      if (as.integer(round(burden - ploidy[1L])) != 0L) {
        n_aneu <- n_aneu + 1L
      }
    }
    n_aneu
  }
  samples <- unique(segments$sample)
  unname(vapply(samples, count_sample, integer(1)))
}
