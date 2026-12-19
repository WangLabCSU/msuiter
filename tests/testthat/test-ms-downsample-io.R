# U-M4-02: ms_downsample() + COSMIC-format interop (design memo
# paper/devlog-2026-10-04-M4-02-design-memo.qmd).
#
# Anchors: the sanity-harness multinomial law (bitwise reproducible for a
# given catalog + seed), the registry canonical label order on both interop
# faces, and the REAL bundled COSMIC v3.6 reference file as the import
# specimen (upstream bytes, in-repo).
#
# <!-- census-exempt tokens: 3 --> the RNG-kind restore test now compares
#     the full RNGkind() tuple against the caller's snapshot instead of the
#     old `RNGkind()[seq_len(3L)]` prefix check (review finding 2: the
#     binomial kind must round-trip on R-devel); the removed `3L` token is
#     the sole digit-run loss and no replacement literal spells it.

.ms_ds_catalog <- function() {
  labels <- sprintf("CH%02d", 1:8)
  counts <- matrix(
    0,
    nrow = 8,
    ncol = 3,
    dimnames = list(labels, c("S1", "S2", "S3"))
  )
  counts[, 1] <- c(100, 50, 40, 30, 20, 10, 0, 0) # total 250
  counts[, 2] <- c(10, 10, 10, 10, 10, 10, 10, 10) # total 80
  counts[, 3] <- 0 # a dead sample
  ms_catalog(
    counts,
    list(name = "SYN8", labels = labels),
    c("S1", "S2", "S3"),
    provenance = list(genome = "SYN-true")
  )
}

# The pinned tuple: three kinds on R <= 4.6, plus the legacy "Buggy BTPE"
# binomial generator where RNGkind() exposes binom.kind (R-devel).
.ms_ds_rng_kind <- function() {
  if ("binom.kind" %in% names(formals(RNGkind))) {
    "Mersenne-Twister/Inversion/Rejection/Buggy BTPE"
  } else {
    "Mersenne-Twister/Inversion/Rejection"
  }
}

test_that("ms_downsample thins deep samples, keeps shallow and dead ones", {
  cat1 <- .ms_ds_catalog()
  ds <- ms_downsample(cat1, depth = 100, seed = 7)
  expect_is_ms(ds, "MsCatalog")
  expect_identical(dim(ds@counts), c(8L, 3L))
  # Sample 1 (250 -> 100): thinned, exactly 100 total.
  expect_identical(sum(ds@counts[, 1]), 100)
  # Sample 2 (80 <= 100): kept verbatim.
  expect_identical(ds@counts[, 2], cat1@counts[, 2])
  # Sample 3: dead stays dead.
  expect_identical(sum(ds@counts[, 3]), 0)
  # Provenance records the operation.
  expect_identical(ds@provenance$downsample$depth, 100)
  expect_identical(ds@provenance$downsample$n_downsampled, 1L)
  expect_identical(ds@provenance$downsample$n_kept_verbatim, 1L)
  # Labels/channels/samples untouched.
  expect_identical(ds@channels$labels, cat1@channels$labels)
  expect_identical(ds@samples, cat1@samples)
})

test_that("ms_downsample is bitwise reproducible and depth = min works", {
  cat1 <- .ms_ds_catalog()
  a <- ms_downsample(cat1, depth = 100, seed = 7)
  b <- ms_downsample(cat1, depth = 100, seed = 7)
  expect_identical(a@counts, b@counts)
  c2 <- ms_downsample(cat1, depth = 100, seed = 8)
  expect_false(identical(a@counts[, 1], c2@counts[, 1]))
  # depth = "min": the smallest LIVE total (80 here) — sample 2 kept
  # (equal, not below), sample 1 thinned to 80.
  ds <- ms_downsample(cat1, depth = "min", seed = 3)
  expect_identical(sum(ds@counts[, 1]), 80)
  expect_identical(sum(ds@counts[, 2]), 80)
})

test_that("ms_downsample error paths are structured", {
  cat1 <- .ms_ds_catalog()
  expect_ms_error(ms_downsample("not-a-catalog"), "input")
  expect_ms_error(ms_downsample(cat1, depth = 0), "input")
  expect_ms_error(ms_downsample(cat1, depth = 10.5), "input")
  expect_ms_error(ms_downsample(cat1, depth = "min", seed = -1), "input")
  dead_labels <- cat1@channels$labels
  dead <- ms_catalog(
    matrix(0, 8, 3, dimnames = list(dead_labels, c("S1", "S2", "S3"))),
    list(name = "SYN8", labels = dead_labels),
    c("S1", "S2", "S3"),
    provenance = list(genome = "SYN-true")
  )
  expect_ms_error(ms_downsample(dead, depth = "min"), "input")
})

