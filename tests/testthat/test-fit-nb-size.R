# Wave-4 SCI P1-1: per-modality NB size resolution from the catalog's
# channel table. NULL is the sentinel that resolves the modality anchor;
# an explicit number is always passed through unchanged.

.ms_nbsize_fixture <- function(name = "DBS78", seed = 23) {
  m <- 12L
  n <- 4L
  withr::with_seed(seed, {
    w <- matrix(0, nrow = m, ncol = 2L)
    w[1:6, 1L] <- 0.5 + runif(6L)
    w[7:12, 2L] <- 0.5 + runif(6L)
    w <- sweep(w, 2L, colSums(w), "/")
    h <- matrix(400 + 400 * runif(2L * n), nrow = 2L)
    counts <- round(w %*% h)
  })
  labels <- sprintf("CH%02d", seq_len(m))
  samples <- sprintf("S%02d", seq_len(n))
  dimnames(counts) <- list(labels, samples)
  catalog <- ms_catalog(
    counts = counts,
    channels = list(name = name, labels = labels),
    samples = samples,
    provenance = list(genome = "SYN")
  )
  sigs <- w
  dimnames(sigs) <- list(labels, c("SIGa", "SIGb"))
  list(catalog = catalog, sigs = sigs)
}

test_that(".ms_fit_resolve_nb_size maps known tables and falls back to 8", {
  resolve <- msuiter:::.ms_fit_resolve_nb_size
  mk <- function(name) {
    counts <- matrix(
      1,
      nrow = 2L,
      ncol = 2L,
      dimnames = list(c("A", "B"), c("S1", "S2"))
    )
    ms_catalog(
      counts = counts,
      channels = list(name = name, labels = c("A", "B")),
      samples = c("S1", "S2"),
      provenance = list(genome = "SYN")
    )
  }
  for (nm in c("SBS96", "SBS192", "SBS384", "SBS1536", "other")) {
    expect_identical(resolve(NULL, mk(nm)), 8, info = nm)
  }
  expect_identical(resolve(NULL, mk("DBS78")), 50)
  expect_identical(resolve(NULL, mk("ID83")), 100)
  # Fallbacks: NA/absent channel metadata -> SBS96 anchor. A plain
  # ms_catalog(name = NA_character_) is rejected by the catalog validator
  # before the resolver runs, so these fixtures use a minimal S7 object that
  # carries only the channels slot the resolver reads.
  FakeCat <- S7::new_class(
    "FakeCat",
    properties = list(channels = S7::class_any)
  )
  probe <- function(name) {
    FakeCat(channels = list(name = name))
  }
  expect_identical(resolve(NULL, probe(NA_character_)), 8)
  expect_identical(resolve(NULL, probe(NULL)), 8)
  expect_identical(resolve(NULL, list()), 8)
  expect_identical(resolve(NULL, NULL), 8)
  # Explicit values pass through unchanged (including invalid ones, which
  # the downstream gate then rejects).
  expect_identical(resolve(4, mk("DBS78")), 4)
  expect_identical(resolve(0, mk("SBS96")), 0)
  expect_true(is.na(resolve(NA_real_, mk("SBS96"))))
})

test_that("ms_fit resolves modality anchors on the likelihood faces", {
  fx <- .ms_nbsize_fixture("DBS78")
  d_default <- ms_fit(fx$catalog, fx$sigs, method = "lrt")
  d_50 <- ms_fit(fx$catalog, fx$sigs, method = "lrt", nb_size = 50)
  d_8 <- ms_fit(fx$catalog, fx$sigs, method = "lrt", nb_size = 8)
  expect_identical(d_default@exposures, d_50@exposures)
  expect_identical(d_default@tests, d_50@tests)
  expect_false(isTRUE(all.equal(d_default@exposures, d_8@exposures)))

  sbs <- .ms_nbsize_fixture("SBS96")
  s_default <- ms_fit(sbs$catalog, sbs$sigs, method = "lrt")
  s_8 <- ms_fit(sbs$catalog, sbs$sigs, method = "lrt", nb_size = 8)
  expect_identical(s_default@exposures, s_8@exposures)

  id83 <- .ms_nbsize_fixture("ID83")
  i_default <- ms_fit(id83$catalog, id83$sigs, method = "lrt")
  i_100 <- ms_fit(id83$catalog, id83$sigs, method = "lrt", nb_size = 100)
  expect_identical(i_default@exposures, i_100@exposures)
})

test_that("ms_fit_bootstrap and ms_test_presence resolve the same anchor", {
  fx <- .ms_nbsize_fixture("DBS78")
  b_default <- ms_fit_bootstrap(
    fx$catalog,
    fx$sigs,
    method = "lrt",
    n_boot = 10,
    seed = 7
  )
  b_50 <- ms_fit_bootstrap(
    fx$catalog,
    fx$sigs,
    method = "lrt",
    n_boot = 10,
    seed = 7,
    nb_size = 50
  )
  expect_identical(b_default@exposures, b_50@exposures)
  expect_identical(
    attr(b_default@exposures, "ci_lower"),
    attr(b_50@exposures, "ci_lower")
  )

  p_default <- ms_test_presence(fx$catalog, fx$sigs)
  p_50 <- ms_test_presence(fx$catalog, fx$sigs, nb_size = 50)
  p_8 <- ms_test_presence(fx$catalog, fx$sigs, nb_size = 8)
  expect_identical(p_default, p_50)
  expect_identical(p_default$stat, p_50$stat)
  expect_false(isTRUE(all.equal(p_default$stat, p_8$stat)))

  # Invalid explicit values still fail at the gate.
  expect_ms_error(ms_fit(fx$catalog, fx$sigs, nb_size = 0), "input")
  expect_ms_error(
    ms_fit_bootstrap(fx$catalog, fx$sigs, n_boot = 5, nb_size = NA),
    "input"
  )
  expect_ms_error(ms_test_presence(fx$catalog, fx$sigs, nb_size = -1), "input")
})

test_that("ms_test_presence on an MsFit rejects an explicit nb_size", {
  fx <- .ms_nbsize_fixture("DBS78")
  fit <- ms_fit(fx$catalog, fx$sigs, method = "lrt")
  expect_ms_error(ms_test_presence(fit, nb_size = 50), "input")
  expect_ms_error(ms_test_presence(fit, nb_size = 0), "input")
  expect_no_error(ms_test_presence(fit))
})
