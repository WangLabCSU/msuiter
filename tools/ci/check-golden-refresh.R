#!/usr/bin/env Rscript
# Golden-refresh gate (CONTRIBUTING section 5, "the team's iron law").
#
# Section 5 declares the law: "Any golden-fixture update (the bit-for-bit
# semantic goldens, the numerical-protocol goldens, the RNG golden, the channel
# reference files) must state the upstream reason in the corresponding devlog
# (paper/devlog-YYYY-MM-DD-<name>.qmd) -- the upstream version/commit/protocol
# change or the implementation-fix basis. A golden change without a reason is
# refused outright."
#
# The law was documentation only; nothing in CI read a change range and asked
# whether a golden moved without a stated reason. Three commits moved a golden
# with no devlog companion of any vintage (8b8f3de and 91d038c, the 2026-11-05
# kernel-geometry F1 re-bank; 3395d3c, the 2026-11-02 site-deploy pages), which
# is the measured incident that justifies an enforcing instrument (the same
# doc-only-law -> instrument promotion as the section 8 output-channel gate,
# PR #149 -> tools/ci/check-output-channel.R).
#
# The predicate is deliberately narrow and matches the law's own wording: a
# change range that touches at least one golden-roster path and touches NO
# devlog ("the corresponding devlog") is a VIOLATION, and every golden path in
# that range is reported. It does not attempt to match a golden's topic to a
# devlog's topic -- that would be fragile, and the law names only the presence
# of the reason, not a semantic correspondence.
#
# The unit is the change range, not the commit: a devlog may legitimately land
# in a sibling commit of the same PR (the paper/devlog-* corpus itself arrived
# in a separate commit, e9d3e5a). The range therefore defaults to the PR range
# base...HEAD, and a devlog anywhere in that range is the stated reason.
#
# The devlog conventions accepted are all three the repo has used:
#   paper/devlog-*.qmd              (live, since 2026-11-26, PR #135);
#   vignettes/articles/devlog-*.qmd (the corpus's earlier home, until that move);
#   docs/devlog/*.md                (the oldest home, until 2026-11-05).
# Over-accepting an old convention cannot create a false PASS on a live PR
# (whose only live convention is paper/); it only prevents a false RED on a
# backport or a rebased maintenance branch.
#
# Path-exact, never a text grep: golden membership is decided by the exact
# roster below (file entries matched whole, directory entries by prefix), and
# the roster is guarded by a liveness refusal -- if any roster entry matches no
# tracked file, the matcher is blind (a golden was renamed or moved) and the
# gate refuses to report clean, exit 2. A scanner without a firing positive
# control is vacuous and refused house-wide; --selftest is that control.
#
# usage: check-golden-refresh.R [--root=<dir>] [--base=<rev>] [--head=<rev>]
#                               [--range=<A...B>] [--selftest]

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

# The golden roster. A file entry is matched whole; a directory entry (trailing
# slash) is matched by prefix. An explicit, commented list, so its growth is a
# visible edit rather than a silent matcher widening -- and section 5's own
# enumeration (semantic goldens, numerical-protocol goldens, the RNG golden,
# the channel reference files) is the roster's spec.
.GOLDEN <- c(
  "R/sysdata.rda", # channel/registry semantic golden
  "inst/catalog-currency/catalog_registry.rds", # catalog-currency golden
  "inst/reference/refdb/refdb_manifest.rds", # refdb manifest numerical golden
  "tools/channel-reference/", # SBS96/SBS384/SBS1536 + DBS78 reference bits
  "tests/testthat/fixtures/", # in-test tally / geometry / deploy fixtures
  "src/rust/engine/src/rng.rs" # the SplitMix64/PCG64 RNG golden KAT
)
# The provenance note beside the reference files is documentation, not a golden;
# only the reference bits themselves are in scope.
.GOLDEN_EXCLUDE <- c("tools/channel-reference/README.md")

# All three devlog conventions the campaign has used (see header).
.DEVLOG_RE <- c(
  "^paper/devlog-.*[.]qmd$",
  "^vignettes/articles/devlog-.*[.]qmd$",
  "^docs/devlog/.*[.]md$"
)

.is_golden <- function(p) {
  for (g in .GOLDEN) {
    hit <- if (endsWith(g, "/")) startsWith(p, g) else identical(p, g)
    if (hit && p %in% .GOLDEN_EXCLUDE) {
      hit <- FALSE
    }
    if (hit) return(TRUE)
  }
  FALSE
}
.is_devlog <- function(p) any(vapply(.DEVLOG_RE, grepl, logical(1L), x = p))

