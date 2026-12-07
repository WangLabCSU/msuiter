#!/usr/bin/env Rscript
# No-bare-stop() gate (architecture.qmd section 3.5, "the lint bans the raw
# stop()").
#
# The architecture has ALWAYS declared the law -- every public result-object
# file carries the header line "Bare stop() is banned" (R/extract.R,
# R/fit.R, R/ms-compare.R, R/catalog-tally.R, R/kselect-select.R,
# R/io-*.R, R/classes-utils.R) and the error contract routes every
# user-facing abort through `msuiter_abort()` (class
# `msuiter_error_<topic>` + the i/j/c payload). But no instrument enforced
# it: the law was documentation only, and issue #172 measured the gap.
#
# This gate is AST-exact, never a text grep: it parses each R/ source and
# reads `getParseData()`, so `stop(` inside a comment, a string, or a
# `pkg::stop(` qualification is never a false positive, and `stopifnot(`
# (a distinct SYMBOL_FUNCTION_CALL) is never a false negative.
#
# Allowlist (the one principled exemption). The FFI/process boundary layer
# -- R/ffi-probes.R and R/kernel-*.R -- is NOT the public R API surface
# section 3.5 governs. Per section 2 (contracts 3/5): the kernel returns
# `Result<_, MsError>`, converted to a classed R condition only AT the ffi
# boundary; those wrappers relay that Rust-origin condition verbatim
# (`stop(res)` re-signals the already-classed error) and guard
# process/protocol contracts (missing binary, bad handshake, malformed
# manifest) whose plain conditions must NOT be relabelled
# `msuiter_error_<topic>`. Every such call is an internal/defensive stop,
# not a user-validation abort. The allowlist is exact match, not a prefix
# guess.
#
# --selftest drives a synthetic tree through both directions (red: a bare
# stop() in a public file fires; clean: stop() only in a comment / a string
# / `base::stop()` / `stopifnot()` does not). A scanner without a firing
# positive control is vacuous and refused house-wide (cjk-census family).
#
# usage: check-no-bare-stop.R [--root=<dir>] [--selftest]

.args <- local({
  ca <- try(commandArgs(trailingOnly = TRUE), silent = TRUE)
  if (inherits(ca, "try-error")) ca <- character()
  ca <- as.character(ca); ca <- ca[nzchar(ca)]
  seps <- which(ca == "--args")
  if (length(seps)) ca <- ca[(seps[1L] + 1L):length(ca)]
  ca
})
.kv <- function(flag, default) {
  hit <- grep(paste0("^--?", flag, "="), .args)
  if (length(hit) == 0L) default else sub(paste0("^--?", flag, "="), "", .args[hit[1L]])
}

# The boundary-layer exemption (exact basenames under R/).
.allowlist <- c("ffi-probes.R", "kernel-bridge.R", "kernel-farm.R",
                "kernel-parse.R", "kernel-pipeline.R")

# AST-exact bare-stop() locator: returns integer line numbers.
.bare_stops <- function(path) {
  pd <- tryCatch(getParseData(parse(path, keep.source = TRUE)),
                 error = function(e) NULL)
  if (is.null(pd)) {
    stop("check-no-bare-stop: cannot parse ", path)
  }
  hits <- pd[pd$token == "SYMBOL_FUNCTION_CALL" & pd$text == "stop", , drop = FALSE]
  if (!nrow(hits)) return(integer(0))
  qual <- logical(nrow(hits))
  for (i in seq_len(nrow(hits))) {
    # A `::`/`:::` qualification leaves an NS_GET/NS_GET_INT token
    # immediately to the left on the same line: pkg::stop(x).
    prev <- pd[pd$line1 == hits$line1[i] & pd$col2 < hits$col1[i], , drop = FALSE]
    if (nrow(prev)) {
      prev <- prev[which.max(prev$col2), , drop = FALSE]
      if (prev$token %in% c("NS_GET", "NS_GET_INT")) qual[i] <- TRUE
    }
  }
  as.integer(hits$line1[!qual])
}

# Scan R/ under `root`; return "file:line" strings for non-allowlisted hits.
.scan <- function(root) {
  rdir <- file.path(root, "R")
  if (!dir.exists(rdir)) stop("check-no-bare-stop: no R/ directory under ", root)
  files <- sort(list.files(rdir, pattern = "[.]R$", full.names = TRUE))
  out <- character()
  for (f in files) {
    if (basename(f) %in% .allowlist) next
    ln <- .bare_stops(f)
    if (length(ln)) {
      out <- c(out, paste0(sub(paste0("^", rdir, "/"), "R/", f), ":", ln))
    }
  }
  out
}

selftest <- function() {
  fix <- tempfile("nobarestop-selftest-")
  dir.create(file.path(fix, "R"), recursive = TRUE)
  on.exit(unlink(fix, recursive = TRUE), add = TRUE)
  writeLines(c(
    "f <- function(x) {",
    "  if (missing(x)) stop(\"x is required\")",   # RED: fires
    "  x",
    "}"
  ), file.path(fix, "R", "public.R"))
  red <- .scan(fix)
  defects <- character()
  expect <- function(cond, msg) if (!isTRUE(cond)) defects <- c(defects, msg)
  expect(length(red) == 1L && grepl("public[.]R:2$", red[1L]),
         paste0("self-test: red fixture did not fire exactly once at line 2 (got: ",
                paste0(red, collapse = " | "), ")"))

  writeLines(c(
    "# a bare stop() in a comment is not a call",
    "g <- function(x) {",
    "  msg <- \"stop() inside a string is not a call\"",  # string, not a call
    "  if (missing(x)) base::stop(\"qualified\", call. = FALSE)",  # qualified: clean
    "  stopifnot(is.numeric(x))",                                  # distinct fn: clean
    "  rlang::abort(\"classed\", class = \"msuiter_error_topic\")",  # clean
    "  x",
    "}"
  ), file.path(fix, "R", "clean.R"))
  writeLines("h <- function(x) stop(\"boundary relay\")",
             file.path(fix, "R", "kernel-bridge.R"))  # allowlisted: clean
  clean <- .scan(fix)
  expect(length(clean) == 1L && grepl("public[.]R:2$", clean[1L]),
         paste0("self-test: clean fixture should leave only the red hit (got: ",
                paste0(clean, collapse = " | "), ")"))

  if (length(defects)) {
    for (dd in defects) cat("NOBARESTOP SELF-TEST FAILED:", dd, "\n", sep = " ", file = stderr())
    quit(status = 1L)
  }
  cat("NOBARESTOP SELF-TEST OK (red fires; comment/string/qualified/stopifnot/allowlist clean)\n")
  quit(status = 0L)
}

if ("--selftest" %in% .args) selftest()

root <- .kv("root", getwd())
if (!file.exists(file.path(root, "DESCRIPTION"))) {
  p <- normalizePath(root)
  while (!file.exists(file.path(p, "DESCRIPTION"))) {
    up <- dirname(p)
    if (identical(up, p)) quit(status = 2L)
    p <- up
  }
  root <- p
}
hits <- .scan(root)
if (length(hits)) {
  cat("bare-stop(): ", length(hits), " call(s) in a public R file ",
      "(architecture.qmd section 3.5: route through msuiter_abort()):\n",
      sep = "", file = stderr())
  for (h in hits) cat("  ", h, "\n", sep = "", file = stderr())
  quit(status = 1L)
}
cat("bare-stop(): clean (", length(.allowlist), " boundary files exempt, 0 public bare stop())\n",
    sep = "")
