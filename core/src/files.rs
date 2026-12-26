//! Folders, search and safe writes. Shared by the app and the MCP server. No index, no cache: nothing to keep in memory.

use std::cmp::Reverse;
use std::fs;
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::UNIX_EPOCH;

const EXT: &[&str] = &["md", "markdown", "mdown", "mkd", "mdx", "txt"];
const SKIP: &[&str] = &["node_modules", "target", "Pods", "DerivedData", "vendor", "dist", "build", "__pycache__"];

pub fn is_note(p: &Path) -> bool {
    p.extension().and_then(|e| e.to_str()).is_some_and(|e| EXT.iter().any(|x| e.eq_ignore_ascii_case(x)))
}

pub struct Entry {
    pub path: PathBuf,
    pub depth: u32,
    pub dir: bool,
    pub mtime: u64,
}

/// Depth-first listing: folders first, then notes, both by name. Folders that hold only other kinds of files are left out.
pub fn scan(root: &Path) -> Vec<Entry> {
    let mut out = Vec::new();
    walk(root, 0, &mut out);
    out
}

fn walk(dir: &Path, depth: u32, out: &mut Vec<Entry>) -> bool {
    if depth > 24 {
        return false;
    }
    let Ok(rd) = fs::read_dir(dir) else { return false };
    let (mut dirs, mut files, mut foreign) = (Vec::new(), Vec::new(), false);
    for e in rd.flatten() {
        let name = e.file_name();
        let n = name.to_string_lossy();
        if n.starts_with('.') {
            continue;
        }
        let Ok(t) = e.file_type() else { continue };
        let path = e.path();
        // Symlinked folders are not followed, symlinked notes are.
        if t.is_dir() {
            if SKIP.contains(&&*n) { foreign = true } else { dirs.push((fold(&n), path)) }
        } else if is_note(&path) {
            let m = fs::metadata(&path).ok().filter(|m| m.is_file());
            let Some(m) = m else { continue };
            let t = m.modified().ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map_or(0, |d| d.as_millis() as u64);
            files.push((fold(&n), path, t));
        } else {
            foreign = true;
        }
    }
    dirs.sort();
    files.sort();
    let mut any = !files.is_empty();
    let empty = dirs.is_empty() && files.is_empty() && !foreign;
    for (_, path) in dirs {
        let at = out.len();
        out.push(Entry { path: path.clone(), depth, dir: true, mtime: 0 });
        if walk(&path, depth + 1, out) { any = true } else { out.truncate(at) }
    }
    out.extend(files.into_iter().map(|(_, path, mtime)| Entry { path, depth, dir: false, mtime }));
    any || empty
}

/// Lowercase, without diacritics: "Țări" matches "tari".
pub fn fold(s: &str) -> String {
    let mut o = String::with_capacity(s.len());
    for c in s.chars() {
        if c.is_ascii() {
            o.push(c.to_ascii_lowercase());
            continue;
        }
        for c in c.to_lowercase() {
            o.push(match c {
                'à'..='å' | 'ā' | 'ă' | 'ą' => 'a',
                'ç' | 'ć' | 'č' => 'c',
                'ď' | 'đ' => 'd',
                'è'..='ë' | 'ē' | 'ę' | 'ě' => 'e',
                'ğ' => 'g',
                'ì'..='ï' | 'ī' | 'ı' => 'i',
                'ł' | 'ľ' => 'l',
                'ñ' | 'ń' | 'ň' => 'n',
                'ò'..='ö' | 'ø' | 'ő' => 'o',
                'ř' => 'r',
                'ș' | 'ş' | 'ś' | 'š' => 's',
                'ț' | 'ţ' | 'ť' => 't',
                'ù'..='ü' | 'ů' | 'ű' => 'u',
                'ý' | 'ÿ' => 'y',
                'ź' | 'ż' | 'ž' => 'z',
                '\u{300}'..='\u{36f}' => continue,
                c => c,
            });
        }
    }
    o
}

pub struct Hit {
    pub path: PathBuf,
    pub line: u32,
    pub text: String,
    pub score: u32,
    pub mtime: u64,
}

