# MsComparison: the result container of ms_compare() (U-M4-01;
# CAPABILITY-MATRIX L-F, design memo paper/devlog-2026-10-04-M4-01-design-memo.qmd).
#
# metrics:   named list of k_est x k_ref similarity matrices (dimnames kept);
# hungarian: data.frame sweep (one row per threshold) + classification table
#            under attr(..., "classes"), or NULL when the protocol is off;
# islam:     data.frame sweep (greedy max-cosine protocol), or NULL;
# jiang:     list of activity-matching counts/scores (or NULL) -- the
#            bbaf042 fit-evaluation protocol, exposure-driven;
# null:      named list of null evaluations (signature/catalog families),
#            or NULL;
# meta:      named list of protocol version, package version, thresholds,
#            seed and parameter echoes (reproducibility header).

#' MsComparison: signature comparison results
#'
#' An [MsComparison] stores the output of [ms_compare()]: the pairwise
#' similarity `metrics`, the matched-protocol tables (`hungarian`, `islam`,
#' `jiang`) and the null-distribution evaluations (`null`) that carry the
#' zero-calibration of the cosine. Violations raise
#' `msuiter_error_comparison`.
#'
#' @param metrics named list of numeric matrices (k_est x k_ref).
#' @param hungarian,islam data.frame protocol sweeps, or NULL. The `hungarian`
#'   sweep carries `recall` in its per-threshold table; its `attr(,"classes")`
#'   sub-table carries the per-signature classes. The `islam` sweep carries
#'   `truth_coverage` instead -- see Details.
#' @param jiang named list of Jiang-protocol results, or NULL.
#' @param null named list of null evaluations, or NULL.
#' @param meta named list of reproducibility metadata.
#'
#' @details
#' The `islam` sweep is the Islam 2022 greedy max-cosine protocol (one row per
#' threshold `tau`). Its columns are:
#' \describe{
#'   \item{`tau`}{the cosine threshold for the row.}
#'   \item{`tp`,`fp`,`fn`}{counts under the greedy, non-exclusive rule: each
#'     *estimated* signature whose best cosine against any truth reaches `tau`
#'     is a TP, the rest are FP; a truth with no estimated signature reaching
#'     `tau` is an FN.}
#'   \item{`precision`}{`tp / (tp + fp)`.}
#'   \item{`truth_coverage`}{`tp / k_ref`. This is **not recall**: the
#'     classification is greedy and non-exclusive, so one truth may be reached
#'     by several estimated signatures and this ratio **can exceed 1** when
#'     `k_est > k_ref`. It is named `truth_coverage` -- deliberately not
#'     `sensitivity` -- so it is not read as the `hungarian` face's `recall`
#'     (`tp / (tp + fn)`, bounded by 1).}
#'   \item{`f1`}{the generalized harmonic mean `2 * precision * truth_coverage /
#'     (precision + truth_coverage)`. Because `truth_coverage` may exceed 1,
#'     this generalized `f1` is **not bounded by 1**.}
#' }
#'
#' @return An object of class `MsComparison` (an S7 object) whose validated
#'   properties are `metrics`, `hungarian`, `islam`, `jiang`, `null` and
#'   `meta`.
#' @examples
#' MsComparison(metrics = list(cosine = diag(3)))
#'
#' @export
MsComparison <- S7::new_class(
  "MsComparison",
  package = "msuiter",
  properties = list(
    metrics = S7::new_property(S7::class_list),
    hungarian = S7::new_property(S7::class_any),
    islam = S7::new_property(S7::class_any),
    jiang = S7::new_property(S7::class_any),
    null = S7::new_property(S7::class_any),
    meta = S7::new_property(S7::class_list)
  ),
  validator = function(self) msuiter_validate_comparison(self)
)