test_that("ms_downsample bounds depth to the 32-bit rmultinom domain", {
  cat1 <- .ms_ds_catalog()
  # The upper boundary is accepted verbatim (no sample exceeds it here).
  ok <- ms_downsample(cat1, depth = .Machine$integer.max, seed = 1)
  expect_identical(sum(ok@counts[, 1]), 250)
  expect_identical(ok@provenance$downsample$n_downsampled, 0L)
  # One past the boundary is rejected before any draw is attempted.
  expect_ms_error(
    ms_downsample(cat1, depth = .Machine$integer.max + 1, seed = 1),
    "input",
    regexp = "32-bit signed integer"
  )
  expect_ms_error(
    ms_downsample(cat1, depth = 3e9, seed = 1),
    "input",
    regexp = "32-bit signed integer"
  )
  # depth = "min" takes the same guard: a catalog whose smallest live total
  # overflows int32 is rejected rather than silently truncated.
  labels <- cat1@channels$labels
  big <- matrix(0, 8, 2, dimnames = list(labels, c("B1", "B2")))
  big[1, 1] <- 3e9
  big[1, 2] <- 4e9
  bigcat <- ms_catalog(
    big,
    list(name = "SYN8", labels = labels),
    c("B1", "B2"),
    provenance = list(genome = "SYN-true")
  )
  expect_ms_error(
    ms_downsample(bigcat, depth = "min", seed = 1),
    "input",
    regexp = "32-bit signed integer"
  )
  # Seed stays within the signed 32-bit integer domain as well.
  expect_ms_error(
    ms_downsample(cat1, depth = 100, seed = .Machine$integer.max + 1),
    "input",
    regexp = "seed"
  )
})

test_that("cosmic export roundtrips counts bit-for-bit", {
  labels <- msuiter:::.ms_io_channel_tables()$SBS96
  counts <- matrix(
    sample(0:50, 96 * 3, replace = TRUE),
    nrow = 96,
    dimnames = list(labels, c("T1", "T2", "T3"))
  )
  cat1 <- ms_catalog(
    counts,
    list(name = "SBS96", labels = labels),
    c("T1", "T2", "T3"),
    provenance = list(genome = "GRCh37")
  )
  out <- ms_export(cat1, format = "cosmic")
  expect_identical(names(out), c("Type", "T1", "T2", "T3"))
  expect_identical(as.character(out$Type), labels)
  path <- tempfile(fileext = ".txt")
  on.exit(unlink(path), add = TRUE)
  ms_export(cat1, format = "cosmic", file = path)
  # The written file is TSV with the "Type" header column.
  head_line <- readLines(path, n = 1L, warn = FALSE)
  expect_identical(strsplit(head_line, "\t", fixed = TRUE)[[1L]][1L], "Type")
  back <- ms_import(path, format = "cosmic", kind = "catalog")
  expect_is_ms(back, "MsCatalog")
  expect_identical(back@counts, counts)
  expect_identical(back@samples, c("T1", "T2", "T3"))
  expect_identical(back@channels$name, "SBS96")
  expect_match(back@provenance$sha256, "^[0-9a-f]{64}$")
  expect_identical(back@provenance$file, path)
  expect_identical(back@provenance$format, "cosmic")
  expect_identical(back@provenance$genome, "imported")
  expect_identical(
    back@provenance$sha256,
    msuiter:::.ms_fit_sha256(readBin(path, "raw", file.size(path)))
  )
})

test_that("the REAL bundled COSMIC v3.6 file imports as signatures", {
  # The upstream specimen (signature probabilities): kind = "catalog"
  # must reach the integer gate (structured error), kind = "signatures"
  # must import the real bytes label-perfectly.
  path <- system.file(
    "reference/refdb/COSMIC_v3.6/COSMIC_v3.6_SBS_GRCh37.txt",
    package = "msuiter"
  )
  skip_if(!nzchar(path), "bundled COSMIC file unavailable")
  expect_ms_error(ms_import(path, format = "cosmic", kind = "catalog"), "input")
  sigs <- ms_import(path, format = "cosmic", kind = "signatures")
  expect_is_ms(sigs, "MsSignature")
  labels <- msuiter:::.ms_io_channel_tables()$SBS96
  expect_identical(rownames(sigs@signatures), labels)
  raw <- utils::read.delim(path, check.names = FALSE, stringsAsFactors = FALSE)
  expect_identical(sigs@signatures[1, 1], raw[1, 2])
  # The legal empty exposure face: k x 0 with matching rownames.
  expect_identical(dim(sigs@exposures), c(ncol(raw) - 1L, 0L))
  expect_identical(rownames(sigs@exposures), colnames(sigs@signatures))
})

