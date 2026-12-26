import AppKit

/// What lies behind the page: one color, a gradient or a photograph.
struct Backdrop: Codable, Equatable {
    var colors: [String]
    var angle: Double?
    /// Name of a photograph that comes with Mica, or the path of any picture.
    var image: String?
}

/// How `---` looks: line, tape or doodle.
struct Separator: Codable, Equatable {
    var style: String
    var color: String?
    var ink: String?
    /// stripes, checks, dots, numbers, leaves
    var pattern: String?
}

/// The same drawing every time, so a theme never changes by itself.
struct Dice {
    private var s: UInt64
    init(_ seed: UInt64) { s = seed }
    mutating func next() -> CGFloat {
        s &+= 0x9E3779B97F4A7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return CGFloat((z ^ (z >> 31)) >> 11) / CGFloat(1 << 53)
    }
    mutating func of(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * next() }
    mutating func pick<T>(_ a: [T]) -> T { a[min(a.count - 1, Int(next() * CGFloat(a.count)))] }
}

/// Backdrops, separators and the cards of the style gallery.
enum Art {
    static let canvas = CGSize(width: 1200, height: 800)

    /// Read at the size that is needed, and cut to its shape.
    private static func photo(_ name: String, _ size: CGSize, _ scale: CGFloat) -> CGImage? {
        let full = (name as NSString).expandingTildeInPath, own = Bundle.main.resourceURL?.appending(path: "Backdrops")
        // The cards use a small copy, so the gallery opens at once.
        let small = max(size.width, size.height) * scale <= 320
        let u = full.hasPrefix("/") ? URL(filePath: full) : own?.appending(path: small ? name.replacingOccurrences(of: ".jpg", with: "-small.jpg") : name)
        guard let u, let s = CGImageSourceCreateWithURL(u as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let pw = p[kCGImagePropertyPixelWidth] as? CGFloat, let ph = p[kCGImagePropertyPixelHeight] as? CGFloat, pw > 0, ph > 0 else { return nil }
        let k = min(1, max(size.width * scale / pw, size.height * scale / ph))
        guard let i = CGImageSourceCreateThumbnailAtIndex(s, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: (max(pw, ph) * k).rounded(.up)] as CFDictionary) else { return nil }
        let (w, h) = (CGFloat(i.width), CGFloat(i.height)), f = min(w / size.width, h / size.height), c = CGSize(width: size.width * f, height: size.height * f)
        return i.cropping(to: CGRect(x: (w - c.width) / 2, y: (h - c.height) / 2, width: c.width, height: c.height).integral) ?? i
    }

    static func image(_ b: Backdrop, size: CGSize, scale: CGFloat = 1) -> CGImage? {
        if let p = b.image, let i = photo(p, size, scale) { return i }
        let (w, h) = (Int(size.width * scale), Int(size.height * scale))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        // Fill the size, keep the middle.
        let k = max(CGFloat(w) / canvas.width, CGFloat(h) / canvas.height)
        c.translateBy(x: (CGFloat(w) - canvas.width * k) / 2, y: (CGFloat(h) - canvas.height * k) / 2)
        c.scaleBy(x: k, y: k)
        let old = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        draw(b, c)
        NSGraphicsContext.current = old
        return c.makeImage()
    }

    private static func draw(_ b: Backdrop, _ c: CGContext) {
        let full = CGRect(origin: .zero, size: canvas)
        let base = b.colors.map { NSColor(hex: $0) ?? .gray }
        if base.count > 1 { NSGradient(colors: base)?.draw(in: full, angle: b.angle ?? -90) } else { (base.first ?? .gray).setFill(); full.fill() }
    }

