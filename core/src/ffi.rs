//! The C interface for iOS. Text goes in and comes out as UTF-8, results as JSON.

use std::{ffi::c_int, fs::File, mem::ManuallyDrop, os::fd::FromRawFd, slice};

use crate::Pack;

/// Bytes owned by this library until `dictio_free`. `ptr` is null for no result.
#[repr(C)]
pub struct DictioBytes {
    ptr: *mut u8,
    len: usize,
}

impl From<Option<String>> for DictioBytes {
    fn from(text: Option<String>) -> Self {
        match text {
            Some(t) => {
                let b = Box::leak(t.into_bytes().into_boxed_slice());
                DictioBytes {
                    ptr: b.as_mut_ptr(),
                    len: b.len(),
                }
            }
            None => DictioBytes {
                ptr: std::ptr::null_mut(),
                len: 0,
            },
        }
    }
}

/// Maps the dictionary found at `offset` in an open file. The caller keeps the
/// descriptor and may close it afterwards.
pub(crate) fn open(fd: c_int, offset: u64, len: usize) -> Option<Box<Pack>> {
    // SAFETY: the caller passes a descriptor that is open for this call, and
    // `ManuallyDrop` leaves closing it to them.
    let file = ManuallyDrop::new(unsafe { File::from_raw_fd(fd) });
    Pack::open(&file, offset, len).ok().map(Box::new)
}

/// # Safety
/// `fd` must be an open, readable file.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dictio_open(fd: c_int, offset: u64, len: usize) -> *mut Pack {
    open(fd, offset, len).map_or(std::ptr::null_mut(), Box::into_raw)
}

/// # Safety
/// `ptr` must point at `len` readable bytes, or `len` must be zero.
unsafe fn text<'a>(ptr: *const u8, len: usize) -> &'a str {
    if len == 0 {
        return "";
    }
    // SAFETY: promised by the caller.
    std::str::from_utf8(unsafe { slice::from_raw_parts(ptr, len) }).unwrap_or_default()
}

/// # Safety
/// `pack` must come from `dictio_open`. The text must be readable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dictio_suggest(
    pack: *const Pack,
    ptr: *const u8,
    len: usize,
    limit: usize,
) -> DictioBytes {
    // SAFETY: promised by the caller.
    let (pack, query) = unsafe { (&*pack, text(ptr, len)) };
    serde_json::to_string(&pack.suggest(query, limit))
        .ok()
        .into()
}

/// # Safety
/// As for `dictio_suggest`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dictio_page(
    pack: *const Pack,
    ptr: *const u8,
    len: usize,
    stay: bool,
) -> DictioBytes {
    // SAFETY: promised by the caller.
    let (pack, word) = unsafe { (&*pack, text(ptr, len)) };
    pack.page(word, stay).into()
}

/// # Safety
/// As for `dictio_suggest`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dictio_resolve(
    pack: *const Pack,
    ptr: *const u8,
    len: usize,
    maybe_start: bool,
) -> DictioBytes {
    // SAFETY: promised by the caller.
    let (pack, selection) = unsafe { (&*pack, text(ptr, len)) };
    pack.resolve(selection, maybe_start).into()
}

/// Takes headwords separated by newlines.
///
/// # Safety
/// As for `dictio_suggest`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dictio_rows(pack: *const Pack, ptr: *const u8, len: usize) -> DictioBytes {
    // SAFETY: promised by the caller.
    let (pack, words) = unsafe { (&*pack, text(ptr, len)) };
    serde_json::to_string(&pack.rows(words.lines())).ok().into()
}

/// # Safety
/// `pack` must come from `dictio_open`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dictio_meta(pack: *const Pack) -> DictioBytes {
    // SAFETY: promised by the caller.
    Some(unsafe { &*pack }.meta().to_owned()).into()
}

/// # Safety
/// `bytes` must come from this library and must not be used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dictio_free(bytes: DictioBytes) {
    if !bytes.ptr.is_null() {
        // SAFETY: allocated as a boxed slice of this length in `From` above.
        drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(bytes.ptr, bytes.len)) });
    }
}