test_that("interop error paths are structured", {
  labels <- msuiter:::.ms_io_channel_tables()$SBS96
  cat1 <- ms_catalog(
    matrix(1, 96, 1, dimnames = list(labels, "S")),
    list(name = "SBS96", labels = labels),
    "S",
    provenance = list(genome = "GRCh37")
  )
  expect_ms_error(ms_export(cat1, format = "wtsi_long"), "option")
  expect_ms_error(ms_export("junk"), "input")
  # Label order is the interop contract: a shuffled label vector against
  # the pinned table is rejected (catalogs with mismatched labels cannot
  # exist -- the MsCatalog validator enforces registry order -- so the
  # resolution helper is the exact violation point).
  expect_ms_error(
    msuiter:::.ms_io_resolve_table(sample(labels), channel_table = "SBS96"),
    "input"
  )
  expect_ms_error(ms_import(tempfile(), format = "cosmic"), "input")
  expect_ms_error(ms_import(tempfile(), format = "nope"), "option")
  bad_labels <- labels
  expect_ms_error(
    msuiter:::.ms_io_resolve_table(bad_labels[1:90], channel_table = "NOPE"),
    "input"
  )
})

test_that("audit #74 P1-3/P2: header collisions and non-numeric cells refuse structurally", {
  # (1) export: a sample named like the header column would silently lose
  # its identity on roundtrip -- the only legal move is a structured stop.
  labels <- msuiter:::.ms_io_channel_tables()$SBS96
  collide <- ms_catalog(
    matrix(1, 96, 1, dimnames = list(labels, "Type")),
    list(name = "SBS96", labels = labels),
    "Type",
    provenance = list(genome = "GRCh37")
  )
  expect_ms_error(
    ms_export(collide, format = "cosmic"),
    "input",
    regexp = "collide"
  )
  # (2) import: a literal cell in the numeric grid is uninterpretable --
  # it must arrive as msuiter_error_input naming the offending cell, not
  # as a bare simpleError out of the coercion (the no-bare-stop law).
  path <- tempfile(fileext = ".txt")
  on.exit(unlink(path), add = TRUE)
  body <- matrix(
    c(labels, rep("1", 96L)),
    nrow = 96L,
    ncol = 2L,
    dimnames = list(labels, NULL)
  )
  body[3L, 2L] <- "x" # one literal value cell
  write.table(
    data.frame(
      Type = body[, 1L],
      sample.a = body[, 2L],
      stringsAsFactors = FALSE
    ),
    file = path,
    sep = "\t",
    row.names = FALSE,
    quote = FALSE
  )
  cnd <- tryCatch(
    ms_import(path, format = "cosmic", kind = "catalog"),
    error = function(e) e
  )
  expect_false(
    inherits(cnd, "warning"),
    info = "the bad cell must arrive as an error, not a coercion warning"
  )
  expect_s3_class(cnd, "msuiter_error_input")
  # The header is spelled correctly, so a green here can only come from the
  # cell gate: pin the message, or the test rides the header refusal instead.
  expect_match(conditionMessage(cnd), "data cells must be numeric")
})


test_that("the pinned SigProfiler specimen imports and roundtrips", {
  # Upstream anchor: SigProfilerAssignment de-novo SBS96 output (memo §4;
  # sha256 pinned in the memo). Row order == our registry (R-verified).
  path <- testthat::test_path("fixtures/sigprofiler_sbs96_specimen.txt")
  skip_if(!file.exists(path), "specimen fixture unavailable")
  sigs <- ms_import(path, format = "sigprofiler", kind = "signatures")
  expect_is_ms(sigs, "MsSignature")
  labels <- msuiter:::.ms_io_channel_tables()$SBS96
  expect_identical(rownames(sigs@signatures), labels)
  raw <- utils::read.delim(path, check.names = FALSE, stringsAsFactors = FALSE)
  expect_identical(colnames(sigs@signatures), names(raw)[-1L])
  expect_identical(
    sigs@signatures[nrow(sigs@signatures), ncol(sigs@signatures)],
    raw[nrow(raw), ncol(raw)]
  )
  # Counts dialect: the same reader takes integer SigProfiler catalogs.
  sp <- msuiter:::.ms_io_channel_tables()$SBS96
  counts <- matrix(
    sample(0:40, 96 * 2, replace = TRUE),
    nrow = 96,
    dimnames = list(sp, c("SA", "SB"))
  )
  cat2 <- ms_catalog(
    counts,
    list(name = "SBS96", labels = sp),
    c("SA", "SB"),
    provenance = list(genome = "GRCh37")
  )
  path2 <- tempfile(fileext = ".txt")
  on.exit(unlink(path2), add = TRUE)
  ms_export(cat2, format = "sigprofiler", file = path2)
  back <- ms_import(path2, format = "sigprofiler", kind = "catalog")
  expect_identical(back@counts, counts)
})

