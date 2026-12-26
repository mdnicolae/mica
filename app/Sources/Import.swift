import AppKit

/// Turns the HTML that Apple Notes hands out into Markdown.
struct NotesHTML {
    struct Style: Equatable { var bold = false, italic = false, under = false, strike = false, code = false, link: String? }
    private struct Run { var text: String, style: Style, size: CGFloat }
    private struct List { let ordered: Bool, indent: String; var n = 0 }

    private var runs: [Run] = [], out: [String] = [], blank = true
    private var styles: [(tag: String, style: Style, size: CGFloat)] = []
    private var lists: [List] = [], item: String?, heading = 0, quote = 0
    private var rows: [[String]] = [], cell: Int? = nil
    /// Inside a block, and whether it has text already: there a newline is one the user typed.
    private var depth = 0, begun = false
    /// The plain text without spaces, and how many newlines stand before each letter.
    private var letters: [UInt32] = [], breaks: [UInt8] = [], reached = 0

    /// How many newlines the plain text has between two runs that touch in the HTML.
    private mutating func lost(_ a: Run, _ b: Run) -> Int {
        func bare(_ s: String) -> [UInt32] { s.unicodeScalars.filter { !$0.properties.isWhitespace }.map(\.value) }
        let tail = Array(bare(a.text).suffix(16)), key = tail + bare(b.text).prefix(16)
        guard !tail.isEmpty, key.count > tail.count, key.count <= letters.count else { return 0 }
        func find(_ from: Int, _ to: Int) -> Int? {
            guard from <= to else { return nil }
            return (from...to).first { k in letters[k] == key[0] && letters[k..<(k + key.count)].elementsEqual(key) }
        }
        let last = letters.count - key.count
        guard let k = find(min(reached, last), last) ?? find(0, last) else { return 0 }
        reached = k + tail.count
        return Int(breaks[k + tail.count])
    }

    /// The runs of one line, cut where a newline was lost. The number says how many there were before each part.
    private mutating func parts() -> [(Int, [Run])] {
        var o: [(Int, [Run])] = [(0, [])], last: Run?
        for r in runs {
            if !r.text.allSatisfy(\.isWhitespace) {
                if let l = last, !letters.isEmpty { let n = lost(l, r); if n > 0 { o.append((n, [])) } }
                last = r
            }
            o[o.count - 1].1.append(r)
        }
        return o
    }
    private var style: Style { styles.last?.style ?? Style() }
    private var size: CGFloat { styles.last?.size ?? 0 }

    /// `title` is the name of the note. `picture` gets the number of an image and gives back its path.
    /// `plain` is the same note as plain text: Notes loses newlines in its HTML next to links and bold words, but not there.
    static func markdown(_ html: String, plain: String = "", title all: String, picture: (Int) -> String?) -> String {
        let title = firstLine(all)
        var p = NotesHTML()
        var n: UInt8 = 0
        for c in plain.unicodeScalars {
            if CharacterSet.newlines.contains(c) { n = min(n, 9) + 1 } else if !c.properties.isWhitespace { p.letters.append(c.value); p.breaks.append(n); n = 0 }
        }
        p.read(html, picture)
        p.flush()
        while p.out.first == "" { p.out.removeFirst() }
        // The first line of a note is its title.
        if let f = p.out.first, !f.hasPrefix("#"), !title.isEmpty {
            let bare = f.filter { !"*_`~\\ ".contains($0) }, want = title.filter { !"*_`~\\ ".contains($0) }
            if bare == want { p.out[0] = "# " + escape(title) } else { p.out.insert(contentsOf: ["# " + escape(title), ""], at: 0) }
            if p.out.count > 1, p.out[1] != "" { p.out.insert("", at: 1) }
        } else if p.out.isEmpty { p.out = ["# " + escape(title)] }
        while p.out.last == "" { p.out.removeLast() }
        return p.out.joined(separator: "\n") + "\n"
    }

