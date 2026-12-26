import AppKit

enum Files {
    /// "Name.md", "Name 2.md", ... first one that is not taken.
    static func free(_ u: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: u.path) else { return u }
        let (dir, ext) = (u.deletingLastPathComponent(), u.pathExtension)
        let stem = u.deletingPathExtension().lastPathComponent
        for n in 2... {
            let v = dir.appending(path: ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            if !fm.fileExists(atPath: v.path) { return v }
        }
        return u
    }

    /// A name typed by the user, safe as a file name.
    static func clean(_ s: String) -> String {
        var t = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while t.hasPrefix(".") { t.removeFirst() }
        return String(t.prefix(200))
    }
}

/// The open note: autosave, and live merge with whatever agents write on disk.
final class NoteFile {
    let editor: Editor
    private(set) var url: URL?
    private var synced = ""
    private var dirty = false, crlf = false
    private let saver = Debouncer()
    private(set) var readOnly = false

    init(_ e: Editor) {
        editor = e
        e.onEdit = { [weak self] in
            guard let self, self.url != nil, !self.readOnly else { return }
            self.dirty = true
            self.saver.call(after: 0.35) { self.save() }
        }
    }

    private static func read(_ u: URL) -> (text: String, crlf: Bool, utf8: Bool)? {
        guard let d = try? Vault.read(u) else { return nil }
        if let s = String(data: d, encoding: .utf8) {
            let c = s.contains("\r\n")
            return (c ? s.replacingOccurrences(of: "\r\n", with: "\n") : s, c, true)
        }
        return String(data: d, encoding: .isoLatin1).map { ($0, false, false) }
    }

    @discardableResult
    func open(_ u: URL) -> Bool {
        save()
        guard let r = Self.read(u) else { return false }
        (url, synced, crlf, dirty) = (u, r.text, r.crlf, false)
        // Not UTF-8: show it, but never rewrite it in another encoding.
        readOnly = !r.utf8 || !FileManager.default.isWritableFile(atPath: u.path)
        editor.view.isEditable = !readOnly
        editor.load(r.text, url: u)
        return true
    }

    func close() {
        save()
        (url, synced, dirty) = (nil, "", false)
        editor.load("", url: nil)
        editor.view.isEditable = false
    }

    func moved(to u: URL) {
        url = u
        editor.fileURL = u
    }

    func save() {
        saver.cancel()
        guard dirty, let u = url, !readOnly else { return }
        // Someone else may have written the file since the last sync.
        if let d = Self.read(u), d.text != synced { combine(d.text) }
        let text = editor.storage.string
        dirty = false
        guard text != synced else { return }
        let real = u.resolvingSymlinksInPath() // an atomic write would replace a symlink with a file
        do {
            try Vault.write(Data((crlf ? text.replacingOccurrences(of: "\n", with: "\r\n") : text).utf8), to: real, .atomic)
            synced = text
        } catch {
            dirty = true
            let a = NSAlert(error: error)
            a.informativeText = "The note could not be saved. Your text is still in the window."
            a.runModal()
        }
    }

    /// Called when something changed on disk.
    func sync() {
        guard let u = url, let d = Self.read(u), d.text != synced else { return }
        if dirty { return save() }
        synced = d.text
        editor.merge(d.text)
        dirty = false
        saver.cancel()
    }

    private func combine(_ theirs: String) {
        guard let u = url else { return }
        let mine = editor.storage.string
        if let m = TextDiff.merge(base: synced, mine: mine, theirs: theirs) {
            synced = theirs
            editor.merge(m)
            dirty = true
        } else if theirs != mine {
            // Both sides changed the same place: keep the version on disk as a copy, nothing is lost.
            let copy = Files.free(u.deletingLastPathComponent().appending(path: "\(u.deletingPathExtension().lastPathComponent) (other version).\(u.pathExtension)"))
            try? Vault.write(Data(theirs.utf8), to: copy, .withoutOverwriting)
            synced = theirs
        }
    }
}

/// FSEvents on the opened folders.
final class Watcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void

    init(_ f: @escaping () -> Void) { onChange = f }

    func watch(_ paths: [String]) {
        stop()
        guard !paths.isEmpty else { return }
        var c = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            Unmanaged<Watcher>.fromOpaque(info!).takeUnretainedValue().onChange()
        }, &c, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.12, UInt32(kFSEventStreamCreateFlagFileEvents))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    deinit { stop() }
}
