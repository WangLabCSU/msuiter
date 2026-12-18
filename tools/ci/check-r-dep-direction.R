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

# Sections every other section may call without a whitelist entry, exactly as
# architecture.qmd 3.1 states: the caller's own section, `classes` (the S7
# class definitions -- the single source of truth), `ffi` (the FFI wrappers)
# and `extendr` (the rextendr-generated surface).
.ALLOWED <- c("classes", "ffi", "extendr")

# The explicit whitelist: every remaining cross-section edge, as an exact
# from|to|function triple. Growth is a visible, reviewable edit -- never a
# silent widening of the matcher. A triple that no longer matches a live call
# (or that only survives because the function is now also defined in the
# caller's own section) is STALE and reddens: the roster is kept honest.
.AS_WL <- function(chr) {
  p <- strsplit(chr, "|", fixed = TRUE)
  data.frame(
    from = vapply(p, `[`, "", 1L),
    to = vapply(p, `[`, "", 2L),
    fn = vapply(p, `[`, "", 3L),
    stringsAsFactors = FALSE
  )
}
.WLRAW <- c(
  "calibrate|fit|.ms_fit_bootstrap_rust",
  "calibrate|fit|.ms_fit_gate_boot",
  "calibrate|fit|.ms_fit_gate_nb_size",
  "calibrate|fit|.ms_fit_prepare_dictionary",
  "calibrate|fit|.ms_fit_resolve_nb_size",
  "calibrate|fit|.ms_fit_rust",
  "calibrate|rng|.ms_rng_pin_default",
  "calibrate|rng|.ms_rng_restore",
  "calibrate|rng|.ms_rng_snapshot",
  "catalog|fit|.ms_fit_sha256",
  "catalog|refdb|ms_refdb_manifest",
  "engines|extract|.ms_extract_rust",
  "extract|engines|match_ms_engine",
  "extract|kselect|.ms_k_arbitrate",
  "extract|kselect|.ms_k_evidence_frame",
  "io|fit|.ms_fit_sha256",
  "kselect|extract|.ms_pipeline_check_scalar",
  "kselect|extract|.ms_pipeline_rust",
  "ms|engines|match_ms_engine",
  "ms|engines|ms_ard",
  "ms|engines|ms_nmf",
  "ms|engines|ms_sparse",
  "ms|fit|.ms_fit_sha256",
  "ms|io|.ms_io_channel_tables",
  "ms|refdb|ms_refdb_bundled",
  "ms|refdb|ms_refdb_manifest",
  "ms|rng|.ms_rng_pin_default",
  "ms|rng|.ms_rng_restore",
  "ms|rng|.ms_rng_snapshot",
  "ms|viz|.ms_viz_require_ggplot",
  "ms|viz|.ms_viz_theme",
  "refdb|catalog|.ms_cc_sha256_raw",
  "refdb|fit|.ms_fit_sha256",
  "sitrep|refdb|ms_refdb_manifest",
  "treatment|fit|.ms_fit_gate_boot",
  "treatment|fit|.ms_fit_sha256",
  "treatment|refdb|ms_refdb_bundled",
  "viz|ms|.ms_null_emp_pvalue",
  "viz|ms|.ms_null_emp_pvalue_conditional"
)
.WHITELIST <- .AS_WL(.WLRAW)

# Section membership: the file-name prefix, per architecture.qmd 3.1 (flat
# prefixed naming <section>-<topic>.R). A file with no '-' (e.g. stratify.R,
# extract.R, fit.R, sitrep.R, refdb.R, zzz.R) is its own section by stem.
.section_of <- function(rel) sub("-.*$", "", sub("\\..*$", "", rel))

# Every top-level `name <- function(...)` (or `name = function(...)`) in the
# tree, mapped to the set of sections that define it. Also returns the census
# domain so a vacuous walk (nothing found) can be refused.
.r_universe <- function(root) {
  rdir <- file.path(root, "R")
  if (!dir.exists(rdir)) {
    stop("check-r-dep-direction: no R/ directory under ", root)
  }
  files <- sort(list.files(rdir, pattern = "[.]R$", full.names = TRUE))
  defs <- list()
  n_def <- 0L
  for (f in files) {
    rel <- paste0("R/", basename(f))
    sec <- .section_of(basename(f))
    ex <- tryCatch(parse(f, keep.source = FALSE), error = function(e) NULL)
    if (is.null(ex)) {
      stop("check-r-dep-direction: cannot parse ", rel)
    }
    for (e in as.list(ex)) {
      if (!is.call(e) || length(e) != 3L) {
        next
      }
      op <- as.character(e[[1L]])
      if (!(identical(op, "<-") || identical(op, "="))) {
        next
      }
      if (!is.name(e[[2L]])) {
        next
      }
      rhs <- e[[3L]]
      if (!is.call(rhs) || !identical(rhs[[1L]], as.name("function"))) {
        next
      }
      nm <- as.character(e[[2L]])
      defs[[nm]] <- unique(c(defs[[nm]], sec))
      n_def <- n_def + 1L
    }
  }
  list(files = files, defs = defs, n_def = n_def)
}

