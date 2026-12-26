import AppKit

/// A parsed document. Owns the memory allocated by the Rust core; all offsets are UTF-16.
final class Parsed {
    private let raw: MicaDoc
    let lines: UnsafeBufferPointer<MicaLine>
    let spans: UnsafeBufferPointer<MicaSpan>
    let leaves: UnsafeBufferPointer<MicaLeaf>
    let chunks: UnsafeBufferPointer<MicaChunk>
    let length: Int

    init(_ text: String) {
        var t = text
        raw = t.withUTF8 { mica_parse($0.baseAddress, $0.count) }
        lines = .init(start: raw.lines, count: Int(raw.n_lines))
        spans = .init(start: raw.spans, count: Int(raw.n_spans))
        leaves = .init(start: raw.leaves, count: Int(raw.n_leaves))
        chunks = .init(start: raw.chunks, count: Int(raw.n_chunks))
        length = chunks.last.map { Int($0.start + $0.len) } ?? 0
    }

    deinit { mica_doc_free(raw) }

    func info(_ at: UInt32, _ len: UInt32) -> String {
        len == 0 ? "" : String(decoding: UnsafeBufferPointer(start: raw.blob + Int(at), count: Int(len)), as: UTF8.self)
    }

    func line(at pos: Int) -> Int {
        var (lo, hi) = (0, lines.count - 1)
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if Int(lines[mid].start) <= pos { lo = mid } else { hi = mid - 1 }
        }
        return max(lo, 0)
    }

    func chunk(line: Int) -> Int {
        var (lo, hi) = (0, chunks.count - 1)
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if Int(chunks[mid].line0) <= line { lo = mid } else { hi = mid - 1 }
        }
        return max(lo, 0)
    }
}

extension MicaLine {
    var range: NSRange { NSRange(location: Int(start), length: Int(len)) }
    var content: Int { Int(start + prefix) }
    var end: Int { Int(start + len) }
}

extension MicaSpan {
    var range: NSRange { NSRange(location: Int(start), length: Int(len)) }
}

enum Kind {
    static let blank: UInt8 = 0, para: UInt8 = 1, heading: UInt8 = 2, code: UInt8 = 3, fence: UInt8 = 4, row: UInt8 = 5
    static let rowSep: UInt8 = 6, rule: UInt8 = 7, html: UInt8 = 8, meta: UInt8 = 9, underline: UInt8 = 11, math: UInt8 = 12
    static let refdef: UInt8 = 13, callout: UInt8 = 14, image: UInt8 = 15
}

enum Inline {
    static let strong: UInt8 = 1, em: UInt8 = 2, strike: UInt8 = 3, code: UInt8 = 4, link: UInt8 = 5, image: UInt8 = 6
    static let math: UInt8 = 7, footref: UInt8 = 8, mark: UInt8 = 9, tag: UInt8 = 11, hide: UInt8 = 12, sup: UInt8 = 13
    static let sub: UInt8 = 14, url: UInt8 = 15, entity: UInt8 = 16, under: UInt8 = 17, kbd: UInt8 = 18, cell: UInt8 = 19
    static let footdef: UInt8 = 20
}

struct FileEntry {
    let depth: Int, isDir: Bool, mtime: Int, path: String
    var url: URL { URL(filePath: path, directoryHint: isDir ? .isDirectory : .notDirectory) }
    var title: String { isDir ? (path as NSString).lastPathComponent : ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
}

struct SearchHit {
    let path: String, line: Int, text: String
}

enum Core {
    private static func records(_ b: MicaBuf) -> [[Substring]] {
        defer { mica_buf_free(b) }
        guard b.len > 0 else { return [] }
        let s = String(decoding: UnsafeBufferPointer(start: b.ptr, count: b.len), as: UTF8.self)
        return s.split(separator: "\0").map { $0.split(separator: "\u{1f}", omittingEmptySubsequences: false) }
    }

    static func scan(_ root: String) -> [FileEntry] {
        var r = root
        return records(r.withUTF8 { mica_scan($0.baseAddress, $0.count) }).compactMap {
            $0.count == 4 ? FileEntry(depth: Int($0[0]) ?? 0, isDir: $0[1] == "D", mtime: Int($0[2]) ?? 0, path: String($0[3])) : nil
        }
    }

