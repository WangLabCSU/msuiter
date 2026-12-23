# test-hrd-report.R -- U-M6s-01 batch: the ms_hrd_report() API surface and
# its two hard gates. Public API and gate/error classes are the design memo's
# (paper/devlog-2026-10-07-m6s-hrd-report-design.qmd section 2), the ground truth
# for the two scores being cran/SigMiner get_pLOH_score.R / get_Aneuploidy_score.R.
#
# ms_hrd_report() has since landed (R/hrd-report.R); this batch is GREEN. The
# verbatim gates assert their exact msuiter_error_<topic> class (expect_ms_error
# from helper-classes.R) and the accept paths assert the fixed return contract.
# Per-column names and the non-verbatim error topics are CONTRACT CHOICES
# recorded in the batch report for human reconciliation.

# --- contract: fixed return columns (memo section 2 + task return structure) ---
.ms_hrd_required_cols <- c(
  "sample",
  "genome",
  "caller",
  "assay",
  "ploh_fraction",
  "aneuploidy_count",
  "hrd_score",
  "evidence_tier",
  "n_windows_scored",
  "coverage_note",
  "ploidy_source"
)

# a minimal one-sample, autosome, WGS, whitelisted-caller fixture
.ms_hrd_ok_segments <- function(
  sample = "S1",
  caller = "ascat",
  assay = "wgs"
) {
  .make_hrd_segments(
    sample = sample,
    chromosome = "chr1",
    start = c(1, 1000),
    end = c(500, 1500),
    state = c(2, 1),
    minor_cn = c(0, 0),
    caller = caller,
    assay = assay
  )
}

# --- input validation ----------------------------------------------------------

test_that("a non-data.frame input is rejected as an input error", {
  expect_ms_error(
    msuiter::ms_hrd_report(
      42,
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs"
    ),
    "input"
  )
})

test_that("a segment table missing a required column is rejected as an input error", {
  segs <- .ms_hrd_ok_segments()
  segs$state <- NULL # drop the required integer-CN column
  expect_ms_error(
    msuiter::ms_hrd_report(
      segs,
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs"
    ),
    "input"
  )
})

test_that("a non-numeric coordinate/state column is rejected as an input error", {
  segs <- .ms_hrd_ok_segments()
  segs$start <- as.character(segs$start) # coordinates must be numeric, not strings
  expect_ms_error(
    msuiter::ms_hrd_report(
      segs,
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs"
    ),
    "input"
  )
})

test_that("an unrecognised genome build is rejected", {
  expect_ms_error(
    msuiter::ms_hrd_report(
      .ms_hrd_ok_segments(),
      genome = "hg99",
      caller = "ascat",
      assay = "wgs"
    ),
    "genome"
  )
})

# --- WGS-only gate -------------------------------------------------------------

test_that("the WGS assay path is accepted and returns one row per sample", {
  rep1 <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs"
  ))
  expect_identical(nrow(rep1), 1L)
  expect_identical(rep1$assay[[1L]], "wgs")
})

test_that("a WES assay without the experimental opt-in raises hrd-wes-experimental", {
  expect_ms_error(
    msuiter::ms_hrd_report(
      .ms_hrd_ok_segments(assay = "wes"),
      genome = "GRCh37",
      caller = "ascat",
      assay = "wes",
      experimental = FALSE
    ),
    "hrd-wes-experimental"
  )
})

test_that("WES with the experimental opt-in is accepted and tiered as experimental", {
  rep1 <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(assay = "wes"),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wes",
    experimental = TRUE
  ))
  expect_gt(nrow(rep1), 0L)
  expect_true(all(rep1$evidence_tier == "experimental"))
})

test_that("the WGS tier is a non-experimental string (WGS is not the experimental arm)", {
  rep1 <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs"
  ))
  expect_true(is.character(rep1$evidence_tier))
  expect_false(any(rep1$evidence_tier == "experimental"))
})

# --- caller whitelist gate -----------------------------------------------------