/// Every word must appear in the name or in the text. An empty query returns the most recent notes.
pub fn search(roots: &[PathBuf], query: &str, limit: usize) -> Vec<Hit> {
    let mut files: Vec<Entry> = roots.iter().flat_map(|r| scan(r)).filter(|e| !e.dir).collect();
    files.sort_by(|a, b| a.path.cmp(&b.path));
    files.dedup_by(|a, b| a.path == b.path);
    let q = fold(query.trim());
    let words: Vec<&str> = q.split_whitespace().collect();
    if words.is_empty() {
        files.sort_by_key(|e| Reverse(e.mtime));
        return files
            .into_iter()
            .take(limit)
            .map(|e| Hit { path: e.path, line: 0, text: String::new(), score: 0, mtime: e.mtime })
            .collect();
    }
    let next = AtomicUsize::new(0);
    let hits = Mutex::new(Vec::new());
    let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(8).min(files.len().max(1));
    std::thread::scope(|s| {
        for _ in 0..threads {
            s.spawn(|| {
                let mut local = Vec::new();
                while let Some(e) = files.get(next.fetch_add(1, Ordering::Relaxed)) {
                    if let Some(h) = match_file(e, &q, &words) {
                        local.push(h);
                    }
                }
                hits.lock().unwrap().append(&mut local);
            });
        }
    });
    let mut hits = hits.into_inner().unwrap();
    hits.sort_by(|a, b| b.score.cmp(&a.score).then(b.mtime.cmp(&a.mtime)).then(a.path.cmp(&b.path)));
    hits.truncate(limit);
    hits
}

fn match_file(e: &Entry, q: &str, words: &[&str]) -> Option<Hit> {
    let name = fold(&e.path.file_stem()?.to_string_lossy());
    let in_name = words.iter().filter(|w| name.contains(*w)).count() as u32;
    let mut score = in_name * 100;
    if name == q {
        score += 1000;
    } else if name.starts_with(q) {
        score += 400;
    }
    // Notes are small; anything above 8 MB is matched by name only.
    let small = fs::metadata(&e.path).is_ok_and(|m| m.len() < 8 << 20);
    let text = if small { String::from_utf8_lossy(&crate::vault::read(&e.path).unwrap_or_default()).into_owned() } else { String::new() };
    let folded = fold(&text);
    if !words.iter().all(|w| name.contains(w) || folded.contains(w)) {
        return None;
    }
    let (mut best, mut at) = (0u32, None);
    for (i, l) in folded.lines().enumerate() {
        let n = words.iter().filter(|w| l.contains(*w)).count() as u32;
        if n == 0 {
            continue;
        }
        let v = n * 10 + 15 * l.contains(q) as u32 + 10 * l.starts_with('#') as u32;
        if v > best {
            (best, at) = (v, Some(i));
        }
    }
    let line = at.and_then(|i| text.lines().nth(i)).unwrap_or("").trim();
    Some(Hit {
        path: e.path.clone(),
        line: at.map_or(0, |i| i as u32 + 1),
        text: line.chars().take(200).collect(),
        score: score + best,
        mtime: e.mtime,
    })
}

pub struct Task {
    pub path: PathBuf,
    pub line: u32,
    pub done: bool,
    pub text: String,
}

/// Task list items of every note, most recently changed notes first.
pub fn tasks(roots: &[PathBuf], done: bool) -> Vec<Task> {
    let mut out = Vec::new();
    for h in search(roots, "", usize::MAX) {
        let Ok(text) = crate::vault::read_text(&h.path) else { continue };
        // Most notes have no tasks at all: skip the parser for them.
        if !text.contains("[ ]") && !(done && (text.contains("[x]") || text.contains("[X]"))) {
            continue;
        }
        let text = text.replace("\r\n", "\n");
        for (i, (l, raw)) in crate::md::parse(&text).lines.iter().zip(text.split('\n')).enumerate() {
            if l.marker == 3 || (done && l.marker == 4) {
                let body: String = String::from_utf16_lossy(&raw.encode_utf16().skip(l.prefix as usize).collect::<Vec<_>>());
                out.push(Task { path: h.path.clone(), line: i as u32 + 1, done: l.marker == 4, text: body.trim().to_string() });
            }
        }
    }
    out
}

