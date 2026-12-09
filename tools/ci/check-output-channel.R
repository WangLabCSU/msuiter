#!/usr/bin/env Rscript
# Output-channel gate (CONTRIBUTING section 8).
#
# Section 8 declares the law: a user-facing surface (an S3/S7 print or show
# method, or a report surface) writes to STDOUT via cat()/print(); diagnostic
# side-channels write to stderr via message(). The law was documentation only,
# and PR #149 proved the cost: a wholesale cat()->message() sweep over the
# print/report surfaces silently broke every capture.output()/expect_output()
# assertion on them (paper/devlog-2026-12-03-pr149-audit-output-channel.qmd).
# No instrument enforced it; this gate is that instrument.
#
# The predicate is deliberately narrow: a surface is a VIOLATION iff its body
# reaches a stderr emitter (message/warning/packageStartupMessage) and does NOT
# reach stdout (cat/print/writeLines/str/show). That is the exact PR-149 defect
# and nothing else:
#   - a delegating surface (print.MsQcBurden's body is one helper call) is NOT
#     flagged: its channel is the helper's, and the helper is in the domain;
#   - a surface that writes to stdout AND emits a diagnostic message is NOT
#     flagged (section 8 permits diagnostic side-notes on stderr);
#   - a surface that is stderr-only IS flagged (the regression).
#
# AST-exact, never a text grep: it parses each R/ source and reads the parse
# tree, so a string literal or comment mentioning message() is never a hit.
#
# The domain is the union of two self-maintaining forms:
#   Form A -- a print/show/format dot method definition;
#   Form B -- S7::`method<-`(print|show|format, Cls, function(...)), whose
#             parsed head is a `::` call, not a bare name. Matching Form B
#             matters: the nine S7 print surfaces are exactly the ones the
#             S7 print-shadow defect blacked out (devlog 2026-12-08).
#
# --selftest drives a synthetic tree through both directions (red: an
# stderr-only S3 print method AND an stderr-only S7 registration both fire;
# clean: a stdout print, a delegator, a stdout-plus-diagnostic surface,
# comment/string mentions). A scanner without a firing positive control is
# vacuous and refused house-wide. The scan also refuses to call a tree with a
# ZERO-sized surface domain clean: a blind matcher must redden, not pass --
# the exact vacuity that once hid this gate's own Form B bug.
#
# usage: check-output-channel.R [--root=<dir>] [--selftest]

.args <- local({
  ca <- try(commandArgs(trailingOnly = TRUE), silent = TRUE)
  if (inherits(ca, "try-error")) {
    ca <- character()
  }
  ca <- as.character(ca)
  ca <- ca[nzchar(ca)]
  seps <- which(ca == "--args")
  if (length(seps)) {
    ca <- ca[(seps[1L] + 1L):length(ca)]
  }
  ca
})
.kv <- function(flag, default) {
  hit <- grep(paste0("^--?", flag, "="), .args)
  if (length(hit) == 0L) {
    default
  } else {
    sub(paste0("^--?", flag, "="), "", .args[hit[1L]])
  }
}

.STDOUT <- c("cat", "print", "writeLines", "str", "show")
.STDERR <- c("message", "warning", "packageStartupMessage")

# Report surfaces section 8 names by hand (they are not print methods but ARE
# user-facing faces): the situation report and the shared Qc print channel the
# six print.MsQc* surfaces delegate to. An explicit, commented list, so its
# growth is a visible edit rather than a silent matcher widening.
.REPORT_SURFACES <- c("ms_sitrep", ".ms_qc_print_surface")

# Every function-call head reachable in an expression (AST walk, not a grep).
.calls <- function(expr) {
  out <- character()
  walk <- function(e) {
    if (!is.call(e)) {
      return(invisible(NULL))
    }
    if (is.symbol(e[[1L]])) {
      out <<- c(out, as.character(e[[1L]]))
    }
    for (i in seq_along(e)) {
      if (!is.null(e[[i]])) walk(e[[i]])
    }
    invisible(NULL)
  }
  walk(expr)
  out
}

