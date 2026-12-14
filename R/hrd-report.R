# U-M6s-01 -- ms_hrd_report(): the HRD (homologous-recombination-deficiency)
# report face. Public API and the two hard gates are the design memo's
# (paper/devlog-2026-10-07-m6s-hrd-report-design.qmd section 2); the verbatim
# scorers and every frozen constant live in R/hrd-reference.R (single
# ground truth: cran/SigMiner get_pLOH_score.R / get_Aneuploidy_score.R).
# All violations raise `msuiter_error_*` conditions via msuiter_abort().

# --- argument validators -------------------------------------------------------

# The caller whitelist gate (adjudication section 9): the observed caller is
# lowercased before comparison; unknown / non-string callers still hit the
# gate. The offending label is carried in the top-level message so the
# condition reads "caller 'x' is not on the ... whitelist". Returns the
# validated single caller label (or NA for the empty / derive-from-column
# path); raises `msuiter_error_hrd-caller-whitelist` on a miss.
.hrd_check_caller <- function(caller, segments) {
  labels <- character(0L)
  auto <- is.null(caller) ||
    (is.character(caller) &&
      length(caller) == 1L &&
      identical(tolower(caller[1L]), "auto"))
  if (auto) {
    # derive from the segment table's caller column
  } else if (is.character(caller)) {
    labels <- c(labels, tolower(caller[!is.na(caller)]))
  } else {
    labels <- c(labels, paste0(as.character(caller)))
  }
  col <- segments$caller
  if (is.character(col)) {
    labels <- c(labels, tolower(col[!is.na(col)]))
  }

  offenders <- unique(setdiff(labels, .HRD_CALLERS))
  if (length(offenders)) {
    msuiter_abort(
      "hrd-caller-whitelist",
      paste0(
        "caller ",
        msuiter_quote_trunc(offenders),
        " is not on the HRD caller whitelist"
      ),
      i = "the HRD report accepts only the five validated allele-specific callers",
      j = paste0("whitelist: ", msuiter_quote_trunc(.HRD_CALLERS)),
      c = "score the sample with a validated caller, or omit 'caller' to derive it from the segment table"
    )
  }

  if (!auto) {
    return(tolower(caller[1L]))
  }
  derived <- unique(
    if (is.character(col)) tolower(col[!is.na(col)]) else character(0L)
  )
  if (length(derived) <= 1L) {
    return(if (length(derived) == 1L) derived else NA_character_)
  }
  msuiter_abort(
    "input",
    "the caller column is ambiguous; pass a single 'caller' value",
    i = "one HRD report row is attributed to exactly one caller",
    j = paste0("observed callers: ", msuiter_quote_trunc(derived)),
    c = "split the segment table by caller, or pass the caller explicitly"
  )
}

