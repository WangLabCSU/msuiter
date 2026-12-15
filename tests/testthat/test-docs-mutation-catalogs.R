# test-docs-mutation-catalogs.R: C1 cold-start mutation-catalogs guide law.
# vignettes/mutation-catalogs.Rmd builds a miniature 2bit genome inline and
# tallies its six declared records. Two root causes once zeroed the page: the
# packer used a non-2bit code table (A=0,C=1,G=2,T=3 instead of T=0,C=1,A=2,G=3)
# and the fixture did not carry the declared reference alleles at the named
# positions. This law evaluates the page's own chunks in-process over the
# msuiter namespace, independently decodes the written 2bit bytes, and pins
# the non-zero catalog, its channel rows, and the DBS/stratify faces. A reverted
# packer or mismatched fixture reddens (firing controls below).

# --- instrument access (fail-closed) ----------------------------------------------

.mc_tool <- function() {
  if (is.na(.ms_root)) {
    skip("repository checkout not locatable (R CMD check context)")
  }
  f <- .ms_src("tools/tour-face.R")
  if (is.na(f) || !file.exists(f)) {
    stop("tools/tour-face.R missing (C1 test instrument)")
  }
  f
}

.mc_env <- function() {
  f <- .mc_tool()
  e <- new.env(parent = globalenv())
  Sys.setenv(MSUITER_TOOL_NO_MAIN = "1")
  on.exit(Sys.unsetenv("MSUITER_TOOL_NO_MAIN"), add = TRUE)
  source(f, local = e)
  for (n in c("tf_chunks", "tf_read2bit", "tf_unpack")) {
    if (!exists(n, envir = e, inherits = FALSE)) {
      stop("tour-face lost its callable face: ", n)
    }
  }
  e
}

.mc_page <- function() {
  if (is.na(.ms_root)) {
    skip("repository checkout not locatable (R CMD check context)")
  }
  f <- file.path(.ms_root, "vignettes", "mutation-catalogs.Rmd")
  if (!file.exists(f)) {
    stop("vignettes/mutation-catalogs.Rmd missing from the checkout")
  }
  f
}

.mc_need_knitr <- function() {
  if (!requireNamespace("knitr", quietly = TRUE)) {
    skip("knitr unavailable for in-process chunk evaluation")
  }
}

# Evaluate every eval R chunk except setup (setup only loads the package) into a
# fresh env whose parent is the msuiter namespace.
.mc_eval <- function(e, page) {
  chunks <- e$tf_chunks(page)
  env <- new.env(parent = asNamespace("msuiter"))
  for (i in seq_len(nrow(chunks))) {
    if (
      chunks$lang[i] != "r" ||
        !chunks$eval[i] ||
        chunks$name[i] == "setup"
    ) {
      next
    }
    eval(parse(text = chunks$body[[i]]), envir = env)
  }
  list(chunks = chunks, env = env)
}

.mc_need_chunks <- function(chunks) {
  need <- c("genome", "variants", "inspect", "modes", "stratify")
  miss <- setdiff(need, chunks$name)
  if (length(miss)) {
    stop("vignette chunk(s) missing: ", paste(miss, collapse = ", "))
  }
}

# Independent fixture decode via the tour tool's reader/unpacker.
.mc_decode_genome <- function(e, path) {
  g <- e$tf_read2bit(path)
  if (
    !identical(g$magic, "0x1A412743") ||
      !identical(g$index$name, c("chr1", "chr2"))
  ) {
    stop("fixture 2bit header/index unexpected")
  }
  out <- list()
  for (k in seq_len(g$nrec)) {
    sz <- e$.tf_read2bit_int(g$rec_bytes[[k]], 0L)
    dna <- tail(g$rec_bytes[[k]], (sz + 3L) %/% 4L)
    out[[g$index$name[k]]] <- e$tf_unpack(dna, sz)
  }
  out
}

# --- green halves -------------------------------------------------------------------

test_that("C1 the guide's cold-start tally is non-zero and matches the declared records", {
  .mc_need_knitr()
  e <- .mc_env()
  page <- .mc_page()
  st <- .mc_eval(e, page)
  .mc_need_chunks(st$chunks)
  env <- st$env
  on.exit(unlink(env$genome), add = TRUE)
  cat96 <- env$cat96
  expect_is_ms(cat96, "MsCatalog")
  cnt <- cat96@counts
  expect_identical(dim(cnt), c(96L, 3L))
  expect_identical(colnames(cnt), c("S1", "S2", "S3"))
  expect_identical(cat96@channels$name, "SBS96")
  expect_identical(length(cat96@channels$labels), 96L)
  expect_identical(sum(cnt), 6L)
  expect_identical(cat96@provenance$n_skipped, 0L)
  expect_identical(cat96@provenance$n_variants, 6L)
  expect_identical(cat96@provenance$caller, "catalogs-guide")
  expect_identical(cat96@provenance$matched_normal, "none")
  expect_identical(cat96@provenance$genome, "GRCh38")
  expect_identical(cat96@provenance$mode, "SBS96")
  want <- matrix(
    0L,
    nrow = 5L,
    ncol = 3L,
    dimnames = list(
      c("A[C>A]A", "A[C>T]A", "C[T>A]C", "C[T>C]C", "T[C>A]T"),
      c("S1", "S2", "S3")
    )
  )
  want["A[C>A]A", ] <- c(1L, 0L, 0L)
  want["A[C>T]A", ] <- c(1L, 1L, 0L)
  want["C[T>A]C", ] <- c(0L, 1L, 0L)
  want["C[T>C]C", ] <- c(0L, 0L, 1L)
  want["T[C>A]T", ] <- c(0L, 0L, 1L)
  expect_identical(cnt[rownames(want), , drop = FALSE], want)
  # DBS face and stratification also built by the page
  expect_identical(env$cat78@channels$name, "DBS78")
  expect_identical(dim(env$cat78@counts), c(78L, 3L))
  expect_is_ms(env$strat, "MsStratification")
})

