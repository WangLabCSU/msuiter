//! SHA-256 for the provenance-governed reference database.
//!
//! This crate is the Rust home of the pure-R `.ms_fit_sha256` kernel
//! (`R/fit.R`). The R function stays the public face; it delegates to
//! `ms_fit_sha256_rust` through the stateless extendr wrapper
//! (`ms_fit_sha256_rust()` in `src/rust/src/lib.rs`). Byte law: the digest is
//! taken over the EXACT bytes handed to the function, with no serialization,
//! no normalization and no path-dependent behavior -- the same law the
//! manifest pins (`R/refdb.R`) and the same one `.ms_cc_sha256_raw` uses for
//! catalog-currency governance.
//!
//! `sha2` is an optional accelerator in R (`Suggests`), but here it is a
//! compile-time dependency of the frozen Rust budget. Version 0.10.x is
//! pinned because 0.11.x requires rustc >= 1.88 while msuiter's declared
//! floor is rustc >= 1.71 (DESCRIPTION / CI MSRV job).

use sha2::{Digest, Sha256};
use std::fs::File;
use std::io::{self, Read};

/// 1 MiB chunks: amortizes the hasher's per-update overhead on the bundled
/// COSMIC matrices (up to ~177 KB each; the full bundle is ~376 KB).
const BUF_SIZE: usize = 1 << 20;

/// SHA-256 over exact bytes, returned as a lowercase 64-hex string.
///
/// Semantics are byte-identical to the pure-R `.ms_fit_sha256` (`R/fit.R`):
/// empty input, the 55/56/64/65-byte padding boundaries and arbitrary binary
/// bytes all produce the same digest.
pub fn ms_fit_sha256_rust(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    for chunk in bytes.chunks(BUF_SIZE) {
        hasher.update(chunk);
    }
    format!("{:x}", hasher.finalize())
}

/// SHA-256 of a file streamed with a 1 MiB buffer.
///
/// Kept as the file-oriented twin of the byte-slice kernel (the reference
/// implementation reads files in 1 MiB chunks rather than slurping them).
/// The current R loader passes raw bytes already read with `readBin`, so the
/// FFI surface uses `ms_fit_sha256_rust`; this helper is for callers that own
/// a path and want to avoid materializing the whole file.
pub fn sha256_file(path: &str) -> io::Result<String> {
    let mut f = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; BUF_SIZE];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(format!("{:x}", hasher.finalize()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn known_vectors() {
        assert_eq!(
            ms_fit_sha256_rust(b""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            ms_fit_sha256_rust(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn padding_boundaries() {
        // Values from `sha256sum`, i.e. independent of this implementation.
        let cases = [
            (55usize, "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318"),
            (56usize, "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a"),
            (63usize, "7d3e74a05d7db15bce4ad9ec0658ea98e3f06eeecf16b4c6fff2da457ddc2f34"),
            (64usize, "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb"),
            (65usize, "635361c48bb9eab14198e76ea8ab7f1a41685d6ad62aa9146d301d4f17eb0ae0"),
        ];
        for (n, want) in cases {
            let bytes = vec![b'a'; n];
            assert_eq!(ms_fit_sha256_rust(&bytes), want, "length {n}");
        }
    }

    #[test]
    fn chunked_matches_oneshot() {
        // Crosses the 1 MiB update boundary; `chunks` must not change bytes.
        let bytes = vec![0x5au8; BUF_SIZE + 1];
        assert_eq!(ms_fit_sha256_rust(&bytes), format!("{:x}", Sha256::digest(&bytes)));
    }
}
