# test-docs-readme-quickstart.R: README quickstart executable-promise law.
# The README quickstart chunk (plants a truth with ms_simulate, then walks
# simulate -> extract -> compare -> fit) is the first code a reader copies.
# This law parses the README fences through the tour-face chunk reader,
# evaluates ONLY that quickstart chunk in-process over the msuiter namespace,
# and pins the shape of what it returns. A share-scale exposures_ref fed to
# the Jiang activity protocol drives scaled_manhattan to ~20000, so the
# sane-bound assertions redden on that regression.
# <!-- census-exempt tokens: 5 -- the loose 0.5 cosine floor was replaced by the Hungarian-matched diagonal and exposure-share agreement gates, retiring this baseline digit-run token. -->

.rq_tool <- function() {
  if (is.na(.ms_root)) {
    skip("repository checkout not locatable (R CMD check context)")
  }
  f <- .ms_src("tools/tour-face.R")
  if (is.na(f) || !file.exists(f)) {
    stop("tools/tour-face.R missing (README quickstart law)")
  }
  f
}

.rq_env <- function() {
  f <- .rq_tool()
  e <- new.env(parent = globalenv())
  Sys.setenv(MSUITER_TOOL_NO_MAIN = "1")
  on.exit(Sys.unsetenv("MSUITER_TOOL_NO_MAIN"), add = TRUE)
  source(f, local = e)
  if (!exists("tf_chunks", envir = e, inherits = FALSE)) {
    stop("tour-face lost its callable face: tf_chunks")
  }
  e
}

.rq_page <- function() {
  if (is.na(.ms_root)) {
    skip("repository checkout not locatable (R CMD check context)")
  }
  f <- file.path(.ms_root, "README.md")
  if (!file.exists(f)) {
    stop("README.md missing from the checkout")
  }
  f
}

.rq_need_knitr <- function() {
  if (!requireNamespace("knitr", quietly = TRUE)) {
    skip("knitr unavailable for in-process chunk evaluation")
  }
}

# tf_chunks expects ```{r} fences; the README uses plain ```r fences, so the
# conversion happens on a temp copy before parsing.
.rq_chunks <- function(e, page) {
  lines <- readLines(page, warn = FALSE)
  lines <- sub("^```r[[:space:]]*$", "```{r}", lines)
  tmp <- tempfile(fileext = ".md")
  on.exit(unlink(tmp), add = TRUE)
  writeLines(lines, tmp)
  e$tf_chunks(tmp)
}

# Evaluate only the quickstart chunk (the one that calls ms_simulate) into a
# fresh env whose parent is the msuiter namespace.
.rq_eval <- function(e, page) {
  chunks <- .rq_chunks(e, page)
  i <- which(vapply(
    chunks$body,
    function(b) any(grepl("ms_simulate", b, fixed = TRUE)),
    logical(1)
  ))
  if (length(i) != 1L) {
    stop(
      "expected exactly one README chunk containing ms_simulate; got ",
      length(i)
    )
  }
  env <- new.env(parent = asNamespace("msuiter"))
  eval(parse(text = chunks$body[[i]]), envir = env)
  list(chunks = chunks, env = env)
}

.rq_state <- new.env()

.rq_run <- function() {
  if (exists("res", envir = .rq_state, inherits = FALSE)) {
    return(get("res", envir = .rq_state))
  }
  res <- .rq_eval(.rq_env(), .rq_page())
  assign("res", res, envir = .rq_state)
  res
}

test_that("README quickstart evaluates and its round trip is sane", {
  .rq_need_knitr()
  st <- .rq_run()
  env <- st$env
  expect_is_ms(env$sim, "MsCatalog")
  expect_is_ms(env$ext, "MsSignature")
  expect_is_ms(env$cmp, "MsComparison")
  expect_is_ms(env$fit, "MsFit")
  cos <- env$cmp@metrics$cosine
  expect_true(!anyNA(cos))
  # the extracted signatures recover the planted truth: the Hungarian protocol
  # at its most permissive threshold matches every estimated signature to the
  # distinct reference signature it was planted from, with diagonal cosine
  # near one (the quickstart plants a grouped 0.8/0.1/0.1 exposure pattern,
  # the same design as the Get started vignette)
  cls <- attr(env$cmp@hungarian, "classes")
  cls_min <- cls[cls$tau == min(cls$tau), ]
  matched <- cls_min[cls_min$estimated_class == "matched", ]
  expect_identical(nrow(matched), 3L)
  expect_identical(length(unique(matched$reference_index)), 3L)
  diag_cos <- cos[cbind(matched$estimate_index, matched$reference_index)]
  expect_gte(min(diag_cos), 0.95)
  # the NNLS fit recovers the planted exposure shares sample by sample
  expect_identical(dimnames(env$fit@exposures)[[2]], colnames(env$E))
  expect_identical(dimnames(env$fit@exposures)[[1]], colnames(env$S))
  shares <- sweep(env$fit@exposures, 2L, colSums(env$fit@exposures), "/")
  expect_lt(max(abs(shares - env$E)), 0.05)
  expect_true("jiang" %in% env$cmp@meta$protocol)
  expect_equal(env$cmp@meta$null_n_draws, 500)
  expect_true(is.finite(env$cmp@jiang$scaled_manhattan))
  expect_lt(env$cmp@jiang$scaled_manhattan, 10)
  expect_true(is.finite(env$cmp@jiang$combined_score))
  expect_identical(dim(env$fit@exposures), c(3L, 24L))
  expect_true(all(is.finite(env$fit@exposures)))
  cat(
    "README-QUICKSTART CENSUS: cosine-min=",
    round(min(cos), 3),
    " matched-diagonal-min=",
    round(min(diag_cos), 4),
    " share-maxdiff=",
    round(max(abs(shares - env$E)), 4),
    " scaled-manhattan=",
    round(env$cmp@jiang$scaled_manhattan, 3),
    "\n",
    sep = ""
  )
})

test_that("README quickstart chunk is unique and the fences survive", {
  .rq_need_knitr()
  e <- .rq_env()
  chunks <- .rq_chunks(e, .rq_page())
  expect_gt(nrow(chunks), 0L)
  expect_identical(
    sum(vapply(
      chunks$body,
      function(b) any(grepl("ms_simulate", b, fixed = TRUE)),
      logical(1)
    )),
    1L
  )
})

test_that("a share-scale exposures_ref in the quickstart reddens the Jiang bound", {
  .rq_need_knitr()
  e <- .rq_env()
  lines <- readLines(.rq_page(), warn = FALSE)
  hit <- grep("exposures_ref = E * 2000", lines, fixed = TRUE)
  expect_length(hit, 1L)
  bad <- lines
  bad[hit] <- sub(
    "exposures_ref = E * 2000",
    "exposures_ref = E",
    bad[hit],
    fixed = TRUE
  )
  tmp <- tempfile(fileext = ".md")
  on.exit(unlink(tmp), add = TRUE)
  writeLines(bad, tmp)
  res <- tryCatch(
    {
      env <- new.env(parent = asNamespace("msuiter"))
      chunks <- .rq_chunks(e, tmp)
      i <- which(vapply(
        chunks$body,
        function(b) any(grepl("ms_simulate", b, fixed = TRUE)),
        logical(1)
      ))
      expect_length(i, 1L)
      eval(parse(text = chunks$body[[i]]), envir = env)
      env
    },
    error = function(err) err
  )
  if (inherits(res, "error")) {
    expect_true(grepl("count-scale", conditionMessage(res), fixed = TRUE))
  } else {
    expect_gt(res$cmp@jiang$scaled_manhattan, 100)
  }
})
