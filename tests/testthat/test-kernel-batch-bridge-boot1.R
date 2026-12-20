# Lane PERF-P10, P10-B batch-bridge law -- census boot 1 of 4.
#
# Split from test-kernel-batch-bridge.R (commit c1bdac0; audit P3-9: the
# file's 304 s / 346-expects BB4 census dominated shard 1's critical path).
# The original BB4 loop `for (b in 1:4L)` ran the 128 cross-route digest
# pairs across the 16-task bootstrapped true-geometry grid; each boot n of
# 4 now lives in test-kernel-batch-bridge-boot<n>.R with b fixed to n and
# its own census floor (32 pairs per file; the union is still the original
# 128 pairs, 4 tasks x 4 runs x 2 factors per boot). The census controls
# (faithful rerun, rogue-seed breaker) run once, here in boot 1.
#
# Units BB1-BB3 of the family stay in test-kernel-batch-bridge.R. BB4 is
# the attested cross-route census over the committed evidence bank
# (helper-kernel-geometry.R; audit #74 P1-6: the bank lives in the
# repository and a missing or drifted byte is a stop, never a skip).
# Every census reports its inspected-row count; zero is red.

test_that("BB4 boot1 of 4: the batch route is bit-identical to the per-run
           route across 4 bootstrapped tasks, with the census controls
           firing", {
  ev <- .kbg_ev() # stops on absence/drift
  bin <- .kpp_bin()
  inspected <- 0L
  b <- 1L
  V <- .kbg_boot(ev, b)
  seed.base <- 123L + b - 1L
  for (k in 2:5L) {
    unit.b <- kp_serve_unit(
      bin = bin,
      V = V,
      k = as.integer(k),
      seed = seed.base,
      nrun = 4L,
      iters = 2000L,
      init = "nndsvd",
      tag = paste0("bb4b-", b, "-", k)
    )
    for (i in seq_along(unit.b$cases)) {
      unit.p <- kp_serve_unit(
        bin = bin,
        V = V,
        k = as.integer(k),
        seed = seed.base + as.integer(i) - 1L,
        nrun = 1L,
        iters = 2000L,
        init = "nndsvd",
        tag = paste0("bb4p-", b, "-", k, "-", i)
      )
      dir.b <- file.path(unit.b$out.root, unit.b$cases[[i]], "out")
      dir.p <- file.path(unit.p$out.root, unit.p$cases[[1L]], "out")
      for (f in c("W.csv", "H.csv")) {
        expect_identical(
          .kbg_sha(file.path(dir.b, f)),
          .kbg_sha(file.path(dir.p, f)),
          info = paste0("boot", b, " k", k, " run", i, " ", f)
        )
        inspected <- inspected + 1L
      }
    }
  }
  cat(
    "BB4 CENSUS (boot ",
    b,
    " of 4): cross-route digest pairs inspected=",
    inspected,
    " (4 tasks x 4 runs x 2 factors)\n",
    sep = ""
  )
  expect_gte(inspected, 32L)
  # ---- census controls ------------------------------------------------
  # Constructed perfect: a faithful rerun of one batch unit reproduces
  # every digest (the census speaks true on faithful bytes).
  V1 <- .kbg_boot(ev, 1L)
  again <- kp_serve_unit(
    bin = bin,
    V = V1,
    k = 2L,
    seed = 123L,
    nrun = 1L,
    iters = 2000L,
    init = "nndsvd",
    tag = "bb4-ctl"
  )
  dir.a <- file.path(again$out.root, again$cases[[1L]], "out")
  first <- kp_serve_unit(
    bin = bin,
    V = V1,
    k = 2L,
    seed = 123L,
    nrun = 1L,
    iters = 2000L,
    init = "nndsvd",
    tag = "bb4-ctl2"
  )
  dir.b <- file.path(first$out.root, first$cases[[1L]], "out")
  for (f in c("W.csv", "H.csv")) {
    expect_identical(
      .kbg_sha(file.path(dir.a, f)),
      .kbg_sha(file.path(dir.b, f))
    )
  }
  # Constructed broken: a seed OUTSIDE the frozen law (the law only ever
  # issues seed + i - 1 for the unit's own i) must land outside the
  # attested digest set -- a census blind to this is a dead metric.
  rogue <- kp_serve_unit(
    bin = bin,
    V = V1,
    k = 2L,
    seed = 999L,
    nrun = 1L,
    iters = 2000L,
    init = "nndsvd",
    tag = "bb4-brk"
  )
  dir.r <- file.path(rogue$out.root, rogue$cases[[1L]], "out")
  expect_false(identical(
    .kbg_sha(file.path(dir.r, "W.csv")),
    .kbg_sha(file.path(dir.b, "W.csv"))
  ))
})
