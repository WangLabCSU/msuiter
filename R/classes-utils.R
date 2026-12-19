# Shared infrastructure for the S7 class skeleton (U-M0-03):
#   * error discipline  (ARCHITECTURE.md section 3.5): every validator
#     violation raises `msuiter_error_<topic>` via rlang::abort with the
#     i/j/c three-part information payload (i = what is wrong, j = where,
#     c = how to fix). Bare stop() is banned.
#   * channel-label hashing: deterministic digest feeding the MsSignature
#     `catalog_summary` snapshot (A5: dimension + channel-table hash + build,
#     never an embedded MsCatalog).
#   * snapshot-summary builders used by later units (ms_extract, ms_fit).

# Abort with the project-wide error contract. `topic` becomes the condition
# class `msuiter_error_<topic>`; `i`, `j` and `c` are mandatory single
# strings (info / location / fix) stored on the condition as the
# `msuiter_error` payload and rendered as message bullets.
#
# `data` is the FFI-layer compatibility hatch (vignettes/articles/ffi-surface.qmd): a named
# list spliced onto the condition as TOP-LEVEL fields, for callers whose
# condition shape is pinned downstream -- the ffi validators keep the
# literal `context` string (rlang reserves `c` for child conditions) and
# the integer i/j offender coordinates that the `msuiter_error_rust`
# protocol mirrors. It never replaces the mandatory i/j/c bullets.
msuiter_abort <- function(
  topic,
  message,
  i,
  j,
  c,
  call = rlang::caller_call(),
  data = NULL
) {
  if (
    !is.character(topic) ||
      length(topic) != 1L ||
      is.na(topic) ||
      !nzchar(topic) ||
      !is.character(message) ||
      length(message) != 1L ||
      is.na(message) ||
      !nzchar(message)
  ) {
    rlang::abort(
      "msuiter_abort: 'topic' and 'message' must be single non-empty strings",
      class = "msuiter_error_internal"
    )
  }
  parts <- list(topic = topic, i = i, j = j, c = c)
  for (nm in c("i", "j", "c")) {
    if (
      !is.character(parts[[nm]]) ||
        length(parts[[nm]]) != 1L ||
        is.na(parts[[nm]]) ||
        !nzchar(parts[[nm]])
    ) {
      # Programmer error, never a user-facing path; still respects the
      # no-bare-stop() discipline.
      rlang::abort(
        sprintf("msuiter_abort: bullet '%s' must be a non-empty string", nm),
        class = "msuiter_error_internal"
      )
    }
  }
  if (!is.null(data)) {
    if (
      !is.list(data) ||
        length(data) == 0L ||
        !is.character(names(data)) ||
        !all(nzchar(names(data)))
    ) {
      rlang::abort(
        "msuiter_abort: 'data' must be NULL or a non-empty named list",
        class = "msuiter_error_internal"
      )
    }
  }
  rlang::abort(
    message,
    class = paste0("msuiter_error_", topic),
    msuiter_error = parts,
    body = c(i = i, j = j, c = c),
    call = call,
    !!!data
  )
}

# Render a truncated, quoted list of offending labels/indices for `j` bullets.
msuiter_quote_trunc <- function(x, max_n = 10L) {
  x <- as.character(x)
  if (length(x) == 0L) {
    return("(none)")
  }
  shown <- utils::head(x, max_n)
  out <- paste0("'", shown, "'", collapse = ", ")
  if (length(x) > max_n) {
    out <- paste0(out, ", ... (", length(x), " total)")
  }
  out
}

# ---------------------------------------------------------------------------
# Channel-label hashing
# ---------------------------------------------------------------------------