pub fn support_dir() -> PathBuf {
    PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join("Library/Application Support/Mica")
}

/// Folders opened in the app, from the config file the app writes.
pub fn roots() -> Vec<PathBuf> {
    roots_listed().iter().filter_map(|r| fs::canonicalize(r).ok()).filter(|p| p.is_dir()).collect()
}

/// The same folders, only as they are written in the config file.
pub fn roots_listed() -> Vec<String> {
    let file = std::env::var_os("MICA_CONFIG").map_or_else(|| support_dir().join("config.json"), PathBuf::from);
    let v: serde_json::Value = fs::read(file).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
    v["roots"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|r| r.as_str().map(String::from))
        .collect()
}

/// Turns what an agent sent into a real path, and refuses anything outside the opened folders (`..` and symlinks included).
pub fn resolve(roots: &[PathBuf], input: &str) -> Result<PathBuf, String> {
    if roots.is_empty() {
        return Err("No folder is open in Mica. Open one in the app first.".into());
    }
    let given = Path::new(input.trim());
    if given.components().any(|c| matches!(c, Component::ParentDir)) {
        return Err("`..` is not allowed in paths".into());
    }
    let candidate = if given.is_absolute() {
        given.to_path_buf()
    } else {
        // "Folder/note.md" may start with the name of an opened folder.
        let named = roots.iter().find_map(|r| given.strip_prefix(r.file_name()?).ok().map(|rest| r.join(rest)));
        let plain = roots.iter().map(|r| r.join(given)).find(|p| p.exists());
        plain.or(named).unwrap_or_else(|| roots[0].join(given))
    };
    // Resolve symlinks of the part that exists.
    let mut base = candidate.as_path();
    let mut tail = Vec::new();
    let real = loop {
        match fs::canonicalize(base) {
            Ok(p) => break p,
            Err(_) => {
                if fs::symlink_metadata(base).is_ok_and(|m| m.is_symlink()) {
                    return Err(format!("{input} is a broken link"));
                }
                tail.push(base.file_name().ok_or("Invalid path")?.to_os_string());
                base = base.parent().ok_or("Invalid path")?;
            }
        }
    };
    let full = tail.into_iter().rev().fold(real, |p, n| p.join(n));
    if roots.iter().any(|r| full.starts_with(r)) {
        Ok(full)
    } else {
        Err(format!("{input} is outside the folders opened in Mica"))
    }
}

pub fn resolve_note(roots: &[PathBuf], input: &str) -> Result<PathBuf, String> {
    let mut p = resolve(roots, input)?;
    if p.is_dir() {
        return Err(format!("{input} is a folder"));
    }
    if p.extension().is_none() {
        p.as_mut_os_string().push(".md");
    }
    if is_note(&p) { Ok(p) } else { Err("Only Markdown and text files are allowed".into()) }
}

/// Write to a temporary file next to the note, then rename: a reader never sees half a file.
pub fn write(path: &Path, text: &str) -> Result<(), String> {
    let run = || -> std::io::Result<()> {
        // Only the app has the key, and an encrypted note is never replaced with a readable one.
        let mut head = [0; 8];
        if fs::File::open(path).and_then(|mut f| f.read_exact(&mut head)).is_ok() && crate::vault::is_sealed(&head) {
            return Err(std::io::Error::other("this note is encrypted, and can only be changed in the Mica app"));
        }
        let dir = path.parent().unwrap();
        fs::create_dir_all(dir)?;
        let tmp = dir.join(format!(".mica-{}-{}", std::process::id(), path.file_name().unwrap().to_string_lossy()));
        let mut f = fs::File::create(&tmp)?;
        f.write_all(text.as_bytes())?;
        if let Ok(m) = fs::metadata(path) {
            let _ = f.set_permissions(m.permissions());
        }
        drop(f);
        fs::rename(&tmp, path).inspect_err(|_| {
            let _ = fs::remove_file(&tmp);
        })
    };
    run().map_err(|e| format!("Could not write {}: {e}", path.display()))
}

