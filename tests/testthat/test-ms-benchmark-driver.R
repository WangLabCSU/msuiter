# U-M7-pre: ms_run_benchmark() -- the grid driver first version (design
# memo paper/devlog-2026-10-05-benchmark-design-memo.qmd, D1 stage 1 + D2
# PROVISIONAL).
#
# Anchors: seed determinism (same seed -> identical results table), the
# results schema (MsBenchmark validator + the six metrics), single-cell
# error isolation (a failing extraction records cell_error and the grid
# continues), the provisional settings echo, and structured errors.

.ms_bd_grid <- function() {
  list(
    easy = ms_benchmark_grid(
      name = "easy",
      n_samples = 6,
      burden = 3000,
      k_active = 2,
      arm = "multinomial"
    )
  )
}

test_that("grid and engine validation errors are structured", {
  sc <- ms_benchmark_grid(
    name = "s",
    n_samples = 6,
    burden = 3000,
    k_active = 2
  )
  expect_ms_error(ms_run_benchmark("junk"), "input")
  expect_ms_error(ms_run_benchmark(list(sc)), "input") # unnamed
  bad <- sc
  bad$name <- NULL
  expect_ms_error(ms_run_benchmark(list(s = bad)), "input")
  expect_ms_error(ms_run_benchmark(list(s = sc), engines = list()), "input")
  expect_ms_error(
    ms_run_benchmark(list(s = sc), engines = list(nmf = ms_nmf()), seed = -1),
    "input"
  )
})

test_that("scenario constructor validation errors are structured", {
  expect_ms_error(ms_benchmark_grid(name = ""), "input")
  expect_ms_error(ms_benchmark_grid(n_samples = 3), "input")
  expect_ms_error(ms_benchmark_grid(burden = 100), "input")
  expect_ms_error(ms_benchmark_grid(k_active = 1), "input")
  expect_ms_error(ms_benchmark_grid(k_active = 21), "input")
  expect_ms_error(ms_benchmark_grid(arm = "warp"), "option")
  expect_ms_error(ms_benchmark_grid(arm = "nb", size = 0), "input")
})

test_that("scenario constructor returns the documented grid spec", {
  sc <- ms_benchmark_grid(
    name = "x",
    n_samples = 6,
    burden = 3000,
    k_active = 2
  )
  expect_identical(
    sc,
    list(
      name = "x",
      n_samples = 6L,
      burden = 3000,
      k_active = 2L,
      arm = "multinomial",
      size = 8L
    )
  )
  sc2 <- ms_benchmark_grid(arm = "nb", size = 12)
  expect_identical(sc2$arm, "nb")
  expect_equal(sc2$size, 12)
})

test_that("the driver runs a tiny cell with the full metric schema", {
  skip_if_not_installed("ggplot2") # registry assembly pulls the viz deps
  bm <- ms_run_benchmark(
    .ms_bd_grid(),
    engines = list(nmf = ms_nmf()),
    seed = 1
  )
  expect_is_ms(bm, "MsBenchmark")
  metrics <- bm@results$.metric
  expect_setequal(
    metrics,
    c(
      "precision",
      "recall",
      "f1",
      "paired_l1_abs",
      "paired_l1_comp",
      "runtime_s"
    )
  )
  expect_identical(unique(bm@results$.engine), "nmf")
  expect_identical(unique(bm@results$.scenario), "easy")
  # No error row on the easy cell.
  expect_false("cell_error" %in% metrics)
  # The provisional echo rides in settings.
  expect_match(bm@settings$defaults, "CONFIRMED", fixed = TRUE)
  expect_match(bm@settings$defaults, "D1 stage 1 + D2", fixed = TRUE)
})

test_that("the NMF cell's deterministic scores are pinned", {
  skip_if_not_installed("ggplot2") # registry assembly pulls the viz deps
  bm <- ms_run_benchmark(
    .ms_bd_grid(),
    engines = list(nmf = ms_nmf()),
    seed = 1
  )
  expect_is_ms(bm, "MsBenchmark")
  res <- bm@results
  expect_identical(dim(res), c(6L, 4L))
  expect_identical(
    names(res),
    c(".engine", ".scenario", ".metric", ".estimate")
  )
  expect_identical(unique(res$.engine), "nmf")
  expect_identical(unique(res$.scenario), "easy")
  est <- stats::setNames(res$.estimate, res$.metric)
  expect_equal(est[["precision"]], 1)
  expect_equal(est[["recall"]], 1)
  expect_equal(est[["f1"]], 1)
  expect_equal(est[["paired_l1_abs"]], 0.288203292521015)
  expect_equal(est[["paired_l1_comp"]], 0.288145372314923)
  expect_true(est[["runtime_s"]] >= 0)
  expect_identical(bm@settings$seed, 1)
  expect_identical(bm@settings$scenarios, "easy")
  expect_identical(bm@settings$engines, "nmf")
  expect_identical(
    bm@settings$memo,
    "paper/devlog-2026-10-05-benchmark-design-memo.qmd"
  )
})

