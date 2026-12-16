# MsEngine: abstract spec (name / mode / params / deterministic / packages /
# label). Concrete engine specs are registered by U-M0-04; here we exercise
# the abstract contract with a local subclass.

.KnownEngine <- S7::new_class(
  "KnownEngine",
  package = "msuiter.test",
  parent = MsEngine,
  properties = list()
)

test_that("MsEngine is abstract", {
  expect_error(MsEngine(), regexp = "abstract")
})

test_that("concrete engine specs construct and print", {
  eng <- .KnownEngine(
    name = "nmf_kl",
    mode = "extract",
    params = list(rank = 5L),
    deterministic = TRUE,
    packages = character(0)
  )
  expect_is_ms(eng, "MsEngine")
  expect_true(S7::S7_inherits(eng, MsEngine))
  # label is optional; printing falls back to the engine name
  expect_identical(eng@label, "")

  printed <- capture.output(print(eng))
  expect_length(printed, 1)
  expect_match(printed[1], "MsEngine")
  expect_match(printed[1], "nmf_kl")
  expect_match(printed[1], "extract")
})

test_that("engine spec fields are validated", {
  expect_ms_error(
    .KnownEngine(
      name = "Bad Name",
      mode = "extract",
      params = list(),
      deterministic = TRUE
    ),
    "engine",
    regexp = "name"
  )
  expect_ms_error(
    .KnownEngine(
      name = "x",
      mode = "transform",
      params = list(),
      deterministic = TRUE
    ),
    "engine",
    regexp = "mode"
  )
  expect_ms_error(
    .KnownEngine(
      name = "x",
      mode = "extract",
      params = list(),
      deterministic = NA
    ),
    "engine",
    regexp = "deterministic"
  )
  expect_ms_error(
    .KnownEngine(
      name = "x",
      mode = "extract",
      params = list(a = 1),
      deterministic = TRUE,
      packages = c("ggplot2", NA)
    ),
    "engine",
    regexp = "packages"
  )
})

test_that("engine specs survive RDS round trips", {
  eng <- .KnownEngine(
    name = "ard",
    mode = "fit",
    params = list(),
    deterministic = FALSE,
    packages = "msuiter"
  )
  eng2 <- .roundtrip(eng)
  expect_identical(format(eng2), format(eng))
  expect_is_ms(eng2, "MsEngine")
})

test_that("MsArd and MsSparse format/print show frozen hyper-parameters", {
  ard <- ms_ard()
  ard_fmt <- format(ard)
  expect_match(ard_fmt, "<MsArd> ard", fixed = TRUE)
  expect_match(ard_fmt, "a0: 10", fixed = TRUE)
  expect_match(ard_fmt, "b0: 5", fixed = TRUE)
  expect_match(ard_fmt, "tol: 1e-05", fixed = TRUE)
  expect_match(ard_fmt, "max_iter: 2000, seed: 1", fixed = TRUE)
  expect_output(print(ard), "<MsArd> ard", fixed = TRUE)

  sp <- ms_sparse(mu = 1)
  sp_fmt <- format(sp)
  expect_match(sp_fmt, "<MsSparse> sparse", fixed = TRUE)
  expect_match(sp_fmt, "lambda: 0", fixed = TRUE)
  expect_match(sp_fmt, "mu: 1", fixed = TRUE)
  expect_match(sp_fmt, "delta: 0", fixed = TRUE)
  expect_match(sp_fmt, "tol: 1e-07", fixed = TRUE)
  expect_match(sp_fmt, "max_iter: 2000, seed: 1", fixed = TRUE)
  expect_output(print(sp), "<MsSparse> sparse", fixed = TRUE)
})

test_that("ms_sparse() and MsSparse() default constructors are valid", {
  sp <- ms_sparse()
  expect_is_ms(sp, "MsSparse")
  expect_identical(sp@variant, "volume")
  expect_identical(sp@mu, 0L)
  expect_identical(sp@lambda, 0L)

  bare <- MsSparse()
  expect_is_ms(bare, "MsSparse")
  expect_identical(bare@variant, "volume")
  expect_identical(bare@mu, 0L)
})

test_that("match_ms_engine('sparse') string sugar returns a valid MsSparse", {
  sp <- match_ms_engine("sparse")
  expect_true(S7::S7_inherits(sp, MsSparse))
  expect_identical(sp@name, "sparse")
  expect_identical(sp@variant, "volume")
  expect_identical(sp@mu, 0L)
  expect_silent(ms_sparse())
})

test_that("shipped engine validators reject deterministic = FALSE", {
  expect_ms_error(
    MsNmf(name = "nmf_kl", mode = "extract", deterministic = FALSE),
    "engine",
    regexp = "deterministic"
  )
  expect_ms_error(
    MsArd(name = "ard", mode = "fit", deterministic = FALSE),
    "engine",
    regexp = "deterministic"
  )
  expect_ms_error(
    MsSparse(name = "sparse", mode = "fit", deterministic = FALSE),
    "engine",
    regexp = "deterministic"
  )
  # The abstract MsEngine contract still accepts logical FALSE for
  # third-party engines.
  third_party <- .KnownEngine(
    name = "third_party",
    mode = "extract",
    deterministic = FALSE
  )
  expect_true(S7::S7_inherits(third_party, MsEngine))
})

test_that("shipped engine validators reject max_iter beyond the int32 FFI range", {
  expect_ms_error(MsSparse(max_iter = 2^31), "engine", regexp = "max_iter")
  expect_ms_error(MsArd(max_iter = 2^31), "engine", regexp = "max_iter")
  # The largest int32 value stays legal.
  expect_silent(MsSparse(max_iter = 2^31 - 1))
  expect_silent(MsArd(max_iter = 2^31 - 1))
})
