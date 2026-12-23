# MsCatalog: counts(channels x samples) + channel-registry snapshot +
# samples + provenance.
# Validator contract: dimension consistency, label-by-label agreement,
# non-negativity, anyNA rejection.

test_that("valid MsCatalog constructs and prints a one-line summary", {
  cat1 <- .make_catalog()
  expect_is_ms(cat1, "MsCatalog")
  expect_identical(cat1@samples, c("S1", "S2", "S3"))

  printed <- capture.output(print(cat1))
  expect_length(printed, 1)
  expect_match(printed[1], "MsCatalog")
  expect_match(printed[1], "6 channels")
  expect_match(printed[1], "3 samples")
  expect_match(printed[1], "SYN")
})

test_that("the channel snapshot stores name, labels and a computed hash", {
  cat1 <- .make_catalog()
  ch <- cat1@channels
  expect_identical(ch$name, "SYN")
  expect_identical(ch$labels, .make_catalog_labels())
  expect_identical(ch$hash, msuiter_hash_channel_table(ch$name, ch$labels))
  # Forged hashes are rejected on the mutation path too (validator runs on
  # every property write, not only at construction).
  forged <- ch
  forged$hash <- paste0(rep("0", 32), collapse = "")
  expect_ms_error(
    {
      cat1@channels <- forged
    },
    "catalog",
    regexp = "hash"
  )
})

test_that("the snapshot hash binds the table name to its labels", {
  labels <- .make_catalog_labels()
  cat1 <- .make_catalog()
  ch <- cat1@channels
  # Same labels under another name hash differently; custom names stay legal.
  custom <- ms_catalog(
    counts = .make_counts(),
    channels = list(name = "SYN4", labels = labels),
    samples = c("S1", "S2", "S3"),
    provenance = list(genome = "GRCh38")
  )
  expect_identical(custom@channels$name, "SYN4")
  expect_false(identical(custom@channels$hash, ch$hash))
  expect_identical(
    custom@channels$hash,
    msuiter_hash_channel_table("SYN4", labels)
  )
  # A legacy label-only digest is rejected by the validator.
  legacy <- ch
  legacy$hash <- msuiter_hash_labels(ch$labels)
  expect_ms_error(
    {
      cat1@channels <- legacy
    },
    "catalog",
    regexp = "hash"
  )
})