test_that("seed determinism: identical seeds give identical tables", {
  a <- ms_run_benchmark(.ms_bd_grid(), engines = list(nmf = ms_nmf()), seed = 7)
  b <- ms_run_benchmark(.ms_bd_grid(), engines = list(nmf = ms_nmf()), seed = 7)
  # Runtime varies; every other metric is a bitwise function of the seed.
  a2 <- a@results[a@results$.metric != "runtime_s", ]
  b2 <- b@results[b@results$.metric != "runtime_s", ]
  expect_identical(a2, b2)
})

test_that("engines = NULL runs all three certified defaults (P0 regression)", {
  bm <- ms_run_benchmark(.ms_bd_grid(), seed = 1)
  expect_setequal(unique(bm@results$.engine), c("nmf", "ard", "sparse"))
  expect_false(any(bm@results$.metric == "cell_error"))
  expect_identical(nrow(bm@results), 18L) # 3 engines x 6 metrics
})

test_that("duplicate scenario names are refused (P1 regression)", {
  expect_ms_error(
    ms_run_benchmark(
      structure(
        list(
          ms_benchmark_grid(name = "a"),
          ms_benchmark_grid(name = "a")
        ),
        names = c("a", "a")
      ),
      seed = 1
    ),
    "input"
  )
})

test_that("zero-TP cells score 0 with no NA and no L1 rows (P1 regression)", {
  grid <- list(
    easy = ms_benchmark_grid(
      name = "easy",
      n_samples = 6,
      burden = 3000,
      k_active = 2,
      arm = "multinomial"
    )
  )
  testthat::local_mocked_bindings(
    ms_match_solutions_rust = function(estimated, reference, dim, thresholds) {
      # Every pair misses the 0.90 line: tp = 0, fp = 2, fn = 2.
      list(
        threshold = thresholds,
        tp = rep(0L, length(thresholds)),
        fp = rep(2L, length(thresholds)),
        fn = rep(2L, length(thresholds)),
        p_per_threshold = rep(2L, length(thresholds)),
        estimate_index = c(1L, 2L),
        estimated_class = rep("novel", 2L),
        reference_index = c(0L, 0L)
      )
    },
    .package = "msuiter"
  )
  bm <- ms_run_benchmark(grid, engines = list(nmf = ms_nmf()), seed = 1)
  metrics <- bm@results$.metric
  expect_false(anyNA(bm@results$.estimate)) # container contract
  expect_false(any(metrics %in% c("paired_l1_abs", "paired_l1_comp")))
  expect_identical(bm@results$.estimate[bm@results$.metric == "precision"], 0)
  expect_identical(bm@results$.estimate[bm@results$.metric == "f1"], 0)
})

test_that("an all-zero estimated signature column scores without cell_error", {
  grid <- .ms_bd_grid()
  testthat::local_mocked_bindings(
    ms_extract = function(catalog, k, method = NULL, ...) {
      counts <- catalog@counts
      est <- matrix(1, nrow(counts), k)
      est <- sweep(est, 2L, colSums(est), "/")
      est[, 1L] <- 0 # dead component: all-zero column survives the
      # signature validator (finite, non-negative) and normalizes to NaN
      # in the driver's share normalization.
      dimnames(est) <- list(rownames(counts), sprintf("Sig%d", seq_len(k)))
      ex <- matrix(1, k, ncol(counts))
      dimnames(ex) <- list(colnames(est), colnames(counts))
      ms_signature(
        signatures = est,
        exposures = ex,
        catalog_summary = msuiter:::msuiter_catalog_summary(catalog),
        engine = "synthetic",
        seed = 1
      )
    },
    .package = "msuiter"
  )
  bm <- ms_run_benchmark(grid, engines = list(nmf = ms_nmf()), seed = 1)
  metrics <- bm@results$.metric
  # The dead column enters the FFI as the all-zero vector (zero-filled,
  # never a structured "na" cell error) and never matches; the surviving
  # uniform column misses every real dictionary signature at 0.90, so
  # zero TP scores precision/recall/f1 at exactly 0 and no 0.90 pair
  # reaches the L1 rows (the sibling zero-TP contract).
  expect_false("cell_error" %in% metrics)
  expect_true(all(c("precision", "recall", "f1") %in% metrics))
  expect_false(anyNA(bm@results$.estimate))
  expect_false(any(metrics %in% c("paired_l1_abs", "paired_l1_comp")))
  expect_identical(bm@results$.estimate[metrics == "precision"], 0)
  expect_identical(bm@results$.estimate[metrics == "recall"], 0)
  expect_identical(bm@results$.estimate[metrics == "f1"], 0)
})

