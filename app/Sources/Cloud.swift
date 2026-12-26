import AppKit

/// iCloud Drive is only a folder on this Mac. macOS does the syncing, Mica itself never goes online.
enum Cloud {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    /// Tests run with their own settings, and must never reach the real notes.
    private static let trial = ProcessInfo.processInfo.environment["MICA_CONFIG"].map { URL(filePath: $0).deletingLastPathComponent() }
    static var local = trial?.appending(path: "local") ?? home.appending(path: "Mica", directoryHint: .isDirectory)
    static let drive = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
    static var folder = trial?.appending(path: "cloud") ?? drive.appending(path: "Mica", directoryHint: .isDirectory)

    static func holds(_ path: String) -> Bool { path.hasPrefix(home.path + "/Library/Mobile Documents/") }
    static var hasDrive: Bool { FileManager.default.fileExists(atPath: drive.path) }

    /// The first time, macOS asks the user for access, so this waits away from the main thread.
    static func reach(_ dir: URL, _ done: @escaping (Error?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: Error?
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                _ = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            } catch { failure = error }
            DispatchQueue.main.async { done(failure) }
        }
    }

    /// Moves everything inside `a` into `b`. Nothing is replaced: a name already taken gets a number.
    static func pour(_ a: URL, _ b: URL, moved: (URL, URL) -> Void) throws {
        let fm = FileManager.default
        for n in try fm.contentsOfDirectory(atPath: a.path) where n != ".DS_Store" {
            let from = a.appending(path: n), to = Files.free(b.appending(path: n))
            try fm.moveItem(at: from, to: to)
            moved(from, to)
        }
        let left = try fm.contentsOfDirectory(atPath: a.path)
        if left.allSatisfy({ $0 == ".DS_Store" }) { try? fm.removeItem(at: a) }
    }

    private static var last = Date.distantPast

    /// Brings down notes that are only in the cloud, and keeps both sides when two devices changed one note.
    static func tend(_ entries: [FileEntry]) {
        guard Date().timeIntervalSince(last) > 5 else { return }
        last = Date()
        for e in entries where !e.isDir && holds(e.path) {
            var s = stat()
            guard lstat(e.path, &s) == 0 else { continue }
            if s.st_flags & UInt32(SF_DATALESS) != 0 { try? FileManager.default.startDownloadingUbiquitousItem(at: e.url); continue }
            if (try? e.url.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey]))?.ubiquitousItemHasUnresolvedConflicts == true { keepBoth(e.url) }
        }
    }

    private static func keepBoth(_ u: URL) {
        for v in NSFileVersion.unresolvedConflictVersionsOfItem(at: u) ?? [] {
            guard let theirs = try? Vault.read(v.url), let mine = try? Vault.read(u) else { continue }
            if theirs != mine {
                let copy = Files.free(u.deletingLastPathComponent().appending(path: "\(u.deletingPathExtension().lastPathComponent) (other version).\(u.pathExtension)"))
                guard (try? Vault.write(theirs, to: copy, .withoutOverwriting)) != nil else { continue }
            }
            v.isResolved = true
        }
    }
}