test_that("snapshot labels carrying newlines are rejected", {
  # Labels are joined as newline-delimited lines by the channel-table hash, so
  # a newline would erase a label boundary; both construction paths reject it.
  nl <- intToUtf8(10L)
  labels_nl <- .make_catalog_labels()
  labels_nl[1] <- paste0("CH", nl, "X")
  expect_ms_error(
    ms_catalog(
      counts = .make_counts(labels_nl),
      channels = .make_catalog_channels(labels = labels_nl),
      samples = c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "input",
    regexp = "newline"
  )
  # Direct construction reaches the MsCatalog validator first and reports the
  # catalog topic; the label check precedes the hash equality check.
  ch <- .make_catalog_channels(labels = labels_nl)
  ch$hash <- paste0(rep("0", 32), collapse = "")
  expect_ms_error(
    MsCatalog(
      counts = .make_counts(labels_nl),
      channels = ch,
      samples = c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog",
    regexp = "newline"
  )
})

test_that("malformed snapshot argument types are structured catalog errors", {
  # The exported constructor honors its documented msuiter_error_catalog
  # contract before S7 property validation or snapshot slicing could leak
  # base `$` errors and raw S7 property errors.
  for (ch in list("SYN", 1:6, NULL)) {
    expect_ms_error(
      ms_catalog(
        counts = .make_counts(),
        channels = ch,
        samples = c("S1", "S2", "S3"),
        provenance = list(genome = "GRCh38")
      ),
      "catalog",
      regexp = "channels must be a list"
    )
  }
  expect_ms_error(
    ms_catalog(
      counts = .make_counts(),
      channels = .make_catalog_channels(),
      samples = 1:3,
      provenance = list(genome = "GRCh38")
    ),
    "catalog",
    regexp = "samples must be a character vector"
  )
  for (prov in list("GRCh38", NULL)) {
    expect_ms_error(
      ms_catalog(
        counts = .make_counts(),
        channels = .make_catalog_channels(),
        samples = c("S1", "S2", "S3"),
        provenance = prov
      ),
      "catalog",
      regexp = "provenance must be a named list"
    )
  }
})

test_that("dimension mismatches are rejected", {
  # channel count != nrow(counts)
  expect_ms_error(
    ms_catalog(
      counts = .make_counts(),
      channels = .make_catalog_channels(labels = .make_catalog_labels(7)),
      samples = c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog",
    regexp = "dimension"
  )
  # sample count != ncol(counts)
  expect_ms_error(
    ms_catalog(
      counts = .make_counts(),
      channels = .make_catalog_channels(),
      samples = c("S1", "S2"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog"
  )
})

test_that("labels are matched by label, never by position", {
  labels <- .make_catalog_labels()
  counts <- .make_counts(labels)
  # Same label set, scrambled order in the registry snapshot: must fail
  # because rownames(counts) and labels are not identical element-wise.
  expect_ms_error(
    ms_catalog(
      counts = counts,
      channels = .make_catalog_channels(labels = rev(labels)),
      samples = c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog",
    regexp = "label"
  )
  # A single divergent label is caught and reported.
  labels2 <- labels
  labels2[4] <- "CHXX"
  expect_ms_error(
    ms_catalog(
      counts = counts,
      channels = .make_catalog_channels(labels = labels2),
      samples = c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog"
  )
  # colnames(counts) must agree with samples element-wise.
  counts2 <- counts
  colnames(counts2) <- c("S1", "S2", "SX")
  expect_ms_error(
    ms_catalog(
      counts = counts2,
      channels = .make_catalog_channels(),
      samples = c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog"
  )
})

test_that("negative counts are rejected", {
  counts <- .make_counts()
  counts[2, 3] <- -1
  expect_ms_error(
    ms_catalog(
      counts = counts,
      channels = .make_catalog_channels(),
      samples = c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog",
    regexp = "negative"
  )
})

test_that("anyNA and non-finite counts are rejected", {
  counts <- .make_counts()
  counts[3, 1] <- NA_real_
  expect_ms_error(
    ms_catalog(
      counts = counts,
      channels = .make_catalog_channels(),
      samples = c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog",
    regexp = "NA"
  )
  counts2 <- .make_counts()
  counts2[3, 1] <- Inf
  expect_ms_error(
    ms_catalog(
      counts = counts2,
      channels = .make_catalog_channels(),
      samples = c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog"
  )
})

test_that("fractional counts are rejected", {
  counts <- .make_counts()
  counts[2, 1] <- 1.5
  expect_ms_error(
    ms_catalog(
      counts = counts,
      channels = .make_catalog_channels(),
      samples = c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog",
    regexp = "whole"
  )
  counts2 <- .make_counts()
  counts2[1, 3] <- 3.25
  expect_ms_error(
    ms_catalog(
      counts = counts2,
      channels = .make_catalog_channels(),
      samples = c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog",
    regexp = "whole"
  )
})

test_that("counts without dimnames and duplicate labels are rejected", {
  counts <- .make_counts()
  counts <- unname(counts)
  expect_ms_error(
    ms_catalog(
      counts,
      .make_catalog_channels(),
      c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog"
  )
  labels <- .make_catalog_labels()
  labels[2] <- labels[1]
  counts <- .make_counts()
  rownames(counts) <- labels
  expect_ms_error(
    ms_catalog(
      counts,
      .make_catalog_channels(labels = labels),
      c("S1", "S2", "S3"),
      provenance = list(genome = "GRCh38")
    ),
    "catalog",
    regexp = "duplicate"
  )
})

test_that("provenance must carry the genome build", {
  expect_ms_error(
    ms_catalog(
      .make_counts(),
      .make_catalog_channels(),
      c("S1", "S2", "S3"),
      provenance = list(caller = "x")
    ),
    "catalog",
    regexp = "genome"
  )
})

test_that("optional simulation provenance fields are type-checked when present", {
  mk <- function(extra) {
    ms_catalog(
      .make_counts(),
      .make_catalog_channels(),
      c("S1", "S2", "S3"),
      provenance = c(list(genome = "GRCh38"), extra)
    )
  }
  expect_ms_error(mk(list(signature_normalized = "yes")), "catalog")
  expect_ms_error(mk(list(signature_normalized = NA)), "catalog")
  expect_ms_error(mk(list(signature_normalized = c(TRUE, FALSE))), "catalog")
  expect_ms_error(mk(list(exposure_sample_scale = 1)), "catalog")
  expect_ms_error(mk(list(exposure_sample_scale = c("share", NA))), "catalog")
  expect_ms_error(mk(list(exposure_sample_scale = "bogus")), "catalog")
  expect_ms_error(mk(list(exposure_target_total = "3")), "catalog")
  expect_ms_error(mk(list(exposure_target_total = Inf)), "catalog")
  expect_ms_error(mk(list(exposure_target_total = numeric(0))), "catalog")
  # Valid optional fields pass; lengths are not cross-checked against counts
  # (catalog provenance carries no sample-count context).
  ok <- mk(list(
    signature_normalized = FALSE,
    exposure_sample_scale = c("share", "count", "share"),
    exposure_target_total = c(1000, 3, 1000)
  ))
  expect_no_error(S7::validate(ok))
  expect_identical(ok@provenance$exposure_sample_scale[2], "count")
})

test_that("RDS round trip preserves dispatch and validity", {
  cat1 <- .make_catalog()
  cat2 <- .roundtrip(cat1)
  expect_identical(format(cat2), format(cat1))
  expect_identical(cat2@channels$hash, cat1@channels$hash)
  expect_no_error(S7::validate(cat2))
  expect_is_ms(cat2, "MsCatalog")
})