test_that("each of the five validated callers is accepted on the whitelist", {
  accepted <- vapply(
    .HRD_CALLERS,
    function(cl) {
      r <- tryCatch(
        {
          as.data.frame(msuiter::ms_hrd_report(
            .ms_hrd_ok_segments(),
            genome = "GRCh37",
            caller = cl,
            assay = "wgs"
          ))
          TRUE
        },
        error = function(e) FALSE
      )
      r
    },
    logical(1)
  )
  expect_true(all(accepted))
  expect_identical(
    .HRD_CALLERS,
    c("battenberg", "ascat", "facets", "purple", "sequenza")
  )
})

test_that("an off-whitelist caller raises hrd-caller-whitelist naming the value", {
  expect_ms_error(
    msuiter::ms_hrd_report(
      .ms_hrd_ok_segments(),
      genome = "GRCh37",
      caller = "cnvkit",
      assay = "wgs"
    ),
    "hrd-caller-whitelist",
    regexp = "cnvkit"
  )
})

test_that("a second off-whitelist caller is rejected case-preservingly", {
  expect_ms_error(
    msuiter::ms_hrd_report(
      .ms_hrd_ok_segments(),
      genome = "GRCh37",
      caller = "oncoscan",
      assay = "wgs"
    ),
    "hrd-caller-whitelist",
    regexp = "oncoscan"
  )
})

test_that("CNVkit is rejected on the report even though the segments reader knows it", {
  # the report whitelist is narrower than the caller roster it may ingest;
  # CNVkit output is not allele-specific, so it is never HRD-scoreable
  expect_ms_error(
    msuiter::ms_hrd_report(
      .ms_hrd_ok_segments(),
      genome = "GRCh37",
      caller = "cnvkit",
      assay = "wgs"
    ),
    "hrd-caller-whitelist"
  )
})

# --- S3 shape ------------------------------------------------------------------

test_that("the report is an MsHrdReport object whose data.frame face is all atomic", {
  rep <- msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs"
  )
  expect_true("MsHrdReport" %in% class(rep))
  df <- as.data.frame(rep)
  expect_true(is.data.frame(df))
  expect_true(all(.ms_hrd_required_cols %in% names(df)))
  atomics <- vapply(
    df,
    function(col) is.atomic(col) && !is.matrix(col),
    logical(1)
  )
  expect_true(all(atomics))
})

test_that("every required column is present and equal length across samples", {
  segs <- rbind(
    .ms_hrd_ok_segments(sample = "A"),
    .ms_hrd_ok_segments(sample = "B")
  )
  df <- as.data.frame(msuiter::ms_hrd_report(
    segs,
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs"
  ))
  expect_identical(nrow(df), 2L)
  lens <- lengths(df[.ms_hrd_required_cols])
  expect_true(all(lens == 2L))
})

test_that("the per-chromosome aneuploidy detail is exposed as a chrom-level table", {
  rep <- msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    arms = .hrd_arms_chr1(),
    ploidy = 2
  )
  detail <- attr(rep, "aneuploidy_detail")
  expect_true(is.data.frame(detail))
  expect_true("chrom" %in% names(detail))
})

# --- uncertainty reporting -----------------------------------------------------

test_that("n_windows_scored is NA without geometry and a non-negative integer with it", {
  no_geom <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs"
  ))
  expect_true(is.integer(no_geom$n_windows_scored))
  expect_true(all(is.na(no_geom$n_windows_scored)))
  expect_identical(length(no_geom$n_windows_scored), nrow(no_geom))

  scored <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    arms = .hrd_arms_chr1(),
    ploidy = 2
  ))
  expect_true(is.integer(scored$n_windows_scored))
  expect_false(anyNA(scored$n_windows_scored))
  expect_true(all(scored$n_windows_scored >= 0L))
  expect_identical(length(scored$n_windows_scored), nrow(scored))
})

test_that("coverage_note is a character column and ploidy_source is caller or derived", {
  df <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    ploidy = 2
  ))
  expect_true(is.character(df$coverage_note))
  expect_true(all(df$ploidy_source %in% c("caller", "derived")))
  expect_true(all(is.na(df$coverage_note) | nzchar(df$coverage_note)))
})

test_that("a caller-supplied ploidy is tagged caller, an omitted one tagged derived", {
  with_p <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    ploidy = 2
  ))
  expect_identical(unique(with_p$ploidy_source), "caller")
  # the omitted-ploidy branch is exercised: ploidy_source flips to derived
  without_p <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs"
  ))
  expect_identical(unique(without_p$ploidy_source), "derived")
  expect_true(all(
    grepl("ploidy-source=derived", without_p$coverage_note, fixed = TRUE)
  ))
})

