# test-refdb-sha256.R: the Rust SHA-256 kernel behind .ms_fit_sha256().
#
# The refdb/fit/currency digests are governance-critical: a wrong byte would
# fail closed, so the migration from the interpreted R loop to the Rust
# kernel must be byte-for-byte invisible. These tests replay real calls on
# every payload shape the old kernel handled (padding boundaries, binary
# bytes, the five bundled COSMIC files).

test_that("the Rust kernel matches the pure-R oracle on edge payloads", {
  set.seed(1L)
  payloads <- list(
    raw(0L),
    charToRaw("abc"),
    as.raw(0:255),
    charToRaw(strrep("a", 55L)),
    charToRaw(strrep("a", 56L)),
    charToRaw(strrep("a", 63L)),
    charToRaw(strrep("a", 64L)),
    charToRaw(strrep("a", 65L)),
    as.raw(sample.int(256L, 1024L, replace = TRUE) - 1L)
  )
  for (p in payloads) {
    expect_identical(.ms_fit_sha256(p), .ms_fit_sha256_pure_r(p))
    expect_type(.ms_fit_sha256(p), "character")
    expect_match(.ms_fit_sha256(p), "^[0-9a-f]{64}$")
  }
})

test_that("the Rust kernel matches the pinned manifest digests", {
  dir <- system.file("reference", "refdb", package = "msuiter")
  manifest <- readRDS(file.path(dir, "refdb_manifest.rds"))
  subdir <- file.path(dir, paste0(manifest$name, "_", manifest$version))
  for (nm in names(manifest$files)) {
    bytes <- readBin(file.path(subdir, nm), "raw", manifest$files[[nm]]$bytes)
    expect_identical(.ms_fit_sha256(bytes), manifest$files[[nm]]$sha256)
    expect_identical(.ms_fit_sha256_pure_r(bytes), manifest$files[[nm]]$sha256)
  }
})

test_that(".ms_fit_sha256 keeps its input contract", {
  expect_error(
    .ms_fit_sha256("abc"),
    "requires a raw vector",
    class = "msuiter_error_internal"
  )
  expect_error(
    .ms_fit_sha256_pure_r("abc"),
    "requires a raw vector",
    class = "msuiter_error_internal"
  )
})