    /// A title in Notes may have several lines. The first one is the name here, the others are text.
    static func firstLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
    }

    /// An older Mica wrote all lines of such a title as a heading, and then once more as text. Gives the note with one title,
    /// or nothing if the note does not look exactly like that.
    static func oneTitle(_ s: String) -> String? {
        var l = s.components(separatedBy: "\n")
        let parts = l[0].split(whereSeparator: \.isNewline).map(String.init)
        func bare(_ x: String) -> String {
            x.replacingOccurrences(of: "</?u>", with: "", options: .regularExpression).filter { !"*_`~\\ #".contains($0) }
        }
        let want = parts.map(bare).filter { !$0.isEmpty }
        guard l[0].hasPrefix("# "), parts.count > 1, let name = parts.first(where: { !bare($0).isEmpty }) else { return nil }
        var i = 1, first: Int?
        for (k, w) in want.enumerated() {
            while i < l.count, bare(l[i]).isEmpty { i += 1 }
            guard i < l.count, bare(l[i]) == w || k == want.count - 1 && bare(l[i]).hasPrefix(w) else { return nil }
            first = first ?? i
            i += 1
        }
        guard let f = first else { return nil }
        l.replaceSubrange(0...f, with: ["# " + name.drop { $0 == "#" || $0 == " " }.trimmingCharacters(in: .whitespaces)] + (f + 1 < l.count && l[f + 1].isEmpty ? [] : [""]))
        return l.joined(separator: "\n")
    }

    /// Images sit in the HTML as long base64 texts. They are taken out first.
    static func images(_ html: String) -> (String, [(ext: String, data: Data)]) {
        let s = html as NSString, out = NSMutableString()
        var found: [(String, Data)] = [], at = 0
        while true {
            let r = s.range(of: "src=\"data:", range: NSRange(location: at, length: s.length - at))
            guard r.length > 0 else { break }
            let from = NSMaxRange(r), end = s.range(of: "\"", range: NSRange(location: from, length: s.length - from))
            guard end.length > 0 else { break }
            let comma = s.range(of: ",", range: NSRange(location: from, length: end.location - from))
            out.append(s.substring(with: NSRange(location: at, length: r.location - at)))
            if comma.length > 0, let d = Data(base64Encoded: s.substring(with: NSRange(location: comma.location + 1, length: end.location - comma.location - 1)), options: .ignoreUnknownCharacters) {
                let kind = s.substring(with: NSRange(location: from, length: comma.location - from)).components(separatedBy: ";")[0]
                let ext = ["image/jpeg": "jpg", "image/svg+xml": "svg", "image/tiff": "tiff"][kind] ?? kind.replacingOccurrences(of: "image/", with: "")
                out.append("src=\"mica:\(found.count)\"")
                found.append((ext, d))
            } else { out.append("src=\"\"") }
            at = end.location + 1
        }
        out.append(s.substring(from: at))
        return (out as String, found)
    }

    private mutating func read(_ html: String, _ picture: (Int) -> String?) {
        let u = Array(html.utf8)
        var i = 0
        func text(_ a: Int, _ b: Int) -> String { String(decoding: u[a..<b], as: UTF8.self) }
        while i < u.count {
            if u[i] == 60 { // <
                var j = i + 1, q: UInt8 = 0
                while j < u.count, q != 0 || u[j] != 62 { if u[j] == 34 || u[j] == 39 { q = q == 0 ? u[j] : q == u[j] ? 0 : q }; j += 1 }
                tag(text(i + 1, min(j, u.count)), picture)
                i = j + 1
            } else {
                var j = i
                while j < u.count, u[j] != 60 { j += 1 }
                let lines = Self.decode(text(i, j)).split(omittingEmptySubsequences: false) { $0.isNewline }
                for (k, t) in lines.enumerated() {
                    if k > 0, depth > 0 { lineBreak() }
                    guard !t.isEmpty else { continue }
                    runs.append(Run(text: String(t), style: style, size: size))
                    if !t.allSatisfy(\.isWhitespace) { begun = true }
                }
                i = j
            }
        }
    }

    private static func attribute(_ n: String, _ t: String) -> String? {
        guard let r = t.range(of: n + "=\"", options: .caseInsensitive), let e = t[r.upperBound...].firstIndex(of: "\"") else { return nil }
        return decode(String(t[r.upperBound..<e]))
    }

    private mutating func lineBreak() {
        if cell != nil { runs.append(Run(text: " ", style: Style(), size: 0)) }
        else if runs.contains(where: { !$0.text.allSatisfy(\.isWhitespace) }) { flush() }
        else if begun { newline() }
    }

    private mutating func tag(_ t: String, _ picture: (Int) -> String?) {
        let close = t.hasPrefix("/"), name = String(t.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }).lowercased()
        if ["div", "p", "li", "h1", "h2", "h3", "h4", "h5", "h6"].contains(name) { depth = max(0, depth + (close ? -1 : 1)); begun = false }
        switch name {
        case "b", "strong", "i", "em", "u", "strike", "s", "del", "tt", "code", "a", "span", "font":
            if close {
                if let k = styles.lastIndex(where: { $0.tag == name }) { styles.remove(at: k) }
                return
            }
            var s = style, z = size
            switch name {
            case "b", "strong": s.bold = true
            case "i", "em": s.italic = true
            case "u": s.under = true
            case "strike", "s", "del": s.strike = true
            case "tt", "code": s.code = true
            case "a": s.link = Self.attribute("href", t)
            default:
                if let c = Self.attribute("style", t), let r = c.range(of: "font-size:"),
                   let v = Double(c[r.upperBound...].drop { $0 == " " }.prefix { $0.isNumber || $0 == "." }) { z = v }
            }
            styles.append((name, s, z))
        case "br": if cell == nil { if runs.isEmpty { newline() } else { flush() } } else { runs.append(Run(text: " ", style: Style(), size: 0)) }
        case "h1", "h2", "h3", "h4", "h5", "h6":
            if cell == nil { flush() }
            heading = close ? 0 : Int(name.suffix(1))!
        case "div", "p": if cell == nil { flush() } else if !runs.isEmpty { runs.append(Run(text: " ", style: Style(), size: 0)) }
        case "blockquote":
            flush()
            quote = max(0, quote + (close ? -1 : 1))
            if close { gap() }
        case "ul", "ol":
            flush()
            if close { _ = lists.popLast(); if lists.isEmpty { gap() } } else {
                if lists.isEmpty { gap() }
                let up = lists.last
                lists.append(List(ordered: name == "ol", indent: up.map { $0.indent + ($0.ordered ? "   " : "  ") } ?? ""))
            }
        case "li":
            flush()
            guard !close, !lists.isEmpty else { item = nil; return }
            lists[lists.count - 1].n += 1
            let l = lists[lists.count - 1]
            item = l.indent + (l.ordered ? "\(l.n). " : "- ")
        case "table":
            if !close { flush(); rows = [] } else {
                cell = nil
                let w = rows.map(\.count).max() ?? 0
                if w > 0 {
                    gap()
                    for (i, r) in rows.enumerated() {
                        out.append("| " + (r + Array(repeating: "", count: w - r.count)).joined(separator: " | ") + " |")
                        if i == 0 { out.append("|" + String(repeating: " --- |", count: w)) }
                    }
                    blank = false
                    gap()
                }
                rows = []
            }
        case "tr": if !close { rows.append([]) }
        case "td", "th":
            if !close { cell = rows.count; runs = []; if rows.isEmpty { rows = [[]] } } else {
                let all = parts().flatMap { n, r in n > 0 ? [Run(text: " ", style: Style(), size: 0)] + r : r }
                rows[rows.count - 1].append(Self.inline(all.map { ($0.text, $0.style) }).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "|", with: "\\|"))
                runs = []
                cell = nil
            }
        case "img":
            guard let s = Self.attribute("src", t), s.hasPrefix("mica:"), let n = Int(s.dropFirst(5)), let p = picture(n) else { return }
            if cell != nil { return runs.append(Run(text: "![](\(p))", style: Style(link: "!"), size: 0)) }
            flush()
            gap()
            out.append("![](\(p))")
            blank = false
            gap()
        default: break
        }
    }

    private mutating func newline() { if !blank { out.append(""); blank = true } }
    private mutating func gap() { newline() }

    /// Ends the line that is being read.
    private mutating func flush() {
        for (n, r) in parts() {
            if n > 1 { newline() }
            runs = r
            emit()
        }
    }

    private mutating func emit() {
        defer { runs = [] }
        guard runs.contains(where: { !$0.text.allSatisfy(\.isWhitespace) }) else { return }
        let big = runs.filter { !$0.text.allSatisfy(\.isWhitespace) }.map(\.size).min() ?? 0
        let level = heading > 0 ? heading : lists.isEmpty && quote == 0 ? (big >= 22 ? 1 : big >= 17 ? 2 : 0) : 0
        var line = Self.inline(runs.map { r in (r.text, level > 0 ? { var s = r.style; s.bold = false; return s }() : r.style) }).trimmingCharacters(in: .whitespaces)
        if level > 0 {
            gap()
            out.append(String(repeating: "#", count: level) + " " + line)
            blank = false
            return gap()
        }
        if let m = item { line = m + line; item = nil } else if let l = lists.last {
            line = l.indent + (l.ordered ? "   " : "  ") + line
        } else if !blank, let p = out.last, !p.hasPrefix("|"), !p.hasPrefix("- ") {
            out[out.count - 1] = p + "  " // the line break of the note is kept in every Markdown app
        }
        out.append(String(repeating: "> ", count: quote) + line)
        blank = false
    }

    // MARK: Text

    /// Markers go around words, never around spaces.
    static func inline(_ parts: [(String, Style)]) -> String {
        var merged: [(String, Style)] = []
        for p in parts { if let l = merged.last, l.1 == p.1 { merged[merged.count - 1].0 += p.0 } else { merged.append(p) } }
        var o = ""
        for (t, s) in merged {
            if s.link == "!" { o += t; continue }
            let core = t.trimmingCharacters(in: .whitespaces)
            guard !core.isEmpty, s != Style() else { o += escape(t); continue }
            let lead = String(t.prefix { $0.isWhitespace }), tail = String(t.reversed().prefix { $0.isWhitespace }.reversed())
            var x = s.code ? (core.contains("`") ? "`` \(core) ``" : "`\(core)`") : escape(core)
            if s.under, s.link == nil { x = "<u>\(x)</u>" }
            if s.strike { x = "~~\(x)~~" }
            if s.italic { x = "*\(x)*" }
            if s.bold { x = "**\(x)**" }
            if let l = s.link, !l.isEmpty {
                x = l == core || l == core + "/" ? (l.contains(" ") ? core : "<\(l)>") : "[\(x)](\(l.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: ")", with: "%29")))"
            }
            o += lead + x + tail
        }
        return o
    }

    /// Only what Markdown would really read as a sign.
    static func escape(_ s: String) -> String {
        let c = Array(s)
        var o = ""
        for (i, x) in c.enumerated() {
            let before = i > 0 ? c[i - 1] : " ", after = i + 1 < c.count ? c[i + 1] : " "
            switch x {
            case "\\" where after.isPunctuation || after.isSymbol, "`": o += "\\"
            case "*" where !(before == " " && after == " "): o += "\\"
            case "_" where !(before.isLetter || before.isNumber) || !(after.isLetter || after.isNumber): o += "\\"
            case "<" where after.isLetter || after == "/" || after == "!": o += "\\"
            case "]" where after == "(": o += "\\"
            case "~" where after == "~", "=" where after == "=": o += "\\"
            case "$" where after != " " && c.dropFirst(i + 1).contains("$"): o += "\\"
            default: break
            }
            o.append(x)
        }
        return o
    }

    private static let names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
    static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s.replacingOccurrences(of: "\u{A0}", with: " ") }
        var o = "", i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let e = s[i...].prefix(12).firstIndex(of: ";") {
                let n = String(s[s.index(after: i)..<e])
                let code = n.hasPrefix("#x") ? UInt32(n.dropFirst(2), radix: 16) : n.hasPrefix("#") ? UInt32(n.dropFirst()) : nil
                if let v = names[n] ?? code.flatMap(Unicode.Scalar.init).map({ String(Character($0)) }) { o += v; i = s.index(after: e); continue }
            }
            // Notes often leaves out the semicolon.
            if s[i] == "&", let n = names.keys.first(where: { s[s.index(after: i)...].hasPrefix($0) }) { o += names[n]!; i = s.index(i, offsetBy: n.count + 1); continue }
            o.append(s[i])
            i = s.index(after: i)
        }
        return o.replacingOccurrences(of: "\u{A0}", with: " ")
    }
}

