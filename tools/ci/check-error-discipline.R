#!/usr/bin/env Rscript
# Error-discipline gate (ARCHITECTURE section 3.5 / CONTRIBUTING section 7).
#
# The law: the package's error surface follows the msuiter_error_<topic>
# convention -- msuiter_abort(): the rlang abort + the cnd payload + the i/j/c
# three-segment message -- and "a bare stop() is forbidden" (CONTRIBUTING
# section 7); ARCHITECTURE section 3.5 advertises it as "the lint bans the raw
# stop()". The law was documentation only: there is no .lintr, no lint step,
# and the existing AST census (tests/testthat/test-abort-contract.R) enforces
# the i/j/c payload on msuiter_abort() calls but is BLIND to a raw stop(). This
# gate is the instrument the architecture doc already claims exists -- the same
# doc-only-law -> instrument promotion as section 8 (check-output-channel.R) and
# section 5 (check-golden-refresh.R).
#
# The predicate is AST-exact, never a text grep: it reads a
# SYMBOL_FUNCTION_CALL token equal to "stop", so a string or comment mentioning
# stop() is never a hit, and stopifnot() (a different symbol) is never a hit.
#
# Two sanctioned forms are NOT violations:
#   * the re-signal idiom stop(<condition>): a stop() whose single argument is a
#     SYMBOL re-raises an ALREADY-STRUCTURED condition so a tryCatch handler
#     sees it (the documented case, R/ffi-probes.R .msffi_check(), which
#     re-signals the msuiter_error_rust object built across the FFI boundary);
#   * the P2 kernel orchestration layer (R/kernel-*.R): a self-contained,
#     non-rlang, UN-EXPORTED process-plumbing domain (the kp_* call sites,
#     worker farm, output readers) whose faults intentionally surface as base
#     errors to their own single internal caller, not to a package user. This
#     exemption is an explicit, commented roster (below) with a LIVENESS guard:
#     a roster entry that names no file, or a file with no stop(), reddens as a
#     stale/blind entry and exits 2 -- so the exemption is a visible edit,
#     reviewable, and revocable by deleting one line. (An exemption for a file
#     that no longer stops is itself a defect: remove the line.)
#
# --selftest drives a synthetic tree through both directions: red fixtures (a
# bare stop("msg"), a stop(paste(...)), a multi-argument stop) fire; clean
# fixtures (the stop(<symbol>) re-signal, an exempt kernel file, a comment or
# string mentioning stop(), a stopifnot()) do not. The scan also refuses to
# call a tree clean when the exempt roster is blind (vacuity), and the
# self-test asserts the roster is non-empty. A scanner without a firing
# positive control is vacuous and refused house-wide.
#
# exit: 0 clean, 1 hit, 2 producer/blindness error.
#
# usage: check-error-discipline.R [--root=<dir>] [--selftest]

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

# The exempt domain: exact repo-relative paths, each justified. Growth is a
# visible edit, never a silent matcher widening (the census-exempt precedent).
.EXEMPT <- c(
  "R/kernel-bridge.R", # P2 call site: structure-only client faults
  "R/kernel-farm.R", # P2 farm controller: cap / RSS-guard / orphan faults
  "R/kernel-parse.R", # P2 output readers: byte-shape faults
  "R/kernel-pipeline.R" # P2 pipeline: kp_exec / kp_status faults
)

# Every raw stop() site in one source text: data.frame(line, resignal). A
# "resignal" site is stop(<single symbol>) -- the sanctioned re-raise idiom.
.stop_sites <- function(text) {
  empty <- data.frame(line = integer(), resignal = logical())
  pd <- tryCatch(
    utils::getParseData(parse(text = text, keep.source = TRUE)),
    error = function(e) NULL
  )
  if (is.null(pd) || !nrow(pd)) {
    return(empty)
  }
  nr <- nrow(pd)
  rows <- which(pd$token == "SYMBOL_FUNCTION_CALL" & pd$text == "stop")
  if (!length(rows)) {
    return(empty)
  }
  res <- lapply(rows, function(r) {
    opn <- which(pd$token == "'('" & seq_len(nr) > r)[1L]
    if (is.na(opn)) {
      return(NULL)
    }
    d <- 0L
    cls <- NA_integer_
    for (i in opn:nr) {
      if (pd$token[i] == "'('") {
        d <- d + 1L
      } else if (pd$token[i] == "')'") {
        d <- d - 1L
        if (d == 0L) {
          cls <- i
          break
        }
      }
    }
    if (is.na(cls)) {
      return(NULL)
    }
    inner <- which(seq_len(nr) > opn & seq_len(nr) < cls)
    dd <- 0L
    at0 <- integer()
    for (i in inner) {
      if (pd$token[i] == "'('") {
        dd <- dd + 1L
        at0 <- c(at0, i)
      } else if (pd$token[i] == "')'") {
        dd <- dd - 1L
      } else if (dd == 0L && isTRUE(pd$terminal[i])) {
        # only LEAF tokens count as arguments: getParseData wraps every argument
        # in a non-terminal `expr` row, which is not itself a token.
        at0 <- c(at0, i)
      }
    }
    data.frame(
      line = pd$line1[r],
      resignal = length(at0) == 1L && pd$token[at0] == "SYMBOL"
    )
  })
  res <- do.call(rbind, res)
  if (is.null(res)) empty else res
}

# Roster liveness: every exempt path must exist AND still contain >= 1 stop().
# A blind entry means the exemption has rotted (the file moved, or no longer
# stops) -- refuse, never pass.
.exempt_blind <- function(root) {
  blind <- character()
  for (p in .EXEMPT) {
    f <- file.path(root, p)
    if (!file.exists(f)) {
      blind <- c(blind, p)
      next
    }
    if (
      nrow(.stop_sites(paste(readLines(f, warn = FALSE), collapse = "\n"))) ==
        0L
    ) {
      blind <- c(blind, p)
    }
  }
  blind
}

