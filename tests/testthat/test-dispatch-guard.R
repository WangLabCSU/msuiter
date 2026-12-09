# Dispatch guard: a replacement-form S7 registration rebinds the generic NAME
# into the package namespace.
#
#   S7::method(print, MsQcBurden) <- function(x, ...) {...}
#
# expands through R's replacement-function rule, which assigns the *first
# argument back into the evaluating environment* -- so the msuiter namespace
# acquires a local binding named `print` (verified: the bound value is
# base::print itself; `format` leaks identically). base::registerS3methods
# then sees that name in `loc <- names(env)`, takes its localGeneric branch,
# and imports the roxygen-declared S3method(g, <plain class>) methods into the
# NAMESPACE's own .__S3MethodsTable__. instead of the generic's home table.
# UseMethod() looks in the ORIGINAL generic's environment, so every one of
# those methods stops dispatching and print() falls back to the raw list /
# data.frame. Ten print surfaces were dark this way in msuiter 0.1.0.9000
# (found 2026-12-08, fixed by re-registering via the direct-call form).
#
# The direct-call form does not rebind and keeps the routing intact:
#
#   S7::`method<-`(print, MsQcBurden, function(x, ...) {...})
#
# This guard is the source-level law for that invariant: it is portable (no
# namespace needed) and it reddens on the exact regression, naming the file,
# line, and generic. The guard's domain is the union of three self-maintaining
# sources, each with its own reason to be covered:
#
#   s3      -- generics carrying a NAMESPACE `S3method()` declaration: the set
#              whose misrouting is user-visible (roxygen emits these);
#   own     -- `g <- S7::new_generic(...)` bindings in R/ (the package's own
#              generics; their leak coincides with the namespace binding so it
#              is benign, but the form is still the footgun);
#   foreign -- every generic named in an S7 registration in R/ that is not own:
#              the foreign generics S7 is asked to dispatch. This is what
#              catches `format`, which carries no S3method() line today but
#              would darken format() dispatch the moment one were added.

.ms_dg_root <- local({
  found <- NA_character_
  d <- try(normalizePath(getwd()), silent = TRUE)
  ok <- !inherits(d, "try-error") && nzchar(d)
  while (ok && is.na(found)) {
    f <- file.path(d, "DESCRIPTION")
    if (file.exists(f)) {
      l <- try(readLines(f, warn = FALSE), silent = TRUE)
      if (
        !inherits(l, "try-error") &&
          length(grep("^Package:[[:space:]]*msuiter[[:space:]]*$", l)) &&
          !any(grepl("^Built:", l))
      ) {
        found <- d
      }
    }
    up <- dirname(d)
    if (identical(up, d)) {
      ok <- FALSE
    }
    d <- up
  }
  found
})

.ms_dg_sources <- function() {
  if (is.na(.ms_dg_root)) {
    return(character())
  }
  list.files(file.path(.ms_dg_root, "R"), pattern = "\\.R$", full.names = TRUE)
}

.ms_dg_census <- function() {
  empty <- list(s3 = character(), own = character(), foreign = character())
  if (is.na(.ms_dg_root)) {
    return(empty)
  }
  files <- .ms_dg_sources()
  ns <- readLines(file.path(.ms_dg_root, "NAMESPACE"), warn = FALSE)
  s3 <- unique(trimws(sub(
    "^S3method\\(([^,]+),.*$",
    "\\1",
    grep("^S3method\\(", ns, value = TRUE)
  )))
  own <- character()
  used <- character()
  for (f in files) {
    ln <- readLines(f, warn = FALSE)
    for (i in grep("[[:space:]]*S7::new_generic\\(", ln)) {
      m <- regmatches(
        ln[i],
        regexec(
          "^[[:space:]]*([A-Za-z_.][A-Za-z0-9_.]*)[[:space:]]*<-",
          ln[i]
        )
      )
      if (length(m[[1L]]) >= 2L) own <- c(own, m[[1L]][[2L]])
    }
    for (i in grep("S7::`?method", ln)) {
      m <- regmatches(
        ln[i],
        regexec(
          "S7::`?method(<-)?`?\\([[:space:]]*([A-Za-z_.][A-Za-z0-9_.]*)",
          ln[i]
        )
      )
      if (length(m[[1L]]) >= 3L) used <- c(used, m[[1L]][[3L]])
    }
  }
  own <- unique(own)
  used <- unique(used)
  list(s3 = s3, own = own, foreign = setdiff(used, own))
}

.ms_dg_generics <- function(census) {
  sort(unique(c(census$s3, census$own, census$foreign)))
}

# The shared predicate: does `line` hold a REPLACEMENT-form registration of `g`?
# Anchored on `S7::method(` -- the sanctioned `S7::`method<-`(` has a backtick
# after `::` and so cannot match -- with optional leading whitespace.
.ms_dg_is_violation <- function(line, g) {
  grepl(sprintf("^[[:space:]]*S7::method\\(%s,", g), line)
}