    private static func petal(_ at: NSPoint, _ r: CGFloat, _ angle: CGFloat, _ wide: CGFloat) -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: .zero)
        p.curve(to: NSPoint(x: r, y: 0), controlPoint1: NSPoint(x: r * 0.2, y: r * wide), controlPoint2: NSPoint(x: r * 0.95, y: r * wide * 1.1))
        p.curve(to: .zero, controlPoint1: NSPoint(x: r * 0.95, y: -r * wide * 0.8), controlPoint2: NSPoint(x: r * 0.3, y: -r * wide * 0.7))
        var t = AffineTransform(translationByX: at.x, byY: at.y)
        t.rotate(byRadians: angle)
        p.transform(using: t)
        return p
    }

    // MARK: Separators

    /// Draws `---` into a row. The view is flipped, the shapes do not mind.
    static func separator(_ s: Separator?, _ r: NSRect, theme t: Theme) {
        let color = NSColor.theme(s?.color, t.accent), ink = NSColor.theme(s?.ink, t.text)
        switch s?.style {
        case "tape":
            let h = min(24, r.height), b = NSRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h)
            tape(b, color, ink, s?.pattern)
        case "doodle":
            var d = Dice(41)
            let p = NSBezierPath()
            p.move(to: NSPoint(x: r.minX + 4, y: r.midY - 4))
            p.curve(to: NSPoint(x: r.maxX, y: r.midY - 3), controlPoint1: NSPoint(x: r.minX + r.width * 0.3, y: r.midY - 7), controlPoint2: NSPoint(x: r.minX + r.width * 0.7, y: r.midY - 2 + d.of(-2, 1)))
            p.curve(to: NSPoint(x: r.minX, y: r.midY - 1), controlPoint1: NSPoint(x: r.minX + r.width * 0.7, y: r.midY + 1), controlPoint2: NSPoint(x: r.minX + r.width * 0.3, y: r.midY - 5))
            p.curve(to: NSPoint(x: r.maxX - 8, y: r.midY + 1), controlPoint1: NSPoint(x: r.minX + r.width * 0.35, y: r.midY + 9), controlPoint2: NSPoint(x: r.minX + r.width * 0.75, y: r.midY + 4))
            p.lineWidth = 1.7
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            color.setStroke()
            p.stroke()
        default:
            t.text.withAlphaComponent(0.16).setFill()
            NSRect(x: r.minX, y: r.midY, width: r.width, height: 1).fill()
        }
    }

    /// Washi tape, torn at both ends.
    static func tape(_ b: NSRect, _ color: NSColor, _ ink: NSColor, _ pattern: String?) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let p = NSBezierPath(), n = 5, s = b.height / CGFloat(n)
        p.move(to: b.origin)
        p.line(to: NSPoint(x: b.maxX, y: b.minY))
        for i in 0..<n { p.line(to: NSPoint(x: b.maxX - 3.5, y: b.minY + (CGFloat(i) + 0.5) * s)); p.line(to: NSPoint(x: b.maxX, y: b.minY + CGFloat(i + 1) * s)) }
        p.line(to: NSPoint(x: b.minX, y: b.maxY))
        for i in (0..<n).reversed() { p.line(to: NSPoint(x: b.minX + 3.5, y: b.minY + (CGFloat(i) + 0.5) * s)); p.line(to: NSPoint(x: b.minX, y: b.minY + CGFloat(i) * s)) }
        p.close()
        color.setFill()
        p.fill()
        p.addClip()
        ink.setFill()
        ink.setStroke()
        let h = b.height
        switch pattern {
        case "checks":
            let q = h / 3
            var i = 0
            while CGFloat(i) * q < b.width { for j in 0..<3 where (i + j) % 2 == 0 { NSRect(x: b.minX + CGFloat(i) * q, y: b.minY + CGFloat(j) * q, width: q, height: q).fill() }; i += 1 }
        case "dots":
            var x = b.minX + h * 0.4, k = 0
            while x < b.maxX { let y = b.minY + h * (k % 2 == 0 ? 0.32 : 0.68); NSBezierPath(ovalIn: NSRect(x: x - 2.4, y: y - 2.4, width: 4.8, height: 4.8)).fill(); x += h * 0.5; k += 1 }
        case "numbers":
            var x = b.minX + h
            let f = NSFont.systemFont(ofSize: h * 0.5, weight: .heavy)
            while x < b.maxX {
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: x - h * 0.38, y: b.minY + h * 0.12, width: h * 0.76, height: h * 0.76)).fill()
                let a = NSAttributedString(string: "8", attributes: [.font: f, .foregroundColor: ink])
                a.draw(at: NSPoint(x: x - a.size().width / 2, y: b.midY - a.size().height / 2))
                x += h * 2.4
            }
        case "leaves":
            var x = b.minX + h * 0.5, d = Dice(5)
            while x < b.maxX { petal(NSPoint(x: x, y: b.minY + h * d.of(0.3, 0.7)), h * d.of(0.45, 0.75), d.of(0, 6.3), 0.3).fill(); x += h * d.of(0.45, 0.8) }
        case "stripes":
            var x = b.minX - h
            while x < b.maxX { let l = NSBezierPath(); l.move(to: NSPoint(x: x, y: b.maxY)); l.line(to: NSPoint(x: x + h, y: b.minY)); l.lineWidth = h * 0.2; l.stroke(); x += h * 0.55 }
        default: break
        }
    }

    /// A small page on its backdrop, like in the gallery of styles.
    static func thumbnail(_ f: ThemeFile, dark: Bool, size: CGSize) -> NSImage {
        let t = Theme(f, dark: dark, zoom: 0, glass: 1)
        let back = t.backdrop.flatMap { image($0, size: size, scale: 2) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        paint(t, f.name, back).draw(in: NSRect(origin: .zero, size: size))
        let out = NSImage(size: size)
        out.addRepresentation(rep)
        return out
    }

    private static func paint(_ t: Theme, _ name: String, _ back: CGImage?) -> NSImage {
        let size = CGSize(width: 116, height: 142)
        let i = NSImage(size: size, flipped: true) { r in
            let all = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
            NSGraphicsContext.saveGraphicsState()
            all.addClip()
            if let back { NSImage(cgImage: back, size: r.size).draw(in: r, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil) }
            else { (t.background.blended(withFraction: t.isDark ? 0.16 : 0.07, of: t.text) ?? t.background).withAlphaComponent(1).setFill(); r.fill() }
            NSGraphicsContext.restoreGraphicsState()
            NSColor.gray.withAlphaComponent(0.25).setStroke()
            all.stroke()
            let p = NSRect(x: r.midX - r.width * 0.27, y: r.height * 0.2, width: r.width * 0.54, height: r.height * 0.6)
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow()
            sh.shadowColor = .black.withAlphaComponent(0.28)
            sh.shadowBlurRadius = 6
            sh.shadowOffset = NSSize(width: 0, height: -1)
            sh.set()
            t.background.withAlphaComponent(1).setFill()
            NSBezierPath(roundedRect: p, xRadius: 5, yRadius: 5).fill()
            NSGraphicsContext.restoreGraphicsState()
            var pt: CGFloat = 10, look: [NSAttributedString.Key: Any] = [:]
            repeat { // the longest word has to fit on one line
                look = [.font: NSFont(descriptor: t.heading(3).fontDescriptor, size: pt) ?? t.body, .foregroundColor: t.title]
                pt -= 0.5
            } while pt > 6 && name.split(separator: " ").contains { ($0 as NSString).size(withAttributes: look).width > p.width - 13 }
            let title = NSAttributedString(string: name, attributes: look)
            title.draw(with: p.insetBy(dx: 6, dy: 6), options: [.usesLineFragmentOrigin])
            let y = p.minY + p.height * 0.62
            if t.separator?.style == "tape" { tape(NSRect(x: p.minX, y: y, width: p.width, height: 9), .theme(t.separator?.color, t.accent), .theme(t.separator?.ink, t.text), t.separator?.pattern) }
            else { separator(t.separator, NSRect(x: p.minX + 6, y: y, width: p.width - 12, height: 9), theme: t) }
            t.accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: p.minX + 6, y: p.maxY - 13, width: 16, height: 4), xRadius: 2, yRadius: 2).fill()
            t.secondary.withAlphaComponent(0.35).setFill()
            NSBezierPath(roundedRect: NSRect(x: p.minX + 25, y: p.maxY - 13, width: p.width - 33, height: 4), xRadius: 2, yRadius: 2).fill()
            return true
        }
        i.cacheMode = .never
        return i
    }
}