# Scan R/ under root; return list(hits = "R/file.R:line", domain = stop sites).
.scan <- function(root) {
  rdir <- file.path(root, "R")
  if (!dir.exists(rdir)) {
    stop("check-error-discipline: no R/ directory under ", root)
  }
  files <- sort(list.files(rdir, pattern = "[.]R$", full.names = TRUE))
  out <- character()
  domain <- 0L
  for (f in files) {
    if (is.null(tryCatch(parse(f), error = function(e) NULL))) {
      stop("check-error-discipline: cannot parse ", f)
    }
    rel <- paste0("R/", basename(f))
    sites <- .stop_sites(paste(readLines(f, warn = FALSE), collapse = "\n"))
    domain <- domain + nrow(sites)
    if (!nrow(sites) || rel %in% .EXEMPT) {
      next
    }
    for (i in seq_len(nrow(sites))) {
      if (!sites$resignal[i]) {
        out <- c(out, sprintf("%s:%d", rel, sites$line[i]))
      }
    }
  }
  list(hits = out, domain = domain)
}

selftest <- function() {
  fix <- tempfile("errdisc-selftest-")
  dir.create(file.path(fix, "R"), recursive = TRUE)
  on.exit(unlink(fix, recursive = TRUE), add = TRUE)
  w <- function(name, lines) writeLines(lines, file.path(fix, "R", name))
  w(
    "red-surface.R",
    c(
      # 3 RED hits (not exempt)
      "f <- function(x, y) {",
      "  if (missing(x)) stop(\"a bare string error\")",
      "  if (bad(y)) stop(paste(\"value\", y, \"is wrong\"))",
      "  stop(x, \" and more\")",
      "}"
    )
  )
  w("kernel-pipeline.R", "kp_g <- function() stop(\"exempt kernel fault\")")
  w("kernel-bridge.R", "kp_b <- function() stop(\"exempt\")")
  w("kernel-farm.R", "kp_f <- function() stop(\"exempt\")")
  w("kernel-parse.R", "kp_r <- function() stop(\"exempt\")")
  w(
    "ffi-probes.R",
    c(
      # resignal CLEAN + one RED
      ".check <- function(res) {",
      "  if (inherits(res, \"condition\")) stop(res)",
      "  stop(\"not a condition\")",
      "}"
    )
  )
  w(
    "clean.R",
    c(
      # all CLEAN
      "h <- function(x) {",
      "  stopifnot(is.numeric(x))", # a different symbol, not stop()
      "  note <- \"a string calling stop() is not a call\"",
      "  # a comment naming stop() is not a call either",
      "  note",
      "}"
    )
  )
  sc <- .scan(fix)
  defects <- character()
  expect <- function(cond, msg) if (!isTRUE(cond)) defects <- c(defects, msg)
  expect(
    identical(
      sc$hits,
      c(
        "R/red-surface.R:2",
        "R/red-surface.R:3",
        "R/red-surface.R:4",
        "R/ffi-probes.R:3"
      )
    ),
    paste0(
      "self-test: hits wrong (got: ",
      paste0(sc$hits, collapse = " | "),
      ")"
    )
  )
  expect(
    sc$domain == 8L,
    paste0("self-test: domain should be 8 stop sites (got ", sc$domain, ")")
  )
  expect(
    length(.exempt_blind(fix)) == 0L,
    "self-test: the exempt roster was judged blind on a live tree"
  )
  # a stale exemption (a kernel file with no stop) must redden
  w("kernel-farm.R", "kp_f <- function() 1")
  expect(
    identical(.exempt_blind(fix), "R/kernel-farm.R"),
    "self-test: a stale exemption (file with no stop) did not redden"
  )
  expect(
    length(.EXEMPT) >= 4L,
    paste0("self-test: exempt roster collapsed to ", length(.EXEMPT))
  )
  if (length(defects)) {
    for (dd in defects) {
      cat("ERRDISC SELF-TEST FAILED:", dd, "\n", sep = " ", file = stderr())
    }
    quit(status = 1L)
  }
  cat(
    "ERRDISC SELF-TEST OK (bare/multi-arg/paste stops fire; resignal, kernel",
    "exemption, stopifnot, string/comment clean; stale exemption reddens)\n"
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
blind <- .exempt_blind(root)
if (length(blind)) {
  cat(
    "error-discipline: exempt roster entr",
    if (length(blind) == 1L) "y is" else "ies are",
    " blind -- names no file or a file with no stop(), refusing to report",
    " clean (remove or re-anchor the stale line):\n",
    sep = "",
    file = stderr()
  )
  for (b in blind) {
    cat("  ", b, "\n", sep = "", file = stderr())
  }
  quit(status = 2L)
}
sc <- .scan(root)
if (length(sc$hits)) {
  cat(
    "error-discipline: ",
    length(sc$hits),
    " raw stop() call(s) outside the sanctioned forms (ARCHITECTURE 3.5 /",
    " CONTRIBUTING 7: use msuiter_abort(), or re-signal with stop(<condition>)):\n",
    sep = "",
    file = stderr()
  )
  for (h in sc$hits) {
    cat("  ", h, "\n", sep = "", file = stderr())
  }
  quit(status = 1L)
}
cat(
  "error-discipline: clean (",
  sc$domain,
  " stop() site(s); every non-exempt,",
  " non-re-signal call is msuiter_abort())\n",
  sep = ""
)
