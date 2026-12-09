# compat-matrix.R -- the reverse-dependency compatibility matrix face
# (ARCHITECTURE 3.4 / A17 engine governance).
#
# Five public surfaces promise a "monthly reverse-dependency compatibility
# matrix job over the certified engines" (CONTRIBUTING 3.4, extending.Rmd 8,
# architecture.qmd 3.4, and the two review records that adjudicated A17),
# but no workflow implemented it. This is that face: it reads the MEASURED
# CRAN reverse-dependency set for msuiter -- from a banked JSON
# (--revdeps-json, a byte-true capture of the crandb endpoint) or live
# (--live) -- and stays a no-op unless the set is non-empty.
#
# Activation is a controller decision taken separately: this guard never
# installs a package and never fabricates a matrix. The dormant/armed
# verdicts ride stdout as proof lines, the same house shape as
# tools/site-deploy.R.
#
# Measured 2026-12-08 (lane probe): crandb /-/revdeps/msuiter answers `{}`
# and /msuiter answers 404 {"error":"not_found"} -- msuiter 0.1.0.9000 is
# unpublished, so the set is empty and the guard can only ever voice
# DORMANT today. The guard lines state the measured quantity, never a
# reason it did not measure.
#
# usage: Rscript tools/compat-matrix.R (--revdeps-json=<file> | --live)
args <- commandArgs(FALSE)
.has <- function(flag) any(grepl(paste0("^", flag), args))
.get <- function(pref, required = TRUE) {
  hit <- which(grepl(paste0("^", pref), args))
  if (!length(hit)) {
    if (required) {
      stop("missing required argument ", pref, "<value>")
    }
    return("")
  }
  sub(pref, "", args[hit[1L]])
}

# The revdeps response is one JSON object keyed by package name whose values
# are flat string arrays under these dependency fields. The roster is every
# quoted string that is neither the leading key nor a field label.
.cm_labels <- c("Imports", "Depends", "Suggests", "LinkingTo", "Enhances")

# classify a measured body -> list(ok=TRUE, roster=chr) or
# list(ok=FALSE, why=chr). Pure; the selftest drives it directly.
.cm_classify <- function(body) {
  t <- gsub("[[:space:]]", "", paste0(body, collapse = ""))
  if (!nzchar(t)) {
    return(list(ok = FALSE, why = "empty body"))
  }
  if (!substr(t, 1L, 1L) %in% c("{", "[")) {
    return(list(ok = FALSE, why = "not a JSON object"))
  }
  if (identical(t, "{}")) {
    return(list(ok = TRUE, roster = character(0)))
  }
  q <- strsplit(t, '"', fixed = TRUE)[[1L]]
  q <- q[c(FALSE, TRUE)] # the quoted strings, in order
  roster <- q[-1L] # drop the leading package key
  roster <- roster[!(roster %in% .cm_labels)]
  roster <- roster[nzchar(roster)]
  list(ok = TRUE, roster = unique(roster))
}

.cm_voice_dormant <- function(src) {
  cat(paste0(
    "COMPAT-MATRIX DORMANT: reverse-dependency set empty (",
    src,
    ") -- staying no-op, no matrix fabricated, ",
    "no package installed\n"
  ))
  quit(status = 0L)
}

.cm_voice_unmeasured <- function(rc) {
  cat(paste0(
    "COMPAT-MATRIX DORMANT: reverse-dependency set unmeasured ",
    "(live rc=",
    rc,
    ") -- staying no-op, no matrix fabricated, ",
    "no package installed\n"
  ))
  quit(status = 0L)
}

.cm_voice_armed <- function(roster, src) {
  shown <- if (length(roster) > 20L) {
    paste0(paste(roster[seq_len(20L)], collapse = ", "), ", ...")
  } else {
    paste(roster, collapse = ", ")
  }
  cat(paste0(
    "COMPAT-MATRIX ARMED: ",
    length(roster),
    " reverse ",
    if (length(roster) == 1L) "dependency" else "dependencies",
    " measured (",
    src,
    "): ",
    shown,
    " -- per-package install+check deferred to controller ",
    "dispatch (no package installed)\n"
  ))
  quit(status = 0L)
}