# The reference-geometry resolution (adjudication section 5). Geometry is
# injected through `...`; there is deliberately NO invented genome default --
# msuiter ships no get_cn_ploidy / arm-table API, so un-supplied geometry is
# reported as NA through the uncertainty columns rather than fabricated.
# Injected values always win (this is the only source) and are validated
# fail-closed: an unknown `...` name or a malformed injection raises
# `msuiter_error_input` instead of being silently dropped or mis-scored.
.hrd_resolve_geometry <- function(opts) {
  allowed <- c("chr_size", "arms", "ploidy", "rm_black_arms")
  nms <- names(opts)
  if (is.null(nms)) {
    nms <- rep("", length(opts))
  }
  unknown <- nms[!is.na(nms) & nzchar(nms) & !nms %in% allowed]
  if (
    anyNA(nms) ||
      !all(nzchar(nms)) ||
      length(unknown) ||
      anyDuplicated(nms)
  ) {
    shown <- nms
    shown[is.na(shown)] <- "<NA>"
    shown[!nzchar(shown)] <- "<unnamed>"
    msuiter_abort(
      "input",
      paste0(
        "unknown, unnamed or duplicated geometry argument(s): ",
        msuiter_quote_trunc(shown)
      ),
      i = "reference geometry is injected only through the four documented names",
      j = paste0("accepted: ", msuiter_quote_trunc(allowed)),
      c = "pass chr_size, arms, ploidy and/or rm_black_arms by name"
    )
  }
  chr_size <- opts$chr_size
  arms <- opts$arms
  ploidy <- opts$ploidy
  rm_black_arms <- opts$rm_black_arms

  if (
    !is.null(chr_size) &&
      (!is.numeric(chr_size) ||
        length(chr_size) != 1L ||
        !is.finite(chr_size) ||
        chr_size <= 0)
  ) {
    msuiter_abort(
      "input",
      "injected 'chr_size' must be a single positive number",
      i = "chr_size is the pLOH denominator over which LOH bases are normalised",
      j = paste0("received: ", msuiter_quote_trunc(chr_size)),
      c = "pass a single positive chromosome-length scalar (e.g. 1e6)"
    )
  }
  if (!is.null(arms)) {
    need <- c("chrom", "location", "arm_start", "arm_end")
    bad_shape <- !is.data.frame(arms) ||
      !all(need %in% names(arms)) ||
      !is.character(arms$chrom) ||
      !is.character(arms$location) ||
      !is.numeric(arms$arm_start) ||
      !is.numeric(arms$arm_end)
    if (bad_shape) {
      msuiter_abort(
        "input",
        "injected 'arms' must be a data.frame(chrom, location, arm_start, arm_end)",
        i = "the arm table drives the per-arm aneuploidy weighting",
        j = paste0(
          "received: ",
          if (is.data.frame(arms)) {
            paste0(names(arms), collapse = ", ")
          } else {
            class(arms)[1L]
          }
        ),
        c = "pass a data.frame with columns chrom, location (p/q), arm_start, arm_end"
      )
    }
    n_arms <- nrow(arms)
    bad_values <- n_arms == 0L ||
      anyNA(arms$chrom) ||
      !all(nzchar(arms$chrom)) ||
      anyNA(arms$location) ||
      !all(arms$location %in% c("p", "q")) ||
      !all(is.finite(arms$arm_start)) ||
      !all(is.finite(arms$arm_end)) ||
      any(arms$arm_end < arms$arm_start)
    if (bad_values) {
      msuiter_abort(
        "input",
        "injected 'arms' has invalid rows",
        i = "each arm row must name a chromosome, p or q, and a finite closed interval",
        j = sprintf(
          "rows: %d; locations: %s",
          n_arms,
          msuiter_quote_trunc(unique(arms$location))
        ),
        c = "supply non-empty chrom, location in {p, q}, and finite arm_end >= arm_start"
      )
    }
    chroms <- unique(arms$chrom)
    locs_ok <- vapply(
      chroms,
      function(ch) {
        ca <- arms[arms$chrom == ch, , drop = FALSE]
        sum(ca$location == "p") == 1L && sum(ca$location == "q") == 1L
      },
      logical(1L)
    )
    if (!all(locs_ok)) {
      msuiter_abort(
        "input",
        "injected 'arms' must carry exactly one p and one q arm per chromosome",
        i = "the aneuploidy_weighting weights the two arms of every chromosome",
        j = paste0(
          "offending chrom(s): ",
          msuiter_quote_trunc(chroms[!locs_ok])
        ),
        c = "keep one p row and one q row for every chrom in the arm table"
      )
    }
    pa <- arms[arms$location == "p", , drop = FALSE]
    qa <- arms[arms$location == "q", , drop = FALSE]
    key_p <- match(chroms, pa$chrom)
    key_q <- match(chroms, qa$chrom)
    if (any(pa$arm_end[key_p] >= qa$arm_start[key_q])) {
      msuiter_abort(
        "input",
        "injected 'arms' p and q arms must not overlap",
        i = "overlapping arms would double-count the same bases in the aneuploidy score",
        j = paste0(
          "chrom(s): ",
          msuiter_quote_trunc(
            chroms[pa$arm_end[key_p] >= qa$arm_start[key_q]]
          )
        ),
        c = "make every p arm end before its q arm starts"
      )
    }
  }
  if (
    !is.null(ploidy) &&
      (!is.numeric(ploidy) ||
        length(ploidy) < 1L ||
        !is.finite(ploidy[[1L]]))
  ) {
    msuiter_abort(
      "input",
      "injected 'ploidy' must be a numeric vector with a finite first element",
      i = "the aneuploidy flag subtracts ploidy[1] from the arm-weighted copy number",
      j = paste0("received: ", msuiter_quote_trunc(ploidy)),
      c = "pass the caller ploidy (e.g. 2), or omit it to leave the row unscored"
    )
  }
  if (
    !is.null(rm_black_arms) &&
      (!is.logical(rm_black_arms) ||
        length(rm_black_arms) != 1L ||
        is.na(rm_black_arms))
  ) {
    msuiter_abort(
      "input",
      "injected 'rm_black_arms' must be a single non-NA logical",
      i = "the blacklist switch toggles the acrocentric p-arm drop",
      j = paste0("received: ", msuiter_quote_trunc(rm_black_arms)),
      c = "pass TRUE or FALSE"
    )
  }
  list(
    chr_size = chr_size,
    arms = arms,
    ploidy = ploidy,
    rm_black_arms = isTRUE(rm_black_arms),
    ploidy_source = if (!is.null(ploidy)) "caller" else "derived"
  )
}