/// Holds the open note. With a backdrop, the note becomes a page lying on it.
final class Stage: NSView {
    private let clip = NSView()
    private let scroll: NSScrollView
    private var drawn: Backdrop?

    init(_ s: NSScrollView) {
        scroll = s
        super.init(frame: .zero)
        wantsLayer = true
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.cornerCurve = .continuous
        clip.layer?.contentsGravity = .resizeAspectFill
        addSubview(clip)
        clip.addSubview(s)
    }
    required init?(coder: NSCoder) { fatalError() }

    var backdrop: Backdrop? { didSet { if backdrop != oldValue { paint(); needsLayout = true } } }
    override var isHidden: Bool { didSet { paint() } }
    var picture: (CGImage, NSRect)? { clip.layer?.contents.map { ($0 as! CGImage, clip.frame) } }

    /// The drawing is kept only while a note is on screen.
    private func paint() {
        let want = isHidden ? nil : backdrop
        guard want != drawn else { return }
        drawn = want
        guard let b = want else { clip.layer?.contents = nil; return }
        DispatchQueue.global(qos: .userInteractive).async {
            let i = autoreleasepool { Art.image(b, size: Art.canvas, scale: b.image == nil ? 0.5 : 1.6) }
            DispatchQueue.main.async { if self.drawn == b { self.clip.layer?.contents = i } }
        }
    }

