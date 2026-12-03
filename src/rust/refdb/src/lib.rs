#![forbid(unsafe_code)]
//! FFI-free SHA-256 kernel for the provenance-governed reference database.
//!
//! Pure digest logic only: no R types, no I/O at the FFI boundary (the
//! file-streaming helper in `sha256.rs` is plain `std::io`), no globals.
//! The extendr shell in `src/rust/src/lib.rs` is the only crate that touches
//! R objects and exposes `ms_fit_sha256_rust()` to the R side.

pub mod sha256;

pub use sha256::{ms_fit_sha256_rust, sha256_file};
