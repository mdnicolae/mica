import AppKit

/// What a tab shows.
enum Place: Equatable {
    case all, tasks, folder(URL), note(URL)

    var code: String {
        switch self {
        case .all: "all"
        case .tasks: "tasks"
        case .folder(let u): "folder:" + u.path
        case .note(let u): "note:" + u.path
        }
    }
    init(code: String) {
        if code.hasPrefix("folder:") { self = .folder(URL(filePath: String(code.dropFirst(7)), directoryHint: .isDirectory)) }
        else if code.hasPrefix("note:") { self = .note(URL(filePath: String(code.dropFirst(5)))) }
        else { self = code == "tasks" ? .tasks : .all }
    }
    var title: String {
        switch self {
        case .all: "All Notes"
        case .tasks: "Tasks"
        case .folder(let u): u.lastPathComponent
        case .note(let u): u.deletingPathExtension().lastPathComponent
        }
    }
    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .tasks: "checkmark.circle"
        case .folder: "folder"
        case .note: "text.alignleft"
        }
    }
    var isNote: Bool { if case .note = self { return true }; return false }
    var url: URL? {
        switch self {
        case .folder(let u), .note(let u): u
        default: nil
        }
    }
    static func == (a: Place, b: Place) -> Bool { a.code == b.code }
}

/// Folders and notes on disk, plus the color and star of each note.
final class Library {
    static let shared = Library()
    private(set) var scans: [(root: String, entries: [FileEntry])] = []
    private(set) var notes: [FileEntry] = []
    private var signature: [String] = []
    private var generation = 0
    var onChange: (() -> Void)?

    func reload(then done: (() -> Void)? = nil) {
        let paths = Config.shared.roots
        generation += 1
        let g = generation
        DispatchQueue.global(qos: .userInitiated).async {
            let s = paths.map { (root: $0, entries: Core.scan($0)) }
            DispatchQueue.main.async {
                if g == self.generation { self.apply(s) }
                done?()
            }
            Cloud.tend(s.flatMap(\.entries))
        }
    }

    private func apply(_ s: [(root: String, entries: [FileEntry])]) {
        let sig = s.flatMap { [$0.root] + $0.entries.map { "\($0.isDir)\($0.mtime)\($0.path)" } }
        guard sig != signature else { return }
        signature = sig
        scans = s
        var seen = Set<String>()
        notes = s.flatMap(\.entries).filter { !$0.isDir && seen.insert($0.path).inserted }
        follow()
        onChange?()
    }

    private static func inode(_ p: String) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: p))?[.systemFileNumber] as? UInt64
    }

    /// Keeps colors and stars on notes that an agent or Finder moved.
    private func follow() {
        var marks = Config.shared.notes
        let lost = marks.filter { !FileManager.default.fileExists(atPath: $0.key) && $0.value.inode != nil }
        if !lost.isEmpty {
            let ids = Dictionary(notes.compactMap { n in Self.inode(n.path).map { ($0, n.path) } }, uniquingKeysWith: { a, _ in a })
            for (old, m) in lost { if let now = ids[m.inode!], marks[now] == nil { marks[now] = m; marks[old] = nil } }
        }
        for k in marks.keys { if let i = Self.inode(k) { marks[k]?.inode = i } }
        if marks != Config.shared.notes { Config.shared.notes = marks }
    }

    func notes(in p: Place) -> [FileEntry] {
        var n = notes
        if case .folder(let u) = p { n = n.filter { $0.path.hasPrefix(u.path + "/") } }
        return Self.order(n)
    }

    static func order(_ n: [FileEntry]) -> [FileEntry] {
        Config.shared.byName
            ? n.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            : n.sorted { ($0.mtime, $1.path) > ($1.mtime, $0.path) }
    }

    var starred: [URL] {
        Config.shared.notes.filter { $0.value.star == true && FileManager.default.fileExists(atPath: $0.key) }
            .map { URL(filePath: $0.key) }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func mark(_ u: URL) -> Config.Mark { Config.shared.notes[u.path] ?? .init() }

    func change(_ u: URL, quiet: Bool = false, _ f: (inout Config.Mark) -> Void) {
        var m = mark(u)
        f(&m)
        m.inode = Self.inode(u.path)
        Config.shared.notes[u.path] = m.isEmpty ? nil : m
        if !quiet { onChange?() }
    }

    func moved(_ a: URL, _ b: URL) {
        for (k, m) in Config.shared.notes where k == a.path || k.hasPrefix(a.path + "/") {
            Config.shared.notes[k] = nil
            Config.shared.notes[b.path + k.dropFirst(a.path.count)] = m
        }
    }

    /// "Folder / Sub", without the opened folder when there is only one.
    func folder(of path: String) -> String {
        let dir = (path as NSString).deletingLastPathComponent
        guard let r = Config.shared.roots.first(where: { dir == $0 || dir.hasPrefix($0 + "/") }) else { return dir }
        return ((r as NSString).lastPathComponent + dir.dropFirst(r.count)).replacingOccurrences(of: "/", with: " / ")
    }
}

