import AppKit
import LocalAuthentication

/// Reads and writes notes, encrypted when the user has set a password. The key lives only in memory, until Mica quits.
enum Vault {
    struct Locked: LocalizedError { var errorDescription: String? { "This file is encrypted with another password." } }

    static var on: Bool { Config.shared.lock != nil }
    private static let magic = Data([0x89]) + Data("MICA1\r\n".utf8)
    static func sealed(_ d: Data) -> Bool { d.starts(with: magic) }

    /// Only Mica's own folder is encrypted. Other folders opened here may belong to other programs.
    static func covers(_ u: URL) -> Bool {
        let p = real(u)
        return homes.contains { p.hasPrefix(real($0) + "/") }
    }
    /// The path without links. Also for a file that is not there yet: its folder decides, or a new note would be written in plain text.
    private static func real(_ u: URL) -> String {
        var u = u.standardizedFileURL, rest = ""
        while true {
            if let r = realpath(u.path, nil) { defer { free(r) }; return (String(cString: r) == "/" ? "" : String(cString: r)) + rest }
            guard u.path != "/", !u.lastPathComponent.isEmpty else { return rest }
            rest = "/" + u.lastPathComponent + rest
            u.deleteLastPathComponent()
        }
    }
    private static var homes: [URL] { [Cloud.local, Cloud.folder] }

    private static func take(_ b: MicaBuf) -> Data? {
        guard let p = b.ptr else { return nil }
        defer { mica_buf_free(b) }
        return Data(bytes: p, count: b.len)
    }
    private static func call(_ d: Data, _ f: (UnsafePointer<UInt8>?, Int) -> MicaBuf) -> Data? {
        d.withUnsafeBytes { take(f($0.bindMemory(to: UInt8.self).baseAddress, d.count)) }
    }

    // MARK: Files

    static func read(_ u: URL) throws -> Data {
        let d = try Data(contentsOf: u, options: .mappedIfSafe)
        guard sealed(d) else { return d }
        guard let o = call(d, mica_open) else { throw Locked() }
        return o
    }

    /// The beginning of a file.
    static func head(_ u: URL, _ n: Int) -> Data {
        guard let h = try? FileHandle(forReadingFrom: u) else { return Data() }
        defer { try? h.close() }
        let d = (try? h.read(upToCount: n)) ?? Data()
        return sealed(d) ? ((try? read(u)) ?? Data()).prefix(n) : d
    }

    static func write(_ d: Data, to u: URL, _ how: Data.WritingOptions) throws {
        guard on, covers(u) else { return try d.write(to: u, options: how) }
        guard let s = call(d, mica_seal) else { throw Locked() }
        try s.write(to: u, options: how)
    }

    private static let shown = FileManager.default.temporaryDirectory.appending(path: "mica-shown", directoryHint: .isDirectory)
    /// A readable copy of an attachment, for other programs. It goes away when Mica quits.
    static func readable(_ u: URL) -> URL {
        guard sealed(head0(u)), let d = try? read(u) else { return u }
        let dir = shown.appending(path: UUID().uuidString, directoryHint: .isDirectory), v = dir.appending(path: u.lastPathComponent)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return (try? d.write(to: v)) == nil ? u : v
    }
    static func forget() { try? FileManager.default.removeItem(at: shown) }

    private static func head0(_ u: URL) -> Data {
        guard let h = try? FileHandle(forReadingFrom: u) else { return Data() }
        defer { try? h.close() }
        return (try? h.read(upToCount: magic.count)) ?? Data()
    }

    // MARK: Password

    /// What the password is checked with. Without the settings, any encrypted note does it.
    static func proof() -> Data? {
        if let l = Config.shared.lock { return l }
        let f = files(homes).here.first { sealed(head0($0)) }
        return f.flatMap { try? Data(contentsOf: $0) }
    }

    static func enter(_ password: String, proof: Data = Data()) -> Bool {
        // The same letter can be typed in two ways; this makes them one.
        let p = Data(password.precomposedStringWithCanonicalMapping.utf8)
        let t = p.withUnsafeBytes { a in proof.withUnsafeBytes { b in
            take(mica_vault_enter(a.bindMemory(to: UInt8.self).baseAddress, p.count, b.bindMemory(to: UInt8.self).baseAddress, proof.count))
        } }
        guard let t else { return false }
        Config.shared.lock = t
        return true
    }

