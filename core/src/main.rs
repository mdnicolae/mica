//! Mica's MCP server: JSON-RPC over stdio, one message per line. Works without the app running.
//! Speaks both the stateless protocol (2026-07-28) and the older one that starts with `initialize`.

use mica_core::files;
use serde_json::{Value, json};
use std::fs;
use std::io::{BufRead, Write};
use std::path::{Path, PathBuf};
use std::process::Command;

const MODERN: &str = "2026-07-28";
const LEGACY: &[&str] = &["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];
const HELP: &str = "Mica holds the user's local Markdown notes. Paths can be relative to an opened folder (\"Ideas/Trip.md\") or absolute. \
Read a note before changing it, and prefer edit_note or append_note over rewriting a whole note. Changes show up live in the app. \
Notes support CommonMark, GFM (tables, tasks, footnotes, alerts), [[wiki links]], $math$, ==highlights== and mermaid blocks.";

/// macOS decides about iCloud Drive by the program that started this one. Starting again on its own makes it
/// use the permission given to Mica, instead of the one of each agent.
#[cfg(target_os = "macos")]
fn stand_alone() {
    use std::ffi::{CString, c_char, c_int, c_short, c_void};
    use std::os::unix::ffi::{OsStrExt, OsStringExt};
    unsafe extern "C" {
        fn posix_spawnattr_init(a: *mut *mut c_void) -> c_int;
        fn posix_spawnattr_setflags(a: *mut *mut c_void, f: c_short) -> c_int;
        fn responsibility_spawnattrs_setdisclaim(a: *mut *mut c_void, d: c_int) -> c_int;
        fn posix_spawn(pid: *mut c_int, path: *const c_char, actions: *const c_void, a: *const *mut c_void, argv: *const *const c_char, env: *const *const c_char) -> c_int;
    }
    const SETEXEC: c_short = 0x40; // takes the place of this process
    let Ok(me) = std::env::current_exe() else { return };
    if std::env::var_os("MICA_ALONE").is_some() || !files::roots_listed().iter().any(|r| r.contains("/Library/Mobile Documents/")) {
        return;
    }
    let Ok(path) = CString::new(me.as_os_str().as_bytes()) else { return };
    let vars: Vec<CString> = std::env::vars_os()
        .chain([("MICA_ALONE".into(), "1".into())])
        .filter_map(|(k, v)| {
            let mut kv = k.into_vec();
            kv.push(b'=');
            kv.extend(v.into_vec());
            CString::new(kv).ok()
        })
        .collect();
    let mut env: Vec<*const c_char> = vars.iter().map(|v| v.as_ptr()).collect();
    env.push(std::ptr::null());
    let argv = [path.as_ptr(), std::ptr::null()];
    let (mut attr, mut pid) = (std::ptr::null_mut(), 0);
    // If any of it fails, this process simply goes on.
    unsafe {
        if posix_spawnattr_init(&mut attr) == 0
            && posix_spawnattr_setflags(&mut attr, SETEXEC) == 0
            && responsibility_spawnattrs_setdisclaim(&mut attr, 1) == 0
        {
            posix_spawn(&mut pid, path.as_ptr(), std::ptr::null(), &attr, argv.as_ptr(), env.as_ptr());
        }
    }
}

fn main() {
    #[cfg(target_os = "macos")]
    stand_alone();
    let mut out = std::io::stdout().lock();
    for line in std::io::stdin().lock().lines() {
        let Ok(line) = line else { break };
        if line.trim().is_empty() {
            continue;
        }
        let reply = match serde_json::from_str::<Value>(&line) {
            Ok(m) => handle(&m),
            Err(_) => Some(error(Value::Null, -32700, "Parse error", Value::Null)),
        };
        if let Some(r) = reply
            && (writeln!(out, "{r}").is_err() || out.flush().is_err())
        {
            break;
        }
    }
}

fn error(id: Value, code: i32, message: &str, data: Value) -> Value {
    let mut e = json!({"code": code, "message": message});
    if !data.is_null() {
        e["data"] = data;
    }
    json!({"jsonrpc": "2.0", "id": id, "error": e})
}

fn handle(m: &Value) -> Option<Value> {
    let id = m.get("id")?.clone(); // notifications get no answer
    let p = &m["params"];
    let info = json!({"name": "mica", "title": "Mica", "version": env!("CARGO_PKG_VERSION")});
    if let Some(v) = p["_meta"]["io.modelcontextprotocol/protocolVersion"].as_str()
        && v != MODERN
        && !LEGACY.contains(&v)
    {
        return Some(error(id, -32022, "Unsupported protocol version", json!({"supported": [MODERN], "requested": v})));
    }
    let mut result = match m["method"].as_str().unwrap_or("") {
        "initialize" => {
            let v = p["protocolVersion"].as_str().filter(|v| LEGACY.contains(v)).unwrap_or(LEGACY[0]);
            json!({"protocolVersion": v, "capabilities": {"tools": {}}, "serverInfo": info, "instructions": HELP})
        }
        "server/discover" => json!({
            "supportedVersions": [MODERN], "capabilities": {"tools": {}}, "instructions": HELP,
            "ttlMs": 3_600_000, "cacheScope": "public"
        }),
        "ping" => json!({}),
        "tools/list" => json!({"tools": tools(), "ttlMs": 3_600_000, "cacheScope": "public"}),
        "tools/call" => {
            let name = p["name"].as_str().unwrap_or("");
            match call(name, &p["arguments"]) {
                Some(Ok(t)) => json!({"content": [{"type": "text", "text": t}], "isError": false}),
                Some(Err(t)) => json!({"content": [{"type": "text", "text": t}], "isError": true}),
                None => return Some(error(id, -32602, &format!("Unknown tool: {name}"), Value::Null)),
            }
        }
        _ => return Some(error(id, -32601, "Method not found", Value::Null)),
    };
    result["resultType"] = json!("complete");
    result["_meta"] = json!({"io.modelcontextprotocol/serverInfo": info});
    Some(json!({"jsonrpc": "2.0", "id": id, "result": result}))
}

fn tools() -> Value {
    let tool = |name: &str, title: &str, text: &str, props: Value, required: &[&str], hints: (bool, bool)| {
        json!({
            "name": name, "title": title, "description": text,
            "inputSchema": {"type": "object", "properties": props, "required": required, "additionalProperties": false},
            "annotations": {"readOnlyHint": hints.0, "destructiveHint": hints.1, "openWorldHint": false}
        })
    };
    let path = json!({"type": "string", "description": "Path of the note"});
    let (read, safe, risky) = ((true, false), (false, false), (false, true));
    json!([
        tool("list_notes", "List notes", "List folders and notes. Without `folder`, lists every folder opened in Mica.",
            json!({"folder": {"type": "string", "description": "Only this folder"}}), &[], read),
        tool("search_notes", "Search notes",
            "Full-text search in names and contents; every word must match, case and diacritics are ignored. An empty query returns the most recently changed notes.",
            json!({"query": {"type": "string"}, "limit": {"type": "integer", "minimum": 1, "maximum": 200, "default": 20}}), &["query"], read),
        tool("list_tasks", "List tasks", "List the open tasks (`- [ ]`) of every note, with file and line. Tick one with edit_note.",
            json!({"include_done": {"type": "boolean", "default": false}}), &[], read),
        tool("read_note", "Read note", "Read a note, or only the section under one heading.",
            json!({"path": path, "heading": {"type": "string", "description": "Only the section with this heading"}}), &["path"], read),
        tool("write_note", "Write note", "Create a note, folders included. Fails if the note exists, unless `overwrite` is true.",
            json!({"path": path, "content": {"type": "string"}, "overwrite": {"type": "boolean", "default": false}}), &["path", "content"], risky),
        tool("edit_note", "Edit note", "Replace an exact piece of text. `old_text` must appear exactly once, unless `replace_all` is true.",
            json!({"path": path, "old_text": {"type": "string"}, "new_text": {"type": "string"}, "replace_all": {"type": "boolean", "default": false}}),
            &["path", "old_text", "new_text"], safe),
        tool("append_note", "Append to note", "Add text at the end of a note, or at the end of the section under `heading`. Creates the note if it is missing.",
            json!({"path": path, "content": {"type": "string"}, "heading": {"type": "string"}}), &["path", "content"], safe),
        tool("move_note", "Move or rename", "Move or rename a note or a folder. Never replaces an existing one.",
            json!({"from": {"type": "string"}, "to": {"type": "string"}}), &["from", "to"], safe),
        tool("trash_note", "Move to Trash", "Move a note to the macOS Trash. The user can put it back from there.",
            json!({"path": path}), &["path"], risky),
        tool("open_note", "Show in Mica", "Open a note in the Mica window, so the user sees it.",
            json!({"path": path}), &["path"], read)
    ])
}

fn call(name: &str, a: &Value) -> Option<Result<String, String>> {
    let roots = files::roots();
    let s = |k: &str| a[k].as_str().ok_or_else(|| format!("Missing argument: {k}"));
    let note = |k: &str| files::resolve_note(&roots, s(k)?);
    let load = |p: &Path| mica_core::vault::read_text(p).map_err(|e| format!("Could not read {}: {e}", show(&roots, p)));
    Some((|| match name {
        "list_notes" => {
            let one = a["folder"].as_str().filter(|f| !f.is_empty()).map(|f| files::resolve(&roots, f)).transpose()?;
            let list = one.map_or(roots.clone(), |r| vec![r]);
            if list.is_empty() {
                return Err("No folder is open in Mica. Open one in the app first.".into());
            }
            let mut o = String::new();
            for r in &list {
                o += &format!("{}/  ({})\n", show(&roots, r), r.display());
                for e in files::scan(r) {
                    let n = e.path.file_name().unwrap_or_default().to_string_lossy();
                    o += &format!("{}{n}{}\n", "  ".repeat(e.depth as usize + 1), if e.dir { "/" } else { "" });
                }
            }
            Ok(o)
        }
        "search_notes" => {
            let limit = a["limit"].as_u64().unwrap_or(20).clamp(1, 200) as usize;
            let hits = files::search(&roots, a["query"].as_str().unwrap_or(""), limit);
            if hits.is_empty() {
                return Ok("No notes found.".into());
            }
            Ok(hits
                .iter()
                .map(|h| match h.line {
                    0 => show(&roots, &h.path),
                    n => format!("{}:{n}: {}", show(&roots, &h.path), h.text),
                })
                .collect::<Vec<_>>()
                .join("\n"))
        }
        "list_tasks" => {
            let t = files::tasks(&roots, a["include_done"] == json!(true));
            if t.is_empty() {
                return Ok("No tasks.".into());
            }
            let row = |t: &files::Task| format!("{}:{}: [{}] {}", show(&roots, &t.path), t.line, if t.done { 'x' } else { ' ' }, t.text);
            Ok(t.iter().map(row).collect::<Vec<_>>().join("\n"))
        }
        "read_note" => {
            let text = load(&note("path")?)?;
            match a["heading"].as_str() {
                Some(h) => files::section(&text, h).map(|(s, e)| text[s..e].to_string()).ok_or(format!("No heading \"{h}\" in this note")),
                None => Ok(text),
            }
        }
        "write_note" => {
            let p = note("path")?;
            if p.exists() && a["overwrite"] != json!(true) {
                return Err(format!("{} already exists. Use edit_note, or pass overwrite: true.", show(&roots, &p)));
            }
            files::write(&p, s("content")?)?;
            Ok(format!("Saved {}", show(&roots, &p)))
        }
        "edit_note" => {
            let (p, old, new) = (note("path")?, s("old_text")?, s("new_text")?);
            let text = load(&p)?;
            let n = if old.is_empty() { 0 } else { text.matches(old).count() };
            match n {
                0 => return Err("old_text was not found in the note".into()),
                1 => {}
                _ if a["replace_all"] == json!(true) => {}
                _ => return Err(format!("old_text appears {n} times; add more context or pass replace_all: true")),
            }
            files::write(&p, &text.replace(old, new))?;
            Ok(format!("Edited {} ({n} replaced)", show(&roots, &p)))
        }
        "append_note" => {
            let (p, add) = (note("path")?, s("content")?);
            let text = if p.exists() { load(&p)? } else { String::new() };
            let at = match a["heading"].as_str() {
                Some(h) => files::section(&text, h).ok_or(format!("No heading \"{h}\" in this note"))?.1,
                None => text.len(),
            };
            let (head, tail) = text.split_at(at);
            let head = head.trim_end();
            // A list item continues a list, anything else starts a new block.
            let item = |l: &str| l.trim_start().starts_with(['-', '*', '+']) || l.trim_start().starts_with(|c: char| c.is_ascii_digit());
            let tight = head.lines().last().is_some_and(item) && add.lines().next().is_some_and(item);
            let gap = if head.is_empty() { "" } else if tight { "\n" } else { "\n\n" };
            let end = if tail.is_empty() { "\n" } else { "\n\n" };
            files::write(&p, &format!("{head}{gap}{}{end}{tail}", add.trim_end()))?;
            Ok(format!("Added to {}", show(&roots, &p)))
        }
        "move_note" => {
            let from = files::resolve(&roots, s("from")?)?;
            let folder = from.is_dir();
            if roots.contains(&from) {
                return Err("The opened folder itself cannot be moved".into());
            }
            let (from, to) = if folder { (from, files::resolve(&roots, s("to")?)?) } else { (note("from")?, note("to")?) };
            if !from.exists() {
                return Err(format!("{} does not exist", show(&roots, &from)));
            }
            if to.exists() {
                return Err(format!("{} already exists", show(&roots, &to)));
            }
            fs::create_dir_all(to.parent().unwrap()).and_then(|_| fs::rename(&from, &to)).map_err(|e| e.to_string())?;
            Ok(format!("Moved to {}", show(&roots, &to)))
        }
        "trash_note" => {
            let p = note("path")?;
            run(Command::new("/usr/bin/trash").arg(&p))?;
            Ok(format!("Moved {} to the Trash", show(&roots, &p)))
        }
        "open_note" => {
            let p = note("path")?;
            if !p.exists() {
                return Err(format!("{} does not exist", show(&roots, &p)));
            }
            run(Command::new("/usr/bin/open").args(["-b", option_env!("MICA_ID").unwrap_or("app.mica.notes")]).arg(&p))?;
            Ok(format!("Opened {}", show(&roots, &p)))
        }
        _ => Err(String::new()),
    })())
    .filter(|_| tools().as_array().unwrap().iter().any(|t| t["name"] == name))
}

fn run(c: &mut Command) -> Result<(), String> {
    let o = c.output().map_err(|e| e.to_string())?;
    if o.status.success() { Ok(()) } else { Err(String::from_utf8_lossy(&o.stderr).trim().to_string()) }
}

/// "Folder/note.md", starting with the name of the opened folder.
fn show(roots: &[PathBuf], p: &Path) -> String {
    let r = roots.iter().find(|r| p.starts_with(r));
    let short = r.and_then(|r| p.strip_prefix(r.parent()?).ok()).unwrap_or(p);
    short.display().to_string()
}
