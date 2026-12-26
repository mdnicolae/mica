import AppKit
import WebKit
import ImageIO

final class Rendered {
    let image: NSImage
    let size: NSSize
    /// Distance from the bottom of the picture to the text baseline.
    let depth: CGFloat
    init(_ i: NSImage, _ s: NSSize, depth: CGFloat = 0) { (image, size, self.depth) = (i, s, depth) }
}

enum RenderState {
    case ready(Rendered), waiting, failed(String)
}

/// Pictures for images, math, diagrams and HTML blocks. Math, diagrams and HTML go through a web view that exists only while there is work,
/// so a plain note never pays for one.
final class Renderer: NSObject, WKNavigationDelegate {
    static let shared = Renderer()
    var onChange: (() -> Void)?

    private final class Entry { let v: RenderState; init(_ v: RenderState) { self.v = v } }
    private struct Job { let key: String, kind: String, source: String, options: [String: Any] }

    private let cache = NSCache<NSString, Entry>()
    /// What the open note shows. The cache may drop a picture at any time; these stay until the note no longer needs them.
    private var shown: [String: Entry] = [:], before: [String: Entry] = [:]
    /// The last picture of each file. It keeps its place while a new width or a changed file is being read.
    private var last: [String: Rendered] = [:]
    private var pending = Set<String>()
    private var jobs: [Job] = []
    private var busy = false, loaded = false
    private var web: WKWebView?
    private var window: NSWindow?
    private let idle = Debouncer(), notify = Debouncer()

    override init() {
        super.init()
        cache.totalCostLimit = 48 << 20
    }

    private func finish(_ key: String, _ s: RenderState) {
        var cost = 200
        if case .ready(let r) = s { cost = Int(r.size.width * r.size.height * 16) }
        let e = Entry(s)
        cache.setObject(e, forKey: key as NSString, cost: cost)
        shown[key] = e
        pending.remove(key)
        notify.call(after: 0.02) { self.onChange?() }
    }

    func forget() { cache.removeAllObjects() }

    /// Around a full restyle of the note: what it does not ask for again is let go.
    func begin() { (before, shown) = (shown, [:]) }
    func end() {
        before = [:]
        let files = Set((Array(shown.keys) + pending).compactMap(Self.file))
        last = last.filter { files.contains($0.key) }
    }

    private static func file(_ key: String) -> String? {
        let p = key.components(separatedBy: "|")
        return p.count > 3 && p[0] == "img" ? p[1] : nil
    }

    private func find(_ key: String) -> RenderState? {
        guard let e = shown[key] ?? before[key] ?? cache.object(forKey: key as NSString) else { return nil }
        shown[key] = e
        return e.v
    }

    // MARK: Images

    func image(_ source: String, base: URL?, maxWidth: CGFloat) -> RenderState {
        let src = source.trimmingCharacters(in: .whitespaces)
        // Mica never goes online: such pictures stay as a line of text.
        if src.contains("://"), !src.hasPrefix("file://") { return .failed("Online image, not loaded") }
        guard let url = Links.file(src, base: base) else { return .failed("Image not found") }
        let stamp = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "img|\(url.absoluteString)|\(Int(maxWidth))|\(stamp)"
        let file = url.absoluteString
        if let v = find(key) {
            if case .ready(let r) = v { last[file] = r }
            return v
        }
        let old = last[file].map { r in
            let w = min(maxWidth, r.size.width)
            return RenderState.ready(Rendered(r.image, NSSize(width: w, height: (r.size.height * w / r.size.width).rounded())))
        } ?? .waiting
        guard pending.insert(key).inserted else { return old }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        DispatchQueue.global(qos: .userInitiated).async {
            let r = (try? Vault.read(url)).flatMap { Self.decode($0, maxWidth, scale) }
            DispatchQueue.main.async { self.finish(key, r.map { .ready($0) } ?? .failed("Image not found")) }
        }
        return old
    }

