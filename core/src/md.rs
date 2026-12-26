//! Markdown -> flat description of lines and inline spans (UTF-16 offsets), ready to be applied on a text view.
//! The source text is never changed: the UI only hides markers and draws on top.

use crate::hl::Highlighter;
use pulldown_cmark::{Alignment, BlockQuoteKind, CodeBlockKind, Event, LinkType, Options, Parser, Tag, TagEnd};
use std::hash::{DefaultHasher, Hasher};

// Line kinds
pub const BLANK: u8 = 0;
pub const PARA: u8 = 1;
pub const HEADING: u8 = 2;
pub const CODE: u8 = 3;
pub const FENCE: u8 = 4;
pub const ROW: u8 = 5;
pub const ROW_SEP: u8 = 6;
pub const RULE: u8 = 7;
pub const HTML: u8 = 8;
pub const META: u8 = 9;
pub const UNDERLINE: u8 = 11;
pub const MATH: u8 = 12;
pub const REFDEF: u8 = 13;
pub const CALLOUT: u8 = 14;
pub const IMAGE: u8 = 15;

// Inline kinds
pub const STRONG: u8 = 1;
pub const EM: u8 = 2;
pub const STRIKE: u8 = 3;
pub const ICODE: u8 = 4;
pub const LINK: u8 = 5;
pub const IIMAGE: u8 = 6;
pub const IMATH: u8 = 7;
pub const FOOTREF: u8 = 8;
pub const MARK: u8 = 9;
pub const TAG: u8 = 11;
pub const HIDE: u8 = 12;
pub const SUP: u8 = 13;
pub const SUB: u8 = 14;
pub const URL: u8 = 15;
pub const ENTITY: u8 = 16;
pub const UNDER: u8 = 17;
pub const KBD: u8 = 18;
pub const CELL: u8 = 19;
pub const FOOTDEF: u8 = 20;

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Line {
    pub start: u32,
    /// Without the line break.
    pub len: u32,
    /// Block syntax at the start of the line (`## `, `> - `, indentation).
    pub prefix: u32,
    /// Index into `leaves`, or u32::MAX.
    pub leaf: u32,
    /// Ordinal of an ordered list item, or offset of the task box from the line start.
    pub aux: u32,
    pub kind: u8,
    pub level: u8,
    pub quote: u8,
    pub indent: u8,
    /// 0 none, 1 bullet, 2 ordered, 3 open task, 4 done task
    pub marker: u8,
    /// 1 first line of leaf, 2 last line of leaf, 4 first line of quote, 8 last line of quote, 16 short gap
    pub flags: u8,
    /// 0 none, 1 note, 2 tip, 3 important, 4 warning, 5 caution
    pub callout: u8,
    pub pad: u8,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Span {
    pub start: u32,
    pub len: u32,
    pub open: u32,
    pub close: u32,
    pub info: u32,
    pub info_len: u32,
    pub kind: u8,
    pub arg: u8,
    pub pad: [u8; 2],
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct LeafOut {
    pub start: u32,
    pub len: u32,
    pub info: u32,
    pub info_len: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Chunk {
    pub hash: u64,
    pub start: u32,
    pub len: u32,
    pub line0: u32,
    pub lines: u32,
    pub span0: u32,
    pub spans: u32,
}

#[derive(Default)]
pub struct Doc {
    pub lines: Vec<Line>,
    pub spans: Vec<Span>,
    pub leaves: Vec<LeafOut>,
    pub chunks: Vec<Chunk>,
    pub blob: Vec<u8>,
}

enum Kind {
    Quote(u8),
    Item { ordinal: Option<u64>, task: u8, box_at: usize, content: usize, indent: usize },
    Foot,
}

struct Container {
    kind: Kind,
    start: usize,
    end: usize,
}

struct Leaf {
    kind: u8,
    level: u8,
    start: usize,
    end: usize,
    info: (u32, u32),
    fenced: bool,
    images: u32,
    maths: u32,
    others: u32,
}

/// Byte offset -> UTF-16 offset with a checkpoint every 64 bytes.
struct Utf16<'a> {
    b: &'a [u8],
    marks: Vec<u32>,
}

impl<'a> Utf16<'a> {
    fn new(s: &'a str) -> Self {
        let b = s.as_bytes();
        let mut marks = Vec::new();
        if !s.is_ascii() {
            let mut n = 0;
            for c in b.chunks(64) {
                marks.push(n);
                n += Self::count(c);
            }
            marks.push(n);
        }
        Utf16 { b, marks }
    }
    fn count(c: &[u8]) -> u32 {
        c.iter().map(|&x| ((x & 0xC0) != 0x80) as u32 + (x >= 0xF0) as u32).sum()
    }
    fn at(&self, p: usize) -> u32 {
        if self.marks.is_empty() {
            return p as u32;
        }
        let k = p / 64;
        self.marks[k] + Self::count(&self.b[k * 64..p])
    }
}

/// Skips up to `cols` columns of indentation.
fn skip_ws(b: &[u8], mut p: usize, end: usize, cols: usize) -> usize {
    let mut c = 0;
    while p < end && c < cols {
        match b[p] {
            b' ' => c += 1,
            b'\t' => c += 4 - c % 4,
            _ => break,
        }
        p += 1;
    }
    p
}

fn options() -> Options {
    Options::ENABLE_TABLES
        | Options::ENABLE_FOOTNOTES
        | Options::ENABLE_STRIKETHROUGH
        | Options::ENABLE_TASKLISTS
        | Options::ENABLE_MATH
        | Options::ENABLE_GFM
        | Options::ENABLE_WIKILINKS
}

/// Length of a YAML front matter block at the top of the document, 0 if there is none.
pub fn front_matter(src: &str) -> usize {
    if !src.starts_with("---\n") {
        return 0;
    }
    let mut p = 4;
    for line in src[4..].split_inclusive('\n') {
        p += line.len();
        let t = line.trim_end();
        if t == "---" || t == "..." {
            return p;
        }
    }
    0
}

struct RawSpan {
    start: usize,
    end: usize,
    open: usize,
    close: usize,
    kind: u8,
    arg: u8,
    info: (u32, u32),
}

struct Open {
    kind: u8,
    start: usize,
    first: usize,
    last: usize,
    info: (u32, u32),
    link: Option<LinkType>,
}

pub fn parse(src: &str) -> Doc {
    let b = src.as_bytes();
    let base = front_matter(src);
    let mut blob: Vec<u8> = Vec::new();
    let mut put = |s: &str| {
        let at = blob.len() as u32;
        blob.extend_from_slice(s.as_bytes());
        (at, s.len() as u32)
    };

    let mut conts: Vec<Container> = Vec::new();
    let mut leaves: Vec<Leaf> = Vec::new();
    let mut raw: Vec<RawSpan> = Vec::new();
    let mut tops: Vec<(usize, usize)> = Vec::new();
    let leaf = |kind, level, start, end, info| Leaf {
        kind, level, start, end, info, fenced: false, images: 0, maths: 0, others: 0,
    };
    if base > 0 {
        leaves.push(leaf(META, 0, 0, base, (0, 0)));
        tops.push((0, base));
    }

    let mut depth = 0usize;
    let mut items: Vec<usize> = Vec::new();
    let mut lists: Vec<Option<u64>> = Vec::new();
    let mut open: Vec<Open> = Vec::new();
    let mut implicit = false;
    let mut in_leaf = false;
    let mut in_code = false;
    let mut aligns: Vec<Alignment> = Vec::new();
    let mut col = 0usize;
    // Contiguous runs of plain text, used for bare URLs and ==marks==.
    let mut runs: Vec<(usize, usize, usize)> = Vec::new();
    let mut tags: Vec<(String, usize, usize, (u32, u32))> = Vec::new();
    let mut last_end = base;

    for (ev, r) in Parser::new_ext(&src[base..], options()).into_offset_iter() {
        let (s, e) = (r.start + base, r.end + base);
        let inline = !in_code
            && matches!(
                ev,
                Event::Text(_) | Event::Code(_) | Event::InlineMath(_) | Event::DisplayMath(_) | Event::InlineHtml(_)
                    | Event::FootnoteReference(_)
                    | Event::Start(Tag::Emphasis | Tag::Strong | Tag::Strikethrough | Tag::Link { .. } | Tag::Image { .. })
            );
        if inline {
            if !in_leaf {
                leaves.push(leaf(PARA, 0, s, e, (0, 0)));
                in_leaf = true;
                implicit = true;
                tags.clear();
            }
            let l = leaves.last_mut().unwrap();
            if implicit {
                l.end = l.end.max(e);
            }
            if open.is_empty() {
                match &ev {
                    Event::Start(Tag::Image { .. }) => l.images += 1,
                    Event::DisplayMath(_) => l.maths += 1,
                    _ => l.others += 1,
                }
            }
            for o in open.iter_mut() {
                o.first = o.first.min(s);
                o.last = o.last.max(e);
            }
        }
        match ev {
            Event::Start(tag) => {
                let block = !matches!(
                    tag,
                    Tag::Emphasis | Tag::Strong | Tag::Strikethrough | Tag::Link { .. } | Tag::Image { .. }
                );
                if block {
                    if implicit {
                        implicit = false;
                        in_leaf = false;
                    }
                    if depth == 0 {
                        tops.push((s, e));
                    }
                    depth += 1;
                }
                match tag {
                    Tag::Paragraph => {
                        leaves.push(leaf(PARA, 0, s, e, (0, 0)));
                        in_leaf = true;
                        tags.clear();
                    }
                    Tag::Heading { level, .. } => {
                        leaves.push(leaf(HEADING, level as u8, s, e, (0, 0)));
                        in_leaf = true;
                        tags.clear();
                    }
                    Tag::CodeBlock(k) => {
                        let mut l = leaf(CODE, 0, s, e, (0, 0));
                        if let CodeBlockKind::Fenced(info) = k {
                            l.info = put(info.split([' ', ',', '{']).next().unwrap_or(""));
                            l.fenced = true;
                        }
                        leaves.push(l);
                        in_leaf = true;
                        in_code = true;
                    }
                    Tag::HtmlBlock => {
                        leaves.push(leaf(HTML, 0, s, e, (0, 0)));
                        in_leaf = true;
                        in_code = true;
                    }
                    Tag::Table(a) => {
                        leaves.push(leaf(ROW, a.len() as u8, s, e, (0, 0)));
                        in_leaf = true;
                        aligns = a;
                    }
                    Tag::TableHead | Tag::TableRow => col = 0,
                    Tag::TableCell => {
                        let (mut cs, mut ce) = (s, e);
                        while cs < ce && matches!(b[cs], b' ' | b'\t' | b'|') {
                            cs += 1;
                        }
                        while ce > cs && (matches!(b[ce - 1], b' ' | b'\t' | b'\n' | b'\r') || (b[ce - 1] == b'|' && (ce < 2 || b[ce - 2] != b'\\'))) {
                            ce -= 1;
                        }
                        if cs == ce {
                            // Empty cell: keep a usable insertion point right after the pipe.
                            cs = if b.get(s) == Some(&b'|') { s + 1 } else { s };
                            ce = cs;
                        }
                        let al = match aligns.get(col) {
                            Some(Alignment::Center) => 1,
                            Some(Alignment::Right) => 2,
                            _ => 0,
                        };
                        raw.push(RawSpan { start: cs, end: ce, open: col, close: 0, kind: CELL, arg: al, info: (0, 0) });
                        col += 1;
                        tags.clear();
                    }
                    Tag::BlockQuote(k) => {
                        let c = match k {
                            None => 0,
                            Some(BlockQuoteKind::Note) => 1,
                            Some(BlockQuoteKind::Tip) => 2,
                            Some(BlockQuoteKind::Important) => 3,
                            Some(BlockQuoteKind::Warning) => 4,
                            Some(BlockQuoteKind::Caution) => 5,
                        };
                        conts.push(Container { kind: Kind::Quote(c), start: s, end: e });
                    }
                    Tag::List(first) => lists.push(first),
                    Tag::Item => {
                        let mut m = s;
                        while m < e && matches!(b[m], b' ' | b'\t') {
                            m += 1;
                        }
                        let mut p = m;
                        while p < b.len() && b[p].is_ascii_digit() {
                            p += 1;
                        }
                        p = (p + 1).min(b.len());
                        let mark = p - m;
                        let after = skip_ws(b, p, b.len(), 5);
                        let content = if after - p >= 5 || after == b.len() || b[after] == b'\n' {
                            (p + 1).min(after.max(p))
                        } else {
                            after
                        };
                        let ordinal = lists.last_mut().and_then(|l| {
                            let n = *l;
                            if let Some(x) = l {
                                *x += 1;
                            }
                            n
                        });
                        items.push(conts.len());
                        conts.push(Container {
                            kind: Kind::Item { ordinal, task: 0, box_at: 0, content, indent: mark + (content - p).max(1) },
                            start: m,
                            end: e,
                        });
                    }
                    Tag::FootnoteDefinition(_) => {
                        let end = src[s..e].find("]:").map_or(s, |p| s + p + 2);
                        raw.push(RawSpan { start: s, end, open: 2, close: 2, kind: FOOTDEF, arg: 0, info: (0, 0) });
                        conts.push(Container { kind: Kind::Foot, start: s, end: e });
                    }
                    Tag::Emphasis => open.push(Open { kind: EM, start: s, first: e, last: s, info: (0, 0), link: None }),
                    Tag::Strong => open.push(Open { kind: STRONG, start: s, first: e, last: s, info: (0, 0), link: None }),
                    Tag::Strikethrough => {
                        open.push(Open { kind: STRIKE, start: s, first: e, last: s, info: (0, 0), link: None })
                    }
                    Tag::Link { link_type, dest_url, .. } => {
                        let info = match link_type {
                            LinkType::Email => put(&format!("mailto:{dest_url}")),
                            LinkType::WikiLink { .. } => put(&format!("wiki:{dest_url}")),
                            _ => put(&dest_url),
                        };
                        open.push(Open { kind: LINK, start: s, first: e, last: s, info, link: Some(link_type) });
                    }
                    Tag::Image { link_type, dest_url, .. } => {
                        let info = put(&dest_url);
                        open.push(Open { kind: IIMAGE, start: s, first: e, last: s, info, link: Some(link_type) });
                    }
                    _ => {}
                }
            }
            Event::End(tag) => {
                match tag {
                    TagEnd::Emphasis | TagEnd::Strong | TagEnd::Strikethrough | TagEnd::Link | TagEnd::Image => {
                        if let Some(o) = open.pop() {
                            let (op, cl) = match (o.kind, o.link) {
                                (EM, _) => (1, 1),
                                (STRONG, _) => (2, 2),
                                (STRIKE, _) => {
                                    let n = if src[o.start..].starts_with("~~") { 2 } else { 1 };
                                    (n, n)
                                }
                                (LINK, Some(LinkType::WikiLink { .. })) if o.first < e => (o.first - o.start, e - o.last),
                                (LINK, _) => (1, if o.last > o.start { e - o.last } else { e - o.start - 1 }),
                                _ => {
                                    let alt = if o.last > o.start { o.last } else { (o.start + 2).min(e) };
                                    (2, e - alt)
                                }
                            };
                            raw.push(RawSpan { start: o.start, end: e, open: op, close: cl, kind: o.kind, arg: 0, info: o.info });
                        }
                        last_end = e;
                        continue;
                    }
                    TagEnd::Item => {
                        items.pop();
                    }
                    TagEnd::List(_) => {
                        lists.pop();
                    }
                    _ => {}
                }
                if implicit {
                    implicit = false;
                    in_leaf = false;
                }
                if matches!(
                    tag,
                    TagEnd::Paragraph | TagEnd::Heading(_) | TagEnd::CodeBlock | TagEnd::HtmlBlock | TagEnd::Table
                ) {
                    in_leaf = false;
                    in_code = false;
                }
                depth = depth.saturating_sub(1);
            }
            Event::Text(t) if !in_code => {
                if b.get(s) == Some(&b'&') && e - s > 2 && b[e - 1] == b';' && &src[s..e] != &*t {
                    let info = put(&t);
                    raw.push(RawSpan { start: s, end: e, open: 0, close: 0, kind: ENTITY, arg: 0, info });
                } else {
                    if s > base && b[s - 1] == b'\\' && last_end < s && b[s].is_ascii_punctuation() {
                        raw.push(RawSpan { start: s - 1, end: s, open: 1, close: 0, kind: HIDE, arg: 0, info: (0, 0) });
                    }
                    let in_link = open.iter().any(|o| o.kind == LINK || o.kind == IIMAGE);
                    if !in_link {
                        let li = leaves.len() - 1;
                        match runs.last_mut() {
                            Some(r) if r.1 == s && r.2 == li => r.1 = e,
                            _ => runs.push((s, e, li)),
                        }
                    }
                }
            }
            Event::Code(_) => {
                let n = b[s..e].iter().take_while(|&&c| c == b'`').count();
                let (mut op, mut cl) = (n, n);
                if e - s > 2 * n + 2 && b[s + n] == b' ' && b[e - n - 1] == b' ' && !src[s + n..e - n].trim().is_empty() {
                    op += 1;
                    cl += 1;
                }
                raw.push(RawSpan { start: s, end: e, open: op, close: cl, kind: ICODE, arg: 0, info: (0, 0) });
            }
            Event::InlineMath(t) => {
                let info = put(&t);
                raw.push(RawSpan { start: s, end: e, open: 1, close: 1, kind: IMATH, arg: 0, info });
            }
            Event::DisplayMath(t) => {
                let info = put(&t);
                raw.push(RawSpan { start: s, end: e, open: 2, close: 2, kind: IMATH, arg: 1, info });
            }
            Event::FootnoteReference(_) => {
                raw.push(RawSpan { start: s, end: e, open: 2, close: 1, kind: FOOTREF, arg: 0, info: (0, 0) });
            }
            Event::InlineHtml(t) => inline_html(&t, s, e, &mut tags, &mut raw, &mut put),
            Event::HardBreak => {
                if b.get(s) == Some(&b'\\') {
                    raw.push(RawSpan { start: s, end: s + 1, open: 1, close: 0, kind: HIDE, arg: 0, info: (0, 0) });
                }
            }
            Event::TaskListMarker(done) => {
                if let Some(&i) = items.last()
                    && let Kind::Item { task, box_at, content, .. } = &mut conts[i].kind
                {
                    *task = if done { 4 } else { 3 };
                    *box_at = s;
                    *content = if matches!(b.get(e), Some(b' ' | b'\t')) { e + 1 } else { e };
                }
            }
            Event::Rule => {
                if depth == 0 {
                    tops.push((s, e));
                }
                if implicit {
                    implicit = false;
                    in_leaf = false;
                }
                leaves.push(leaf(RULE, 0, s, e, (0, 0)));
            }
            _ => {}
        }
        last_end = e;
    }

    scan_runs(src, &runs, &mut raw, &mut put);

    let u = Utf16::new(src);
    let mut doc = Doc::default();
    lines(src, b, &u, &conts, &leaves, &tops, &mut raw, &mut doc);

    raw.sort_by(|a, b| a.start.cmp(&b.start).then(b.end.cmp(&a.end)));
    doc.spans = raw
        .iter()
        .map(|r| {
            let start = u.at(r.start);
            let len = u.at(r.end) - start;
            let (open, close) = if r.kind == CELL {
                (r.open as u32, 0)
            } else if r.open + r.close > r.end - r.start {
                (0, 0)
            } else {
                (u.at(r.start + r.open) - start, start + len - u.at(r.end - r.close))
            };
            Span { start, len, open, close, info: r.info.0, info_len: r.info.1, kind: r.kind, arg: r.arg, pad: [0; 2] }
        })
        .collect();
    doc.leaves = leaves
        .iter()
        .map(|l| {
            let s = u.at(l.start);
            LeafOut { start: s, len: u.at(l.end) - s, info: l.info.0, info_len: l.info.1 }
        })
        .collect();
    doc.blob = blob;
    chunks(b, &mut doc, &u);
    doc
}

fn inline_html(
    t: &str, s: usize, e: usize, tags: &mut Vec<(String, usize, usize, (u32, u32))>, raw: &mut Vec<RawSpan>,
    put: &mut impl FnMut(&str) -> (u32, u32),
) {
    let body = t.trim_start_matches('<');
    let closing = body.starts_with('/');
    let name: String =
        body.trim_start_matches('/').chars().take_while(|c| c.is_ascii_alphanumeric()).collect::<String>().to_ascii_lowercase();
    let kind = match name.as_str() {
        "b" | "strong" => STRONG,
        "i" | "em" => EM,
        "s" | "del" | "strike" => STRIKE,
        "code" => ICODE,
        "u" | "ins" => UNDER,
        "kbd" => KBD,
        "mark" => MARK,
        "sub" => SUB,
        "sup" => SUP,
        "a" => LINK,
        "img" => IIMAGE,
        _ => 0,
    };
    let attr = |key: &str| {
        let p = t.find(&format!("{key}="))? + key.len() + 1;
        let q = t.as_bytes().get(p).copied()?;
        if q == b'"' || q == b'\'' {
            t[p + 1..].split(q as char).next()
        } else {
            t[p..].split([' ', '>']).next()
        }
    };
    if kind == IIMAGE {
        let info = put(attr("src").unwrap_or(""));
        raw.push(RawSpan { start: s, end: e, open: e - s, close: 0, kind, arg: 1, info });
    } else if kind != 0 && closing {
        if let Some(i) = tags.iter().rposition(|x| x.0 == name) {
            let (_, os, oe, info) = tags.remove(i);
            raw.push(RawSpan { start: os, end: e, open: oe - os, close: e - s, kind, arg: 0, info });
        }
    } else if kind != 0 && !t.ends_with("/>") {
        let info = if kind == LINK { put(attr("href").unwrap_or("")) } else { (0, 0) };
        tags.push((name, s, e, info));
    } else {
        raw.push(RawSpan { start: s, end: e, open: 0, close: 0, kind: TAG, arg: (name == "br") as u8, info: (0, 0) });
    }
}

fn scan_runs(
    src: &str, runs: &[(usize, usize, usize)], raw: &mut Vec<RawSpan>, put: &mut impl FnMut(&str) -> (u32, u32),
) {
    let mut mark: Option<(usize, usize)> = None;
    for &(s, e, leaf) in runs {
        let t = &src[s..e];
        let b = src.as_bytes();
        let mut from = 0;
        while let Some(p) = ["https://", "http://", "www."].iter().filter_map(|k| t[from..].find(k)).min() {
            let us = s + from + p;
            let boundary = us == 0 || !b[us - 1].is_ascii_alphanumeric();
            let mut ue = us;
            while ue < e && !b[ue].is_ascii_whitespace() && b[ue] != b'<' {
                ue += 1;
            }
            // GFM: trailing punctuation and unbalanced ')' are not part of the link.
            while ue > us {
                let c = b[ue - 1];
                let unbalanced = c == b')' && {
                    let x = &b[us..ue];
                    x.iter().filter(|&&c| c == b')').count() > x.iter().filter(|&&c| c == b'(').count()
                };
                if matches!(c, b'?' | b'!' | b'.' | b',' | b':' | b'*' | b'_' | b'~' | b'\'' | b'"' | b';') || unbalanced {
                    ue -= 1;
                } else {
                    break;
                }
            }
            if boundary && ue - us > 8 {
                let u = &src[us..ue];
                let info = if u.starts_with("www.") { put(&format!("http://{u}")) } else { put(u) };
                raw.push(RawSpan { start: us, end: ue, open: 0, close: 0, kind: URL, arg: 0, info });
            }
            from = (ue.max(us + 4) - s).min(t.len());
            while !t.is_char_boundary(from) {
                from += 1;
            }
        }
        let mut i = s;
        while i + 1 < e {
            if b[i] == b'=' && b[i + 1] == b'=' {
                let mut j = i;
                while j < e && b[j] == b'=' {
                    j += 1;
                }
                if j - i == 2 {
                    match mark {
                        Some((m, l)) if l == leaf && !b[i - 1].is_ascii_whitespace() && i > m + 2 => {
                            raw.push(RawSpan { start: m, end: j, open: 2, close: 2, kind: MARK, arg: 0, info: (0, 0) });
                            mark = None;
                        }
                        _ if j < src.len() && !b[j].is_ascii_whitespace() => mark = Some((i, leaf)),
                        _ => {}
                    }
                }
                i = j;
            } else {
                i += 1;
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn lines(
    src: &str, b: &[u8], u: &Utf16, conts: &[Container], leaves: &[Leaf], tops: &[(usize, usize)], raw: &mut Vec<RawSpan>,
    doc: &mut Doc,
) {
    let mut active: Vec<usize> = Vec::new();
    let (mut ci, mut li, mut ti) = (0, 0, 0);
    let mut ls = 0;
    let mut quotes: Vec<usize> = Vec::new();
    let mut chunk_ids: Vec<usize> = Vec::new();
    let mut hl: Option<(usize, Highlighter)> = None;
    let mut fence: (usize, u8, usize) = (usize::MAX, 0, 0);
    loop {
        let nl = src[ls..].find('\n').map(|p| ls + p);
        let le = nl.unwrap_or(src.len());
        let ov = nl.map_or(le, |n| n + 1).max(ls + 1); // overlap end, newline included
        active.retain(|&i| conts[i].end > ls);
        while ci < conts.len() && conts[ci].start < ov {
            if conts[ci].end > ls {
                active.push(ci);
            }
            ci += 1;
        }
        while li < leaves.len() && leaves[li].end <= ls {
            li += 1;
        }
        while ti < tops.len() && tops[ti].1 <= ls {
            ti += 1;
        }
        let mut line = Line { start: u.at(ls), len: 0, leaf: u32::MAX, ..Default::default() };
        let mut p = ls;
        let mut quote_id = usize::MAX;
        let empty = src[ls..le].trim().is_empty();
        for &i in &active {
            match &conts[i].kind {
                Kind::Quote(c) => {
                    let q = skip_ws(b, p, le, 3);
                    if q < le && b[q] == b'>' {
                        p = q + 1;
                        if p < le && (b[p] == b' ' || b[p] == b'\t') {
                            p += 1;
                        }
                    } else if empty {
                        continue;
                    }
                    if quote_id == usize::MAX {
                        quote_id = i;
                        line.callout = *c;
                    }
                    line.quote += 1;
                }
                Kind::Item { ordinal, task, box_at, content, indent } => {
                    line.indent += 1;
                    if conts[i].start >= ls {
                        p = (*content).clamp(p, le);
                        (line.marker, line.aux) = match (*task, ordinal) {
                            (0, None) => (1, 0),
                            (0, Some(n)) => (2, *n as u32),
                            (t, _) => (t, u.at(*box_at) - u.at(ls)),
                        };
                    } else {
                        p = skip_ws(b, p, le, *indent);
                    }
                }
                Kind::Foot => {
                    if conts[i].start < ls {
                        p = skip_ws(b, p, le, 4);
                    }
                }
            }
        }
        let rest_blank = src[p..le].trim().is_empty();
        let covered = li < leaves.len() && leaves[li].start < ov && leaves[li].end > ls;
        let verbatim = covered && matches!(leaves[li].kind, CODE | HTML | META);
        if covered && (!rest_blank || verbatim) {
            let l = &leaves[li];
            line.leaf = li as u32;
            line.kind = l.kind;
            line.level = l.level;
            let first = l.start >= ls;
            let last = l.end <= ov || src[ov.min(src.len())..l.end.max(ov.min(src.len()))].trim().is_empty();
            line.flags = first as u8 | (last as u8) << 1;
            match l.kind {
                PARA => {
                    if l.images == 1 && l.maths == 0 && l.others == 0 {
                        line.kind = IMAGE;
                    } else if l.maths == 1 && l.images == 0 && l.others == 0 {
                        line.kind = MATH;
                    } else {
                        p = skip_ws(b, p, le, 3);
                    }
                }
                HEADING => {
                    let h = skip_ws(b, p, le, 3);
                    if b.get(h) == Some(&b'#') && first {
                        let n = h + b[h..le].iter().take_while(|&&c| c == b'#').count();
                        let t = skip_ws(b, n, le, 64);
                        // `#` alone stays visible until there is a space after it.
                        p = if t > n { t } else { h };
                        let body = src[p..le].trim_end();
                        let cut = body.trim_end_matches('#');
                        if cut.len() < body.len() && (cut.is_empty() || cut.ends_with([' ', '\t'])) && t > n {
                            let at = p + cut.trim_end().len();
                            if at < le {
                                raw.push(RawSpan { start: at, end: le, open: le - at, close: 0, kind: HIDE, arg: 0, info: (0, 0) });
                            }
                        }
                    } else if last && !first {
                        line.kind = UNDERLINE;
                    }
                }
                CODE => {
                    if l.fenced {
                        let f = skip_ws(b, p, le, 3);
                        if first {
                            let c = b.get(f).copied().unwrap_or(b'`');
                            fence = (li, c, b[f..le].iter().take_while(|&&x| x == c).count());
                            line.kind = FENCE;
                            let name = &doc_info(src, l);
                            hl = Some((li, Highlighter::new(name)));
                        } else if last && fence.0 == li {
                            let t = src[f..le].trim_end().as_bytes();
                            if t.len() >= fence.2 && !t.is_empty() && t.iter().all(|&x| x == fence.1) {
                                line.kind = FENCE;
                            }
                        }
                        if line.kind == CODE
                            && let Some((i, h)) = &mut hl
                            && *i == li
                        {
                            h.line(&src[p..le], |a, n, k| {
                                let (mut x, mut y) = (p + a, p + a + n);
                                while !src.is_char_boundary(x) { x -= 1 }
                                while y < le && !src.is_char_boundary(y) { y += 1 }
                                raw.push(RawSpan { start: x, end: y.min(le), open: 0, close: 0, kind: k, arg: 0, info: (0, 0) });
                            });
                        }
                    } else {
                        p = skip_ws(b, p, le, 4);
                    }
                }
                ROW => {
                    let t = src[p..le].trim();
                    let second = !first && doc.lines.last().is_some_and(|x| x.leaf == li as u32 && x.flags & 1 != 0);
                    if second && t.bytes().all(|c| matches!(c, b'|' | b'-' | b':' | b' ' | b'\t')) {
                        line.kind = ROW_SEP;
                    }
                }
                _ => {}
            }
        } else if !rest_blank {
            line.kind = if line.callout > 0 && src[p..le].trim_start().starts_with("[!") { CALLOUT } else { REFDEF };
        } else if line.marker != 0 {
            line.kind = PARA;
        }
        line.len = u.at(le) - line.start;
        line.prefix = u.at(p.min(le)) - line.start;
        doc.lines.push(line);
        quotes.push(quote_id);
        chunk_ids.push(if ti < tops.len() && tops[ti].0 < ov { ti * 2 + 1 } else { ti * 2 });
        match nl {
            Some(n) => ls = n + 1,
            None => break,
        }
    }

    // Quote edges and paragraph gaps need the neighbours.
    let n = doc.lines.len();
    for i in 0..n {
        if quotes[i] != usize::MAX {
            if i == 0 || quotes[i - 1] != quotes[i] {
                doc.lines[i].flags |= 4;
            }
            if i + 1 == n || quotes[i + 1] != quotes[i] {
                doc.lines[i].flags |= 8;
            }
        }
        if doc.lines[i].kind == BLANK && i > 0 && i + 1 < n && doc.lines[i - 1].kind != BLANK {
            doc.lines[i].flags |= 16;
        }
    }
    let mut i = 0;
    while i < n {
        let mut j = i + 1;
        while j < n && chunk_ids[j] == chunk_ids[i] {
            j += 1;
        }
        doc.chunks.push(Chunk { line0: i as u32, lines: (j - i) as u32, ..Default::default() });
        i = j;
    }
}

fn doc_info(src: &str, l: &Leaf) -> String {
    let line = src[l.start..l.end].lines().next().unwrap_or("");
    line.trim_start_matches(['`', '~', ' ']).split([' ', ',', '{']).next().unwrap_or("").to_string()
}

fn chunks(b: &[u8], doc: &mut Doc, u: &Utf16) {
    let total = u.at(b.len());
    let mut byte = 0usize;
    let mut sp = 0usize;
    for k in 0..doc.chunks.len() {
        let c = doc.chunks[k];
        let start = doc.lines[c.line0 as usize].start;
        let next = (c.line0 + c.lines) as usize;
        let end = if next < doc.lines.len() { doc.lines[next].start } else { total };
        let mut h = DefaultHasher::new();
        // Walk the same number of lines in bytes.
        let mut e = byte;
        for _ in 0..c.lines {
            e = b[e..].iter().position(|&x| x == b'\n').map_or(b.len(), |p| e + p + 1);
        }
        h.write(&b[byte..e]);
        byte = e;
        for l in &doc.lines[c.line0 as usize..next] {
            h.write_u32(l.start - start);
            h.write_u32(l.prefix);
            h.write_u32(l.aux);
            h.write(&[l.kind, l.level, l.quote, l.indent, l.marker, l.flags, l.callout]);
        }
        let s0 = sp;
        while sp < doc.spans.len() && (doc.spans[sp].start < end || next == doc.lines.len()) {
            let s = &doc.spans[sp];
            h.write_u32(s.start - start);
            h.write_u32(s.len);
            h.write_u32(s.open);
            h.write(&[s.kind, s.arg]);
            h.write(&doc.blob[s.info as usize..(s.info + s.info_len) as usize]);
            sp += 1;
        }
        let c = &mut doc.chunks[k];
        c.start = start;
        c.len = end - start;
        c.span0 = s0 as u32;
        c.spans = (sp - s0) as u32;
        c.hash = h.finish();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn kinds(s: &str) -> Vec<u8> {
        parse(s).lines.iter().map(|l| l.kind).collect()
    }
    /// Visible text of a line: without the prefix and hidden inline markers.
    fn visible(s: &str) -> String {
        let d = parse(s);
        let mut t: Vec<Option<u16>> = s.encode_utf16().map(Some).collect();
        for l in &d.lines {
            for i in l.start..l.start + l.prefix {
                t[i as usize] = None;
            }
        }
        for x in d.spans.iter().filter(|x| x.kind < 40 && x.kind != CELL) {
            for i in (x.start..x.start + x.open).chain(x.start + x.len - x.close..x.start + x.len) {
                t[i as usize] = None;
            }
        }
        String::from_utf16(&t.into_iter().flatten().collect::<Vec<_>>()).unwrap()
    }

    #[test]
    fn blocks() {
        assert_eq!(kinds("# a\n\ntext\n\n---\n"), [HEADING, BLANK, PARA, BLANK, RULE, BLANK]);
        assert_eq!(kinds("a\n===\n"), [HEADING, UNDERLINE, BLANK]);
        assert_eq!(kinds("```js\nlet a\n\nb\n```\n"), [FENCE, CODE, CODE, CODE, FENCE, BLANK]);
        assert_eq!(kinds("|a|b|\n|-|-|\n|1|2|"), [ROW, ROW_SEP, ROW]);
        assert_eq!(kinds("---\nt: 1\n---\n# x"), [META, META, META, HEADING]);
        assert_eq!(kinds("> [!NOTE]\n> hi"), [CALLOUT, PARA]);
        assert_eq!(kinds("![a](b.png)\n\n$$\nx\n$$"), [IMAGE, BLANK, MATH, MATH, MATH]);
        assert_eq!(kinds("[a]: http://x.y\n"), [REFDEF, BLANK]);
        assert_eq!(kinds(""), [BLANK]);
    }

    #[test]
    fn markers_are_hidden() {
        assert_eq!(visible("## Hello **bold** and *it* ##"), "Hello bold and it");
        assert_eq!(visible("- a\n  - [x] b\n    c\n3. d"), "a\nb\nc\nd");
        assert_eq!(visible("> - q `x`\n>   r"), "q x\nr");
        assert_eq!(visible("[t](http://a.b) [[W|w]] [[Z]] ~~s~~ ==m== \\*"), "t w Z s m *");
        assert_eq!(visible("ăîș **țâ** 🎉 _x_"), "ăîș țâ 🎉 x");
        assert_eq!(visible("<kbd>K</kbd> <b>x</b>"), "K x");
        assert_eq!(visible("[a [b] c](u) [r][x]\n\n[x]: /u"), "a [b] c r\n\n[x]: /u");
    }

    #[test]
    fn details() {
        let d = parse("1. a\n2. b\n");
        assert_eq!((d.lines[0].marker, d.lines[0].aux, d.lines[1].aux), (2, 1, 2));
        let d = parse("see https://a.b/c_d_e). ok");
        let s = d.spans.iter().find(|s| s.kind == URL).unwrap();
        assert_eq!((s.start, s.len), (4, 17));
        let d = parse("|a|b|\n|:-:|--:|\n| x \\| y | |\n");
        let c: Vec<_> = d.spans.iter().filter(|s| s.kind == CELL).collect();
        assert_eq!(c.len(), 4);
        assert_eq!((c[2].len, c[3].len, c[0].arg, c[1].arg), (6, 0, 1, 2));
    }

    #[test]
    fn unchanged_chunks_keep_their_hash() {
        let a = parse("# a\n\none\n\n- x\n- y\n");
        let b = parse("# a\n\none two\n\n- x\n- y\n");
        assert_eq!(a.chunks.first().unwrap().hash, b.chunks.first().unwrap().hash);
        assert_eq!(a.chunks[4].hash, b.chunks[4].hash);
        assert_ne!(a.chunks[2].hash, b.chunks[2].hash);
    }

    /// Never panics and always covers the whole text, whatever the input.
    #[test]
    fn survives_garbage() {
        let bits = ["#", " ", "\n", "- ", "> ", "`", "```", "|", "*", "_", "[", "](", ")", "$", "ă", "🎉", "\\", "<b>", "</b>", "1. ",
            "    ", "\t", "---", "==", "[ ] ", "&amp;", "[^1]", ": ", "http://", "![", "~~", "[[", "]]", "\r"];
        let mut x = 7u64;
        for _ in 0..60_000 {
            let mut s = String::new();
            for _ in 0..(x % 24) {
                x = x.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                s.push_str(bits[(x >> 33) as usize % bits.len()]);
            }
            x = x.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407) >> 1;
            let d = parse(&s);
            let total = s.encode_utf16().count() as u32;
            assert_eq!(d.lines.len(), s.matches('\n').count() + 1);
            for l in &d.lines {
                assert!(l.prefix <= l.len && l.start + l.len <= total, "{s:?}");
            }
            for p in &d.spans {
                assert!(p.start + p.len <= total, "{s:?}");
                if p.kind != CELL {
                    assert!(p.open + p.close <= p.len, "{s:?} kind {}", p.kind);
                }
            }
        }
    }
}
