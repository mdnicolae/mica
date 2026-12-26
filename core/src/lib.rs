pub mod files;
pub mod hl;
pub mod md;
pub mod vault;

use std::path::PathBuf;

// C interface used by the app. Every pointer returned here is released with the matching `_free`.

#[repr(C)]
pub struct MicaDoc {
    pub lines: *const md::Line,
    pub spans: *const md::Span,
    pub leaves: *const md::LeafOut,
    pub chunks: *const md::Chunk,
    pub blob: *const u8,
    pub n_lines: u32,
    pub n_spans: u32,
    pub n_leaves: u32,
    pub n_chunks: u32,
    owner: *mut md::Doc,
}

unsafe fn text<'a>(p: *const u8, n: usize) -> &'a str {
    if n == 0 {
        return "";
    }
    std::str::from_utf8(unsafe { std::slice::from_raw_parts(p, n) }).unwrap_or("")
}

/// # Safety
/// `p` must point to `n` bytes of UTF-8.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mica_parse(p: *const u8, n: usize) -> MicaDoc {
    let d = Box::new(md::parse(unsafe { text(p, n) }));
    MicaDoc {
        lines: d.lines.as_ptr(),
        spans: d.spans.as_ptr(),
        leaves: d.leaves.as_ptr(),
        chunks: d.chunks.as_ptr(),
        blob: d.blob.as_ptr(),
        n_lines: d.lines.len() as u32,
        n_spans: d.spans.len() as u32,
        n_leaves: d.leaves.len() as u32,
        n_chunks: d.chunks.len() as u32,
        owner: Box::into_raw(d),
    }
}

/// # Safety
/// `d` must come from `mica_parse` and must not be used afterwards.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mica_doc_free(d: MicaDoc) {
    drop(unsafe { Box::from_raw(d.owner) });
}

#[repr(C)]
pub struct MicaBuf {
    pub ptr: *mut u8,
    pub len: usize,
    cap: usize,
}

fn buf(s: impl Into<Vec<u8>>) -> MicaBuf {
    let mut v = std::mem::ManuallyDrop::new(s.into());
    MicaBuf { ptr: v.as_mut_ptr(), len: v.len(), cap: v.capacity() }
}

/// # Safety
/// `b` must come from this library and must not be used afterwards.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mica_buf_free(b: MicaBuf) {
    if !b.ptr.is_null() {
        drop(unsafe { Vec::from_raw_parts(b.ptr, b.len, b.cap) });
    }
}

/// Records of `depth \x1f D|F \x1f mtime \x1f path`, separated by `\0`.
///
/// # Safety
/// `p` must point to `n` bytes of UTF-8.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mica_scan(p: *const u8, n: usize) -> MicaBuf {
    let mut o = String::new();
    for e in files::scan(&PathBuf::from(unsafe { text(p, n) })) {
        let k = if e.dir { 'D' } else { 'F' };
        o += &format!("{}\x1f{k}\x1f{}\x1f{}\0", e.depth, e.mtime, e.path.display());
    }
    buf(o)
}

/// `p` is `root \0 root \0 ... \0 query`. Records of `path \x1f line \x1f text`, separated by `\0`.
///
/// # Safety
/// `p` must point to `n` bytes of UTF-8.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mica_search(p: *const u8, n: usize, limit: usize) -> MicaBuf {
    let mut parts: Vec<&str> = unsafe { text(p, n) }.split('\0').collect();
    let query = parts.pop().unwrap_or("");
    let roots: Vec<PathBuf> = parts.iter().map(PathBuf::from).collect();
    let mut o = String::new();
    for h in files::search(&roots, query, limit) {
        o += &format!("{}\x1f{}\x1f{}\0", h.path.display(), h.line, h.text);
    }
    buf(o)
}

/// `p` is `root \0 root ...`. Records of `path \x1f line \x1f text` for every open task, separated by `\0`.
///
/// # Safety
/// `p` must point to `n` bytes of UTF-8.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mica_tasks(p: *const u8, n: usize) -> MicaBuf {
    let roots: Vec<PathBuf> = unsafe { text(p, n) }.split('\0').filter(|r| !r.is_empty()).map(PathBuf::from).collect();
    let mut o = String::new();
    for t in files::tasks(&roots, false) {
        o += &format!("{}\x1f{}\x1f{}\0", t.path.display(), t.line, t.text);
    }
    buf(o)
}

unsafe fn bytes<'a>(p: *const u8, n: usize) -> &'a [u8] {
    if n == 0 { &[] } else { unsafe { std::slice::from_raw_parts(p, n) } }
}

/// A null pointer says that it did not work.
fn maybe(v: Option<Vec<u8>>) -> MicaBuf {
    v.map_or(MicaBuf { ptr: std::ptr::null_mut(), len: 0, cap: 0 }, buf)
}

/// Opens the vault with a password; `proof` is anything sealed before, or empty for a new vault. Returns a new proof.
///
/// # Safety
/// `p` must point to `n` bytes and `proof` to `m` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mica_vault_enter(p: *const u8, n: usize, proof: *const u8, m: usize) -> MicaBuf {
    maybe(unsafe { vault::enter(bytes(p, n), bytes(proof, m)) })
}

#[unsafe(no_mangle)]
pub extern "C" fn mica_vault_leave() {
    vault::leave();
}

/// # Safety
/// `p` must point to `n` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mica_seal(p: *const u8, n: usize) -> MicaBuf {
    maybe(vault::seal(unsafe { bytes(p, n) }))
}

/// # Safety
/// `p` must point to `n` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mica_open(p: *const u8, n: usize) -> MicaBuf {
    maybe(vault::open(unsafe { bytes(p, n) }.to_vec()))
}