test_that("hrd_score is present and one value per sample (composite threshold left open)", {
  df <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs"
  ))
  expect_true(is.logical(df$hrd_score) || is.numeric(df$hrd_score))
  expect_identical(length(df$hrd_score), nrow(df))
})

# --- edge discipline (memo section 3.3) ----------------------------------------

test_that("an N=0 sample set returns a zero-row data.frame with the contract columns", {
  empty <- .ms_hrd_ok_segments()[0, , drop = FALSE]
  df <- as.data.frame(msuiter::ms_hrd_report(
    empty,
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs"
  ))
  expect_identical(nrow(df), 0L)
  expect_true(all(.ms_hrd_required_cols %in% names(df)))
})

test_that("a single-segment genome and a chrY-less set both score without error", {
  single <- .make_hrd_segments(
    sample = "S1",
    chromosome = "chr1",
    start = 1,
    end = 100,
    state = 2,
    minor_cn = 0
  )
  no_chrY <- single[!single$chromosome == "chrY", ]
  expect_no_error(
    df <- as.data.frame(msuiter::ms_hrd_report(
      no_chrY,
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs",
      chr_size = .HRD_TEST_CHR_SIZE
    ))
  )
  expect_identical(nrow(df), 1L)
})

test_that("row order of the input does not change the reported scores", {
  base <- .make_hrd_basic_segments()
  rev1 <- base[nrow(base):1, , drop = FALSE]
  df1 <- as.data.frame(msuiter::ms_hrd_report(
    base,
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    chr_size = .HRD_TEST_CHR_SIZE
  ))
  df2 <- as.data.frame(msuiter::ms_hrd_report(
    rev1,
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    chr_size = .HRD_TEST_CHR_SIZE
  ))
  expect_identical(
    .hrd_row(df1, "S1", "ploh_fraction"),
    .hrd_row(df2, "S1", "ploh_fraction")
  )
})

# --- print method --------------------------------------------------------------

test_that("print renders the header with the caller label and the null default", {
  rep1 <- msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    chr_size = .HRD_TEST_CHR_SIZE
  )
  out <- paste(capture.output(print(rep1)), collapse = "\n")
  expect_match(out, "<msuiter HRD report>")
  expect_match(out, "genome=GRCh37  caller=ascat  assay=wgs")
  # S3 print must also tolerate a hand-built report without a caller: the
  # null-default branch of the header line (floor-safe since the hygiene fix).
  bare <- list(
    rows = data.frame(),
    genome = "GRCh37",
    caller = NULL,
    assay = "wgs"
  )
  class(bare) <- "MsHrdReport"
  out2 <- paste(capture.output(print(bare)), collapse = "\n")
  expect_match(out2, "caller=\\(none\\)")
})

# --- fail-closed geometry validation ------------------------------------------

test_that("unknown geometry arguments are rejected instead of ignored", {
  expect_ms_error(
    msuiter::ms_hrd_report(
      .ms_hrd_ok_segments(),
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs",
      arm_table = .hrd_arms_chr1()
    ),
    "input",
    regexp = "arm_table"
  )
})

test_that("unnamed and duplicated geometry arguments are rejected", {
  expect_ms_error(
    msuiter::ms_hrd_report(
      .ms_hrd_ok_segments(),
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs",
      experimental = FALSE,
      .hrd_arms_chr1()
    ),
    "input"
  )
  expect_ms_error(
    do.call(
      msuiter::ms_hrd_report,
      c(
        list(
          .ms_hrd_ok_segments(),
          genome = "GRCh37",
          caller = "ascat",
          assay = "wgs"
        ),
        list(chr_size = 1000),
        list(chr_size = 2000)
      )
    ),
    "input"
  )
  # An unnamed fifth positional binds to the `experimental` formal, not `...`;
  # it must be rejected rather than silently coerced to FALSE.
  expect_ms_error(
    msuiter::ms_hrd_report(
      .ms_hrd_ok_segments(),
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs",
      .hrd_arms_chr1()
    ),
    "input",
    regexp = "experimental"
  )
})