test_that("C1 the written 2bit carries the declared ref alleles and true 2bit packing", {
  .mc_need_knitr()
  e <- .mc_env()
  st <- .mc_eval(e, .mc_page())
  .mc_need_chunks(st$chunks)
  env <- st$env
  on.exit(unlink(env$genome), add = TRUE)
  # packer convention: c(A=2, C=1, A=2, C=1) -> 0x99 (T=0 C=1 A=2 G=3, high bits)
  expect_identical(env$.pack_bases(c(2L, 1L, 2L, 1L)), as.raw(0x99))
  expect_identical(env$.pack_bases(c(3L, 1L, 3L, 1L)), as.raw(0xDD))
  bases <- .mc_decode_genome(e, env$genome)
  expect_identical(length(bases$chr1), 64L)
  expect_identical(length(bases$chr2), 40L)
  expect_identical(bases$chr1[c(12L, 22L, 14L, 50L)], c("C", "C", "C", "G"))
  expect_identical(bases$chr2[c(9L, 31L)], c("T", "T"))
  # surrounding trinucleotides expected by the SBS rows
  expect_identical(paste0(bases$chr1[c(11L:13L)], collapse = ""), "ACA")
  expect_identical(paste0(bases$chr1[c(21L:23L)], collapse = ""), "ACA")
  expect_identical(paste0(bases$chr1[c(13L:15L)], collapse = ""), "ACA")
  expect_identical(paste0(bases$chr1[c(49L:51L)], collapse = ""), "AGA")
  expect_identical(paste0(bases$chr2[c(8L:10L)], collapse = ""), "CTC")
  expect_identical(paste0(bases$chr2[c(30L:32L)], collapse = ""), "CTC")
})

# --- red halves: firing controls -----------------------------------------------------

test_that("C1 a reverted packer code table zeroes the catalog (firing control)", {
  .mc_need_knitr()
  e <- .mc_env()
  # the pre-fix table A=0,C=1,G=2,T=3 mispacked every base
  bad_pack <- function(ints) {
    code <- c(A = 0L, C = 1L, G = 2L, T = 3L)
    bases <- code[match(ints, c(1L, 2L, 3L, 4L))]
    bases[is.na(bases)] <- 0L
    out <- raw((length(bases) + 3L) %/% 4L)
    acc <- 0L
    filled <- 0L
    k <- 0L
    for (b in bases) {
      acc <- bitwOr(bitwShiftL(acc, 2L), b)
      filled <- filled + 1L
      if (filled == 4L) {
        k <- k + 1L
        out[k] <- as.raw(acc)
        acc <- 0L
        filled <- 0L
      }
    }
    if (filled > 0L) {
      out[k + 1L] <- as.raw(bitwShiftL(acc, 2L * (4L - filled)))
    }
    out
  }
  expect_false(identical(bad_pack(c(2L, 1L, 2L, 1L)), as.raw(0x99)))
  env <- new.env(parent = asNamespace("msuiter"))
  env$.u32le <- function(x) {
    writeBin(as.integer(x), raw(), size = 4L, endian = "little")
  }
  env$.pack_bases <- bad_pack
  # pull only the .write_2bit function body from the page, then tally
  st <- .mc_eval(e, .mc_page())
  bad_src <- paste(
    st$chunks$body[[which(st$chunks$name == "genome")]],
    collapse = "\n"
  )
  bad_src <- sub(
    "\\.pack_bases <- function\\(bases\\).*?\\n\\}",
    "",
    bad_src
  )
  bad_src <- sub(
    "\\.u32le <- function\\(x\\)[^\n]*",
    "",
    bad_src
  )
  eval(parse(text = bad_src), envir = env)
  tab <- st$env$tab
  v <- ms_variants(tab, "GRCh38", caller = "x", matched_normal = "none")
  bad_cat <- ms_tally(v, env$genome, mode = "SBS96")
  expect_lt(sum(bad_cat@counts), 6L)
  expect_gt(bad_cat@provenance$n_skipped, 0L)
})

test_that("C1 removing the fixture ref corrections mismatches records (firing control)", {
  .mc_need_knitr()
  e <- .mc_env()
  st <- .mc_eval(e, .mc_page())
  env <- new.env(parent = asNamespace("msuiter"))
  bad_src <- paste(
    st$chunks$body[[which(st$chunks$name == "genome")]],
    collapse = "\n"
  )
  bad_src <- sub(
    "chr1 <- rep\\(c\\(2L, 1L\\), 32L\\); chr1\\[50L\\] <- 3L",
    "chr1 <- rep(c(2L, 1L), 32L)",
    bad_src
  )
  bad_src <- sub(
    "chr2 <- rep\\(c\\(3L, 1L\\), 20L\\); chr2\\[c\\(9L, 31L\\)\\] <- 0L",
    "chr2 <- rep(c(3L, 1L), 20L)",
    bad_src
  )
  eval(parse(text = bad_src), envir = env)
  tab <- st$env$tab
  v <- ms_variants(tab, "GRCh38", caller = "x", matched_normal = "none")
  bad_cat <- ms_tally(v, env$genome, mode = "SBS96")
  expect_lt(sum(bad_cat@counts), 6)
  expect_gt(bad_cat@provenance$n_skipped, 0L)
})
