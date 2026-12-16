# U-M4 remainder: ms_cluster_signatures() -- the signature clustering
# face (CAPABILITY-MATRIX L-F "signature clustering", first version).
#
# Anchors: the designed 4-signature fixture (two near-duplicates + two
# orthogonal), threshold monotonicity, medoid semantics, determinism
# under threshold, the audit-driven loop guard, and structured errors.

.ms_cl_labels <- function() msuiter:::.ms_io_channel_tables()$SBS96

.ms_cl_fixture <- function() {
  # Pure spike vectors: orthogonal supports give EXACT zeros (a 0.01
  # background made every pair weakly correlated and broke the
  # threshold-monotonicity design).
  mk <- function(idx) {
    v <- numeric(96)
    v[idx] <- 1
    v / sqrt(sum(v^2))
  }
  s1 <- mk(1:32)
  s2 <- mk(33:64)
  s3 <- mk(65:96)
  s1b <- s1 + 0.05 * s2
  s1b <- s1b / sqrt(sum(s1b^2))
  sigs <- cbind(s1, s2, s3, s1b)
  rownames(sigs) <- .ms_cl_labels()
  colnames(sigs) <- c("S1", "S2", "S3", "S1b")
  sigs
}

test_that("designed clusters form and the medoid is the central member", {
  sigs <- .ms_cl_fixture()
  r <- ms_cluster_signatures(sigs, threshold = 0.90)
  expect_named(r, c("signature", "cluster", "is_medoid", "cluster_size"))
  # S1 + S1b merge; the singletons stay separate.
  expect_identical(
    r$cluster[r$signature == "S1"],
    r$cluster[r$signature == "S1b"]
  )
  expect_false(r$cluster[r$signature == "S2"] == r$cluster[r$signature == "S1"])
  expect_false(r$cluster[r$signature == "S3"] == r$cluster[r$signature == "S1"])
  # Sizes: C1 = 2 (descending-size labels), C2 = C3 = 1.
  expect_identical(r$cluster_size, c(2L, 1L, 1L, 2L))
  # Medoids: one per cluster; the near-duplicate cluster's medoid is one
  # of its two members.
  expect_identical(sum(r$is_medoid), 3L)
  expect_true(r$is_medoid[r$signature == "S2"])
  expect_true(r$is_medoid[r$signature == "S3"])
  expect_identical(sum(r$is_medoid & r$cluster == "C1"), 1L)
  # The cosine matrix rides as an attribute.
  cm <- attr(r, "cosines")
  expect_identical(dim(cm), c(4L, 4L))
  expect_equal(unname(diag(cm)), rep(1, 4)) # float-parity (dput rounds)
})

test_that("threshold monotonicity: higher threshold splits clusters", {
  sigs <- .ms_cl_fixture()
  r90 <- ms_cluster_signatures(sigs, threshold = 0.90)
  r999 <- ms_cluster_signatures(sigs, threshold = 0.999)
  expect_gt(length(unique(r999$cluster)), length(unique(r90$cluster)))
  # A very low threshold cannot merge EXACTLY orthogonal signatures
  # (their cosines are 0): the floor is 3 clusters on this fixture.
  r05 <- ms_cluster_signatures(sigs, threshold = 0.05)
  expect_identical(length(unique(r05$cluster)), 3L)
})

test_that("the clustering is deterministic and permutation-stable in labels", {
  sigs <- .ms_cl_fixture()
  a <- ms_cluster_signatures(sigs, threshold = 0.90)
  b <- ms_cluster_signatures(sigs, threshold = 0.90)
  expect_identical(a, b)
  # Permuting the input columns preserves the PARTITION (S1 with S1b,
  # S2 and S3 singletons) and the medoid status; the label NAMES may
  # renumber with the descending-size order of the permuted input.
  perm <- c(3L, 1L, 4L, 2L)
  rp <- ms_cluster_signatures(sigs[, perm], threshold = 0.90)
  cl <- setNames(rp$cluster, rp$signature)
  expect_identical(cl[["S1"]], cl[["S1b"]])
  expect_false(cl[["S2"]] == cl[["S1"]])
  expect_false(cl[["S3"]] == cl[["S1"]])
  expect_identical(
    rp$is_medoid[rp$signature == "S1b"],
    a$is_medoid[a$signature == "S1b"]
  )
})

test_that("cluster labels follow descending size with non-adjacent roots", {
  mk <- function(idx) {
    v <- numeric(96)
    v[idx] <- 1
    v / sqrt(sum(v^2))
  }
  a <- mk(1:32)
  b <- mk(33:64)
  c1 <- mk(65:96)
  # Interleaved members, and the root (smallest index) order sees sizes
  # 1, 4, 2 -- NOT descending in root order, so the mapping must reorder.
  sigs <- cbind(c1, a, b, a, a, b, a)
  rownames(sigs) <- .ms_cl_labels()
  colnames(sigs) <- paste0("S", 1:7)
  r <- ms_cluster_signatures(sigs, threshold = 0.90)
  cl <- setNames(r$cluster, r$signature)
  expect_identical(
    unname(cl[paste0("S", 1:7)]),
    c("C3", "C1", "C2", "C1", "C1", "C2", "C1")
  )
  expect_identical(r$cluster_size, c(1L, 4L, 2L, 4L, 4L, 2L, 4L))
})