test_that("malformed experimental is rejected", {
  for (x in list("TRUE", NA, c(TRUE, FALSE), 1, NULL)) {
    expect_ms_error(
      msuiter::ms_hrd_report(
        .ms_hrd_ok_segments(),
        genome = "GRCh37",
        caller = "ascat",
        assay = "wgs",
        experimental = x
      ),
      "input"
    )
  }
})

test_that("malformed chr_size is rejected", {
  bad <- list("1000", 0, -1, NA_real_, Inf, c(1e6, 2e6), numeric(0))
  for (x in bad) {
    expect_ms_error(
      msuiter::ms_hrd_report(
        .ms_hrd_ok_segments(),
        genome = "GRCh37",
        caller = "ascat",
        assay = "wgs",
        chr_size = x
      ),
      "input"
    )
  }
})

test_that("malformed arm tables are rejected", {
  base <- .hrd_arms_chr1()
  bad_tables <- list(
    base[0, , drop = FALSE],
    "not a data.frame",
    base[, c("chrom", "location"), drop = FALSE],
    transform(base, location = c("p", "x")),
    transform(base, location = c("p", NA_character_)),
    transform(base, chrom = c(NA_character_, "chr1")),
    transform(base, arm_end = c(-1, 1000000)),
    transform(base, arm_end = c(Inf, 1000000)),
    transform(base, arm_start = c(1, 1), arm_end = c(500, 500))[
      1,
      ,
      drop = FALSE
    ],
    data.frame(
      chrom = c("chr1", "chr1"),
      location = c("p", "q"),
      arm_start = c(1, 400),
      arm_end = c(500, 1000000)
    ),
    data.frame(
      chrom = c("chr1", "chr1"),
      location = c("p", "p"),
      arm_start = c(1, 501),
      arm_end = c(500, 1000000)
    ),
    transform(base, arm_end = NA_real_),
    data.frame(
      chrom = c("chr1", "chr1"),
      location = c("p", "q"),
      arm_start = c(1, 501),
      arm_end = c(600, 1000000),
      stringsAsFactors = FALSE
    )
  )
  for (tb in bad_tables) {
    expect_ms_error(
      msuiter::ms_hrd_report(
        .ms_hrd_ok_segments(),
        genome = "GRCh37",
        caller = "ascat",
        assay = "wgs",
        arms = tb,
        ploidy = 2
      ),
      "input"
    )
  }
  # The well-formed table is accepted.
  expect_no_error(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    arms = base,
    ploidy = 2
  ))
})

test_that("malformed ploidy and rm_black_arms are rejected", {
  for (p in list("2", NA_real_, NaN, Inf, numeric(0), c(NA, 2))) {
    expect_ms_error(
      msuiter::ms_hrd_report(
        .ms_hrd_ok_segments(),
        genome = "GRCh37",
        caller = "ascat",
        assay = "wgs",
        ploidy = p
      ),
      "input"
    )
  }
  for (r in list(NA, "TRUE", c(TRUE, FALSE), 1)) {
    expect_ms_error(
      msuiter::ms_hrd_report(
        .ms_hrd_ok_segments(),
        genome = "GRCh37",
        caller = "ascat",
        assay = "wgs",
        rm_black_arms = r
      ),
      "input"
    )
  }
})

test_that("missing geometry propagates NA to its dependent score and composite", {
  # chr_size only: pLOH scored, aneuploidy/n_windows/composite NA.
  only_size <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    chr_size = .HRD_TEST_CHR_SIZE
  ))
  expect_false(is.na(only_size$ploh_fraction))
  expect_true(is.na(only_size$aneuploidy_count))
  expect_true(is.na(only_size$n_windows_scored))
  expect_true(is.na(only_size$hrd_score))

  # arms + ploidy only: aneuploidy scored, pLOH/composite NA.
  no_size <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    arms = .hrd_arms_chr1(),
    ploidy = 2
  ))
  expect_true(is.na(no_size$ploh_fraction))
  expect_false(is.na(no_size$aneuploidy_count))
  expect_false(is.na(no_size$n_windows_scored))
  expect_true(is.na(no_size$hrd_score))

  # arms without ploidy: aneuploidy stays NA and the note says no-ploidy.
  arms_only <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    chr_size = .HRD_TEST_CHR_SIZE,
    arms = .hrd_arms_chr1()
  ))
  expect_true(is.na(arms_only$aneuploidy_count))
  expect_true(is.na(arms_only$n_windows_scored))
  expect_true(grepl(
    "aneuploidy=no-ploidy",
    arms_only$coverage_note,
    fixed = TRUE
  ))
})

