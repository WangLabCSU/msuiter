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
