#[cfg(panic = "abort")]
compile_error!("jhentai-ffi requires panic=unwind for Dart fallback");

mod filter;
mod import;
mod natural;
mod pages;
mod ranking;

use std::ffi::{CString, c_char};
use std::panic::catch_unwind;
use std::slice;

// A null pointer means unsupported input. JSON null identifies a caught panic.
fn compute(op: u32, input: &[u8]) -> Option<Vec<u8>> {
    match op {
        1 => natural::sort(input),
        2 => ranking::rank(input),
        3 => pages::image(input),
        4 => pages::thumbnails(input),
        5 => import::translations(input),
        6 => import::counts(input),
        7 => filter::search(input),
        8 => filter::unblocked(input),
        _ => None,
    }
}

/// # Safety
/// The caller keeps `input` readable for `len` bytes until return, then frees any result once with jh_free_v1.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn jh_compute_v1(op: u32, input: *const u8, len: usize) -> *mut c_char {
    catch_unwind(|| {
        if input.is_null() || len == 0 || len > 64 * 1024 * 1024 {
            return None;
        }
        // SAFETY: Dart owns the allocation for the duration of this synchronous call.
        let bytes = unsafe { slice::from_raw_parts(input, len) };
        CString::new(compute(op, bytes)?)
            .ok()
            .map(CString::into_raw)
    })
    .map_or_else(
        |_| c"null".to_owned().into_raw(),
        |result| result.unwrap_or(std::ptr::null_mut()),
    )
}

/// # Safety
/// `output` must be null or an unmodified, not yet freed jh_compute_v1 result.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn jh_free_v1(output: *mut c_char) {
    if !output.is_null() {
        // SAFETY: ownership of this CString is transferred back exactly once.
        drop(unsafe { CString::from_raw(output) });
    }
}