test_that("multi-sample scoring applies the first ploidy element uniformly", {
  segs <- rbind(
    .ms_hrd_ok_segments(sample = "A"),
    .ms_hrd_ok_segments(sample = "B")
  )
  one <- as.data.frame(msuiter::ms_hrd_report(
    segs,
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    arms = .hrd_arms_chr1(),
    ploidy = 2
  ))
  two <- as.data.frame(msuiter::ms_hrd_report(
    segs,
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    arms = .hrd_arms_chr1(),
    ploidy = c(2, 10)
  ))
  expect_identical(one$aneuploidy_count, two$aneuploidy_count)
  expect_true(all(one$ploidy_source == "caller"))
})

# --- fail-closed segment integrity ---------------------------------------------

test_that("non-canonical chromosome labels are rejected fail-closed", {
  base <- .ms_hrd_ok_segments()
  for (bad in c("1", "chr23", "", "chrM", NA_character_)) {
    segs <- base
    segs$chromosome <- bad
    expect_ms_error(
      msuiter::ms_hrd_report(
        segs,
        genome = "GRCh37",
        caller = "ascat",
        assay = "wgs"
      ),
      "input"
    )
  }
  # a factor chromosome column never matches the autosome universe
  segs <- base
  segs$chromosome <- factor(segs$chromosome)
  expect_ms_error(
    msuiter::ms_hrd_report(
      segs,
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs"
    ),
    "input"
  )
  # canonical sex labels remain tolerated and are simply not scored
  segs <- rbind(base, .make_hrd_segments("S1", "chrX", 1, 1000, 2, 0))
  expect_no_error(as.data.frame(msuiter::ms_hrd_report(
    segs,
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    chr_size = .HRD_TEST_CHR_SIZE
  )))
})

test_that("injected arms must carry canonical chr-prefixed chromosome labels", {
  arms <- .hrd_arms_chr1()
  arms$chrom <- "1"
  expect_ms_error(
    msuiter::ms_hrd_report(
      .ms_hrd_ok_segments(),
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs",
      arms = arms,
      ploidy = 2
    ),
    "input"
  )
})

test_that("sex-chromosome arm rows are tolerated unscored; sex-only arm tables are rejected", {
  chr1 <- .hrd_arms_chr1()
  sex <- data.frame(
    chrom = c("chrX", "chrX", "chrY", "chrY"),
    location = c("p", "q", "p", "q"),
    arm_start = c(1L, 500001L, 1L, 500001L),
    arm_end = c(500000L, 1000000L, 500000L, 1000000L),
    stringsAsFactors = FALSE
  )
  base <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    arms = chr1,
    ploidy = 2
  ))
  with_sex <- as.data.frame(msuiter::ms_hrd_report(
    .ms_hrd_ok_segments(),
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    arms = rbind(chr1, sex),
    ploidy = 2
  ))
  # the kernel scores autosomes only: chrX/chrY rows add no window and no flag
  expect_identical(with_sex$aneuploidy_count, base$aneuploidy_count)
  expect_identical(with_sex$n_windows_scored, base$n_windows_scored)
  expect_identical(with_sex$aneuploidy_count, 1L)

  # chrX-only, chrY-only and chrX+chrY tables describe no scored autosome:
  # a "scored zero" from such a table would be a fabricated diploid reading
  for (tb in list(
    sex[sex$chrom == "chrX", , drop = FALSE],
    sex[sex$chrom == "chrY", , drop = FALSE],
    sex
  )) {
    expect_ms_error(
      msuiter::ms_hrd_report(
        .ms_hrd_ok_segments(),
        genome = "GRCh37",
        caller = "ascat",
        assay = "wgs",
        arms = tb,
        ploidy = 2
      ),
      "input",
      regexp = "autosome"
    )
  }
})