/// Paper colors for cards. Framed ones have a stronger edge.
struct Paper {
    let name: String, light: String, dark: String, frame: String?

    static let all: [Paper] = [
        Paper(name: "Coral", light: "#FFE9E4", dark: "#43231F", frame: "#FF7D6B"),
        Paper(name: "Lemon", light: "#FFFBCF", dark: "#3C3716", frame: nil),
        Paper(name: "Mint", light: "#E2F6E7", dark: "#1B3626", frame: "#63B585"),
        Paper(name: "Sky", light: "#E2F4FE", dark: "#17323F", frame: "#56C8EC"),
        Paper(name: "Ink", light: "#ACC0F2", dark: "#1F2C55", frame: "#3B5196"),
        Paper(name: "Orchid", light: "#FBE8FD", dark: "#38203F", frame: "#BE7ACB"),
        Paper(name: "Sand", light: "#F3EADB", dark: "#352C20", frame: nil),
        Paper(name: "Slate", light: "#E3E7EC", dark: "#29303A", frame: "#77879B"),
    ]

    static func of(_ u: URL) -> Paper? {
        Library.shared.mark(u).color.flatMap { all.indices.contains($0) ? all[$0] : nil }
    }

    func fill(_ dark: Bool) -> NSColor { NSColor(hex: dark ? self.dark : light)! }
    var edge: NSColor? { frame.flatMap { NSColor(hex: $0) } }

    func draw(_ r: NSRect, radius: CGFloat, border: CGFloat, dark: Bool) {
        if let e = edge {
            e.setFill()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            fill(dark).setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: border, dy: border), xRadius: radius - border * 0.8, yRadius: radius - border * 0.8).fill()
        } else {
            fill(dark).setFill()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
        }
    }
}

enum Disk {
    static func fail(_ e: Error) { NSAlert(error: e).runModal() }