# Every cross-section call edge: (from, to, fn, line). A call whose target is
# defined in the caller's own section is not an edge; a call to an undefined
# name is not an edge.
.r_edges <- function(root) {
  u <- .r_universe(root)
  rows <- list()
  for (f in u$files) {
    rel <- paste0("R/", basename(f))
    sec <- .section_of(basename(f))
    pd <- tryCatch(
      utils::getParseData(parse(f, keep.source = TRUE)),
      error = function(e) NULL
    )
    if (is.null(pd)) {
      next
    }
    cc <- pd[pd$token == "SYMBOL_FUNCTION_CALL" & !is.na(pd$text), ]
    if (!nrow(cc)) {
      next
    }
    # qualified calls (a::b) are not section edges: the caller names the owner.
    qp <- unique(pd$parent[pd$token %in% c("NS_GET", "NS_GET_INT")])
    for (r in seq_len(nrow(cc))) {
      if (cc$parent[r] %in% qp) {
        next
      }
      nm <- cc$text[r]
      tos <- u$defs[[nm]]
      if (is.null(tos)) {
        next
      }
      for (to in tos) {
        if (!identical(to, sec)) {
          rows[[length(rows) + 1L]] <- data.frame(
            from = sec,
            to = to,
            fn = nm,
            loc = sprintf("%s:%d", rel, cc$line1[r]),
            stringsAsFactors = FALSE
          )
        }
      }
    }
  }
  if (!length(rows)) {
    return(data.frame(
      from = character(),
      to = character(),
      fn = character(),
      loc = character(),
      stringsAsFactors = FALSE
    ))
  }
  unique(do.call(rbind, rows))
}

# Classify: allowed = own section / classes / ffi / extendr / whitelisted.
.r_classify <- function(root, wl = .WHITELIST) {
  ed <- .r_edges(root)
  bad <- ed[!(ed$to %in% .ALLOWED), , drop = FALSE]
  if (nrow(bad)) {
    key_e <- paste(bad$from, bad$to, bad$fn, sep = "|")
    key_w <- paste(wl$from, wl$to, wl$fn, sep = "|")
    bad <- bad[!(key_e %in% key_w), , drop = FALSE]
  }
  # stale whitelist rows: no live edge matches, or the row is redundant
  # (to is a blanket-allowed section, or from == to).
  key_e_all <- paste(ed$from, ed$to, ed$fn, sep = "|")
  key_w <- paste(wl$from, wl$to, wl$fn, sep = "|")
  stale <- wl[
    !(key_w %in% key_e_all) | wl$to %in% .ALLOWED | wl$from == wl$to,
    ,
    drop = FALSE
  ]
  list(hits = bad, stale = stale, edges = ed)
}