# Composite HRD classifier (adjudication section 4; project-protocol
# cut-offs, not a published value -- see .HRD_PLOH_CUTOFF/.HRD_ANEU_CUTOFF).
# 1L iff BOTH cut-offs are met inclusively; NA where a sub-score is unknown.
.hrd_composite <- function(ploh_fraction, aneuploidy_count) {
  n <- length(ploh_fraction)
  out <- integer(n)
  known <- !is.na(ploh_fraction) & !is.na(aneuploidy_count)
  pos <- known &
    ploh_fraction >= .HRD_PLOH_CUTOFF &
    aneuploidy_count >= .HRD_ANEU_CUTOFF
  out[pos] <- 1L
  out[known & !pos] <- 0L
  out[!known] <- NA_integer_
  out
}

# Per-sample scoring: one row per sample. pLOH needs only an injected
# denominator; aneuploidy needs both an arm table and a ploidy. Missing
# geometry yields NA for the dependent score (and NA n_windows_scored when
# arms/ploidy are missing) instead of fabricating a biological constant.
.hrd_score_samples <- function(segments, geom) {
  samples <- unique(segments$sample)
  n <- length(samples)
  if (n == 0L) {
    return(list(
      sample = character(0L),
      ploh_fraction = numeric(0L),
      aneuploidy_count = integer(0L),
      n_windows_scored = integer(0L),
      detail = .hrd_empty_detail()
    ))
  }
  ploh_fraction <- if (is.null(geom$chr_size)) {
    rep(NA_real_, n)
  } else {
    vapply(
      samples,
      function(s) {
        hrd_ploh_score(
          segments[segments$sample == s, , drop = FALSE],
          geom$chr_size
        )
      },
      numeric(1L)
    )
  }

  if (is.null(geom$arms) || is.null(geom$ploidy)) {
    an <- list(
      count = rep(NA_integer_, n),
      windows = rep(NA_integer_, n),
      detail = .hrd_empty_detail()
    )
  } else {
    an <- hrd_aneuploidy(segments, geom$arms, geom$ploidy, geom$rm_black_arms)
  }
  list(
    sample = samples,
    ploh_fraction = unname(ploh_fraction),
    aneuploidy_count = as.integer(an$count),
    n_windows_scored = as.integer(an$windows),
    detail = an$detail
  )
}

.hrd_empty_detail <- function() {
  data.frame(
    sample = character(0L),
    chrom = character(0L),
    arms_covered = integer(0L),
    fraction = numeric(0L),
    flag = integer(0L),
    stringsAsFactors = FALSE
  )
}

.hrd_coverage_note <- function(geom) {
  den <- if (is.null(geom$chr_size)) {
    "denominator=absent"
  } else {
    "denominator=injected"
  }
  aneu <- if (!is.null(geom$arms) && !is.null(geom$ploidy)) {
    "aneuploidy=scored"
  } else if (is.null(geom$arms)) {
    "aneuploidy=no-arm-table"
  } else {
    "aneuploidy=no-ploidy"
  }
  paste0("ploidy-source=", geom$ploidy_source, "; ", den, "; ", aneu)
}

