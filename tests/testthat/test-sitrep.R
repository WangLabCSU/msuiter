# ms_sitrep() (U-M0-09): the diagnostics surface of the platform.

test_that("ms_sitrep prints a report and returns the sections invisibly", {
  out <- withr::with_options(
    list(msuiter.threads = NULL),
    expect_invisible(ms_sitrep())
  )
  expect_type(out, "list")
  expect_named(
    out,
    c(
      "r_version",
      "package_version",
      "rust_core",
      "threads",
      "refdb",
      "options",
      "not_yet_available"
    )
  )
  expect_identical(
    out$package_version,
    as.character(utils::packageVersion("msuiter"))
  )
  # R devel self-reports as "R Under development (unstable) (<date> r<n>)"
  # instead of "R version 4.x.y ..." -- the sitrep section passes
  # R.version.string through verbatim (honesty contract), so the assertion
  # admits both shapes (r-lib devel arm, CI audit 2026-10-07).
  expect_match(out$r_version, "^R (version|Under development)")
  expect_type(out$threads, "list")
  expect_identical(out$threads$effective, .ms_resolve_threads())
  # refdb v1 shipped (U-M3a-06): derived from the governance manifest,
  # reported as bundled, not "not yet".
  man <- ms_refdb_manifest()
  expect_match(
    out$refdb,
    paste0("^", man$name, " ", man$version, " bundled \\(")
  )
  expect_match(out$refdb, paste0("schema_version ", man$schema_version))
  expect_match(out$refdb, "see ms_refdb_bundled()")
  expect_match(out$refdb, "SBS96/DBS78 GRCh37\\+GRCh38, ID83 GRCh37")
  # Every manifest class/build/channel entry is represented.
  expect_match(out$refdb, "SBS96", fixed = TRUE)
  expect_match(out$refdb, "DBS78", fixed = TRUE)
  expect_match(out$refdb, "ID83", fixed = TRUE)
  expect_match(out$refdb, "GRCh37+GRCh38", fixed = TRUE)
  # Data that does not ship yet is reported honestly, not guessed.
  expect_true(all(grepl("planned|M3b", out$not_yet_available)))
})

test_that("ms_sitrep derives the refdb string from the manifest (fixture)", {
  fixture <- list(
    schema_version = "7",
    name = "FIXTURE",
    version = "v9.9",
    classes = c("SBS", "DBS"),
    files = list(
      a = list(
        class = "SBS",
        build = "GRCh37",
        build_independent = FALSE,
        availability = c("GRCh37", "GRCh38"),
        n_channels = 192L
      ),
      b = list(
        class = "SBS",
        build = "GRCh38",
        build_independent = FALSE,
        availability = c("GRCh37", "GRCh38"),
        n_channels = 192L
      ),
      c = list(
        class = "DBS",
        build = "GRCh38",
        build_independent = TRUE,
        availability = "GRCh38",
        n_channels = 78L
      )
    )
  )
  testthat::local_mocked_bindings(
    ms_refdb_manifest = function() fixture,
    .package = "msuiter"
  )
  report <- withr::with_options(
    list(msuiter.threads = NULL),
    testthat::capture_output_lines(ms_sitrep())
  )
  refdb_text <- paste(report, collapse = "\n")
  expect_match(refdb_text, "FIXTURE v9.9 bundled")
  expect_match(refdb_text, "SBS192 GRCh37\\+GRCh38, DBS78 GRCh38")
  expect_match(refdb_text, "schema_version 7")
  expect_false(grepl("v3.6", refdb_text, fixed = TRUE))
})

test_that("ms_sitrep reports a manifest failure honestly (fail-closed)", {
  testthat::local_mocked_bindings(
    ms_refdb_manifest = function() stop("manifest boom"),
    .package = "msuiter"
  )
  out <- withr::with_options(
    list(msuiter.threads = NULL),
    testthat::capture_output_lines(ms_sitrep())
  )
  expect_true(any(grepl(
    "not available \\(reference manifest failed: manifest boom\\)",
    out
  )))
  expect_false(any(grepl("COSMIC v3.6", out, fixed = TRUE)))
})

test_that("ms_sitrep output mentions the core facts", {
  report <- withr::with_options(
    list(msuiter.threads = 4L),
    testthat::capture_output_lines(ms_sitrep())
  )
  expect_true(any(grepl("msuiter", report)))
  expect_true(any(grepl("Rust core", report)))
  expect_true(any(grepl("msuiter.threads", report)))
  expect_true(any(grepl("Refdb", report)))
})
