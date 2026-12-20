#!/usr/bin/env Rscript
# Required-Suggests installation census (audit P2-3, 2026-12-20).
#
# The Suggests field is a promise: every package listed there (testthat,
# withr, xml2, sigminer, ...) must be installed in any lane that resolves
# Suggests, or the suite/snippets that use them silently skip or fail late.
# This gate reads DESCRIPTION's Suggests field -- with version constraints
# stripped ('testthat (>= 3.0.0)' -> 'testthat') -- and fails closed if any
# listed package is not loadable via requireNamespace(). It runs after the
# lane's dependency install (before any package INSTALL in some lanes), where
# a miss means "the install did not honor Suggests", never "the package is
# genuinely optional here".
#
# --selftest drives a firing fixture (a nonexistent package, with a version
# constraint to prove stripping) and a clean fixture (base/recommended only,
# so it needs no network): a gate that cannot fire is refused house-wide.
#
# usage: check-required-suggests.R [--root=<dir>] [--selftest]

.args <- local({
  ca <- try(commandArgs(trailingOnly = TRUE), silent = TRUE)
  if (inherits(ca, "try-error")) {
    ca <- character()
  }
  ca <- as.character(ca)
  ca <- ca[nzchar(ca)]
  seps <- which(ca == "--args")
  if (length(seps) && seps[1L] < length(ca)) {
    ca <- ca[(seps[1L] + 1L):length(ca)]
  } else if (length(seps)) {
    ca <- character()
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

read_suggests <- function(root) {
  dcf <- read.dcf(file.path(root, "DESCRIPTION"))
  if (!"Suggests" %in% colnames(dcf) || is.na(dcf[1L, "Suggests"])) {
    return(character())
  }
  raw <- dcf[1L, "Suggests"]
  parts <- unlist(strsplit(raw, "[,\n]"))
  parts <- trimws(parts)
  parts <- parts[nzchar(parts)]
  pkg <- trimws(sub("\\s*\\(.*$", "", parts))
  unique(pkg[nzchar(pkg)])
}

missing_suggests <- function(pkgs) {
  loaded <- vapply(
    pkgs,
    function(p) {
      suppressPackageStartupMessages(
        requireNamespace(p, quietly = TRUE)
      )
    },
    logical(1L),
    USE.NAMES = FALSE
  )
  pkgs[!loaded]
}

selftest <- function() {
  fix <- tempfile("reqsug-selftest-")
  dir.create(fix, recursive = TRUE)
  on.exit(unlink(fix, recursive = TRUE), add = TRUE)
  mk <- function(name, suggests) {
    d <- file.path(fix, name)
    dir.create(d, recursive = TRUE)
    writeLines(
      c(
        "Package: fxx",
        "Version: 1.0",
        "Title: Required-Suggests fixture",
        "Description: Synthetic package for the required-Suggests controls.",
        "Author: msuiter CI",
        "Maintainer: msuiter CI <ci@example.invalid>",
        "License: GPL-2",
        suggests
      ),
      file.path(d, "DESCRIPTION")
    )
    d
  }
  defects <- character()
  expect <- function(cond, msg) {
    if (!isTRUE(cond)) defects <<- c(defects, msg)
  }

  red <- mk(
    "red",
    "Suggests: stats, NotARealPkg999xyz (>= 1.0),\n    utils"
  )
  red_pkgs <- read_suggests(red)
  expect(
    all(c("stats", "utils", "NotARealPkg999xyz") %in% red_pkgs),
    paste0(
      "self-test: continuation-line parse lost a package: ",
      paste0(red_pkgs, collapse = ",")
    )
  )
  miss <- missing_suggests(red_pkgs)
  expect(
    identical(miss, "NotARealPkg999xyz"),
    paste0(
      "self-test: firing fixture missing set was ",
      paste0(miss, collapse = ","),
      " (expected NotARealPkg999xyz after version-constraint strip)"
    )
  )

  clean <- mk("clean", "Suggests: stats, utils, tools")
  miss_clean <- missing_suggests(read_suggests(clean))
  expect(
    length(miss_clean) == 0L,
    paste0(
      "self-test: clean fixture still flagged: ",
      paste0(miss_clean, collapse = ",")
    )
  )

  if (length(defects)) {
    for (dd in defects) {
      cat("REQSUG SELF-TEST FAILED:", dd, "\n", sep = " ", file = stderr())
    }
    quit(status = 1L)
  }
  cat("REQSUG SELF-TEST OK (missing fires, constraint stripped, clean clean)\n")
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
pkgs <- read_suggests(root)
miss <- missing_suggests(pkgs)
if (length(miss)) {
  cat(
    "required-suggests: ",
    length(miss),
    " of ",
    length(pkgs),
    " declared Suggests package(s) not installed:\n",
    sep = "",
    file = stderr()
  )
  for (p in miss) {
    cat("  ", p, "\n", sep = "", file = stderr())
  }
  quit(status = 1L)
}
cat(
  "required-suggests: clean (",
  length(pkgs),
  " declared Suggests installed)\n",
  sep = ""
)
