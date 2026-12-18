# Shared RNG-hygiene guard for library faces that must seed the base RNG.
#
# A library call that runs set.seed() overwrites the user's global stream;
# under the package's bitwise-reproducibility posture that is a side effect,
# not a convenience (audit #74 P1-5, 2026-11-04: seven such faces). The law
# these two helpers carry: the user's RNG state -- the whole recorded tuple,
# kinds included, not just .Random.seed -- is what the caller sees again on
# return, whether or not the face consumed any draws.
#
# Usage at each face (the on.exit rides the face's own frame):
#   saved <- .ms_rng_snapshot()
#   on.exit(.ms_rng_restore(saved), add = TRUE)
#   set.seed(seed)

.ms_rng_state_keys <- c(
  ".Random.seed",
  ".Random.kind",
  ".Random.number.type",
  ".Random.sample.kind",
  ".Random.normal.kind"
)

#' Capture the user-visible base-RNG state from the global environment: the
#' state variables (mirrors) plus the current RNGkind() tuple. The tuple is
#' captured separately because a fresh session that never touched the RNG has
#' no `.Random.seed` to encode the kinds in -- the kinds live only in the C
#' globals, and the restore has to put them back explicitly.
#' @noRd
.ms_rng_snapshot <- function() {
  g <- globalenv()
  present <- .ms_rng_state_keys[
    vapply(
      .ms_rng_state_keys,
      function(k) exists(k, envir = g, inherits = FALSE),
      logical(1L)
    )
  ]
  stats <- mget(present, envir = g)
  attr(stats, "absent") <- setdiff(.ms_rng_state_keys, present)
  attr(stats, "kinds") <- RNGkind()
  stats
}

#' Restore a snapshot taken by .ms_rng_snapshot(): assign the captured state
#' mirrors back and remove the state variables that did not pre-exist (a
#' fresh session that never touched the RNG must not inherit our set.seed()
#' residue). The restore assigns the mirrors directly -- the base's own
#' set.seed(mirror) round-trip re-expands an advanced MT state through its
#' seed layout and does not reproduce it (measured on this base); the
#' mirrors are what the stream consults.
#'
#' When `.Random.seed` did not pre-exist, the C RNG-kind globals were set by
#' the face's pin and there is no mirror to put them back through
#' (`GetRNGstate` on an unbound `.Random.seed` only calls `Randomize(RNG_kind)`,
#' leaving the normal/sample/binom kind globals untouched). So re-apply the
#' captured `RNGkind()` tuple explicitly; that call creates `.Random.seed`
#' via `PutRNGstate`, and the subsequent `rm(absent)` removes it again.
#' @noRd
.ms_rng_restore <- function(saved) {
  g <- globalenv()
  kinds <- attr(saved, "kinds")
  absent <- setdiff(attr(saved, "absent"), names(saved))
  if (".Random.seed" %in% absent && !is.null(kinds)) {
    suppressWarnings(do.call(RNGkind, as.list(kinds)))
  }
  if (length(absent)) {
    suppressWarnings(rm(list = absent, envir = g))
  }
  for (k in names(saved)) {
    assign(k, saved[[k]], envir = g)
  }
  invisible(NULL)
}

#' Pin the base-R RNG kinds to the package's frozen default tuple.
#'
#' Base-R drawing faces call this right after the snapshot guard and before
#' set.seed(), so the drawn stream is the documented Mersenne-Twister /
#' Inversion / Rejection one even when the caller set another RNGkind().
#' On bases whose RNGkind() exposes `binom.kind` (R-devel, PR#19049, which
#' changed rbinom()'s BTPE algorithm; rmultinom() draws through rbinom()),
#' the pin additionally selects the legacy "Buggy BTPE" binomial generator
#' -- the pre-4.7 default -- so the seeded multinomial bytes stay identical
#' to R <= 4.6. The snapshot's restore returns the caller's kinds on exit.
#' Faces record the resolved tuple in provenance (rng_kind) so a catalog
#' carries the algorithm that produced it.
#' @noRd
.ms_rng_pin_default <- function() {
  if ("binom.kind" %in% names(formals(RNGkind))) {
    suppressWarnings(RNGkind(
      "Mersenne-Twister",
      "Inversion",
      "Rejection",
      "Buggy BTPE"
    ))
  } else {
    suppressWarnings(RNGkind("Mersenne-Twister", "Inversion", "Rejection"))
  }
  invisible(NULL)
}