test_that("equal-size clusters tie-break by smallest member index", {
  mk <- function(idx) {
    v <- numeric(96)
    v[idx] <- 1
    v / sqrt(sum(v^2))
  }
  # S1 (ch 1:16), S5 (ch 17:32), S7 (ch 1:32 = S1 + S5 normalized):
  # cos(S7, S1) = cos(S7, S5) = 1/sqrt(2) ~ 0.707 >= 0.65, so S7 bridges
  # {S1, S5} into one 3-member cluster. S2, S3, S4 share ch 33:64 and form
  # a second 3-member cluster; S6 (ch 65:80) is an orthogonal singleton.
  # The union-find root of {S1, S5, S7} is S5 (edges are visited in
  # (i, j) order: (1, 7) sets parent[7] <- 1, then (5, 7) sets
  # parent[1] <- 5), while the other cluster's root is S2.
  s1 <- mk(1:16)
  s5 <- mk(17:32)
  s7 <- mk(1:32)
  s2 <- mk(33:64)
  sigs <- cbind(s1, s2, s2, s2, s5, mk(65:80), s7)
  rownames(sigs) <- .ms_cl_labels()
  colnames(sigs) <- paste0("S", 1:7)
  r <- ms_cluster_signatures(sigs, threshold = 0.65)
  cl <- setNames(r$cluster, r$signature)
  # Both clusters have size 3; {S1, S5, S7} has smallest member index 1,
  # so it takes C1 despite its root being index 5, and {S2, S3, S4} (root
  # index 2) takes C2. S6 is the size-1 singleton C3.
  expect_identical(
    unname(cl[paste0("S", 1:7)]),
    c("C1", "C2", "C2", "C2", "C1", "C3", "C1")
  )
  expect_identical(r$cluster_size, c(3L, 3L, 3L, 3L, 3L, 1L, 3L))
})

test_that("error paths are structured", {
  sigs <- .ms_cl_fixture()
  expect_ms_error(ms_cluster_signatures("junk"), "input")
  # No colnames -> structured (the identities are the colnames).
  anon <- sigs
  colnames(anon) <- NULL
  expect_ms_error(ms_cluster_signatures(anon), "input")
  dup <- sigs[, c(1, 1, 2, 3)]
  colnames(dup) <- c("S1", "S1", "S2", "S3")
  expect_ms_error(ms_cluster_signatures(dup), "input")
  expect_ms_error(ms_cluster_signatures(sigs, threshold = 0), "input")
  expect_ms_error(ms_cluster_signatures(sigs, threshold = 1.5), "input")
  expect_ms_error(ms_cluster_signatures(sigs[, 1, drop = FALSE]), "input")
  nan_sig <- sigs
  nan_sig[1, 1] <- NA
  expect_ms_error(ms_cluster_signatures(nan_sig), "input")
})

test_that("signature rownames must be a registry channel table in canonical order", {
  sigs <- .ms_cl_fixture()
  # Missing rownames: rejected with the canonical-order hint.
  no_rows <- sigs
  rownames(no_rows) <- NULL
  expect_ms_error(ms_cluster_signatures(no_rows), "input", regexp = "rownames")
  # Reordered rows: rejected (cosine alignment needs the canonical order).
  reordered <- sigs[rev(seq_len(nrow(sigs))), , drop = FALSE]
  expect_ms_error(
    ms_cluster_signatures(reordered),
    "input",
    regexp = "canonical order"
  )
  # Unknown / non-registry labels: rejected.
  bogus <- sigs
  rownames(bogus) <- paste0("X", seq_len(nrow(bogus)))
  expect_ms_error(ms_cluster_signatures(bogus), "input", regexp = "rownames")
  # Every registry channel table is accepted in canonical order.
  tables <- msuiter:::.ms_io_channel_tables()
  for (tbl in names(tables)) {
    labs <- tables[[tbl]]
    m <- length(labs)
    idx <- split(seq_len(m), cut(seq_len(m), 4, labels = FALSE))
    generic <- vapply(
      idx,
      function(ii) {
        v <- numeric(m)
        v[ii] <- 1
        v / sqrt(sum(v^2))
      },
      numeric(m)
    )
    rownames(generic) <- labs
    colnames(generic) <- paste0('G', 1:4)
    r <- ms_cluster_signatures(generic, threshold = 0.90)
    expect_identical(nrow(r), 4L)
  }
})