# Deterministic digest of a channel label vector.
#
# Implementation note: base R has no raw-vector digest, so the canonical form
# (the label count and the UTF-8 labels, joined as newline-delimited lines) is
# written to a temp file and digested with tools::md5sum. This is deterministic
# across sessions and platforms, and cheap: validators run at the API boundary
# only, never in hot loops. Because labels are joined raw, labels containing
# newline or carriage-return characters are rejected so a label boundary can
# never be forged ({"a\nb", "c"} and {"a", "b\nc"} would otherwise collide).
msuiter_hash_labels <- function(labels) {
  if (!is.character(labels) || anyNA(labels)) {
    msuiter_abort(
      "input",
      "channel labels to hash must be a character vector without NA",
      i = "the label digest is only defined for plain label vectors",
      j = paste0(
        "received: ",
        class(labels)[1L],
        " with anyNA = ",
        anyNA(labels)
      ),
      c = "pass the canonical channel labels (character, NA free)"
    )
  }
  if (
    any(grepl("\n", labels, fixed = TRUE) | grepl("\r", labels, fixed = TRUE))
  ) {
    msuiter_abort(
      "input",
      "channel labels to hash must not contain newline characters",
      i = "labels are joined as newline-delimited lines, so newlines would erase label boundaries",
      j = "received: a label containing a newline or carriage return",
      c = "pass labels without embedded newline characters"
    )
  }
  payload <- paste0(
    paste(c(as.character(length(labels)), enc2utf8(labels)), collapse = "\n"),
    "\n"
  )
  .ms_md5_payload(payload)
}

# Digest a canonical UTF-8 payload string as a lowercase md5 hex digest.
# Shared by the label and channel-table hashes; the payload is written as
# exact bytes to a temp file because base R has no raw-vector digest.
.ms_md5_payload <- function(payload) {
  path <- tempfile("msuiter-label-hash-")
  on.exit(unlink(path), add = TRUE)
  con <- file(path, open = "wb")
  writeBin(charToRaw(enc2utf8(payload)), con)
  close(con) # flush before digesting: md5sum must see the buffered bytes
  unname(tools::md5sum(path))
}

# Deterministic digest of a channel-table snapshot: the table name bound
# to its label vector.
#
# The payload binds the name to its labels: "name:" followed by the name's
# UTF-8 byte length and the name, then the label count and the label lines
# (the same canonical form as msuiter_hash_labels). The name is
# length-prefixed, so a name cannot bleed into the label block, and labels
# containing newline or carriage-return characters are rejected before the
# payload is built, so no two (name, labels) pairs collide. Two snapshots
# with identical labels but different names therefore hash differently; the
# name is not validated against the registry, so custom names stay legal.
# This is the digest stored in MsCatalog@channels$hash and MsSignature
# catalog_summary$channel_hash.
msuiter_hash_channel_table <- function(name, labels) {
  if (
    !is.character(name) ||
      length(name) != 1L ||
      is.na(name) ||
      !nzchar(name)
  ) {
    msuiter_abort(
      "input",
      "the channel table name to hash must be a single non-empty string",
      i = "the snapshot digest binds the table name to its labels",
      j = paste0("received: ", msuiter_quote_trunc(name)),
      c = 'pass the channel table name, e.g. "SBS96"'
    )
  }
  if (!is.character(labels) || anyNA(labels)) {
    msuiter_abort(
      "input",
      "channel labels to hash must be a character vector without NA",
      i = "the label digest is only defined for plain label vectors",
      j = paste0(
        "received: ",
        class(labels)[1L],
        " with anyNA = ",
        anyNA(labels)
      ),
      c = "pass the canonical channel labels (character, NA free)"
    )
  }
  if (
    any(grepl("\n", labels, fixed = TRUE) | grepl("\r", labels, fixed = TRUE))
  ) {
    msuiter_abort(
      "input",
      "channel labels to hash must not contain newline characters",
      i = "labels are joined as newline-delimited lines, so newlines would erase label boundaries",
      j = "received: a label containing a newline or carriage return",
      c = "pass labels without embedded newline characters"
    )
  }
  name_utf8 <- enc2utf8(name)
  payload <- paste0(
    c(
      paste0("name:", nchar(name_utf8, type = "bytes"), ":", name_utf8),
      as.character(length(labels)),
      enc2utf8(labels)
    ),
    collapse = "\n"
  )
  .ms_md5_payload(paste0(payload, "\n"))
}

# ---------------------------------------------------------------------------
# Snapshot-summary builders (A5: objects reference each other only through
# small summaries: dimensions + channel-table hash + build/version)
# ---------------------------------------------------------------------------

