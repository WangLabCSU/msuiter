# Unit tests for the channel-label hashing helper (R/classes-utils.R).
# The hash feeds the MsSignature catalog_summary snapshot (A5), so it must be
# deterministic across sessions, platforms and RDS round trips.

test_that("label hash is a stable hex digest", {
  h <- msuiter_hash_labels(c("A[C>A]A", "A[C>A]C", "T[T>G]T"))
  expect_type(h, "character")
  expect_length(h, 1)
  expect_match(h, "^[0-9a-f]{32}$") # md5 hex digest
  # Independent golden: md5 of the canonical payload
  # "3\nA[C>A]A\nA[C>A]C\nT[T>G]T\n" (UTF-8 bytes), computed outside R
  # (printf ... | md5). Pins the algorithm and payload framing so a change
  # to either cannot pass by merely agreeing with itself.
  expect_identical(h, "560318c5aeedf1c7b0438922d8a3867d")
  expect_identical(
    h,
    msuiter_hash_labels(c("A[C>A]A", "A[C>A]C", "T[T>G]T"))
  )
})

test_that("label hash is order sensitive and content sensitive", {
  a <- c("A[C>A]A", "A[C>A]C")
  b <- c("A[C>A]C", "A[C>A]A")
  expect_false(identical(msuiter_hash_labels(a), msuiter_hash_labels(b)))
  expect_false(identical(
    msuiter_hash_labels(a),
    msuiter_hash_labels(c("A[C>A]A", "A[C>A]C", "A[C>A]G"))
  ))
})

test_that("label hash rejects NA and non-character input", {
  expect_ms_error(msuiter_hash_labels(c("A", NA)), "input")
  expect_ms_error(msuiter_hash_labels(1:3), "input")
})

test_that("label hash handles the empty vector and unicode deterministically", {
  expect_identical(
    msuiter_hash_labels(character(0)),
    msuiter_hash_labels(character(0))
  )
  # Same bytes across sessions regardless of native encoding.
  # The payload is deliberately non-ASCII multibyte UTF-8 (Greek here, where
  # the historical payload was CJK): the same enc2utf8 hashing-determinism
  # exercise, no CJK bytes in the shipped corpus.
  labels <- enc2utf8(c("A[C>A]A", "ΣήμαA"))
  expect_identical(msuiter_hash_labels(labels), msuiter_hash_labels(labels))
})

test_that("channel-table hash binds the table name to its labels", {
  h <- msuiter_hash_channel_table("SYN4", c("CH1", "CH2"))
  expect_type(h, "character")
  expect_length(h, 1)
  expect_match(h, "^[0-9a-f]{32}$")
  # Independent golden: md5 of the canonical payload
  # "name:4:SYN4\n2\nCH1\nCH2\n" (name byte-length prefixed, label lines
  # newline-joined) computed outside R (printf ... | md5), so a framing or
  # algorithm change cannot pass by self-agreement.
  expect_identical(h, "462ae32f9440c8147e68d84894a82a99")
  # Same labels under another name carry a different digest.
  expect_false(identical(
    h,
    msuiter_hash_channel_table("SYN4b", c("CH1", "CH2"))
  ))
  expect_identical(
    msuiter_hash_channel_table("SYN4b", c("CH1", "CH2")),
    "87702748079ff944fd0c9b4fa5663830"
  )
  # Single-label minimal table.
  expect_identical(
    msuiter_hash_channel_table("SYN4", "CH1"),
    "46b0fca1b3592782b2545d51389029a9"
  )
  # Label order still matters.
  expect_false(identical(
    h,
    msuiter_hash_channel_table("SYN4", c("CH2", "CH1"))
  ))
  # The channel-table digest differs from the legacy label-only digest.
  expect_false(identical(
    h,
    msuiter_hash_labels(c("CH1", "CH2"))
  ))
  # Non-ASCII UTF-8 labels hash deterministically on the byte-length-prefixed
  # name and the UTF-8 label lines.
  greek <- enc2utf8(c("Σήμα1", "Σήμα2"))
  expect_identical(
    msuiter_hash_channel_table("ΣYN", greek),
    msuiter_hash_channel_table("ΣYN", greek)
  )
  expect_match(msuiter_hash_channel_table("ΣYN", greek), "^[0-9a-f]{32}$")
})

test_that("label and channel-table hashes reject newline-bearing labels", {
  nl <- "a\nb"
  cr <- "a\rb"
  # Without rejection this pair would share one digest: labels are joined as
  # newline-delimited lines, so c("a\nb", "c") and c("a", "b\nc") serialize
  # to the same bytes.
  expect_ms_error(
    msuiter_hash_channel_table("TEST", c(nl, "c")),
    "input",
    regexp = "newline"
  )
  expect_ms_error(
    msuiter_hash_channel_table("TEST", c("a", paste0("b", nl, "c"))),
    "input",
    regexp = "newline"
  )
  expect_ms_error(
    msuiter_hash_channel_table("TEST", c(cr, "c")),
    "input",
    regexp = "newline"
  )
  expect_ms_error(
    msuiter_hash_labels(c(nl, "c")),
    "input",
    regexp = "newline"
  )
})

test_that("channel-table hash rejects malformed name and labels", {
  expect_ms_error(
    msuiter_hash_channel_table(NA_character_, "CH1"),
    "input"
  )
  expect_ms_error(msuiter_hash_channel_table(1L, "CH1"), "input")
  expect_ms_error(msuiter_hash_channel_table("", "CH1"), "input")
  expect_ms_error(msuiter_hash_channel_table(c("A", "B"), "CH1"), "input")
  expect_ms_error(msuiter_hash_channel_table("SYN4", c("CH1", NA)), "input")
  expect_ms_error(msuiter_hash_channel_table("SYN4", 1:2), "input")
})