# --- public face ---------------------------------------------------------------

#' HRD report from allele-specific segment calls
#'
#' `ms_hrd_report()` scores each sample of an allele-specific segment table
#' with the two published genomic-scar scores -- the fraction of partial
#' loss of heterozygosity (`pLOH`, `hrd_ploh_score()`) and the autosome-level
#' aneuploidy count (`hrd_aneuploidy()`) -- and combines them into the
#' composite HRD call. The verbatim scoring expressions are anchored on the
#' cran/SigMiner reference (`R/hrd-reference.R`: the `.HRD_PLOH_CUTOFF` /
#' `.HRD_ANEU_CUTOFF` kernels) and are replayed digit-for-digit against an
#' independent oracle by the fidelity suite.
#'
#' Two hard gates protect the score's provenance (design memo section 2):
#' a `wes` assay needs `experimental = TRUE` (`msuiter_error_hrd-wes-experimental`);
#' a caller outside the five validated allele-specific callers is refused
#' (`msuiter_error_hrd-caller-whitelist`). Reference geometry (the pLOH
#' denominator, the arm table and ploidy) is injected through `...` --
#' msuiter ships no genome-derived default and never fabricates one, so
#' un-supplied geometry is surfaced through the uncertainty columns
#' (`n_windows_scored`, `coverage_note`, `ploidy_source`) rather than invented.
#' A missing `chr_size` yields `NA` `ploh_fraction`; a missing `arms` or
#' `ploidy` yields `NA` `aneuploidy_count` and `n_windows_scored`; any `NA`
#' sub-score propagates to `NA` `hrd_score`. Every injected value is validated
#' fail-closed: unknown, unnamed or duplicated `...` names and malformed
#' geometry raise `msuiter_error_input`.
#'
#' @param segments A `data.frame` with columns `sample`, `chromosome`, `start`,
#'   `end`, `state` (integer major copy number), `minor_cn`, `caller` and
#'   `assay`. `start`/`end` are 1-based closed bp and together with
#'   `state`/`minor_cn` must be numeric.
#' @param genome Build label, one of `"GRCh37"` / `"GRCh38"`. Required and
#'   explicit -- there is no silent default. Anything else raises
#'   `msuiter_error_genome`.
#' @param caller The allele-specific caller label to attribute and validate
#'   against the five-name whitelist (`battenberg`, `ascat`, `facets`,
#'   `purple`, `sequenza`); compared case-insensitively. `NULL` or `"auto"`
#'   derives it from the segment table's `caller` column.
#' @param assay Modality, `"wgs"` (default) or `"wes"`. A `"wes"` assay is
#'   refused unless `experimental = TRUE`.
#' @param experimental Single logical (default `FALSE`): the opt-in that lets a
#'   `"wes"` assay through the WGS-only gate; the tier column then reads
#'   `"experimental"`. Anything other than a single non-NA logical raises
#'   `msuiter_error_input`.
#' @param ... Reference-geometry injections: `chr_size` (single finite
#'   positive pLOH denominator), `arms` (`data.frame(chrom, location,
#'   arm_start, arm_end)`; non-empty, one p and one non-overlapping q arm per
#'   chromosome, `location` in `p`/`q`, finite `arm_end >= arm_start`),
#'   `ploidy` (numeric with a finite first element; `ploidy[1]` is subtracted
#'   by the aneuploidy flag) and `rm_black_arms` (single non-NA logical,
#'   default `FALSE`; drops the acrocentric p-arms `13,14,15,21,22` from the
#'   aneuploidy count). Names must be unique, non-empty and drawn from the four
#'   above; unknown, unnamed or duplicated names and malformed values raise
#'   `msuiter_error_input` rather than being ignored. Because `experimental` is
#'   the fifth formal, an unnamed fifth argument binds there and is rejected as
#'   a non-logical `experimental`.
#'
#' @return An object of class `MsHrdReport`. Its [as.data.frame()][as.data.frame.MsHrdReport]
#'   face is an all-atomic table with one row per sample and the columns
#'   `sample`, `genome`, `caller`, `assay`, `ploh_fraction`, `aneuploidy_count`,
#'   `hrd_score`, `evidence_tier`, `n_windows_scored`, `coverage_note` and
#'   `ploidy_source`. A `chrom`-level aneuploidy table is carried on the object
#'   as `attr(rep, "aneuploidy_detail")`.
#' @seealso `hrd_ploh_score()` and `hrd_aneuploidy()` (internal, defined in
#'   `R/hrd-reference.R`) for the verbatim scorers.
#'
#' @examples
#' seg <- data.frame(
#'   sample = "S1", chromosome = "chr1",
#'   start = 1L, end = 1000L, state = 2L, minor_cn = 0L,
#'   caller = "ascat", assay = "wgs", stringsAsFactors = FALSE
#' )
#' arms <- data.frame(
#'   chrom = "chr1", location = c("p", "q"),
#'   arm_start = c(1L, 501L), arm_end = c(500L, 1000L),
#'   stringsAsFactors = FALSE
#' )
#' rep1 <- ms_hrd_report(seg, genome = "GRCh37", caller = "ascat", assay = "wgs",
#'   chr_size = 1000, ploidy = 2, arms = arms
#' )
#' as.data.frame(rep1)
#' @export
ms_hrd_report <- function(
  segments,
  genome,
  caller,
  assay = c("wgs", "wes"),
  experimental = FALSE,
  ...
) {
  # -- structural input gate (topic: input) --------------------------------
  if (!is.data.frame(segments)) {
    msuiter_abort(
      "input",
      "segments must be a data.frame of allele-specific segment calls",
      i = "ms_hrd_report() scores a per-segment table, not an arbitrary object",
      j = paste0("received: ", class(segments)[[1L]]),
      c = "pass the segment table with columns sample/chromosome/start/end/state/minor_cn/caller/assay"
    )
  }
  missing_cols <- setdiff(.HRD_REQUIRED_COLS, names(segments))
  if (length(missing_cols)) {
    msuiter_abort(
      "input",
      paste0(
        "segments is missing required column(s): ",
        msuiter_quote_trunc(missing_cols)
      ),
      i = "the verbatim scorers need the full segment column contract",
      j = paste0("required: ", msuiter_quote_trunc(.HRD_REQUIRED_COLS)),
      c = "add the missing column(s) before calling ms_hrd_report()"
    )
  }
  numeric_cols <- c("start", "end", "state", "minor_cn")
  non_numeric <- numeric_cols[
    !vapply(numeric_cols, function(cn) is.numeric(segments[[cn]]), logical(1L))
  ]
  if (length(non_numeric)) {
    msuiter_abort(
      "input",
      paste0(
        "coordinate/state column(s) must be numeric: ",
        msuiter_quote_trunc(non_numeric)
      ),
      i = "start/end/state/minor_cn are read as numbers by the scorers",
      j = paste0("non-numeric: ", msuiter_quote_trunc(non_numeric)),
      c = "coerce the coordinate/state columns to numeric/integer"
    )
  }

  # -- genome gate (topic: genome) -----------------------------------------
  if (
    !is.character(genome) ||
      length(genome) != 1L ||
      is.na(genome) ||
      !genome %in% .HRD_SUPPORTED_BUILDS
  ) {
    msuiter_abort(
      "genome",
      paste0("unsupported genome build: ", msuiter_quote_trunc(genome)),
      i = "ms_hrd_report() exposes the reference build explicitly",
      j = paste0("supported: ", msuiter_quote_trunc(.HRD_SUPPORTED_BUILDS)),
      c = 'pass genome = "GRCh37" or "GRCh38"'
    )
  }

  # -- assay scalar + choices ----------------------------------------------
  if (length(assay) > 1L) {
    assay <- assay[[1L]]
  } # collapse the choices-style default
  if (
    !is.character(assay) ||
      length(assay) != 1L ||
      is.na(assay) ||
      !assay %in% .HRD_SUPPORTED_ASSAYS
  ) {
    msuiter_abort(
      "input",
      paste0("assay must be \"wgs\" or \"wes\""),
      i = "the report is defined for the WGS and (opt-in) WES modalities",
      j = paste0("received: ", msuiter_quote_trunc(assay)),
      c = 'pass assay = "wgs" or assay = "wes" (the latter with experimental = TRUE)'
    )
  }

  # -- caller whitelist gate (topic: hrd-caller-whitelist) -----------------
  caller_label <- .hrd_check_caller(caller, segments)

  # -- WGS-only gate (topic: hrd-wes-experimental) -------------------------
  if (
    !is.logical(experimental) ||
      length(experimental) != 1L ||
      is.na(experimental)
  ) {
    msuiter_abort(
      "input",
      "experimental must be a single non-NA logical",
      i = "experimental is the explicit opt-in for the experimental WES tier",
      j = paste0("received: ", msuiter_quote_trunc(experimental)),
      c = "pass experimental = TRUE or FALSE; geometry arguments must be named"
    )
  }
  if (identical(assay, "wes") && !experimental) {
    msuiter_abort(
      "hrd-wes-experimental",
      "a wes assay is experimental and needs experimental = TRUE",
      i = "the HRD scar scores are validated for WGS; WES is offered only opt-in",
      j = 'received assay = "wes" with experimental = FALSE',
      c = "pass experimental = TRUE to accept the experimental WES tier"
    )
  }

  # -- reference geometry (adjudication section 5) ---------------------------
  geom <- .hrd_resolve_geometry(list(...))

  # -- per-sample scoring + assembly ---------------------------------------
  scored <- .hrd_score_samples(segments, geom)
  n <- length(scored$sample)
  evidence_tier <- if (identical(assay, "wes") && experimental) {
    "experimental"
  } else {
    "standard"
  }
  coverage_note <- .hrd_coverage_note(geom)

  rows <- data.frame(
    sample = scored$sample,
    genome = rep(genome, n),
    caller = rep(caller_label, n),
    assay = rep(assay, n),
    ploh_fraction = scored$ploh_fraction,
    aneuploidy_count = scored$aneuploidy_count,
    hrd_score = .hrd_composite(scored$ploh_fraction, scored$aneuploidy_count),
    evidence_tier = rep(evidence_tier, n),
    n_windows_scored = scored$n_windows_scored,
    coverage_note = rep(coverage_note, n),
    ploidy_source = rep(geom$ploidy_source, n),
    stringsAsFactors = FALSE
  )

  out <- list(
    rows = rows,
    genome = genome,
    caller = caller_label,
    assay = assay,
    experimental = experimental
  )
  attr(out, "aneuploidy_detail") <- scored$detail
  class(out) <- "MsHrdReport"
  out
}