# The whole predicate, pure over a character vector of changed paths. Returned
# with the golden set that was SEEN (non-vacuity is checked on `golden`, not on
# the empty `hits`) and the verdict, so the self-test can assert every branch.
.judge <- function(changed) {
  golden <- changed[vapply(changed, .is_golden, logical(1L))]
  devlogs <- changed[vapply(changed, .is_devlog, logical(1L))]
  if (length(golden) == 0L) {
    return(list(
      hits = character(),
      golden = golden,
      devlogs = devlogs,
      verdict = "no-golden"
    ))
  }
  if (length(devlogs) > 0L) {
    return(list(
      hits = character(),
      golden = golden,
      devlogs = devlogs,
      verdict = "reasoned"
    ))
  }
  list(
    hits = golden,
    golden = golden,
    devlogs = devlogs,
    verdict = "unreasoned"
  )
}

# --- git plumbing ---------------------------------------------------------

.git <- function(root, args) {
  out <- suppressWarnings(
    system2("git", c("-C", root, args), stdout = TRUE, stderr = FALSE)
  )
  st <- attr(out, "status")
  list(ok = is.null(st) || identical(as.integer(st), 0L), out = out)
}

.rev_ok <- function(root, rev) {
  r <- .git(
    root,
    c("rev-parse", "--verify", "--quiet", paste0(rev, "^{commit}"))
  )
  r$ok && length(r$out) >= 1L && nzchar(r$out[1L])
}

# Resolve the change range. Precedence: --range, then --base (default origin/main
# then main), with --head defaulting to HEAD. Two-dot base..head is normalised to
# the merge-base range so a branch that merged main is not misread.
.resolve_range <- function(root) {
  rng <- .kv("range", NA_character_)
  if (!is.na(rng)) {
    return(rng)
  }
  head <- .kv("head", "HEAD")
  base <- .kv("base", NA_character_)
  if (is.na(base)) {
    for (cand in c("origin/main", "main")) {
      if (.rev_ok(root, cand)) {
        base <- cand
        break
      }
    }
  }
  if (is.na(base) || !.rev_ok(root, base)) {
    return(NA_character_)
  }
  mb <- .git(root, c("merge-base", base, head))
  if (mb$ok && length(mb$out) >= 1L && nzchar(mb$out[1L])) {
    paste0(mb$out[1L], "..", head)
  } else {
    paste0(base, "..", head)
  }
}

.changed_paths <- function(root, range) {
  # Union of the net diff (merge-base..head) and every path any commit in the
  # range touched, so a golden added then reverted still counts as moved.
  a <- .git(root, c("diff", "--name-only", range, "--"))
  b <- .git(root, c("log", "--name-only", "--format=", range, "--"))
  if (!a$ok && !b$ok) {
    stop("check-golden-refresh: git range failed: ", range)
  }
  unique(c(a$out, b$out)[nzchar(c(a$out, b$out))])
}

# Roster liveness: every entry must match >= 1 tracked file. A blind entry means
# the golden the roster names is gone (renamed/moved) -- refuse, do not pass.
.roster_blind <- function(root) {
  ls <- .git(root, c("ls-files"))
  if (!ls$ok) {
    stop("check-golden-refresh: git ls-files failed")
  }
  files <- ls$out[nzchar(ls$out)]
  blind <- character()
  for (g in .GOLDEN) {
    m <- if (endsWith(g, "/")) startsWith(files, g) else files == g
    if (!any(m)) blind <- c(blind, g)
  }
  blind
}

# --- self-test (the firing positive control) ------------------------------

