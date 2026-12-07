# Guard: plain-S3 methods must reach the GENERIC's home namespace.
#
# R/classes-*.R register S7 print/format methods with
# `S7::method(print, <S7class>) <- fn`, which leaves a LOCAL `print` binding
# in the package namespace. base's loader (`base:::registerS3methods`) then
# treats `print` as a *local* generic and files this package's plain-S3
# methods (`print.MsHrdReport`, `print.MsTreatmentReport`, the `print.MsQc*`
# / `print.ms_*` family) into `namespace:msuiter`'s own method table instead
# of base's. `UseMethod("print")` from outside the namespace then falls back
# to `print.default` and dumps a raw list.
#
# `msuiter:::.ms_register_plain_s3_methods()` (R/zzz.R, called from .onLoad)
# re-homes them. This test fails if a future method is added without being
# re-homed, or if the re-homing is dropped.

.plain_s3_info <- function() {
  info <- getNamespaceInfo(asNamespace("msuiter"), "S3methods")
  generic <- as.character(info[, 1L])
  klass <- as.character(info[, 2L])
  keep <- !is.na(generic) & nzchar(generic) &
    !is.na(klass) & nzchar(klass) &
    # S7-class methods carry a namespaced signature ("pkg::Class") and are
    # registered on the generic by S7 itself.
    !grepl("::", klass, fixed = TRUE)
  cbind(generic = generic[keep], klass = klass[keep])
}

.generic_home <- function(generic) {
  gen <- get0(generic, envir = asNamespace("msuiter"), inherits = TRUE)
  if (is.null(gen) || is.primitive(gen)) return(baseenv())
  topenv(environment(gen))
}

test_that("every plain-S3 method is registered on its generic's home namespace", {
  info <- .plain_s3_info()
  expect_gt(nrow(info), 0L)
  for (i in seq_len(nrow(info))) {
    generic <- info[i, "generic"]
    klass <- info[i, "klass"]
    method <- paste0(generic, ".", klass)
    home <- .generic_home(generic)
    table <- home[[".__S3MethodsTable__."]]
    expect_true(
      exists(method, envir = table, inherits = FALSE),
      info = sprintf("%s not findable in %s's method table", method,
                     environmentName(home))
    )
  }
})

test_that("plain-S3 print dispatch works from a non-namespace caller", {
  # Simulate a user script / testthat env: the caller sits outside the
  # msuiter namespace, so only base's S3 table is consulted.
  f <- function(x) paste(capture.output(print(x)), collapse = "\n")
  x <- structure(
    list(rows = data.frame(a = 1L), genome = "g", caller = "c",
         assay = "w", experimental = FALSE),
    class = "MsHrdReport"
  )
  expect_match(f(x), "<msuiter HRD report>", fixed = TRUE)
})

test_that("re-homing is idempotent", {
  before <- ls(baseenv()[[".__S3MethodsTable__."]])
  n <- msuiter:::.ms_register_plain_s3_methods()
  after <- ls(baseenv()[[".__S3MethodsTable__."]])
  expect_identical(before, after)
  expect_true(is.integer(n) || is.numeric(n))
})