test_that("overlapping or duplicated segments in one sample-chromosome are rejected", {
  overlap <- rbind(
    .make_hrd_segments("S1", "chr1", 1, 500, 1, 0),
    .make_hrd_segments("S1", "chr1", 400, 900, 1, 0)
  )
  expect_ms_error(
    msuiter::ms_hrd_report(
      overlap,
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs",
      chr_size = .HRD_TEST_CHR_SIZE
    ),
    "input"
  )
  # row order does not rescue an overlap
  expect_ms_error(
    msuiter::ms_hrd_report(
      overlap[2:1, , drop = FALSE],
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs",
      chr_size = .HRD_TEST_CHR_SIZE
    ),
    "input"
  )
  # an exact duplicate row is an overlap too
  dup <- .ms_hrd_ok_segments()
  expect_ms_error(
    msuiter::ms_hrd_report(
      rbind(dup, dup),
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs",
      chr_size = .HRD_TEST_CHR_SIZE
    ),
    "input"
  )
  # identical coordinates in two different samples are not an overlap
  two_samples <- rbind(.ms_hrd_ok_segments("A"), .ms_hrd_ok_segments("B"))
  expect_no_error(as.data.frame(msuiter::ms_hrd_report(
    two_samples,
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    chr_size = .HRD_TEST_CHR_SIZE
  )))
})

test_that("malformed segment intervals are rejected fail-closed", {
  base <- .ms_hrd_ok_segments()
  rejected <- function(mutate) {
    segs <- base
    segs <- mutate(segs)
    expect_ms_error(
      msuiter::ms_hrd_report(
        segs,
        genome = "GRCh37",
        caller = "ascat",
        assay = "wgs",
        chr_size = .HRD_TEST_CHR_SIZE
      ),
      "input"
    )
  }
  rejected(function(s) {
    s$start <- c(600, 1000)
    s
  }) # start > end
  rejected(function(s) {
    s$start <- c(0, 1000)
    s
  }) # 1-based closed coordinates start at 1
  rejected(function(s) {
    s$start <- c(-5, 1000)
    s
  })
  rejected(function(s) {
    s$start <- c(Inf, 1000)
    s
  }) # non-finite coordinate
  rejected(function(s) {
    s$end <- c(500, -Inf)
    s
  })
  # A half-missing coordinate pair must not smuggle a non-finite endpoint past
  # the finite gate: the NA endpoint drops the row anywhere, but the dangling
  # Inf is a malformed interval and fails closed.
  half_inf <- function(s) {
    s$start <- c(Inf, 1000)
    s$end <- c(NA_real_, 1500)
    s
  }
  half_neginf <- function(s) {
    s$start <- c(NA_real_, 1000)
    s$end <- c(-Inf, 1500)
    s
  }
  for (mutate in list(half_inf, half_neginf)) {
    expect_ms_error(
      msuiter::ms_hrd_report(
        mutate(base),
        genome = "GRCh37",
        caller = "ascat",
        assay = "wgs",
        chr_size = .HRD_TEST_CHR_SIZE
      ),
      "input",
      regexp = "finite numbers"
    )
  }
  rejected(function(s) {
    s$state <- c(2, NaN)
    s
  }) # non-finite state
  rejected(function(s) {
    s$state <- c(2, -1)
    s
  }) # negative copy number
  rejected(function(s) {
    s$minor_cn <- c(0, -1)
    s
  })
})

test_that("a pLOH fraction above 1 is refused as a mis-specified denominator", {
  segs <- .make_hrd_segments("S1", "chr1", 1, 200, 1, 0)
  expect_ms_error(
    msuiter::ms_hrd_report(
      segs,
      genome = "GRCh37",
      caller = "ascat",
      assay = "wgs",
      chr_size = 100
    ),
    "input"
  )
  # exactly 1 is the boundary and is accepted
  one <- .make_hrd_segments("S1", "chr1", 1, 100, 1, 0)
  rep1 <- as.data.frame(msuiter::ms_hrd_report(
    one,
    genome = "GRCh37",
    caller = "ascat",
    assay = "wgs",
    chr_size = 100
  ))
  expect_identical(rep1$ploh_fraction, 1)
})