msuiter_validate_comparison <- function(self) {
  metrics <- self@metrics
  if (
    !is.list(metrics) ||
      length(metrics) == 0L ||
      (is.null(names(metrics)) || !all(nzchar(names(metrics))))
  ) {
    msuiter_abort(
      "comparison",
      "comparison metrics must be a named non-empty list",
      i = "each entry is a k_est x k_ref similarity matrix",
      j = paste0("received: ", class(metrics)[1L]),
      c = "pass the metrics list returned by ms_compare()"
    )
  }
  for (nm in names(metrics)) {
    mat <- metrics[[nm]]
    if (!is.numeric(mat) || !is.matrix(mat)) {
      msuiter_abort(
        "comparison",
        sprintf("metric '%s' must be a numeric matrix", nm),
        i = "metrics are k_est x k_ref pairwise similarity matrices",
        j = paste0("received: ", class(mat)[1L]),
        c = "pass the metrics list returned by ms_compare()"
      )
    }
  }
  for (nm in c("hungarian", "islam")) {
    tab <- if (nm == "hungarian") self@hungarian else self@islam
    if (!is.null(tab) && !is.data.frame(tab)) {
      msuiter_abort(
        "comparison",
        sprintf("'%s' must be a data.frame or NULL", nm),
        i = "protocol sweeps are tidy per-threshold tables",
        j = paste0("received: ", class(tab)[1L]),
        c = "pass the slots assembled by ms_compare()"
      )
    }
  }
  for (nm in c("jiang", "null")) {
    lst <- if (nm == "jiang") self@jiang else self@null
    if (!is.null(lst) && (!is.list(lst) || is.null(names(lst)))) {
      msuiter_abort(
        "comparison",
        sprintf("'%s' must be a named list or NULL", nm),
        i = "the protocol/null results are named for reproducibility",
        j = paste0("received: ", class(lst)[1L]),
        c = "pass the slots assembled by ms_compare()"
      )
    }
  }
  if (!is.list(self@meta)) {
    msuiter_abort(
      "comparison",
      "meta must be a list",
      i = "meta carries the reproducibility header",
      j = paste0("received: ", class(self@meta)[1L]),
      c = "pass the meta list assembled by ms_compare()"
    )
  }
  NULL
}

#' Construct an MsComparison object
#'
#' Builds and validates an [MsComparison]. The usual constructor is
#' [ms_compare()].
#'
#' @inheritParams MsComparison
#' @return An [MsComparison] object.
#' @examples
#' ms_comparison(list(cosine = diag(3)))
#' @export
ms_comparison <- function(
  metrics,
  hungarian = NULL,
  islam = NULL,
  jiang = NULL,
  null = NULL,
  meta = list()
) {
  MsComparison(
    metrics = metrics,
    hungarian = hungarian,
    islam = islam,
    jiang = jiang,
    null = null,
    meta = meta
  )
}

# One-line print/format: metric names + the protocols actually present.
S7::`method<-`(format, MsComparison, function(x, ...) {
  protocols <- c(
    hungarian = !is.null(x@hungarian),
    islam = !is.null(x@islam),
    jiang = !is.null(x@jiang)
  )
  sprintf(
    "<MsComparison> metrics: %s | protocols: %s",
    paste(names(x@metrics), collapse = ","),
    if (any(protocols)) {
      paste(names(protocols)[protocols], collapse = "+")
    } else {
      "none"
    }
  )
})

S7::`method<-`(print, MsComparison, function(x, ...) {
  cat(format(x, ...), "\n", sep = "")
  # The one-line banner names the protocols; the Jiang activity scores are
  # the headline numbers, so show them whenever that protocol ran.
  if (!is.null(x@jiang)) {
    j <- x@jiang
    fmt <- function(v) {
      if (is.null(v) || length(v) != 1L || is.na(v)) {
        "NA"
      } else {
        format(round(v, 4), trim = TRUE)
      }
    }
    cat(sprintf(
      "  Jiang: tp=%s fp=%s fn=%s precision=%s recall=%s scaled_manhattan=%s combined_score=%s\n",
      fmt(j$tp),
      fmt(j$fp),
      fmt(j$fn),
      fmt(j$precision),
      fmt(j$recall),
      fmt(j$scaled_manhattan),
      fmt(j$combined_score)
    ))
  }
  invisible(x)
})