/// Copies notes out of Apple Notes. It only reads there; every note becomes a file here.
final class NotesImport {
    struct Item: Codable { var id: String, name: String, folder: [String], made: Double, changed: Double, locked: Bool, body: String, plain: String?, files: [String] }
    struct Result { var added = 0, same = 0, locked = 0, failed = 0 }
    private struct Seen: Codable { var changed: Double, path: String, hash: Int, v: Int? }
    /// Raised when notes are converted better than before: they are read again.
    private static let version = 3

    private let root: URL, ledger: URL
    private var seen: [String: Seen]
    private(set) var result = Result()
    private var process: Process?

    init(root: URL, ledger: URL = Config.dir.appending(path: "apple-notes.json")) {
        (self.root, self.ledger) = (root, ledger)
        seen = (try? Data(contentsOf: ledger)).flatMap { try? JSONDecoder().decode([String: Seen].self, from: $0) } ?? [:]
    }

    /// When nothing of the earlier imports is left here, everything is imported again. `names` are the files here now.
    /// Otherwise a note that was deleted here stays deleted.
    func startOver(unless names: Set<String>) {
        if !seen.values.contains(where: { names.contains(($0.path as NSString).lastPathComponent) }) { seen = [:] }
    }

    private static func hash(_ s: String) -> Int { s.utf8.reduce(5381) { ($0 &* 33) ^ Int($1) } }