# Surface bodies in one parsed expression: list of list(name, body).
.surface_bodies <- function(ex) {
  found <- list()
  walk <- function(e) {
    if (!is.call(e)) {
      return(invisible(NULL))
    }
    h <- e[[1L]]
    # Form A: a print/show/format dot method definition bound to a function.
    if (
      is.symbol(h) &&
        length(e) >= 3L &&
        as.character(h) %in% c("<-", "=") &&
        is.symbol(e[[2L]])
    ) {
      rhs <- e[[3L]]
      if (
        is.call(rhs) &&
          is.symbol(rhs[[1L]]) &&
          as.character(rhs[[1L]]) == "function"
      ) {
        nm <- as.character(e[[2L]])
        if (grepl("^(print|show|format)[.]", nm) || nm %in% .REPORT_SURFACES) {
          found[[length(found) + 1L]] <<- list(name = nm, body = rhs)
        }
      }
    }
    # Form B: `S7::`method<-`(print, Cls, function(...) ...)` -- the head is a
    # `::` call whose RHS is the name `method<-` (or the bare name, in tests).
    is_method_head <- is.symbol(h) && as.character(h) == "method<-"
    if (
      is.call(h) &&
        identical(h[[1L]], as.name("::")) &&
        length(h) >= 3L &&
        identical(as.character(h[[3L]]), "method<-")
    ) {
      is_method_head <- TRUE
    }
    if (is_method_head && length(e) >= 4L && is.symbol(e[[2L]])) {
      gen <- as.character(e[[2L]])
      fn <- e[[4L]]
      cls <- if (is.symbol(e[[3L]])) as.character(e[[3L]]) else "?"
      if (
        gen %in%
          c("print", "show", "format") &&
          is.call(fn) &&
          is.symbol(fn[[1L]]) &&
          as.character(fn[[1L]]) == "function"
      ) {
        found[[length(found) + 1L]] <<-
          list(name = paste0(gen, ".", cls), body = fn)
      }
    }
    for (i in seq_along(e)) {
      if (!is.null(e[[i]])) walk(e[[i]])
    }
    invisible(NULL)
  }
  for (e in ex) {
    walk(e)
  }
  found
}

# TRUE iff the body is the PR-149 defect: stderr-only.
.is_violation <- function(body) {
  cl <- .calls(body)
  any(cl %in% .STDERR) && !any(cl %in% .STDOUT)
}

# Scan R/ under root; return list(hits = "file: surface-name", domain = count).
# A domain of zero means the matchers went blind -- the vacuity that hid the
# real tree once already -- and the caller refuses to call that clean.
.scan <- function(root) {
  rdir <- file.path(root, "R")
  if (!dir.exists(rdir)) {
    stop("check-output-channel: no R/ directory under ", root)
  }
  files <- sort(list.files(rdir, pattern = "[.]R$", full.names = TRUE))
  out <- character()
  n <- 0L
  for (f in files) {
    pd <- tryCatch(parse(f, keep.source = TRUE), error = function(e) NULL)
    if (is.null(pd)) {
      stop("check-output-channel: cannot parse ", f)
    }
    for (s in .surface_bodies(pd)) {
      n <- n + 1L
      if (.is_violation(s$body)) {
        out <- c(
          out,
          paste0(sub(paste0("^", rdir, "/"), "R/", f), ": ", s$name)
        )
      }
    }
  }
  list(hits = out, domain = n)
}