# Canonical SHA-256 of a numeric matrix (dictionary or exposures).
#
# Domain-separated, unambiguous payload: every field is length-prefixed in
# UTF-8 bytes as "<n>:<content>" and the fields are concatenated without
# separators (prefix-free, so no combination of names or values can collide
# with another matrix's encoding). Dims and name presence are explicit; the
# values are the exact big-endian IEEE-754 bit patterns, which is hermetic
# to OutDec/scipen/locale options. Lives in the classes section so both the
# ms and fit sections can share one digest law without a cross-section edge.
.ms_sim_matrix_digest <- function(x, frame) {
  if (!is.matrix(x) || !is.numeric(x)) {
    rlang::abort(
      ".ms_sim_matrix_digest requires a numeric matrix",
      class = "msuiter_error_internal"
    )
  }
  rn <- rownames(x)
  cn <- colnames(x)
  if (
    (!is.null(rn) && length(rn) != nrow(x)) ||
      (!is.null(cn) && length(cn) != ncol(x))
  ) {
    rlang::abort(
      ".ms_sim_matrix_digest: dimnames must match the matrix dims",
      class = "msuiter_error_internal"
    )
  }
  field <- function(s) {
    s <- enc2utf8(as.character(s))
    paste0(nchar(s, type = "bytes"), ":", s)
  }
  names_field <- function(nm) {
    if (is.null(nm)) {
      field(0L)
    } else {
      c(field(1L), field(length(nm)), field(nm))
    }
  }
  bytes <- writeBin(as.double(as.vector(x)), raw(), size = 8L, endian = "big")
  payload <- paste(
    c(
      field(frame),
      field(nrow(x)),
      field(ncol(x)),
      names_field(rn),
      names_field(cn),
      field(length(bytes)),
      sprintf("%02x", as.integer(bytes))
    ),
    collapse = ""
  )
  ms_fit_sha256_rust(charToRaw(payload))
}

# Snapshot summary of an MsCatalog, embedded in MsSignature@catalog_summary.
msuiter_catalog_summary <- function(catalog) {
  if (!S7::S7_inherits(catalog, MsCatalog)) {
    msuiter_abort(
      "input",
      "catalog summary can only be derived from an MsCatalog",
      i = "catalog_summary snapshots are derived from validated MsCatalog objects",
      j = paste0("received: ", class(catalog)[1L]),
      c = "build the catalog with ms_catalog() first"
    )
  }
  list(
    n_channels = length(catalog@channels$labels),
    n_samples = length(catalog@samples),
    channel_name = catalog@channels$name,
    channel_hash = catalog@channels$hash,
    build = catalog@provenance$genome
  )
}

# Snapshot summary of an MsRefDb, embedded in MsFit@reference_summary.
msuiter_refdb_summary <- function(refdb) {
  if (!S7::S7_inherits(refdb, MsRefDb)) {
    msuiter_abort(
      "input",
      "reference summary can only be derived from an MsRefDb",
      i = "reference_summary snapshots are derived from validated MsRefDb objects",
      j = paste0("received: ", class(refdb)[1L]),
      c = "build the reference database with ms_refdb() first"
    )
  }
  signature_labels <- unique(unlist(
    lapply(refdb@matrices, colnames),
    use.names = FALSE
  ))
  list(
    version = refdb@metadata$version,
    class = refdb@metadata$class,
    build = refdb@metadata$build,
    schema_version = refdb@metadata$schema_version,
    sha256 = refdb@metadata$sha256,
    n_signatures = length(signature_labels)
  )
}

# Sequential left-to-right float64 accumulation, matching Python's builtin
# sum() over a numpy array (and the Rust kernels' f64 reduction): R's
# sum()/mean() may accumulate in extended precision, which would change
# low-order bits. Lives in the `classes` section -- the single-source-of-truth
# section every other section may call without a whitelist entry
# (ARCHITECTURE 3.1) -- because two callers in different sections (io and
# stratify) share it; defining it in either would create a cross-section edge.
msuiter_seq_sum <- function(y) {
  acc <- 0L
  for (v in y) {
    acc <- acc + v
  }
  acc
}