    /// Decodes straight to the size on screen, so a 40 MP photo never sits in memory at full size.
    static func decode(_ data: Data, _ maxWidth: CGFloat, _ scale: CGFloat) -> Rendered? {
        guard let s = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              var w = p[kCGImagePropertyPixelWidth] as? CGFloat, var h = p[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0
        else {
            guard let i = NSImage(data: data), i.size.width > 0 else { return nil } // SVG, PDF
            let k = min(1, maxWidth / i.size.width)
            return Rendered(i, NSSize(width: (i.size.width * k).rounded(), height: (i.size.height * k).rounded()))
        }
        if let o = p[kCGImagePropertyOrientation] as? Int, o > 4 { swap(&w, &h) }
        let dpi = (p[kCGImagePropertyDPIWidth] as? CGFloat) ?? 72
        let natural = w / (dpi >= 140 ? 2 : 1)
        let width = min(natural, maxWidth)
        let size = NSSize(width: width.rounded(), height: (width * h / w).rounded())
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: min(max(size.width, size.height) * scale, max(w, h)),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(s, 0, opts as CFDictionary) else { return nil }
        return Rendered(NSImage(cgImage: cg, size: size), size)
    }

    // MARK: Math, Mermaid, HTML

    /// kind: inline, block, mermaid, html
    func web(_ kind: String, _ source: String, theme t: Theme, width: CGFloat, base: URL?) -> RenderState {
        let w = kind == "mermaid" || kind == "html" ? Int(width) : 0
        let key = "\(kind)|\(t.name)|\(t.isDark)|\(t.size)|\(w)|\(source)"
        if let v = find(key) { return v }
        guard pending.insert(key).inserted else { return .waiting }
        let fill = t.background.blended(withFraction: t.isDark ? 0.14 : 0.06, of: t.text.withAlphaComponent(1)) ?? t.background
        jobs.append(Job(key: key, kind: kind, source: source, options: [
            "size": Double(kind == "html" ? t.size : t.size * 1.02), "color": t.text.css, "accent": t.accent.css, "fill": fill.css,
            "dark": t.isDark, "width": Double(width), "base": base?.absoluteString ?? "file:///",
        ]))
        next()
        return .waiting
    }

    private func start() {
        let dir = Bundle.main.resourceURL!.appending(path: "render")
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        let v = WKWebView(frame: NSRect(x: 0, y: 0, width: 1400, height: 1000), configuration: c)
        v.navigationDelegate = self
        v.setValue(false, forKey: "drawsBackground")
        let win = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: true)
        win.isReleasedWhenClosed = false
        win.contentView = v
        (web, window, loaded) = (v, win, false)
        let page = Config.dir.appending(path: "render.html")
        let html = (try? String(contentsOf: dir.appending(path: "index.html"), encoding: .utf8)) ?? ""
        let out = html.replacingOccurrences(of: "<meta charset=\"utf-8\">", with: "<meta charset=\"utf-8\"><base href=\"\(dir.absoluteString)/\">")
        try? FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
        try? out.write(to: page, atomically: true, encoding: .utf8)
        v.loadFileURL(page, allowingReadAccessTo: URL(filePath: "/"))
    }

    func webView(_ v: WKWebView, didFinish n: WKNavigation!) {
        loaded = true
        next()
    }

    func webView(_ v: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        a.request.url?.lastPathComponent == "render.html" ? .allow : .cancel
    }

    func webViewWebContentProcessDidTerminate(_ v: WKWebView) {
        (web, window, busy, loaded) = (nil, nil, false, false)
        next()
    }

    private func next() {
        guard !busy else { return }
        guard !jobs.isEmpty else {
            idle.call(after: 4) { if self.jobs.isEmpty { (self.web, self.window, self.loaded) = (nil, nil, false) } }
            return
        }
        idle.cancel()
        guard let web else { return start() }
        guard loaded else { return }
        busy = true
        let j = jobs.removeFirst()
        web.callAsyncJavaScript("return await micaRender(kind, src, o)", arguments: ["kind": j.kind, "src": j.source, "o": j.options], in: nil, in: .page) { r in
            switch r {
            case .failure(let e):
                let m = (e as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? e.localizedDescription
                self.finish(j.key, .failed(m.components(separatedBy: "\n")[0]))
                self.busy = false
                self.next()
            case .success(let v):
                let d = v as? [String: Double] ?? [:]
                let size = NSSize(width: min(d["w"] ?? 0, 4000), height: min(d["h"] ?? 0, 6000))
                guard size.width > 1, size.height > 1 else {
                    self.finish(j.key, .failed(""))
                    self.busy = false
                    return self.next()
                }
                self.window?.setContentSize(NSSize(width: max(1400, size.width), height: max(1000, size.height)))
                let c = WKSnapshotConfiguration()
                c.rect = NSRect(origin: .zero, size: size)
                web.takeSnapshot(with: c) { img, _ in
                    self.finish(j.key, img.map { .ready(Rendered($0, size, depth: d["depth"] ?? 0)) } ?? .failed("Could not draw"))
                    self.busy = false
                    self.next()
                }
            }
        }
    }
}

enum Links {
    /// Resolves a local link relative to the note.
    static func file(_ s: String, base: URL?) -> URL? {
        var p = s.components(separatedBy: "#")[0]
        if p.hasPrefix("file://") { return URL(string: p) }
        p = p.removingPercentEncoding ?? p
        guard !p.isEmpty else { return nil }
        if p.hasPrefix("~") { return URL(filePath: (p as NSString).expandingTildeInPath) }
        return p.hasPrefix("/") ? URL(filePath: p) : base?.deletingLastPathComponent().appending(path: p).standardizedFileURL
    }
}
