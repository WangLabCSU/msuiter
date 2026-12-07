# On-load hooks.
# * S7 method registration (U-M0-03): finalizes method tables for the S7
#   classes defined in R/classes-*.R (flat prefixed sources; see the
#   implementation note in vignettes/articles/architecture.qmd section 3.1 — R packages
#   only install top-level R/ files, so the ARCHITECTURE section tree maps
#   to `<section>-<topic>.R` names).
# * FFI entry-point registration happens at the C level via
#   `src/entrypoint.c` (rextendr `.registration = TRUE`), so no R-side
#   init call is needed here.
# * Option plumbing (`msuiter.threads`, U-M0-09 / FFI contract 6): the
#   per-call rayon pool size for every Rust call. The option is
#   deliberately left NULL by default (= "rayon default, all cores");
#   the effective value is resolved at CALL time by
#   `.ms_resolve_threads()` (R/ffi-probes.R), which honors the
#   `_R_CHECK_LIMIT_CORES_` switch (default capped at 2 under
#   `R CMD check --as-cran`). Freezing a numeric default here would bake
#   the load-time machine's core count into every session and break the
#   thread-count invariance contract (identical() output for
#   threads in {1, N}, synthesis A7).
#   Set it explicitly with, e.g.: options(msuiter.threads = 4L)
.onLoad <- function(libname, pkgname) {
  S7::methods_register()
  .ms_register_plain_s3_methods()
  invisible(NULL)
}

# Re-home the package's plain-S3 method table (U-M0-03 follow-up).
#
# `S7::method(print, <S7class>) <- fn` (R/classes-*.R, R/engines-nmf.R,
# R/stratify.R) desugars to `print <- \`method<-\`(print, <class>, fn)`, so
# each such top-level definition leaves a LOCAL `print` binding in the
# namespace (identical to `base::print`). base's namespace loader
# (`base:::registerS3methods`) classifies a declared `S3method()` as a
# *local* generic whenever the generic's name is a binding in the namespace,
# and so registers this package's plain-S3 methods -- `print.MsHrdReport`,
# `print.MsTreatmentReport`, the `print.MsQc*` / `print.ms_*` family --
# into `namespace:msuiter`'s OWN `.__S3MethodsTable__.` instead of the
# generic's home namespace (base). `UseMethod("print")` invoked from OUTSIDE
# the namespace (globalenv, a testthat `test_env()`, a user script) then
# cannot see them and silently falls back to `print.default` -- a raw list
# dump. (S7-class methods such as `print.msuiter::MsCatalog` and
# `as.data.frame.MsHrdReport` reach base's table by other paths and are
# unaffected.)
#
# Fix: after `registerS3methods` has run, re-register every plain-S3 method
# in the generic's home namespace, exactly where the loader would have put
# it were `print` not shadowed. Idempotent, and driven off the namespace's
# own S3 metadata so new methods need no change here.
.ms_register_plain_s3_methods <- function() {
  ns <- topenv(environment())
  info <- getNamespaceInfo(ns, "S3methods")
  if (is.null(info) || !length(info)) return(invisible(0L))
  n <- 0L
  for (i in seq_len(nrow(info))) {
    generic <- as.character(info[i, 1L])
    klass <- as.character(info[i, 2L])
    # S7-class methods carry namespaced signatures ("pkg::Class"); S7 has
    # already registered those on the generic's own table.
    if (is.na(generic) || is.na(klass) || grepl("::", klass, fixed = TRUE)) next
    method <- get0(paste0(generic, ".", klass), envir = ns, inherits = FALSE)
    if (!is.function(method)) next
    gen <- get0(generic, envir = ns, inherits = TRUE)
    home <- if (is.null(gen) || is.primitive(gen)) baseenv() else
      topenv(environment(gen))
    registerS3method(generic, klass, method, envir = home)
    n <- n + 1L
  }
  invisible(n)
}