# --- S3 face -------------------------------------------------------------------

#' Coerce an HRD report to its per-sample table
#'
#' All-atomic per-sample view of an `MsHrdReport`: one row per sample with the
#' contract columns documented in [ms_hrd_report()].
#'
#' @param x An `MsHrdReport` as returned by [ms_hrd_report()].
#' @param ... Further arguments (unused; compatibility with the generic).
#' @return The report's all-atomic per-sample table.
#' @export
as.data.frame.MsHrdReport <- function(x, ...) x$rows

#' Print an HRD report
#'
#' Compact print of an `MsHrdReport`: the genome/caller/assay provenance line,
#' the sample count and the per-sample score table.
#'
#' @param x An `MsHrdReport` as returned by [ms_hrd_report()].
#' @param ... Further arguments (unused; compatibility with the generic).
#' @return `x`, invisibly.
#' @export
print.MsHrdReport <- function(x, ...) {
  rows <- x$rows
  cat("<msuiter HRD report>\n")
  cat(sprintf(
    "  genome=%s  caller=%s  assay=%s\n",
    x$genome,
    if (is.null(x$caller)) "(none)" else x$caller,
    x$assay
  ))
  cat(sprintf("  samples=%d\n", nrow(rows)))
  if (nrow(rows)) {
    print(rows, row.names = FALSE)
  } else {
    print(rows)
  }
  invisible(x)
}
