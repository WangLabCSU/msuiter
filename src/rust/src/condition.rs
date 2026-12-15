//! `MsError` → R condition conversion (U-M0-09, FFI contract 5).
//!
//! This module is the ONLY place where a kernel `Result` becomes an
//! R-visible error. The mapping produces a condition object with class
//! `c("msuiter_error_rust", "error", "condition")` — one frozen class for
//! the whole Rust layer — carrying the structured payload `message`,
//! `topic`, `i`, `j` and `c` (the i/j/c triple of ARCHITECTURE §3.5; `i` /
//! `j` are 1-based indices or NULL, `c` is the context string). The R
//! wrappers in `R/ffi-probes.R` re-signal the condition with `stop()`, so
//! `tryCatch` handlers see the documented class and payload end-to-end.
//!
//! Panics never take this path: the generated extendr wrapper catches any
//! panic (`catch_unwind`) and turns it into an R error, and
//! `entrypoint.c` registers the extendr panic hook — contract 5's "any
//! panic fails the whole call, no partial results".

use extendr_api::prelude::*;
use msuiter_engine::error::MsError;

/// Frozen R condition classes for errors raised by the Rust core.
const RUST_ERROR_CLASS: [&str; 3] = ["msuiter_error_rust", "error", "condition"];

/// 1-based index or R `NULL` (R integers are 32-bit).
///
/// An index outside the R `integer` range is saturated to `i32::MIN` or
/// `i32::MAX` (deterministically, without panicking or wrapping) rather
/// than truncated through `as i32`. Real callers cannot produce such an
/// index — probe/kernel indices are validated against matrix extents well
/// below `2^31` (bounds contract 4) — so valid indices convert exactly;
/// saturation only keeps an out-of-range diagnostic value visible while
/// preserving its sign and ordering instead of silently aliasing a small
/// index.
fn index_robj(v: Option<i64>) -> Robj {
    match v {
        Some(x) => Robj::from(i32::try_from(x).unwrap_or(if x < 0 { i32::MIN } else { i32::MAX })),
        None => Robj::from(()),
    }
}

/// Convert an `MsError` into an R condition object (not yet signalled).
pub fn ms_error_to_condition(e: &MsError) -> Robj {
    let pairs = vec![
        ("message", Robj::from(e.to_string())),
        ("topic", Robj::from(e.topic.as_str())),
        ("i", index_robj(e.i)),
        ("j", index_robj(e.j)),
        ("c", Robj::from(format!("rust kernel ({})", e.topic))),
    ];
    let mut robj = Robj::from(List::from_pairs(pairs));
    robj.set_class(RUST_ERROR_CLASS)
        .expect("set_class on a freshly built list cannot fail");
    robj
}

/// Convert a kernel `Result` into the value or the error condition object.
pub fn kernel_result_to_robj<T: Into<Robj>>(res: Result<T, MsError>) -> Robj {
    match res {
        Ok(v) => v.into(),
        Err(e) => ms_error_to_condition(&e),
    }
}
