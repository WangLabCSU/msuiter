# Sync tests: the R-side frozen kernel-protocol constants (R/kernel-pipeline.R)
# vs the Rust kernel binary they mirror
# (src/rust/engine/src/bin/msuiter-kernel.rs):
#
#   .KP_PROTOCOL      <->  PROTOCOL       (the frozen protocol version)
#   .KP_BATCH_HEADER  <->  BATCH_HEADER   (the --cases manifest header)
#   .KP_BATCH_COLUMNS <->  BATCH_COLUMNS  (its column count)
#   .KP_META_KEYS     <->  the meta.csv key order the kernel writes
#
# The R comments call these "mirrors of the certified contract (bin source
# msuiter-kernel.rs, witness of the P1 gate family)", but nothing at compile
# time ties the copies: a protocol bump that moved one side and forgot the
# other would silently falsify the claim the parse/attest paths rely on. Same
# genre as test-channels-sync.R / test-fit-constants-sync.R: fails on drift,
# skips when the Rust source tree is absent (R CMD check of a tarball).

.ms_rust_kernel_consts <- function() {
  path <- testthat::test_path(
    "../../src/rust/engine/src/bin/msuiter-kernel.rs"
  )
  if (!file.exists(path)) {
    skip("Rust source tree not available (R CMD check context)")
  }
  lines <- readLines(path, warn = FALSE)
  one <- function(pat) {
    hit <- grep(pat, lines, fixed = TRUE)
    if (length(hit) != 1L) {
      stop(sprintf("%s declaration not found", pat), call. = FALSE)
    }
    lines[[hit]]
  }
  proto <- one("const PROTOCOL: u64 =")
  hdr <- one("const BATCH_HEADER: &str =")
  cols <- one("const BATCH_COLUMNS: usize =")

  # The meta.csv tuple list: read the first quoted key of each tuple entry,
  # whether the tuple opens inline ("key", ...) or on its own line then the
  # key on the next (the multi-line `replicate` entry).
  i <- grep("for \\(key, val\\) in \\[", lines)
  if (length(i) != 1L) {
    stop("meta writer block not found", call. = FALSE)
  }
  rest <- lines[(i + 1L):length(lines)]
  end <- which(trimws(rest) == "] {")[1L]
  if (is.na(end)) {
    stop("meta writer block end not found", call. = FALSE)
  }
  blk <- rest[seq_len(end - 1L)]
  keys <- character(0)
  k <- 1L
  while (k <= length(blk)) {
    t <- trimws(blk[[k]])
    if (t == "(") {
      nxt <- blk[[k + 1L]]
      m <- regmatches(nxt, regexpr('"[a-z_]+"', nxt))
      keys <- c(keys, sub('"([a-z_]+)"', "\\1", m))
    } else if (startsWith(t, "(")) {
      m <- regmatches(blk[[k]], regexpr('"[a-z_]+"', blk[[k]]))
      keys <- c(keys, sub('"([a-z_]+)"', "\\1", m))
    }
    k <- k + 1L
  }

  list(
    protocol = as.integer(sub(".*=\\s*([0-9]+).*", "\\1", proto)),
    header = sub('.*"(.*)".*', "\\1", hdr),
    columns = as.integer(sub(".*=\\s*([0-9]+).*", "\\1", cols)),
    meta_keys = keys
  )
}

test_that("R .KP_PROTOCOL mirrors the Rust kernel PROTOCOL", {
  k <- .ms_rust_kernel_consts()
  expect_identical(.KP_PROTOCOL, k$protocol)
})

test_that("R .KP_BATCH_HEADER mirrors the Rust kernel BATCH_HEADER", {
  k <- .ms_rust_kernel_consts()
  expect_identical(.KP_BATCH_HEADER, k$header)
})

test_that("R .KP_BATCH_COLUMNS mirrors the Rust kernel BATCH_COLUMNS", {
  k <- .ms_rust_kernel_consts()
  expect_identical(.KP_BATCH_COLUMNS, k$columns)
})

test_that("R .KP_META_KEYS mirrors the Rust kernel meta.csv key order", {
  k <- .ms_rust_kernel_consts()
  expect_identical(.KP_META_KEYS, k$meta_keys)
})