    static func leave() {
        (Config.shared.lock, Config.shared.touch) = (nil, nil)
        mica_vault_leave()
    }

    // MARK: All files

    /// Files on this Mac, and the ones that are only in the cloud.
    private static func files(_ dirs: [URL]) -> (here: [URL], away: [URL]) {
        var o: [URL] = [], away: [URL] = []
        for h in dirs {
            var one = stat()
            if lstat(h.path, &one) == 0, one.st_mode & S_IFMT == S_IFREG { o.append(h); continue }
            let e = FileManager.default.enumerator(at: h, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            while let u = e?.nextObject() as? URL {
                var s = stat()
                guard lstat(u.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { continue }
                if s.st_flags & UInt32(SF_DATALESS) == 0 { o.append(u) } else { away.append(u) }
            }
        }
        return (o, away)
    }

    private static let queue = DispatchQueue(label: "vault", qos: .userInitiated)
    private static var checked: [String: Date] = [:]

    /// Encrypts, or decrypts, every file that is not so yet. Each file is replaced only after its new form was read back.
    static func sweep(_ dirs: [URL]? = nil, seal: Bool, all: Bool = true, progress: @escaping (Int, Int) -> Void = { _, _ in }, done: @escaping (Int) -> Void = { _ in }) {
        queue.async {
            if all { checked = [:] }
            let (list, away) = files(dirs ?? homes)
            var failed = 0
            // Notes that are only in the cloud are brought down first. Encryption gets to them later by itself.
            for u in away { try? FileManager.default.startDownloadingUbiquitousItem(at: u) }
            if !seal { failed = away.count }
            for (i, u) in list.enumerated() {
                autoreleasepool { if !turn(u, seal) { failed += 1 } }
                if i % 8 == 0 { DispatchQueue.main.async { progress(i, list.count) } }
            }
            DispatchQueue.main.async { done(failed) }
        }
    }

    private static func turn(_ u: URL, _ seal: Bool) -> Bool {
        let fm = FileManager.default
        func stamp() -> Date? { (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
        guard let before = stamp() else { return true }
        if checked[u.path] == before { return true }
        guard sealed(head0(u)) != seal else { checked[u.path] = before; return true }
        guard let old = try? Data(contentsOf: u), let new = call(old, seal ? mica_seal : mica_open) else { return false }
        guard (seal ? call(new, mica_open) : new) == (seal ? old : call(old, mica_open)) else { return false }
        // On the main thread, where the open note is saved too, so neither replaces the other.
        return DispatchQueue.main.sync {
            guard seal == on || !seal, stamp() == before, let a = try? fm.attributesOfItem(atPath: u.path) else { return false }
            guard (try? new.write(to: u, options: .atomic)) != nil else { return false }
            try? fm.setAttributes([.creationDate: a[.creationDate] ?? before, .modificationDate: before], ofItemAtPath: u.path)
            queueMark(u.path, before)
            return true
        }
    }
    /// Called while `queue` waits, so nothing else touches the list.
    private static func queueMark(_ p: String, _ d: Date) { checked[p] = d }
}

/// Asks for the password before anything else is shown.
final class LockWindow: NSWindow, NSWindowDelegate {
    private let field = NSSecureTextField(), hint = NSTextField(labelWithString: " ")
    private let proof: Data, then: () -> Void
    private var asking: LAContext?
    override var canBecomeKey: Bool { true }

    init(_ proof: Data, _ then: @escaping () -> Void) {
        (self.proof, self.then) = (proof, then)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 340, height: 330), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        title = "Mica"
        isMovableByWindowBackground = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        delegate = self
        let back = NSVisualEffectView()
        back.material = .underWindowBackground
        back.state = .active
        let icon = NSImageView(image: NSApp.applicationIconImage)
        let title = NSTextField(labelWithString: "Your notes are locked")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        field.placeholderString = "Password"
        field.controlSize = .large
        field.font = .systemFont(ofSize: 14)
        field.alignment = .center
        field.bezelStyle = .roundedBezel
        field.target = self
        field.action = #selector(tryIt)
        field.setAccessibilityLabel("Password")
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .systemRed
        let go = NSButton(title: "Open", target: self, action: #selector(tryIt))
        go.controlSize = .large
        go.keyEquivalent = "\r"
        let finger = NSButton(title: "Use Touch ID", image: NSImage(systemSymbolName: "touchid", accessibilityDescription: nil)!, target: self, action: #selector(useFinger))
        finger.isBordered = false
        finger.contentTintColor = .controlAccentColor
        finger.imagePosition = .imageLeading
        finger.isHidden = Config.shared.touch == nil || !Touch.works
        let s = NSStackView(views: [icon, title, field, hint, go, finger])
        s.orientation = .vertical
        s.spacing = 12
        s.setCustomSpacing(6, after: field)
        s.setCustomSpacing(8, after: hint)
        s.translatesAutoresizingMaskIntoConstraints = false
        back.addSubview(s)
        contentView = back
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 96), icon.heightAnchor.constraint(equalToConstant: 96), field.widthAnchor.constraint(equalToConstant: 230),
                                     go.widthAnchor.constraint(equalToConstant: 110), s.centerXAnchor.constraint(equalTo: back.centerXAnchor), s.centerYAnchor.constraint(equalTo: back.centerYAnchor, constant: 4)])
        initialFirstResponder = field
        center()
    }

    /// True when the password was right.
    @discardableResult
    func enter(_ p: String, byFinger: Bool = false) -> Bool {
        guard !p.isEmpty else { return false }
        guard Vault.enter(p, proof: proof) else {
            hint.stringValue = "That is not the password."
            field.selectText(nil)
            let a = CAKeyframeAnimation(keyPath: "position.x")
            a.values = [0, -8, 8, -5, 5, 0]
            a.isAdditive = true
            a.duration = 0.35
            field.wantsLayer = true
            field.layer?.add(a, forKey: nil)
            return false
        }
        // Fingerprints were added or removed since: this makes Touch ID work again.
        if Config.shared.touch != nil, !byFinger, Touch.works { Config.shared.touch = Touch.box(p) }
        field.stringValue = ""
        asking?.invalidate()
        delegate = nil
        orderOut(nil)
        then()
        return true
    }

    /// Shows the Touch ID window of macOS, if the user has chosen that.
    @objc func useFinger() {
        guard asking == nil, let b = Config.shared.touch, Touch.works else { return }
        let c = LAContext()
        asking = c
        Touch.open(b, c) { [weak self] p in
            guard let self else { return }
            self.asking = nil
            if self.isVisible, let p { self.enter(p, byFinger: true) } else { self.makeFirstResponder(self.field) }
        }
    }

    @objc private func tryIt() { enter(field.stringValue) }
    func windowWillClose(_ n: Notification) { NSApp.terminate(nil) }
}

extension Ask {
    /// A password, typed twice when it is a new one. `check` says what is wrong with it.
    static func password(_ w: NSWindow, _ title: String, _ text: String, ok: String, new: Bool, finger: Bool = true, check: @escaping (String) -> String?, then f: @escaping (String, Bool) -> Void) {
        let a = NSAlert(), one = NSSecureTextField(), two = NSSecureTextField()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "Cancel")
        one.placeholderString = "Password"
        two.placeholderString = "Password again"
        one.frame = NSRect(x: 0, y: new ? 32 : 0, width: 240, height: 24)
        two.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: new ? 56 : 24))
        v.addSubview(one)
        let touch = NSButton(checkboxWithTitle: "Open with Touch ID", target: nil, action: nil)
        touch.state = finger ? .on : .off
        if new, Touch.works {
            v.frame.size.height = 86
            one.frame.origin.y = 62
            two.frame.origin.y = 30
            touch.frame = NSRect(x: 0, y: 0, width: 240, height: 20)
            v.addSubview(touch)
        }
        if new { v.addSubview(two); one.nextKeyView = two; two.nextKeyView = one }
        a.accessoryView = v
        a.window.initialFirstResponder = one
        a.beginSheetModal(for: w) { r in
            guard r == .alertFirstButtonReturn else { return }
            let wrong = new && one.stringValue.count < 8 ? "Use at least 8 characters. A few words are easy to remember and hard to guess."
                : new && one.stringValue != two.stringValue ? "The two passwords are not the same." : check(one.stringValue)
            if let wrong { return onMain { password(w, title, wrong, ok: ok, new: new, finger: touch.state == .on, check: check, then: f) } }
            f(one.stringValue, new && Touch.works && touch.state == .on)
        }
    }
}