    static func create(_ dir: URL, name: String, text: String) -> URL? {
        let u = Files.free(dir.appending(path: Files.clean(name) + ".md"))
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Vault.write(Data(text.utf8), to: u, .withoutOverwriting)
            return u
        } catch { fail(error); return nil }
    }

    /// Never replaces an existing file.
    static func move(_ a: URL, _ b: URL, pictures: Bool = true) -> Bool {
        if FileManager.default.fileExists(atPath: b.path), a.path.lowercased() != b.path.lowercased() {
            let x = NSAlert()
            x.messageText = "\"\(b.lastPathComponent)\" already exists here."
            x.runModal()
            return false
        }
        do { try FileManager.default.moveItem(at: a, to: b) } catch { fail(error); return false }
        if pictures, Core.isNote(a) { carry([(a, b)]) }
        // A note is encrypted in Mica's folder, and plain in every other one.
        if Vault.on, Vault.covers(a) != Vault.covers(b) { Vault.sweep([b], seal: Vault.covers(b)) }
        Library.shared.moved(a, b)
        return true
    }

    /// How a picture may be written in a note.
    private static func spellings(_ n: String) -> [String] {
        Array(Set([n, n.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? n, n.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._"))) ?? n])).map { "assets/" + $0 }
    }
    private static func text(_ u: URL) -> String? { (try? Vault.read(u)).map { String(decoding: $0, as: UTF8.self) } }

    /// Changes links in a note, and keeps its date.
    private static func relink(_ u: URL, _ names: [(String, String)]) {
        guard !names.isEmpty, let old = text(u) else { return }
        var s = old
        for (a, b) in names { for x in spellings(a) { s = s.replacingOccurrences(of: x, with: spellings(b).min { $0.count > $1.count }!) } }
        guard s != old else { return }
        let day = try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate]
        try? Vault.write(Data(s.utf8), to: u, .atomic)
        if let day { try? FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: u.path) }
    }

    /// The pictures of notes go with them to another folder. The ones that other notes use stay too.
    static func carry(_ moves: [(URL, URL)]) {
        let fm = FileManager.default
        struct Way: Hashable { let from: URL, to: URL }
        for (way, notes) in Dictionary(grouping: moves, by: { Way(from: $0.0.deletingLastPathComponent().standardizedFileURL, to: $0.1.deletingLastPathComponent().standardizedFileURL) }) where way.from.path != way.to.path {
            let from = way.from.appending(path: "assets"), to = way.to.appending(path: "assets")
            guard let names = try? fm.contentsOfDirectory(atPath: from.path), !names.isEmpty else { continue }
            let texts = notes.compactMap { text($0.1) }.filter { $0.contains("assets/") }
            let mine = names.filter { n in let w = spellings(n); return texts.contains { t in w.contains { t.contains($0) } } }
            guard !mine.isEmpty else { continue }
            let rest = ((try? fm.contentsOfDirectory(at: way.from, includingPropertiesForKeys: nil)) ?? []).filter(Core.isNote).compactMap(text).filter { $0.contains("assets/") }
            var renamed: [(String, String)] = []
            for n in mine {
                let x = from.appending(path: n)
                guard let d = try? Vault.read(x) else { continue }
                var y = to.appending(path: n)
                if (try? Vault.read(y)) != d {
                    y = Files.free(y)
                    try? fm.createDirectory(at: to, withIntermediateDirectories: true)
                    guard (try? Vault.write(d, to: y, .withoutOverwriting)) != nil else { continue }
                }
                if y.lastPathComponent != n { renamed.append((n, y.lastPathComponent)) }
                let w = spellings(n)
                if !rest.contains(where: { r in w.contains { r.contains($0) } }) { try? fm.removeItem(at: x) }
            }
            for m in notes { relink(m.1, renamed) }
            if (try? fm.contentsOfDirectory(atPath: from.path))?.allSatisfy({ $0 == ".DS_Store" }) == true { try? fm.removeItem(at: from) }
        }
    }

    /// Everything in a folder goes one level up, and the empty folder goes away. Gives back what moved where.
    static func unpack(_ u: URL) -> [(URL, URL)] {
        let fm = FileManager.default, up = u.deletingLastPathComponent(), from = u.appending(path: "assets"), to = up.appending(path: "assets")
        let inside = ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey])) ?? []).filter { $0.lastPathComponent != ".DS_Store" && $0.lastPathComponent != "assets" }
        // Pictures first, so no note is ever without them.
        var renamed: [(String, String)] = []
        if fm.fileExists(atPath: from.path) {
            if !fm.fileExists(atPath: to.path) { do { try fm.moveItem(at: from, to: to) } catch { fail(error); return [] } } else {
                for n in (try? fm.contentsOfDirectory(atPath: from.path)) ?? [] where n != ".DS_Store" {
                    let y = Files.free(to.appending(path: n))
                    do { try fm.moveItem(at: from.appending(path: n), to: y) } catch { fail(error); return [] }
                    if y.lastPathComponent != n { renamed.append((n, y.lastPathComponent)) }
                }
                try? fm.removeItem(at: from)
            }
        }
        var out: [(URL, URL)] = []
        for a in inside {
            let isDir = (try? a.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            let b = Files.free(up.appending(path: a.lastPathComponent, directoryHint: isDir ? .isDirectory : .notDirectory))
            do { try fm.moveItem(at: a, to: b) } catch { fail(error); continue }
            if !isDir, Core.isNote(b) { relink(b, renamed) }
            Library.shared.moved(a, b)
            out.append((a, b))
        }
        if (try? fm.contentsOfDirectory(atPath: u.path))?.allSatisfy({ $0 == ".DS_Store" }) == true { try? fm.removeItem(at: u) }
        return out
    }

    /// Ticks a task from the Tasks list, if that line is still an open task.
    static func tick(_ h: SearchHit) -> Bool {
        let u = URL(filePath: h.path)
        guard let d = try? Vault.read(u), let s = String(data: d, encoding: .utf8) else { return false }
        var lines = s.components(separatedBy: "\n")
        guard h.line > 0, h.line <= lines.count, lines[h.line - 1].contains(h.text), let r = lines[h.line - 1].range(of: "[ ]") else { return false }
        lines[h.line - 1].replaceSubrange(r, with: "[x]")
        return (try? Vault.write(Data(lines.joined(separator: "\n").utf8), to: u.resolvingSymlinksInPath(), .atomic)) != nil
    }
}