    override func layout() {
        super.layout()
        if backdrop == nil {
            clip.frame = bounds
            clip.layer?.cornerRadius = 0
        } else {
            let top = safeAreaInsets.top
            clip.frame = NSRect(x: 8, y: 8, width: max(0, bounds.width - 16), height: max(0, bounds.height - top - 10))
            clip.layer?.cornerRadius = 16
        }
        scroll.frame = clip.bounds
    }
}

/// The gallery of styles: pick one, then tune the font, the separator and the glass.
final class StyleGallery: NSViewController {
    private let dark: Bool
    private var cards: [(String, NSButton)] = []
    var onPick: ((ThemeFile) -> Void)?, onFont: ((String?) -> Void)?, onSeparator: ((String?) -> Void)?
    var onGlass: ((Double) -> Void)?, onNew: (() -> Void)?
    private var fonts: NSSegmentedControl!, rules: NSSegmentedControl!, slider: NSSlider!
    private static let fontNames = ["system", "serif", "mono", "rounded"], ruleNames = ["line", "tape", "doodle"]

    /// What is in use now, for the open note or for the app.
    private let look: () -> Config.Look, note: Bool
    var onReset: (() -> Void)?

    init(dark: Bool, note: Bool, look: @escaping () -> Config.Look) { (self.dark, self.note, self.look) = (dark, note, look); super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let size = CGSize(width: 116, height: 142), cols = 3
        let list = Flipped(frame: NSRect(x: 0, y: 0, width: 400, height: 10))
        let all = ThemeStore.shared.all
        let known = ["Digital", "Photos", "Plain"]
        var sections = known.filter { n in all.contains { $0.section == n } }
        for f in all where !sections.contains(f.section) { sections.insert(f.section, at: 0) }
        var top: CGFloat = 0
        for name in sections {
            let h = NSTextField(labelWithString: name)
            h.font = .systemFont(ofSize: 13, weight: .semibold)
            h.frame = NSRect(x: 20, y: top + 8, width: 300, height: 18)
            list.addSubview(h)
            top += 32
            let part = all.enumerated().filter { $0.element.section == name }
            defer { top += CGFloat((part.count + cols - 1) / cols) * 174 }
            for (place, (i, f)) in part.enumerated() {
                let b = NSButton(image: autoreleasepool { Art.thumbnail(f, dark: dark, size: size) }, target: self, action: #selector(pick(_:)))
                b.isBordered = false
                b.imagePosition = .imageOnly
                b.tag = i
                b.toolTip = f.name
                b.setAccessibilityLabel(f.name)
                b.wantsLayer = true
                b.layer?.cornerRadius = 16
                b.layer?.cornerCurve = .continuous
                let (x, y) = (16 + CGFloat(place % cols) * 124, top + CGFloat(place / cols) * 174)
                b.frame = NSRect(x: x, y: y, width: size.width + 6, height: size.height + 6)
                let l = NSTextField(labelWithString: f.name)
                l.font = .systemFont(ofSize: 12)
                l.textColor = .secondaryLabelColor
                l.lineBreakMode = .byTruncatingTail
                l.frame = NSRect(x: x + 4, y: y + size.height + 8, width: size.width, height: 16)
                list.addSubview(b)
                list.addSubview(l)
                cards.append((f.name, b))
            }
        }
        list.frame.size.height = top
        let s = NSScrollView()
        s.documentView = list
        s.drawsBackground = false
        s.hasVerticalScroller = true
        s.scrollerStyle = .overlay

        fonts = NSSegmentedControl(labels: ["Aa", "Ss", "00", "Rr"], trackingMode: .selectOne, target: self, action: #selector(font))
        for (i, d) in [NSFontDescriptor.SystemDesign.default, .serif, .monospaced, .rounded].enumerated() {
            fonts.setToolTip(["System", "Serif", "Mono", "Rounded"][i], forSegment: i)
            fonts.setLabel("", forSegment: i)
            let f = NSFont.systemFont(ofSize: 14, weight: .medium), g = f.fontDescriptor.withDesign(d).flatMap { NSFont(descriptor: $0, size: 14) } ?? f
            fonts.setImage(Self.word(["Aa", "Ss", "00", "Rr"][i], g), forSegment: i)
        }
        rules = NSSegmentedControl(images: [("minus", "Line"), ("rectangle.pattern.checkered", "Tape"), ("scribble", "Doodle")].map { NSImage(systemSymbolName: $0.0, accessibilityDescription: $0.1)! },
                                   trackingMode: .selectOne, target: self, action: #selector(rule))
        for (i, n) in ["Line", "Washi Tape", "Doodle"].enumerated() { rules.setToolTip(n, forSegment: i) }
        slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: self, action: #selector(glass))
        let more = NSButton(image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "More")!, target: self, action: #selector(menu(_:)))
        more.isBordered = false
        for c in [fonts!, rules!] { c.borderShape = .capsule; c.controlSize = .large; c.segmentDistribution = .fillEqually }
        func row(_ t: String, _ c: NSView) -> NSView {
            let l = NSTextField(labelWithString: t)
            l.font = .systemFont(ofSize: 13)
            l.widthAnchor.constraint(equalToConstant: 76).isActive = true
            c.widthAnchor.constraint(equalToConstant: 280).isActive = true
            let h = NSStackView(views: [l, c])
            h.spacing = 8
            return h
        }
        let title = NSTextField(labelWithString: note ? "Style of This Note" : "Style of the App")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.toolTip = note ? nil : "For lists, and for notes without a style of their own"
        let tune = NSStackView(views: [row("Font", fonts), row("Separator", rules), row("Glass", slider)])
        tune.orientation = .vertical
        tune.alignment = .leading
        tune.spacing = 10
        view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        for v in [title, more, s, tune] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 400), view.heightAnchor.constraint(equalToConstant: 600),
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: 16), title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            more.centerYAnchor.constraint(equalTo: title.centerYAnchor), more.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            s.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8), s.leadingAnchor.constraint(equalTo: view.leadingAnchor), s.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            s.bottomAnchor.constraint(equalTo: tune.topAnchor, constant: -14),
            tune.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), tune.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -18),
        ])
        refresh()
        view.layoutSubtreeIfNeeded()
        // Open where the chosen style is.
        if let b = cards.first(where: { $0.0 == look().theme })?.1 { list.scroll(NSPoint(x: 0, y: max(0, b.frame.minY - 40))) }
    }

    private static func word(_ s: String, _ f: NSFont) -> NSImage {
        let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: NSColor.black])
        let i = NSImage(size: NSSize(width: ceil(a.size().width), height: ceil(a.size().height)), flipped: false) { _ in a.draw(at: .zero); return true }
        i.isTemplate = true
        return i
    }

    /// Marks what is in use now.
    func refresh() {
        let c = look(), f = ThemeStore.shared.file(c.theme), t = Theme(f, dark: dark, zoom: 0, glass: c.glass, font: c.font, separator: c.separator)
        for (n, b) in cards { b.layer?.borderWidth = n == f.name ? 2.5 : 0; b.layer?.borderColor = NSColor.controlAccentColor.cgColor }
        fonts.selectedSegment = Self.fontNames.firstIndex(of: c.font ?? f.font ?? "system") ?? -1
        rules.selectedSegment = Self.ruleNames.firstIndex(of: t.separator?.style ?? "line") ?? 0
        slider.doubleValue = 1 - Double(t.glass)
    }

    @objc private func pick(_ b: NSButton) { onPick?(ThemeStore.shared.all[b.tag]); refresh() }
    @objc private func font() { onFont?(Self.fontNames[fonts.selectedSegment]) }
    @objc private func rule() { onSeparator?(Self.ruleNames[rules.selectedSegment]) }
    @objc private func glass() { onGlass?(slider.doubleValue) }
    @objc private func menu(_ b: NSButton) {
        let m = NSMenu()
        if note { m.addItem(ActionItem("Use the Style of the App") { [weak self] in self?.onReset?(); self?.refresh() }); m.addItem(.separator()) }
        m.addItem(ActionItem("New Custom Style") { [weak self] in self?.onNew?() })
        m.addItem(ActionItem("Show Styles in Finder") { NSWorkspace.shared.open(ThemeStore.userDir) })
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.maxY + 6), in: b)
    }

    private final class Flipped: NSView { override var isFlipped: Bool { true } }
}
