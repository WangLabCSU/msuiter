# ms_sitrep(): installation situation report (U-M0-09; ARCHITECTURE
# section 1.5 — diagnostics are part of the platform's default entry
# point). Reports what exists today and says "not yet available" for the
# data that ships in later milestones (M1s+).

# Derived refdb summary for ms_sitrep(): fail-closed, built from the
# governance manifest so the report can never carry a stale version.
.ms_sitrep_refdb <- function() {
  tryCatch(
    {
      manifest <- ms_refdb_manifest()
      files <- manifest$files
      if (!is.list(files) || length(files) == 0L) {
        msuiter_abort(
          "refdb",
          "the reference manifest carries no file entries",
          i = "each entry pins one shipped matrix (sha256, labels, build)",
          j = "ms_refdb_manifest()$files",
          c = "reinstall msuiter so the bundled manifest matches the package"
        )
      }
      classes <- unique(c(
        manifest$classes,
        vapply(files, function(e) e$class, character(1L))
      ))
      items <- list()
      for (cls in classes) {
        entries <- Filter(function(e) identical(e$class, cls), files)
        if (length(entries) == 0L) {
          next
        }
        channels <- unique(vapply(
          entries,
          function(e) as.character(e$n_channels),
          character(1L)
        ))
        label <- if (length(channels) == 1L) paste0(cls, channels) else cls
        independent <- all(vapply(
          entries,
          function(e) isTRUE(e$build_independent),
          logical(1L)
        ))
        if (independent) {
          avail <- unlist(lapply(entries, function(e) e$availability))
          avail <- unique(as.character(avail[!is.na(avail) & nzchar(avail)]))
          build_text <- if (length(avail) > 0L) {
            paste(avail, collapse = "+")
          } else {
            "build-independent"
          }
          items[[length(items) + 1L]] <- list(
            labels = label,
            build = build_text,
            independent = TRUE
          )
        } else {
          builds <- vapply(
            entries,
            function(e) {
              if (isTRUE(e$build_independent)) {
                NA_character_
              } else {
                as.character(e$build)[[1L]]
              }
            },
            character(1L)
          )
          builds <- unique(builds[!is.na(builds) & nzchar(builds)])
          build_text <- if (length(builds) > 0L) {
            paste(builds, collapse = "+")
          } else {
            "build-independent"
          }
          hit <- NULL
          for (i in seq_along(items)) {
            if (
              !items[[i]]$independent && identical(items[[i]]$build, build_text)
            ) {
              hit <- i
              break
            }
          }
          if (is.null(hit)) {
            items[[length(items) + 1L]] <- list(
              labels = label,
              build = build_text,
              independent = FALSE
            )
          } else {
            items[[hit]]$labels <- c(items[[hit]]$labels, label)
          }
        }
      }
      heading <- paste(
        vapply(
          items,
          function(it) {
            sprintf("%s %s", paste(it$labels, collapse = "/"), it$build)
          },
          character(1L)
        ),
        collapse = ", "
      )
      sprintf(
        "%s %s bundled (%s;\n    schema_version %s; see ms_refdb_bundled())",
        manifest$name,
        manifest$version,
        heading,
        manifest$schema_version
      )
    },
    error = function(e) {
      sprintf(
        "not available (reference manifest failed: %s)",
        conditionMessage(e)
      )
    }
  )
}

#' Situation report for the msuiter installation
#'
#' Prints and (invisibly) returns the state of the installation: R and
#' package versions, the compiled Rust compute core (toolchain reported
#' through the `msffi_build_info` FFI probe), the per-call thread-pool
#' configuration, the bundled reference-database status (derived from
#' [ms_refdb_manifest()]) and the msuiter-related options. Items that do
#' not exist in this release are reported as `"not yet available"` rather
#' than guessed.
#'
#' @return A named list (invisibly) with the collected sections:
#'   `r_version`, `package_version`, `rust_core`, `threads`, `refdb`,
#'   `options`, `not_yet_available`.
#' @export
#' @examples
#' ms_sitrep()
ms_sitrep <- function() {
  pkg_version <- as.character(utils::packageVersion("msuiter"))

  rust <- tryCatch(.msffi_build_info(), error = function(e) NULL)
  rust_core <- if (is.null(rust)) {
    "not available (FFI probe failed; the compiled core did not load)"
  } else {
    sprintf(
      "rustc %s (%s/%s), FFI package %s",
      rust$rustc_version,
      rust$target_os,
      rust$target_arch,
      rust$package_version
    )
  }

  opt_threads <- getOption("msuiter.threads")
  effective <- .ms_resolve_threads()
  threads <- list(
    option = opt_threads,
    effective = effective,
    check_limit_cores = nzchar(Sys.getenv("_R_CHECK_LIMIT_CORES_", "")),
    description = if (identical(effective, 0L)) {
      "rayon default (all cores); one per-call pool per top-level call"
    } else {
      sprintf("%d threads; one per-call pool per top-level call", effective)
    }
  )

  # refdb v1 shipped in U-M3a-06: derive the bundled status from the
  # governance manifest (fail-closed; never a hardcoded version).
  refdb <- .ms_sitrep_refdb()

  not_yet_available <- c(
    "COSMIC on-demand update (tools::R_user_dir cache; planned for M4)",
    paste(
      "MSU-Fit calibration bench result tables (the calibration experiment",
      "face -- ms_calibration_grid()/ms_calibration_verdict()/",
      "plot_calibration_curve()/ms_calibration_sanity() -- shipped in M3b;",
      "the frozen-protocol coverage tables land with the paper bench)"
    )
  )

  msuiter_opts <- options()[grepl("^msuiter\\.", names(options()))]
  out <- list(
    r_version = R.version.string,
    package_version = pkg_version,
    rust_core = rust_core,
    threads = threads,
    refdb = refdb,
    options = msuiter_opts,
    not_yet_available = not_yet_available
  )

  cat(sprintf("== msuiter %s :: situation report ==\n", pkg_version))
  cat(sprintf("R         : %s\n", out$r_version))
  cat(sprintf("Rust core : %s\n", rust_core))
  cat(sprintf(
    "Threads   : %s (option msuiter.threads = %s%s)\n",
    threads$description,
    format(opt_threads),
    if (threads$check_limit_cores) {
      "; _R_CHECK_LIMIT_CORES_ active (default capped at 2)"
    } else {
      ""
    }
  ))
  cat(sprintf("Refdb     : %s\n", refdb))
  if (length(out$options) == 0L) {
    cat("Options   : none set beyond defaults\n")
  } else {
    cat("Options   :\n")
    for (nm in names(out$options)) {
      cat(sprintf("  - %s = %s\n", nm, format(out$options[[nm]])))
    }
  }
  cat("Not yet available:\n")
  for (item in not_yet_available) {
    cat(sprintf("  - %s\n", item))
  }

  invisible(out)
}
