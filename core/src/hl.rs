//! Tiny line-based syntax highlighter for fenced code. No grammars, no regex, no allocations per token.

pub const KEYWORD: u8 = 40;
pub const STRING: u8 = 41;
pub const COMMENT: u8 = 42;
pub const NUMBER: u8 = 43;
pub const TYPE: u8 = 44;
pub const FUNC: u8 = 45;
pub const ADDED: u8 = 46;
pub const REMOVED: u8 = 47;

struct Lang {
    line: &'static [&'static str],
    block: Option<(&'static str, &'static str)>,
    quotes: &'static [u8],
    words: &'static str,
    nocase: bool,
}

const C_WORDS: &str = " abstract actor any as assert async await bool break byte case catch char class const constexpr continue convenience crate default defer deinit delete do double dyn else enum explicit export extends extension extern false fallthrough fileprivate final finally float fn for foreach from func function get go goto guard if impl implements import in indirect inline init inout instanceof int interface internal is lateinit lazy let long loop macro match mod module move mut mutating namespace new nil null nullptr object of open operator override package private protected protocol pub public range readonly record ref required return sealed select self Self short signed sizeof some static struct subscript super suspend switch template this throw throws trait true try type typealias typedef typeof undefined union unowned unsafe unsigned use using val var virtual void volatile weak when where while with yield ";
const PY_WORDS: &str = " False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return self try while with yield begin do end elsif ensure module next nil redo require rescue retry then undef unless until true false puts ";
const SH_WORDS: &str = " if then else elif fi for in do done while until case esac function return export local readonly declare set unset source alias cd echo exit sudo true false FROM RUN COPY WORKDIR ENV EXPOSE CMD ENTRYPOINT ARG ifeq endif ";
const SQL_WORDS: &str = " add all alter and any as asc begin between by cascade case check column commit constraint count create cross database default delete desc distinct drop else end exists false foreign from full function group having if ilike in index inner insert into is join key left like limit not null offset on or order outer primary references returning right rollback select set table then transaction trigger true truncate union unique update using values view when where with ";
const CSS_WORDS: &str = " @media @import @keyframes @font-face @supports @layer @apply important from to ";

fn lang(name: &str) -> Option<Lang> {
    let l = |line, block, quotes, words| Lang { line, block, quotes, words, nocase: false };
    Some(match name.to_ascii_lowercase().as_str() {
        "js" | "javascript" | "jsx" | "ts" | "typescript" | "tsx" | "mjs" | "go" | "golang" | "java" | "kotlin" | "kt"
        | "c" | "h" | "cpp" | "c++" | "cs" | "csharp" | "dart" | "scala" | "zig" | "json5" | "jsonc" | "objc"
        | "groovy" | "solidity" => l(&["//"], Some(("/*", "*/")), b"\"'`", C_WORDS),
        "swift" => l(&["//"], Some(("/*", "*/")), b"\"", C_WORDS),
        "rust" | "rs" => l(&["//"], Some(("/*", "*/")), b"\"", C_WORDS),
        "php" => l(&["//", "#"], Some(("/*", "*/")), b"\"'", C_WORDS),
        "json" => l(&[], None, b"\"", " true false null "),
        "py" | "python" => l(&["#"], Some(("\"\"\"", "\"\"\"")), b"\"'", PY_WORDS),
        "rb" | "ruby" | "elixir" | "ex" => l(&["#"], None, b"\"'", PY_WORDS),
        "sh" | "bash" | "zsh" | "shell" | "console" | "fish" | "dockerfile" | "docker" | "make" | "makefile" => {
            l(&["#"], None, b"\"'", SH_WORDS)
        }
        "yaml" | "yml" | "toml" | "ini" | "conf" | "env" => l(&["#", ";"], None, b"\"'", " true false null yes no on off "),
        "sql" | "postgres" | "postgresql" | "mysql" | "sqlite" => {
            Lang { line: &["--"], block: Some(("/*", "*/")), quotes: b"'\"", words: SQL_WORDS, nocase: true }
        }
        "css" | "scss" | "less" => l(&[], Some(("/*", "*/")), b"\"'", CSS_WORDS),
        "html" | "xml" | "svg" | "vue" | "svelte" | "astro" => l(&[], Some(("<!--", "-->")), b"\"'", ""),
        "lua" | "haskell" | "hs" => l(&["--"], None, b"\"'", PY_WORDS),
        _ => return None,
    })
}