selftest <- function() {
  defects <- character()
  expect <- function(cond, msg) if (!isTRUE(cond)) defects <<- c(defects, msg)

  # RED 1: a single golden moved with no devlog anywhere in the range.
  j1 <- .judge(c("R/sysdata.rda", "R/foo.R"))
  expect(
    identical(j1$verdict, "unreasoned") &&
      length(j1$hits) == 1L &&
      identical(j1$hits[1L], "R/sysdata.rda"),
    paste0(
      "self-test: RED1 did not fire exactly once (got verdict=",
      j1$verdict,
      " hits=",
      paste0(j1$hits, collapse = "|"),
      ")"
    )
  )

  # RED 2: three golden classes at once (a fixture, a channel reference, the
  # in-source RNG golden) -- each roster form must be seen.
  j2 <- .judge(c(
    "tests/testthat/fixtures/kernel-geometry/f1/x.txt",
    "tools/channel-reference/SBS96.txt",
    "src/rust/engine/src/rng.rs"
  ))
  expect(
    identical(j2$verdict, "unreasoned") && length(j2$hits) == 3L,
    paste0(
      "self-test: RED2 did not fire on all three golden forms (got ",
      length(j2$hits),
      " hits)"
    )
  )

  # CLEAN 1 (non-vacuous): the golden IS seen, and the paper devlog is the
  # reason -- the fixture that fails the day a golden slips past the matcher.
  j3 <- .judge(c("R/sysdata.rda", "paper/devlog-2026-12-08-refresh.qmd"))
  expect(
    identical(j3$verdict, "reasoned") &&
      length(j3$golden) == 1L &&
      length(j3$hits) == 0L,
    "self-test: CLEAN1 (paper devlog) did not clear, or the golden went unseen"
  )

  # CLEAN 2: the old docs/devlog convention is accepted (no false RED on history).
  j4 <- .judge(c(
    "inst/reference/refdb/refdb_manifest.rds",
    "docs/devlog/2026-11-05-pcgg.rda.md"
  ))
  expect(
    identical(j4$verdict, "reasoned"),
    "self-test: CLEAN2 (docs/devlog convention) was refused"
  )

  # CLEAN 3: the vignettes convention is accepted.
  j5 <- .judge(c("R/sysdata.rda", "vignettes/articles/devlog-2026-11-20-x.qmd"))
  expect(
    identical(j5$verdict, "reasoned"),
    "self-test: CLEAN3 (vignettes convention) was refused"
  )

  # CLEAN 4: a range with no golden at all is clean (the ordinary PR).
  j6 <- .judge(c("R/foo.R", "src/rust/engine/src/engine.rs"))
  expect(
    identical(j6$verdict, "no-golden") && length(j6$golden) == 0L,
    "self-test: CLEAN4 (no golden) misclassified"
  )

  # The provenance README is documentation, not a golden: it must NOT fire ...
  j7 <- .judge("tools/channel-reference/README.md")
  expect(
    identical(j7$verdict, "no-golden"),
    "self-test: the channel-reference README was wrongly treated as a golden"
  )
  # ... but the reference BITS beside it must (no over-broad exclusion).
  j8 <- .judge("tools/channel-reference/DBS78.txt")
  expect(
    length(j8$golden) == 1L,
    "self-test: the channel reference bits went unseen"
  )

  # The roster itself must be non-empty (vacuity guard in-process).
  expect(
    length(.GOLDEN) >= 6L,
    paste0(
      "self-test: golden roster collapsed to ",
      length(.GOLDEN),
      " entries"
    )
  )

  if (length(defects)) {
    for (dd in defects) {
      cat("GOLDREFRESH SELF-TEST FAILED:", dd, "\n", sep = " ", file = stderr())
    }
    quit(status = 1L)
  }
  cat(
    "GOLDREFRESH SELF-TEST OK (RED fires on all three golden forms; paper/",
    "docs/vignettes devlogs and the README exclusion clean)\n",
    sep = ""
  )
  quit(status = 0L)
}

if ("--selftest" %in% .args) {
  selftest()
}

# --- main -----------------------------------------------------------------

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

blind <- tryCatch(.roster_blind(root), error = function(e) {
  cat(
    "golden-refresh: ",
    conditionMessage(e),
    " -- refusing to report clean\n",
    sep = "",
    file = stderr()
  )
  quit(status = 2L)
})
if (length(blind)) {
  cat(
    "golden-refresh: roster entr",
    if (length(blind) == 1L) "y matches" else "ies match",
    " no tracked file -- the matcher is blind, refusing to report clean:\n",
    sep = "",
    file = stderr()
  )
  for (b in blind) {
    cat("  ", b, "\n", sep = "", file = stderr())
  }
  quit(status = 2L)
}

range <- .resolve_range(root)
if (is.na(range)) {
  cat(
    "golden-refresh: cannot resolve a base revision (no --range/--base, and",
    " neither origin/main nor main resolves) -- refusing to report clean\n",
    sep = "",
    file = stderr()
  )
  quit(status = 2L)
}

changed <- tryCatch(.changed_paths(root, range), error = function(e) {
  cat("golden-refresh: ", conditionMessage(e), "\n", sep = "", file = stderr())
  quit(status = 2L)
})
j <- .judge(changed)

if (length(j$hits)) {
  cat(
    "golden-refresh: ",
    length(j$hits),
    " golden/fixture path(s) changed in ",
    range,
    " with no devlog reason (CONTRIBUTING section 5: a golden change without",
    " a stated reason is refused outright):\n",
    sep = "",
    file = stderr()
  )
  for (h in j$hits) {
    cat("  ", h, "\n", sep = "", file = stderr())
  }
  quit(status = 1L)
}

msg <- if (identical(j$verdict, "reasoned")) {
  sprintf(
    "golden-refresh: clean (%d golden path(s) changed in %s, each with a devlog reason)\n",
    length(j$golden),
    range
  )
} else {
  sprintf("golden-refresh: clean (no golden/fixture change in %s)\n", range)
}
cat(msg)