/// Byte range of a section: from its heading to the next heading of the same or a higher level.
pub fn section(text: &str, heading: &str) -> Option<(usize, usize)> {
    let want = fold(heading.trim_start_matches('#').trim());
    let doc = crate::md::parse(text);
    let units: Vec<u16> = text.encode_utf16().collect();
    let mut found: Option<(u32, u8)> = None;
    let mut end = units.len() as u32;
    for l in doc.lines.iter().filter(|l| l.kind == crate::md::HEADING) {
        match found {
            None => {
                let t = String::from_utf16_lossy(&units[(l.start + l.prefix) as usize..(l.start + l.len) as usize]);
                if fold(t.trim_end_matches('#').trim()) == want {
                    found = Some((l.start, l.level));
                }
            }
            Some((_, level)) if l.level <= level => {
                end = l.start;
                break;
            }
            _ => {}
        }
    }
    let byte = |n: u32| String::from_utf16_lossy(&units[..n as usize]).len();
    found.map(|(s, _)| (byte(s), byte(end)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stays_inside_the_roots() {
        let t = std::env::temp_dir().join(format!("mica-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&t);
        fs::create_dir_all(t.join("notes/sub")).unwrap();
        fs::write(t.join("secret.md"), "x").unwrap();
        fs::write(t.join("notes/Țări.md"), "# Unu\nmâine plouă\n## Doi\nb\n# Trei\nc").unwrap();
        fs::create_dir_all(t.join("notes/only-code")).unwrap();
        fs::write(t.join("notes/only-code/a.rs"), "").unwrap();
        std::os::unix::fs::symlink(&t, t.join("notes/out")).unwrap();
        let r = vec![fs::canonicalize(t.join("notes")).unwrap()];
        assert!(resolve(&r, "../secret.md").is_err());
        assert!(resolve(&r, "out/secret.md").is_err());
        assert!(resolve(&r, "/etc/hosts").is_err());
        assert!(resolve_note(&r, "a.sh").is_err());
        assert_eq!(resolve_note(&r, "sub/new").unwrap(), r[0].join("sub/new.md"));
        assert_eq!(resolve_note(&r, "notes/sub/new.md").unwrap(), r[0].join("sub/new.md"));
        assert_eq!(search(&r, "tari", 5).len(), 1);
        assert_eq!(search(&r, "maine", 5)[0].line, 2);
        assert_eq!(search(&r, "maine nope", 5).len(), 0);
        let names: Vec<_> = scan(&r[0]).iter().map(|e| e.path.file_name().unwrap().to_owned()).collect();
        assert_eq!(names, ["sub", "Țări.md"]);
        let s = fs::read_to_string(r[0].join("Țări.md")).unwrap();
        let (a, b) = section(&s, "unu").unwrap();
        assert_eq!(&s[a..b], "# Unu\nmâine plouă\n## Doi\nb\n");
        fs::write(r[0].join("t.md"), "- [ ] unu\n- [x] doi\n\n```\n- [ ] cod\n```\n").unwrap();
        let t1: Vec<_> = tasks(&r, false).into_iter().map(|t| (t.line, t.text)).collect();
        assert_eq!(t1, [(1, "unu".to_string())]);
        assert_eq!(tasks(&r, true).len(), 2);
        // Agents see the name of an encrypted note, and cannot change it.
        let sealed = r[0].join("Bancă.md");
        fs::write(&sealed, [crate::vault::MAGIC.as_slice(), &[7; 90]].concat()).unwrap();
        assert!(crate::vault::read_text(&sealed).unwrap_err().to_string().contains("encrypted"));
        assert!(write(&sealed, "x").unwrap_err().contains("encrypted") && fs::read(&sealed).unwrap().len() == 98);
        assert!(search(&r, "banca", 9).iter().any(|h| h.path == sealed && h.text.is_empty()));
        assert!(search(&r, "\u{7}", 9).is_empty() && tasks(&r, true).iter().all(|t| t.path != sealed));
        fs::remove_dir_all(&t).unwrap();
    }
}