test_that("scenario-level generation failure isolates per engine", {
  grid <- list(
    good = ms_benchmark_grid(
      name = "good",
      n_samples = 6,
      burden = 3000,
      k_active = 2,
      arm = "multinomial"
    ),
    doomed = ms_benchmark_grid(
      name = "doomed",
      n_samples = 6,
      burden = 3000,
      k_active = 2,
      arm = "multinomial"
    )
  )
  testthat::local_mocked_bindings(
    ms_simulate = function(
      signatures,
      exposures,
      arm = "multinomial",
      size = 8,
      burden = 1000,
      seed = 1
    ) {
      # Honest contract for this unit: generation fails for EVERY scenario
      # and the driver still completes, tagging each cell cell_error. The
      # mock used to fail by accident on an undefined-counter line
      # (`count %||% 0` -- version-dependent error, dead trailing return);
      # the failure is now explicit and R-version-independent, cf. the
      # floor law in test-r-floor-ops.R.
      stop("mocked generation failure (cell-error isolation proof)")
    },
    .package = "msuiter"
  )
  bm <- ms_run_benchmark(grid, engines = list(nmf = ms_nmf()), seed = 1)
  expect_true(all(bm@results$.metric == "cell_error"))
  expect_identical(nrow(bm@results), 2L) # 1 per engine per scenario
})

test_that("single-cell error isolation: the grid continues", {
  sc <- ms_benchmark_grid(
    name = "doomed",
    n_samples = 6,
    burden = 3000,
    k_active = 2,
    arm = "multinomial"
  )
  # testthat 3e's own mocking (no withr dependency needed on the Suggests
  # list -- local_mocked_bindings ships with testthat itself).
  testthat::local_mocked_bindings(
    ms_extract = function(catalog, k, method = NULL, ...) {
      stop("mocked extraction failure")
    },
    .package = "msuiter"
  )
  bm <- ms_run_benchmark(
    list(doomed = sc),
    engines = list(nmf = ms_nmf()),
    seed = 1
  )
  # The failed cell reports ONLY its cell_error row (the container
  # validator rejects NA estimates).
  expect_identical(nrow(bm@results), 1L)
  expect_identical(bm@results$.metric, "cell_error")
  expect_identical(bm@results$.estimate, 1)
})

test_that("the per-scenario grid seed guard is off-by-one correct", {
  # Each scenario's stream seed derives as seed + 1000 * (index - 1), so a
  # two-scenario grid offsets the last stream by 1000; the intermediate
  # seed + 1000 must stay inside [0, 2^31 - 1]. A guard written against
  # `length(grid)` (span 2000) or omitted entirely would either reject a
  # legal seed or let the second scenario's set.seed() overflow to NA.
  skip_if_not_installed("ggplot2")
  sc <- ms_benchmark_grid(
    name = "easy",
    n_samples = 6,
    burden = 3000,
    k_active = 2,
    arm = "multinomial"
  )
  two <- list(a = sc, b = sc)
  span <- 1000L # 1000 * (2 - 1)
  # The largest legal seed leaves the second offset at exactly 2^31 - 1.
  bm <- ms_run_benchmark(
    two,
    engines = list(nmf = ms_nmf()),
    seed = 2147483647L - span
  )
  expect_is_ms(bm, "MsBenchmark")
  # +1 pushes the second offset to 2^31, refused before any compute.
  expect_ms_error(
    ms_run_benchmark(
      two,
      engines = list(nmf = ms_nmf()),
      seed = 2147483647L - span + 1L
    ),
    "input"
  )
  # A single-scenario grid has span 0, so the ceiling seed is legal.
  bm1 <- ms_run_benchmark(
    list(a = sc),
    engines = list(nmf = ms_nmf()),
    seed = 2147483647L
  )
  expect_is_ms(bm1, "MsBenchmark")
})