pub struct Highlighter {
    lang: Option<Lang>,
    diff: bool,
    markup: bool,
    in_block: bool,
}

impl Highlighter {
    pub fn new(name: &str) -> Self {
        let n = name.to_ascii_lowercase();
        Highlighter {
            lang: lang(name),
            diff: n == "diff" || n == "patch",
            markup: matches!(n.as_str(), "html" | "xml" | "svg" | "vue" | "svelte" | "astro"),
            in_block: false,
        }
    }

    /// Highlights one line. `emit(start, len, kind)` gets byte offsets inside `s`.
    pub fn line(&mut self, s: &str, mut emit: impl FnMut(usize, usize, u8)) {
        if self.diff {
            match s.as_bytes().first() {
                Some(b'+') => emit(0, s.len(), ADDED),
                Some(b'-') => emit(0, s.len(), REMOVED),
                Some(b'@') => emit(0, s.len(), COMMENT),
                _ => {}
            }
            return;
        }
        let Some(lang) = &self.lang else { return };
        let b = s.as_bytes();
        let mut i = 0;
        while i < b.len() {
            if self.in_block {
                let end = lang.block.unwrap().1;
                match s[i..].find(end) {
                    Some(p) => {
                        emit(i, p + end.len(), COMMENT);
                        i += p + end.len();
                        self.in_block = false;
                    }
                    None => {
                        emit(i, b.len() - i, COMMENT);
                        return;
                    }
                }
                continue;
            }
            let rest = &b[i..];
            if let Some((open, _)) = lang.block
                && rest.starts_with(open.as_bytes())
            {
                emit(i, open.len(), COMMENT);
                i += open.len();
                self.in_block = true;
                continue;
            }
            if lang.line.iter().any(|c| rest.starts_with(c.as_bytes())) && (i == 0 || b[i - 1] != b':') {
                emit(i, b.len() - i, COMMENT);
                return;
            }
            let c = b[i];
            if lang.quotes.contains(&c) {
                let mut j = i + 1;
                while j < b.len() && b[j] != c {
                    j += if b[j] == b'\\' { 2 } else { 1 };
                }
                let j = (j + 1).min(b.len());
                emit(i, j - i, STRING);
                i = j;
            } else if c.is_ascii_digit() {
                let mut j = i + 1;
                while j < b.len() && (b[j].is_ascii_alphanumeric() || b[j] == b'.' || b[j] == b'_') {
                    j += 1;
                }
                emit(i, j - i, NUMBER);
                i = j;
            } else if self.markup && c == b'<' {
                let mut j = i + 1;
                while j < b.len() && (b[j].is_ascii_alphanumeric() || matches!(b[j], b'/' | b'-' | b'!' | b':')) {
                    j += 1;
                }
                emit(i, j - i, KEYWORD);
                i = j;
            } else if c.is_ascii_alphabetic() || c == b'_' || c == b'@' || c == b'$' || c >= 0x80 {
                let mut j = i + 1;
                while j < b.len() && (b[j].is_ascii_alphanumeric() || b[j] == b'_' || b[j] >= 0x80) {
                    j += 1;
                }
                let w = &s[i..j];
                let known = |w: &str| {
                    lang.words.match_indices(w).any(|(p, _)| {
                        let k = lang.words.as_bytes();
                        p > 0 && k[p - 1] == b' ' && k[p + w.len()] == b' '
                    })
                };
                if (lang.nocase && known(&w.to_ascii_lowercase())) || (!lang.nocase && known(w)) {
                    emit(i, j - i, KEYWORD);
                } else if b.get(j) == Some(&b'(') {
                    emit(i, j - i, FUNC);
                } else if c.is_ascii_uppercase() {
                    emit(i, j - i, TYPE);
                }
                i = j;
            } else {
                i += 1;
            }
        }
    }
}