# ---- self-test: firing controls + the never-install source law ----------
selftest <- function() {
  ok <- TRUE
  say <- function(cond, what) {
    if (!isTRUE(cond)) {
      ok <<- FALSE
      cat("SELFTEST FAIL:", what, "\n")
    }
  }
  empty <- .cm_classify("{}")
  say(
    identical(empty$ok, TRUE) && length(empty$roster) == 0L,
    "the empty measured set must classify as an empty roster (DORMANT)"
  )
  syn <- .cm_classify(
    '{"msuiter":{"Imports":["engineA"],"Suggests":["engineB","engineC"]}}'
  )
  say(
    identical(syn$ok, TRUE) &&
      identical(sort(syn$roster), c("engineA", "engineB", "engineC")),
    "a synthetic set must classify as the three-name roster (ARMED)"
  )
  say(
    identical(.cm_classify("")$ok, FALSE) &&
      identical(.cm_classify("nope")$ok, FALSE),
    "an empty or non-JSON body must be refused (vacuity, not a green)"
  )
  # never-install source law: the guard must carry no install verb anywhere.
  a <- commandArgs(FALSE)
  h <- grep("^--file=", a, value = TRUE)
  say(length(h) == 1L, "the guard must be invoked via Rscript --file=")
  if (length(h) == 1L) {
    body <- paste(
      readLines(sub("^--file=", "", h[1L]), warn = FALSE),
      collapse = "\n"
    )
    # built from parts so the verb literals never appear in this source
    # (else the source law would flag its own instrument)
    D <- "::"
    verbs <- c(
      paste0("install", ".packages"),
      paste0("pak", D),
      paste0("devtools", D),
      paste0("remotes", D),
      paste0("Bioc", "Manager")
    )
    hits <- verbs[vapply(
      verbs,
      function(v) grepl(v, body, fixed = TRUE),
      logical(1L)
    )]
    say(
      length(hits) == 0L,
      paste(
        "the guard must never install a package; found:",
        paste(hits, collapse = " ")
      )
    )
  }
  if (!ok) {
    cat("COMPAT-MATRIX SELF-TEST FAILED\n")
    quit(status = 2L)
  }
  cat(
    "COMPAT-MATRIX SELF-TEST OK (empty set -> DORMANT; synthetic set -> ",
    "ARMED; bad bodies refused; no install verb in the guard)\n",
    sep = ""
  )
  quit(status = 0L)
}

if (.has("--selftest")) {
  selftest()
}

if (.has("--revdeps-json=") == .has("--live")) {
  cat(
    "COMPAT-MATRIX ABORTED: no reverse-dependency state supplied (pass ",
    "exactly one of --revdeps-json=<file> or --live)\n",
    sep = ""
  )
  quit(status = 2L)
}

if (.has("--revdeps-json=")) {
  pj <- .get("--revdeps-json=")
  if (!file.exists(pj)) {
    cat(
      "COMPAT-MATRIX ABORTED: reverse-dependency state file unreadable:",
      pj,
      "\n"
    )
    quit(status = 2L)
  }
  body <- paste(readLines(pj, warn = FALSE), collapse = "")
  src <- paste0("banked ", pj)
} else {
  r <- suppressWarnings(system2(
    "curl",
    c("-sS", "--max-time", "60", "https://crandb.r-pkg.org/-/revdeps/msuiter"),
    stdout = TRUE,
    stderr = TRUE
  ))
  st <- attr(r, "status")
  if (is.null(st)) {
    st <- 0L
  }
  if (st != 0L) {
    .cm_voice_unmeasured(as.integer(st))
  }
  body <- paste0(as.character(r), collapse = "")
  src <- "live"
}

cl <- .cm_classify(body)
if (!cl$ok) {
  cat(
    "COMPAT-MATRIX ABORTED: measured state unparseable (",
    cl$why,
    ") -- the guard refuses to read a matrix out of noise\n",
    sep = ""
  )
  quit(status = 2L)
}
if (length(cl$roster) == 0L) {
  .cm_voice_dormant(src)
}
.cm_voice_armed(cl$roster, src)