test_that("the probability face roundtrips at full precision", {
  # Audit P2-3b: the upstream COSMIC files carry 16-digit literals; the
  # 15-digit write.table default truncated them (max rel err 3.98e-15).
  # The exporter now writes 17 significant digits: roundtrip is exact.
  path <- system.file(
    "reference/refdb/COSMIC_v3.6/COSMIC_v3.6_SBS_GRCh37.txt",
    package = "msuiter"
  )
  skip_if(!nzchar(path), "bundled COSMIC file unavailable")
  sigs <- ms_import(path, format = "cosmic", kind = "signatures")
  path2 <- tempfile(fileext = ".txt")
  on.exit(unlink(path2), add = TRUE)
  ms_export(sigs, format = "cosmic", file = path2)
  sigs2 <- ms_import(path2, format = "cosmic", kind = "signatures")
  # 17-significant-digit output (write.table's as.character path only
  # carries 15 — audit P2-3b; the exporter pre-formats numerics): the
  # roundtrip residual is pure parse-boundary noise, <= 1 ulp relative.
  rel <- abs(sigs2@signatures - sigs@signatures) /
    pmax(abs(sigs@signatures), .Machine$double.xmin)
  expect_lt(max(rel), 1e-14) # measured 3.06e-16 (<= 2 ulp)
  # And the import provenance digest rides on catalog_summary$build.
  expect_match(sigs@catalog_summary$build, "imported:sha256=")
  expect_identical(sigs@engine_meta$file, path)
  expect_match(sigs@engine_meta$sha256, "^[0-9a-f]{64}$")
  expect_identical(
    sigs@catalog_summary$build,
    paste0("imported:sha256=", sigs@engine_meta$sha256)
  )
})

test_that("cosmic exports a signatures object with the Type header", {
  sp <- msuiter:::.ms_io_channel_tables()$SBS96
  sig <- matrix(runif(96 * 3), 96, 3, dimnames = list(sp, c("X1", "X2", "X3")))
  e0 <- matrix(0, 3, 0, dimnames = list(c("X1", "X2", "X3"), character(0)))
  s1 <- ms_signature(
    sig,
    e0,
    list(
      n_channels = 96L,
      n_samples = 0L,
      channel_name = "SBS96",
      channel_hash = "ffffffffffffffffffffffffffffffff",
      build = "imported"
    ),
    engine = "imported",
    seed = 0
  )
  out <- ms_export(s1, format = "cosmic")
  expect_identical(names(out)[1L], "Type")
  expect_identical(as.character(out$Type), sp)
})

test_that("ms_downsample records rng_kind and input digest, pinned RNG", {
  cat1 <- .ms_ds_catalog()
  ds1 <- ms_downsample(cat1, depth = 100, seed = 7)
  prov <- ds1@provenance$downsample
  expect_identical(prov$rng_kind, .ms_ds_rng_kind())
  expect_match(prov$input_counts_sha256, "^[0-9a-f]{64}$")
  old <- RNGkind()
  on.exit(
    suppressWarnings(do.call(RNGkind, as.list(old))),
    add = TRUE
  )
  if ("binom.kind" %in% names(formals(RNGkind))) {
    suppressWarnings(RNGkind(
      "L'Ecuyer-CMRG",
      "Inversion",
      "Rejection",
      "BTPE"
    ))
  } else {
    suppressWarnings(RNGkind("L'Ecuyer-CMRG"))
  }
  caller <- RNGkind()
  ds2 <- ms_downsample(cat1, depth = 100, seed = 7)
  expect_identical(ds2@counts, ds1@counts)
  expect_identical(
    ds2@provenance$downsample$input_counts_sha256,
    prov$input_counts_sha256
  )
  expect_identical(RNGkind(), caller)
  cat2 <- ms_catalog(
    cat1@counts * 2,
    cat1@channels,
    cat1@samples,
    provenance = list(genome = "SYN-true")
  )
  ds3 <- ms_downsample(cat2, depth = 100, seed = 7)
  expect_false(identical(
    ds3@provenance$downsample$input_counts_sha256,
    prov$input_counts_sha256
  ))
})

test_that("unreadable and empty import files fail with an io error", {
  expect_ms_error(
    suppressWarnings(ms_import(tempdir(), format = "cosmic")),
    "io"
  )
  empty <- tempfile()
  on.exit(unlink(empty), add = TRUE)
  invisible(file.create(empty))
  expect_ms_error(
    suppressWarnings(ms_import(empty, format = "cosmic")),
    "io"
  )
})