selftest <- function() {
  fix <- tempfile("outchan-selftest-")
  dir.create(file.path(fix, "R"), recursive = TRUE)
  on.exit(unlink(fix, recursive = TRUE), add = TRUE)
  writeLines(
    c(
      "print.Red <- function(x, ...) {", # RED: stderr-only, Form A
      "  message(\"a surface on the wrong channel\")",
      "  invisible(x)",
      "}",
      # RED, Form B: the S7 registration head `S7::`method<-`` is a `::` call, so
      # this fixture fails the day Form B detection regresses (the vacuity bug).
      "S7::`method<-`(print, RedS7, function(x, ...) {",
      "  message(\"a registered surface on the wrong channel\")",
      "  invisible(x)",
      "})",
      # RED, report surface: section 8 names these by hand (not print methods).
      "ms_sitrep <- function() {",
      "  message(\"a report face on the wrong channel\")",
      "}"
    ),
    file.path(fix, "R", "red.R")
  )
  writeLines(
    c(
      "print.Clean <- function(x, ...) {", # clean: stdout
      "  cat(format(x), \"\\n\", sep = \"\")",
      "  invisible(x)",
      "}",
      "print.Deleg <- function(x, ...) {", # clean: delegates (no emit)
      "  .ms_helper(x)",
      "}",
      "print.Mixed <- function(x, ...) {", # clean: stdout + diagnostic
      "  cat(\"the face\\n\")",
      "  message(\"note: the face has a diagnostic side-note\")",
      "  invisible(x)",
      "}",
      "# a comment naming message() is not a call",
      "print.Commented <- function(x, ...) {", # clean: string/comment only
      "  note <- \"message() inside a string is not a call\"",
      "  cat(note, \"\\n\")",
      "  invisible(x)",
      "}"
    ),
    file.path(fix, "R", "clean.R")
  )
  sc <- .scan(fix)
  red <- sc$hits
  defects <- character()
  expect <- function(cond, msg) if (!isTRUE(cond)) defects <- c(defects, msg)
  expect(
    length(red) == 3L && grepl("red[.]R: print[.]Red$", red[1L]),
    paste0(
      "self-test: red S3 fixture did not fire exactly once (got: ",
      paste0(red, collapse = " | "),
      ")"
    )
  )
  expect(
    any(grepl("red[.]R: print[.]RedS7$", red)),
    paste0(
      "self-test: red S7 registration fixture (Form B) did not fire",
      " (got: ",
      paste0(red, collapse = " | "),
      ")"
    )
  )
  expect(
    any(grepl("red[.]R: ms_sitrep$", red)),
    paste0(
      "self-test: red report-surface fixture did not fire",
      " (got: ",
      paste0(red, collapse = " | "),
      ")"
    )
  )
  expect(
    sc$domain == 7L,
    paste0("self-test: domain should be 7 surfaces (got ", sc$domain, ")")
  )
  if (length(defects)) {
    for (dd in defects) {
      cat("OUTCHAN SELF-TEST FAILED:", dd, "\n", sep = " ", file = stderr())
    }
    quit(status = 1L)
  }
  cat(
    "OUTCHAN SELF-TEST OK (red fires; stdout/delegator/mixed/comment clean)\n"
  )
  quit(status = 0L)
}

if ("--selftest" %in% .args) {
  selftest()
}

root <- .kv("root", getwd())
if (!file.exists(file.path(root, "DESCRIPTION"))) {
  p <- normalizePath(root)
  while (!file.exists(file.path(p, "DESCRIPTION"))) {
    up <- dirname(p)
    if (identical(up, p)) {
      quit(status = 2L)
    }
    p <- up
  }
  root <- p
}
sc <- .scan(root)
if (sc$domain == 0L) {
  cat(
    "output-channel: the matchers found no print/show/format surface under ",
    root,
    " -- the matchers are blind, refusing to report clean\n",
    sep = "",
    file = stderr()
  )
  quit(status = 2L)
}
if (length(sc$hits)) {
  cat(
    "output-channel: ",
    length(sc$hits),
    " surface(s) write to stderr only (CONTRIBUTING section 8: a user-facing",
    " surface writes to stdout):\n",
    sep = "",
    file = stderr()
  )
  for (h in sc$hits) {
    cat("  ", h, "\n", sep = "", file = stderr())
  }
  quit(status = 1L)
}
cat(
  "output-channel: clean (",
  sc$domain,
  " surfaces; every print/show/format surface reaches stdout)\n",
  sep = ""
)