selftest <- function() {
  fix <- tempfile("rdep-selftest-")
  dir.create(file.path(fix, "R"), recursive = TRUE)
  on.exit(unlink(fix, recursive = TRUE), add = TRUE)
  w <- function(name, lines) writeLines(lines, file.path(fix, "R", name))
  # kernels: two sections with a defined helper, plus the blanket-allowed ones
  w(
    "foo-CORE.R",
    c(
      "foo_helper <- function(x) x + 1L",
      "foo_leaf <- function(x) x"
    )
  )
  w(
    "bar-CORE.R",
    c(
      "bar_uses_own <- function(x) bar_local(x)",
      "bar_local <- function(x) x",
      "bar_ok_classes <- function(x) cls_make(x)",
      "bar_ok_ffi <- function(x) ffi_call(x)",
      "bar_ok_ext <- function(x) ext_call(x)",
      "bar_ok_wl <- function(x) foo_helper(x)", # whitelisted below
      "bar_ok_ext_name <- function(x) stats::median(x)", # qualified -> not an edge
      "bar_ok_undef <- function(x) some_external_cradle(x)", # undefined -> no edge
      "bar_bad <- function(x) foo_leaf(x)" # RED: not whitelisted
    )
  )
  w("classes-X.R", "cls_make <- function(x) x")
  w("ffi-X.R", "ffi_call <- function(x) x")
  w("extendr-X.R", "ext_call <- function(x) x")
  w(
    "vlite.R",
    c(
      # no '-' -> own section 'vlite'; a string naming foo_leaf
      "vlite_note <- \"call foo_leaf(x) here\"",
      "# a comment naming foo_leaf(x) is not a call",
      "vlite_real <- function(x) x"
    )
  )
  wl <- .AS_WL("bar|foo|foo_helper")
  cl <- .r_classify(fix, wl)
  defects <- character()
  expect <- function(cond, msg) if (!isTRUE(cond)) defects <- c(defects, msg)

  expect(
    identical(cl$hits$loc, "R/bar-CORE.R:9"),
    paste0(
      "self-test: hits wrong (got: ",
      paste0(cl$hits$loc, collapse = " | "),
      ")"
    )
  )
  expect(
    nrow(cl$stale) == 0L,
    "self-test: a live whitelist row was judged stale"
  )
  expect(nrow(cl$edges) >= 2L, "self-test: edge domain collapsed")

  # a stale whitelist row must redden
  wl2 <- .AS_WL(c(
    "bar|foo|foo_helper",
    "bar|foo|does_not_exist",
    "bar|classes|cls_make"
  ))
  cl2 <- .r_classify(fix, wl2)
  st <- paste(cl2$stale$from, cl2$stale$to, cl2$stale$fn, sep = "|")
  expect(
    "bar|foo|does_not_exist" %in% st,
    "self-test: a nonexistent whitelist row did not redden as stale"
  )
  expect(
    "bar|classes|cls_make" %in% st,
    "self-test: a redundant (blanket-allowed) whitelist row did not redden"
  )

  expect(
    length(.WLRAW) >= 20L,
    paste0("self-test: whitelist collapsed to ", length(.WLRAW))
  )

  if (length(defects)) {
    for (dd in defects) {
      cat("RDEP SELF-TEST FAILED:", dd, "\n", sep = " ", file = stderr())
    }
    quit(status = 1L)
  }
  cat(
    "RDEP SELF-TEST OK (cross-section hit fires; own/classes/ffi/extendr/",
    "whitelisted/qualified/undefined/string & comment clean; stale row reddens)\n",
    sep = ""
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

u <- .r_universe(root)
if (u$n_def < 20L) {
  cat(
    "r-dep-direction: only ",
    u$n_def,
    " top-level definitions found -- the static walk is blind (no R/ section",
    " surface), refusing to report clean\n",
    sep = "",
    file = stderr()
  )
  quit(status = 2L)
}
cl <- .r_classify(root)
if (nrow(cl$stale)) {
  cat(
    "r-dep-direction: ",
    nrow(cl$stale),
    " stale whitelist row(s) -- no live cross-section edge matches (the edge",
    " vanished, the function moved into the caller's section, or the row is",
    " redundant); remove the row:\n",
    sep = "",
    file = stderr()
  )
  for (i in seq_len(nrow(cl$stale))) {
    cat(
      "  ",
      cl$stale$from[i],
      "|",
      cl$stale$to[i],
      "|",
      cl$stale$fn[i],
      "\n",
      sep = "",
      file = stderr()
    )
  }
  quit(status = 2L)
}
if (nrow(cl$hits)) {
  cat(
    "r-dep-direction: ",
    nrow(cl$hits),
    " cross-section call(s) outside the whitelist (ARCHITECTURE 3.1: a section",
    " may call only itself + classes/ + ffi/ + extendr/ + the whitelist):\n",
    sep = "",
    file = stderr()
  )
  for (i in seq_len(nrow(cl$hits))) {
    cat(
      "  ",
      cl$hits$loc[i],
      "  ",
      cl$hits$from[i],
      " -> ",
      cl$hits$to[i],
      "  (",
      cl$hits$fn[i],
      ")\n",
      sep = "",
      file = stderr()
    )
  }
  quit(status = 1L)
}
cat(
  "r-dep-direction: clean (",
  length(u$defs),
  " top-level fn(s); ",
  nrow(cl$edges),
  " cross-section edge(s), ",
  sum(!cl$edges$to %in% .ALLOWED),
  " whitelisted)\n",
  sep = ""
)