test_that("no replacement-form S7 registration for any registered generic", {
  files <- .ms_dg_sources()
  if (!length(files)) {
    skip("repo root not reachable")
  }
  census <- .ms_dg_census()
  gens <- .ms_dg_generics(census)
  expect_true(length(gens) > 0L)

  bad <- list()
  for (f in files) {
    ln <- readLines(f, warn = FALSE)
    for (g in gens) {
      for (i in grep(sprintf("^[[:space:]]*S7::method\\(%s,", g), ln)) {
        bad[[length(bad) + 1L]] <- sprintf(
          "%s:%d  S7::method(%s, ...) <- ...  (use S7::`method<-`(%s, ..., fn))",
          basename(f),
          i,
          g,
          g
        )
      }
    }
  }
  expect_identical(bad, list(), info = paste(unlist(bad), collapse = "\n"))
  cat(
    "DG CENSUS: files=",
    length(files),
    " s3=",
    length(census$s3),
    " own=",
    length(census$own),
    " foreign=",
    length(census$foreign),
    " domain=",
    length(gens),
    " violations=0\n",
    sep = ""
  )
})

test_that("the guard reddens on a fabricated replacement-form line", {
  census <- .ms_dg_census()
  if (!length(.ms_dg_generics(census))) {
    skip("repo root not reachable")
  }
  # One probe from each census source, so every membership class is exercised
  # and a passing run is demonstrably not vacuous.
  probe <- unique(stats::na.omit(c(
    census$s3[1L],
    census$own[1L],
    census$foreign[1L]
  )))
  caught <- vapply(
    probe,
    function(g) {
      .ms_dg_is_violation(
        sprintf("S7::method(%s, Foo) <- function(x, ...) x", g),
        g
      )
    },
    logical(1L)
  )
  clean <- vapply(
    probe,
    function(g) {
      !.ms_dg_is_violation(
        sprintf("S7::`method<-`(%s, Foo, function(x, ...) x)", g),
        g
      )
    },
    logical(1L)
  )
  expect_true(all(caught))
  expect_true(all(clean))
  cat(
    "DG CONTROL: probes=",
    length(probe),
    " caught=",
    sum(caught),
    " sanctioned-clean=",
    sum(clean),
    "\n",
    sep = ""
  )
})

# The source law above reads R/. This block asserts the runtime effect the
# source law exists to prevent: a replacement-form registration binds the
# generic NAME in the loaded namespace (verified: the bound value is
# base::print / base::format itself), and base's loader then misfiles the
# package's plain-S3 methods into the namespace's OWN .__S3MethodsTable__.
# instead of the generic's home table, darkening UseMethod() dispatch. Only
# FOREIGN generics are checked: the package's *own* generics (fit_engine,
# ms_tally, ...) are defined in the namespace by design, so a local binding
# for them is correct; a foreign generic (print, format, as.data.frame) must
# reach us only through imports. Skipped when the namespace cannot be loaded,
# so the source law at the top stays portable.
test_that("no foreign generic is shadowed in the loaded namespace", {
  ns <- if (isNamespaceLoaded("msuiter")) {
    asNamespace("msuiter")
  } else {
    tryCatch(loadNamespace("msuiter"), error = function(e) NULL)
  }
  if (is.null(ns)) {
    skip("msuiter namespace not loadable here")
  }

  census <- .ms_dg_census()
  foreign <- sort(unique(c(census$s3, census$foreign)))
  if (!length(foreign)) {
    skip("repo root not reachable")
  }
  shadowed <- foreign[vapply(
    foreign,
    function(g) {
      exists(g, envir = ns, inherits = FALSE)
    },
    logical(1L)
  )]
  expect_identical(
    shadowed,
    character(),
    info = paste0(
      "namespace-local bindings shadow foreign generics: ",
      paste(shadowed, collapse = ", ")
    )
  )

  # A misfiled plain-S3 method lands in the namespace's own table; base's
  # table must hold every one of them instead. This assertion is deliberately
  # mechanism-neutral: on this branch the invariant holds by construction (R/
  # registers via S7::`method<-`, so nothing is ever misfiled), and it would
  # hold equally under a runtime re-homing shim in R/zzz.R.
  info <- getNamespaceInfo(ns, "S3methods")
  if (!is.null(info) && length(info) && !is.null(dim(info))) {
    g <- as.character(info[, 1L])
    k <- as.character(info[, 2L])
    keep <- !is.na(g) &
      nzchar(g) &
      !is.na(k) &
      nzchar(k) &
      !grepl("::", k, fixed = TRUE)
    tab <- baseenv()[[".__S3MethodsTable__."]]
    nm <- paste0(g[keep], ".", k[keep])
    miss <- nm[
      !vapply(
        nm,
        function(x) exists(x, envir = tab, inherits = FALSE),
        logical(1L)
      )
    ]
    expect_identical(
      miss,
      character(),
      info = paste0(
        "plain-S3 methods absent from base's table: ",
        paste(miss, collapse = ", ")
      )
    )
    cat(
      "DG RUNTIME: shadowed=",
      length(shadowed),
      " plain-registered=",
      sum(keep),
      " missing-from-home=",
      length(miss),
      "\n",
      sep = ""
    )
  }
})