    static func search(_ roots: [String], _ query: String, limit: Int) -> [SearchHit] {
        var q = (roots + [query.replacingOccurrences(of: "\0", with: "")]).joined(separator: "\0")
        return records(q.withUTF8 { mica_search($0.baseAddress, $0.count, limit) }).compactMap {
            $0.count == 3 ? SearchHit(path: String($0[0]), line: Int($0[1]) ?? 0, text: String($0[2])) : nil
        }
    }

    /// Open tasks of every note, as path, line and text.
    static func tasks(_ roots: [String]) -> [SearchHit] {
        var r = roots.joined(separator: "\0")
        return records(r.withUTF8 { mica_tasks($0.baseAddress, $0.count) }).compactMap {
            $0.count == 3 ? SearchHit(path: String($0[0]), line: Int($0[1]) ?? 0, text: String($0[2])) : nil
        }
    }

    static let noteExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mdx", "txt"]
    static func isNote(_ u: URL) -> Bool { noteExtensions.contains(u.pathExtension.lowercased()) }
}

/// `config.json` is shared with the MCP server, which only reaches the folders listed in it.
struct Config: Codable {
    /// A style, with what was changed by hand over it.
    struct Look: Codable, Equatable {
        var theme: String
        var font: String? = nil
        var separator: String? = nil
        var glass: Double? = nil
    }
    /// Color, star and style of a note. Kept here, so the Markdown files stay untouched.
    struct Mark: Codable, Equatable {
        var color: Int?
        var star: Bool?
        /// Finds the note again after someone else moved it.
        var inode: UInt64?
        /// Every note has its own style. nil = the one of the app.
        var look: Look?
        var isEmpty: Bool { color == nil && star == nil && look == nil }
    }
    var roots: [String] = []
    var notes: [String: Mark] = [:]
    var layout = 0
    var byName = false
    var theme = "Original"
    var zoom = 0
    var glass: Double?
    /// Chosen by hand, over the ones of the theme.
    var font: String?, separator: String?
    /// The style of the app: lists, and notes that have none of their own.
    var look: Look {
        get { Look(theme: theme, font: font, separator: separator, glass: glass) }
        set { (theme, font, separator, glass) = (newValue.theme, newValue.font, newValue.separator, newValue.glass) }
    }
    /// Notes in iCloud Drive. nil = not decided yet.
    var cloud: Bool?
    /// Set while the notes are encrypted: something small, sealed with the password, to check it with. The password itself is never written.
    var lock: Data?
    /// The password, for Touch ID on this Mac only.
    var touch: Touch.Box?

    static let dir = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Mica")
    static let file = ProcessInfo.processInfo.environment["MICA_CONFIG"].map { URL(filePath: $0) } ?? dir.appending(path: "config.json")

    static var shared: Config = {
        guard let d = try? Data(contentsOf: file) else { return Config() }
        return (try? JSONDecoder().decode(Config.self, from: d)) ?? Config()
    }() {
        didSet { shared.save() }
    }

    init() {}

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        roots = try c.decodeIfPresent([String].self, forKey: .roots) ?? []
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? "Original"
        notes = try c.decodeIfPresent([String: Mark].self, forKey: .notes) ?? [:]
        layout = try c.decodeIfPresent(Int.self, forKey: .layout) ?? 0
        byName = try c.decodeIfPresent(Bool.self, forKey: .byName) ?? false
        zoom = try c.decodeIfPresent(Int.self, forKey: .zoom) ?? 0
        glass = try c.decodeIfPresent(Double.self, forKey: .glass)
        font = try c.decodeIfPresent(String.self, forKey: .font)
        separator = try c.decodeIfPresent(String.self, forKey: .separator)
        cloud = try c.decodeIfPresent(Bool.self, forKey: .cloud)
        lock = try c.decodeIfPresent(Data.self, forKey: .lock)
        touch = try c.decodeIfPresent(Touch.Box.self, forKey: .touch)
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        try? e.encode(self).write(to: Self.file, options: .atomic)
    }
}

func onMain(after s: Double = 0, _ f: @escaping () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f)
}

/// Runs only the last of several calls that come close together.
final class Debouncer {
    private var item: DispatchWorkItem?
    func call(after s: Double, _ f: @escaping () -> Void) {
        item?.cancel()
        let i = DispatchWorkItem(block: f)
        item = i
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: i)
    }
    func cancel() { item?.cancel() }
}