    /// Writes one note, unless it is already here in this form.
    func take(_ n: Item, staging: URL?) {
        if n.locked { result.locked += 1; return }
        let old = seen[n.id]
        let fm = FileManager.default
        if let old, old.changed == n.changed {
            // Converted by an older Mica: done again, unless it was moved or edited here since.
            let now = (try? Vault.read(root.appending(path: old.path))).map { String(decoding: $0, as: UTF8.self) }
            guard old.v != Self.version, let now, Self.hash(now) == old.hash else { seen[n.id]?.v = Self.version; result.same += 1; return }
        }
        let dir = n.folder.reduce(root) { d, f in let c = Files.clean(f); return d.appending(path: c.isEmpty ? "Notes" : c, directoryHint: .isDirectory) }
        let clean = Files.clean(String(NotesHTML.firstLine(n.name).prefix(80))), name = clean.isEmpty ? "Untitled" : clean
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let (html, pictures) = NotesHTML.images(n.body)
            let assets = dir.appending(path: "assets", directoryHint: .isDirectory)
            func link(_ u: URL) -> String { "assets/" + (u.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._"))) ?? u.lastPathComponent) }
            var lost = false
            func keep(_ file: String, _ d: Data) -> String? {
                let want = assets.appending(path: Files.clean(file)), stem = want.deletingPathExtension().lastPathComponent, ext = want.pathExtension
                for k in 1... {
                    let u = k == 1 ? want : assets.appending(path: ext.isEmpty ? "\(stem) \(k)" : "\(stem) \(k).\(ext)")
                    if fm.fileExists(atPath: u.path) { if (try? Vault.read(u)) == d { return link(u) }; continue }
                    do { try fm.createDirectory(at: assets, withIntermediateDirectories: true); try Vault.write(d, to: u, .withoutOverwriting); return link(u) } catch { break }
                }
                lost = true
                return nil
            }
            var text = NotesHTML.markdown(html, plain: n.plain ?? "", title: n.name) { i in
                pictures.indices.contains(i) ? keep("\(name) \(i + 1).\(pictures[i].ext)", pictures[i].data) : nil
            }
            for f in n.files {
                guard let s = staging?.appending(path: f), let d = try? Data(contentsOf: s) else { lost = true; continue }
                try? fm.removeItem(at: s)
                let shown = f.split(separator: "-", maxSplits: 1).last.map(String.init) ?? f
                if let l = keep(shown, d) { text += "\n[\(NotesHTML.escape(shown))](\(l))\n" }
            }
            // A newer version replaces the file only if nobody touched it here.
            var to = Files.free(dir.appending(path: name + ".md"))
            if let old {
                let was = root.appending(path: old.path)
                if let now = (try? Vault.read(was)).map({ String(decoding: $0, as: UTF8.self) }), Self.hash(now) == old.hash { to = was }
            }
            try Vault.write(Data(text.utf8), to: to, .atomic)
            try? fm.setAttributes([.creationDate: Date(timeIntervalSince1970: n.made), .modificationDate: Date(timeIntervalSince1970: n.changed)], ofItemAtPath: to.path)
            seen[n.id] = Seen(changed: n.changed, path: String(to.path.dropFirst(root.path.count).drop { $0 == "/" }), hash: Self.hash(text), v: Self.version)
            result.added += 1
            if lost { result.failed += 1 }
        } catch { result.failed += 1 }
    }

    func finish() {
        try? FileManager.default.createDirectory(at: ledger.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(seen).write(to: ledger, options: .atomic)
    }

    func cancel() { process?.terminate() }

    /// Asks Notes for its notes, one at a time, in a helper process that is gone afterwards.
    func run(progress: @escaping (Int, Int) -> Void, done: @escaping (Result, String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let fm = FileManager.default
            let staging = fm.temporaryDirectory.appending(path: "mica-notes-\(UUID().uuidString)", directoryHint: .isDirectory)
            try? fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let known = staging.appending(path: ".known.json")
            try? JSONEncoder().encode(seen.filter { $0.value.v == Self.version }.mapValues(\.changed)).write(to: known)
            let p = Process(), out = Pipe(), err = staging.appending(path: ".errors")
            fm.createFile(atPath: err.path, contents: nil)
            p.executableURL = URL(filePath: "/usr/bin/osascript")
            p.arguments = ["-l", "JavaScript", "-e", Self.script, staging.path, known.path]
            p.standardOutput = out
            p.standardError = try? FileHandle(forWritingTo: err)
            process = p
            var fault: String?
            do {
                try p.run()
                var rest = Data(), total = 0, n = 0
                while true {
                    let d = out.fileHandleForReading.availableData
                    if d.isEmpty { break }
                    rest.append(d)
                    // Only the new part can hold the end of a line.
                    guard d.contains(10) else { continue }
                    var parts = rest.split(separator: 10, omittingEmptySubsequences: false)
                    rest = Data(parts.removeLast())
                    for l in parts {
                        autoreleasepool {
                            if let t = try? JSONDecoder().decode([String: Int].self, from: l) { total = t["total"] ?? 0; result.same += t["same"] ?? 0 }
                            else if let i = try? JSONDecoder().decode(Item.self, from: l) { take(i, staging: staging); n += 1 }
                            else { result.failed += 1; n += 1 }
                        }
                        let (a, b) = (n, total)
                        DispatchQueue.main.async { progress(a, b) }
                    }
                }
                p.waitUntilExit()
                if p.terminationStatus != 0, p.terminationReason != .uncaughtSignal { fault = (try? String(contentsOf: err, encoding: .utf8)) ?? "Notes did not answer." }
            } catch { fault = error.localizedDescription }
            finish()
            try? fm.removeItem(at: staging)
            let r = result
            DispatchQueue.main.async { done(r, fault) }
        }
    }

    private static let script = """
    ObjC.import('Foundation')
    function run(argv) {
      const say = o => $.NSFileHandle.fileHandleWithStandardOutput.writeData($(JSON.stringify(o) + '\\n').dataUsingEncoding(4))
      const known = JSON.parse(ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(argv[1], 4, null)) || '{}')
      const app = Application('Notes')
      const trash = ['Recently Deleted', 'Șterse recent', 'Şterse recent', 'Zuletzt gelöscht', 'Suppressions récentes', 'Eliminadas recientemente', 'Eliminati di recente']
      const accounts = app.accounts(), todo = [], done = {}
      let same = 0
      for (const a of accounts) {
        const above = accounts.length > 1 ? [a.name()] : []
        const walk = (f, path) => {
          const name = f.name()
          if (trash.includes(name)) return
          const here = path.concat([name]), ns = f.notes
          for (const s of f.folders()) walk(s, here)
          if (!ns.length) return
          const id = ns.id(), title = ns.name(), made = ns.creationDate(), changed = ns.modificationDate(), locked = ns.passwordProtected()
          id.forEach((x, i) => {
            if (done[x]) return
            done[x] = 1
            const at = Math.floor(changed[i].getTime() / 1000)
            if (!locked[i] && known[x] === at) { same++; return }
            todo.push({ id: x, name: title[i] || '', folder: here, made: made[i].getTime() / 1000, changed: at, locked: locked[i], body: '', files: [] })
          })
        }
        // Folders inside other folders are listed twice, so the deepest path has to come first.
        const all = a.folders(), inner = {}
        for (const f of all) for (const s of f.folders()) inner[s.id()] = 1
        for (const f of all) if (!inner[f.id()]) walk(f, above)
      }
      say({ total: todo.length, same })
      todo.forEach((n, k) => {
        if (!n.locked) {
          try {
            const note = app.notes.byId(n.id)
            n.body = note.body()
            n.plain = note.plaintext()
            const files = note.attachments
            files.name().forEach((x, i) => {
              if (!x || /\\.(png|jpe?g|gif|heic|webp|tiff?)$/i.test(x) || !/\\.[a-z0-9]{1,8}$/i.test(x)) return
              const file = k + '.' + i + '-' + x.replace(/[\\/:]/g, '-')
              n.files.push(file)
              try { files[i].save({ in: Path(argv[0] + '/' + file) }) } catch (e) {}
            })
          } catch (e) { say({ error: String(e) }); return }
        }
        say(n)
      })
    }
    """
}

/// A small sheet with a bar, while something long runs.
final class Progress: NSWindow {
    private let bar = NSProgressIndicator(), label = NSTextField(labelWithString: ""), title2: NSTextField
    var onCancel: (() -> Void)? { didSet { stop.isHidden = onCancel == nil } }
    private let stop = NSButton(title: "Cancel", target: nil, action: nil)

    init(_ title: String, _ first: String) {
        title2 = NSTextField(labelWithString: title)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 130), styleMask: [.titled], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title2.font = .systemFont(ofSize: 14, weight: .semibold)
        label.stringValue = first
        label.textColor = .secondaryLabelColor
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        bar.isIndeterminate = true
        bar.startAnimation(nil)
        stop.target = self
        stop.action = #selector(cancelTapped)
        stop.isHidden = true
        stop.keyEquivalent = "\u{1b}"
        let s = NSStackView(views: [title2, bar, label, stop])
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 10
        s.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22)
        contentView = s
        bar.widthAnchor.constraint(equalToConstant: 316).isActive = true
    }

    func show(_ n: Int, _ total: Int) {
        guard total > 0 else { return }
        bar.isIndeterminate = false
        bar.maxValue = Double(total)
        bar.doubleValue = Double(n)
        label.stringValue = "\(n) of \(total)"
    }
    @objc private func cancelTapped() { onCancel?() }
}
