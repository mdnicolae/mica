import AppKit

/// The first lines of a note, set small.
final class Preview {
    /// Text without its Markdown signs.
    static func plain(_ s: String) -> String {
        let d = Parsed(s), out = NSMutableString(string: s), gone = NSMutableIndexSet()
        for x in d.spans where x.kind < 40 && x.kind != Inline.cell {
            gone.add(in: NSRange(location: Int(x.start), length: Int(x.open)))
            gone.add(in: NSRange(location: NSMaxRange(x.range) - Int(x.close), length: Int(x.close)))
        }
        gone.enumerateRanges(options: .reverse) { r, _ in if NSMaxRange(r) <= out.length { out.deleteCharacters(in: r) } }
        return out as String
    }

    let title: String
    let body: NSAttributedString

    init(_ e: FileEntry, theme t: Theme, width: CGFloat) {
        let url = e.url
        let text = String(decoding: Vault.head(url, 5000), as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        let doc = Parsed(text)
        let ns = text as NSString
        var head: String?
        let out = NSMutableAttributedString()
        let font = NSFont.systemFont(ofSize: 11.5), bold = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let mono = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        var rows = 0, pictures = 0

        func inline(_ l: MicaLine, _ f: NSFont, _ c: NSColor) -> NSMutableAttributedString { inline(NSRange(location: l.content, length: max(0, l.end - l.content)), f, c) }
        func inline(_ q: NSRange, _ f: NSFont, _ c: NSColor) -> NSMutableAttributedString {
            let a = NSMutableAttributedString(string: ns.substring(with: q),
                                              attributes: [.font: f, .foregroundColor: c])
            var cut: [NSRange] = []
            for s in doc.spans where s.kind < 40 && s.kind != Inline.cell && Int(s.start) >= q.location && NSMaxRange(s.range) <= NSMaxRange(q) {
                let r = NSRange(location: Int(s.start) - q.location, length: Int(s.len))
                if s.kind == Inline.strong { a.addAttribute(.font, value: bold, range: r) }
                if s.kind == Inline.code { a.addAttribute(.font, value: mono, range: r) }
                if s.kind == Inline.link || s.kind == Inline.url { a.addAttribute(.foregroundColor, value: t.accent, range: r) }
                if s.kind == Inline.strike { a.addAttribute(.strikethroughStyle, value: 1, range: r) }
                if s.kind == Inline.tag || s.kind == Inline.image || s.kind == Inline.footref { cut.append(r); continue }
                cut.append(NSRange(location: r.location, length: Int(s.open)))
                cut.append(NSRange(location: NSMaxRange(r) - Int(s.close), length: Int(s.close)))
            }
            let gone = NSMutableIndexSet()
            cut.forEach { gone.add(in: $0) }
            gone.enumerateRanges(options: .reverse) { r, _ in if NSMaxRange(r) <= a.length { a.deleteCharacters(in: r) } }
            return a
        }
        func add(_ a: NSAttributedString, indent: CGFloat = 0, hang: CGFloat = 0, before: CGFloat = 2) {
            let p = NSMutableParagraphStyle()
            p.firstLineHeadIndent = indent
            p.headIndent = indent + hang
            p.tabStops = [NSTextTab(textAlignment: .left, location: indent + hang)]
            p.lineSpacing = 2
            p.paragraphSpacingBefore = rows == 0 ? 0 : before
            let m = NSMutableAttributedString(attributedString: a)
            m.append(NSAttributedString(string: "\n", attributes: [.font: font]))
            m.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: m.length))
            out.append(m)
            rows += 1
        }

        for (i, l) in doc.lines.enumerated() {
            if rows >= 18 || out.length > 900 { break }
            let gap: CGFloat = i > 0 && doc.lines[i - 1].kind == Kind.blank ? 8 : 2
            switch l.kind {
            case Kind.heading:
                let a = inline(l, bold, t.text)
                if head == nil && rows == 0 && l.level == 1 { head = a.string; continue }
                add(a, before: 9)
            case Kind.para:
                let x = CGFloat(l.quote) * 8 + CGFloat(max(0, Int(l.indent) - 1)) * 12
                if l.marker == 0 { add(inline(l, font, l.quote > 0 ? t.secondary : t.text), indent: x, before: gap); continue }
                let m = NSMutableAttributedString()
                if l.marker >= 3 {
                    let at = NSTextAttachment()
                    at.image = MicaLayout.symbol(l.marker == 4 ? "checkmark.circle.fill" : "circle", 11, l.marker == 4 ? t.accent : t.secondary)
                    at.bounds = NSRect(x: 0, y: -2, width: 12, height: 12)
                    m.append(NSAttributedString(attachment: at))
                } else {
                    m.append(NSAttributedString(string: l.marker == 2 ? "\(l.aux)." : "•", attributes: [.font: l.marker == 2 ? font : NSFont.systemFont(ofSize: 14, weight: .bold), .foregroundColor: t.secondary]))
                }
                m.append(NSAttributedString(string: "\t", attributes: [.font: font]))
                m.append(inline(l, font, l.marker == 4 ? t.secondary : t.text))
                add(m, indent: x, hang: l.marker == 1 ? 11 : 17, before: gap)
            case Kind.code:
                add(NSAttributedString(string: ns.substring(with: NSRange(location: l.content, length: l.end - l.content)), attributes: [.font: mono, .foregroundColor: t.secondary]), before: 0)
            case Kind.row:
                let cells = doc.spans.filter { $0.kind == Inline.cell && Int($0.start) >= Int(l.start) && Int($0.start) <= l.end }
                let f = l.flags & 1 != 0 ? bold : font, m = NSMutableAttributedString()
                for (i, c) in cells.enumerated() {
                    if i > 0 { m.append(NSAttributedString(string: "   ", attributes: [.font: f])) }
                    m.append(inline(c.range, f, t.text))
                }
                add(m, before: 3)
            case Kind.image where pictures == 0:
                guard let s = doc.spans.first(where: { $0.kind == Inline.image && Int($0.start) >= Int(l.start) }) else { break }
                let src = doc.info(s.info, s.info_len)
                guard !src.hasPrefix("http"), let f = Links.file(src, base: url), let d = try? Vault.read(f),
                      let p = Renderer.decode(d, width, 2) else { break }
                pictures += 1
                let at = NSTextAttachment()
                at.image = p.image
                let k = min(1, 150 / p.size.height)
                at.bounds = NSRect(x: 0, y: 0, width: p.size.width * k, height: p.size.height * k)
                add(NSAttributedString(attachment: at), before: 6)
            default: break
            }
        }
        while out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        // An empty heading is not a title.
        title = head.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? e.title
        body = out
    }

    private var measured: (CGFloat, CGFloat)?
    func height(_ width: CGFloat) -> CGFloat {
        if let m = measured, m.0 == width { return m.1 }
        let o: NSString.DrawingOptions = [.usesLineFragmentOrigin]
        let t = NSAttributedString(string: title, attributes: [.font: CardView.titleFont]).boundingRect(with: NSSize(width: width - 44, height: 52), options: o).height
        let b = body.length == 0 ? 0 : body.boundingRect(with: NSSize(width: width - 44, height: 230), options: o).height
        let h = ceil(22 + t + 25 + min(b, 215) + 22)
        measured = (width, h)
        return h
    }
}

final class CardView: NSView {
    static let titleFont = NSFont.systemFont(ofSize: 17, weight: .bold)
    var entry: FileEntry?, preview: Preview?, theme: Theme?, list = false
    var selected = false { didSet { needsDisplay = true } }
    private var hover = false { didSet { needsDisplay = true } }
    var menuFor: ((URL) -> NSMenu)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func mouseEntered(with e: NSEvent) { hover = true }
    override func mouseExited(with e: NSEvent) { hover = false }
    override func menu(for e: NSEvent) -> NSMenu? { entry.flatMap { menuFor?($0.url) } }
    override func accessibilityLabel() -> String? { preview?.title ?? entry?.title }

    func show(_ e: FileEntry, _ p: Preview?, _ t: Theme, list: Bool) {
        (entry, preview, theme, self.list) = (e, p, t, list)
        hover = false
        layer?.shadowOpacity = list ? 0 : t.isDark ? 0.28 : 0.10
        layer?.shadowRadius = 9
        layer?.shadowOffset = NSSize(width: 0, height: -3)
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        guard let e = entry, let t = theme, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let paper = Paper.of(e.url)
        let star = Library.shared.mark(e.url).star == true
        if list { return row(e, t, paper, star) }
        let r = bounds
        if let paper { paper.draw(r, radius: 18, border: 6, dark: t.isDark) } else {
            (t.isDark ? t.text.withAlphaComponent(0.10) : NSColor.white.withAlphaComponent(0.92)).setFill()
            NSBezierPath(roundedRect: r, xRadius: 18, yRadius: 18).fill()
        }
        if hover || selected {
            t.accent.withAlphaComponent(selected ? 0.9 : 0.35).setStroke()
            let p = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 17, yRadius: 17)
            p.lineWidth = 2
            p.stroke()
        }
        let w = r.width - 44
        let a = NSAttributedString(string: preview?.title ?? e.title, attributes: [.font: Self.titleFont, .foregroundColor: t.text])
        let th = a.boundingRect(with: NSSize(width: w - (star ? 18 : 0), height: 52), options: [.usesLineFragmentOrigin]).height
        a.draw(with: NSRect(x: 22, y: 22, width: w - (star ? 18 : 0), height: min(th, 52)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if star {
            let i = MicaLayout.symbol("star.fill", 12, t.accent)
            i.draw(in: NSRect(x: r.maxX - 22 - i.size.width, y: 25, width: i.size.width, height: i.size.height))
        }
        t.text.withAlphaComponent(0.13).setFill()
        let y = 22 + ceil(th) + 12
        NSRect(x: 22, y: y, width: w, height: 1).fill()
        guard let body = preview?.body, body.length > 0 else { return }
        // The end of a long note fades out.
        let box = NSRect(x: 22, y: y + 13, width: w, height: r.maxY - y - 13 - 14)
        ctx.saveGState()
        ctx.clip(to: box)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        body.draw(with: NSRect(x: box.minX, y: box.minY, width: w, height: 2000), options: [.usesLineFragmentOrigin])
        if body.boundingRect(with: NSSize(width: w, height: 400), options: [.usesLineFragmentOrigin]).height > box.height + 2 {
            ctx.setBlendMode(.destinationOut)
            let g = CGGradient(colorsSpace: nil, colors: [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.cgColor] as CFArray, locations: [0, 1])!
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: box.maxY - 54), end: CGPoint(x: 0, y: box.maxY), options: .drawsAfterEndLocation)
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private func row(_ e: FileEntry, _ t: Theme, _ paper: Paper?, _ star: Bool) {
        if hover || selected {
            t.text.withAlphaComponent(selected ? 0.12 : 0.06).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
        }
        Self.page(NSRect(x: 12, y: bounds.midY - 13, width: 21, height: 26), t, paper)
        let clip = Editor.clip
        let a = NSAttributedString(string: preview?.title ?? e.title, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: t.text, .paragraphStyle: clip])
        let right = NSAttributedString(string: Self.when(e.mtime), attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: t.secondary])
        right.draw(at: NSPoint(x: bounds.maxX - 14 - right.size().width, y: bounds.midY - 8))
        let mid = NSAttributedString(string: Library.shared.folder(of: e.path), attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: t.secondary, .paragraphStyle: clip])
        let wide = bounds.width - 60 - right.size().width
        a.draw(in: NSRect(x: 46, y: bounds.midY - 9, width: wide * 0.62 - (star ? 18 : 0), height: 20))
        mid.draw(in: NSRect(x: 46 + wide * 0.64, y: bounds.midY - 8, width: wide * 0.32, height: 18))
        if star {
            let i = MicaLayout.symbol("star.fill", 11, t.accent)
            i.draw(in: NSRect(x: 46 + min(a.size().width, wide * 0.62 - 18) + 7, y: bounds.midY - i.size.height / 2, width: i.size.width, height: i.size.height))
        }
    }

    /// A tiny sheet of paper in the color of the note.
    static func page(_ r: NSRect, _ t: Theme, _ paper: Paper?) {
        let p = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        (paper?.fill(t.isDark) ?? (t.isDark ? t.text.withAlphaComponent(0.16) : .white)).setFill()
        p.fill()
        (paper?.edge ?? t.text.withAlphaComponent(0.16)).setStroke()
        p.lineWidth = 1.2
        p.stroke()
        (paper?.edge ?? t.secondary).withAlphaComponent(0.7).setFill()
        for i in 0..<3 {
            NSRect(x: r.minX + r.width * 0.24, y: r.minY + r.height * (0.28 + 0.2 * CGFloat(i)), width: r.width * (i == 2 ? 0.32 : 0.52), height: 1.4).fill()
        }
    }

    private static let dates: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        f.doesRelativeDateFormatting = true
        return f
    }()
    static func when(_ t: Int) -> String { dates.string(from: Date(timeIntervalSince1970: Double(t) / 1000)) }
}

final class CardItem: NSCollectionViewItem {
    override func loadView() { view = CardView(frame: .zero) }
    override var isSelected: Bool { didSet { (view as? CardView)?.selected = isSelected } }
}

/// 0 = cards of their own height, 1 = even grid, 2 = list
final class CardLayout: NSCollectionViewLayout {
    var mode = 0, top: CGFloat = 0
    var heightAt: (Int, CGFloat) -> CGFloat = { _, _ in 200 }
    private var frames: [NSRect] = [], total: CGFloat = 0, width: CGFloat = 0
    static let gap: CGFloat = 22

    static func columns(_ w: CGFloat) -> (Int, CGFloat) {
        let inner = max(200, w - 56)
        let n = max(1, Int((inner + gap) / (232 + gap)))
        return (n, floor((inner - gap * CGFloat(n - 1)) / CGFloat(n)))
    }

    override func prepare() {
        guard let v = collectionView else { return }
        width = v.bounds.width
        let count = v.numberOfSections > 0 ? v.numberOfItems(inSection: 0) : 0
        frames = []
        frames.reserveCapacity(count)
        if mode == 2 {
            for i in 0..<count { frames.append(NSRect(x: 28, y: top + CGFloat(i) * 46, width: max(200, width - 56), height: 44)) }
            total = top + CGFloat(count) * 46 + 28
            return
        }
        let (n, w) = Self.columns(width)
        var ends = [CGFloat](repeating: top, count: n)
        for i in 0..<count {
            // Even rows in the grid, the shortest column in the masonry.
            let c = mode == 1 ? i % n : ends.indices.min { ends[$0] + CGFloat($0) * 0.01 < ends[$1] + CGFloat($1) * 0.01 }!
            let h = mode == 1 ? 236 : heightAt(i, w)
            frames.append(NSRect(x: 28 + CGFloat(c) * (w + Self.gap), y: ends[c], width: w, height: h))
            ends[c] += h + Self.gap
        }
        total = (ends.max() ?? top) + 8
    }

    override var collectionViewContentSize: NSSize { NSSize(width: width, height: total) }
    override func layoutAttributesForItem(at p: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard frames.indices.contains(p.item) else { return nil }
        let a = NSCollectionViewLayoutAttributes(forItemWith: p)
        a.frame = frames[p.item]
        return a
    }
    override func layoutAttributesForElements(in r: NSRect) -> [NSCollectionViewLayoutAttributes] {
        frames.indices.filter { frames[$0].intersects(r) }.compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }
    override func shouldInvalidateLayout(forBoundsChange b: NSRect) -> Bool { b.width != width }
}

final class CardGrid: NSCollectionView {
    var onOpen: (() -> Void)?, onAll: (() -> Void)?
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 36: onOpen?()
        case 53: deselectAll(nil)
        default: super.keyDown(with: e)
        }
    }
    override func selectAll(_ s: Any?) { onAll?() }
    /// Shift adds one card, or takes it out again.
    override func mouseDown(with e: NSEvent) {
        guard e.modifierFlags.contains(.shift), let i = indexPathForItem(at: convert(e.locationInWindow, from: nil)) else { return super.mouseDown(with: e) }
        window?.makeFirstResponder(self)
        selectionIndexPaths.formSymmetricDifference([i])
    }
}

/// All notes, or the notes of one folder, as cards.
final class Gallery: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    let grid = CardGrid()
    private let cards = CardLayout(), scroll = FadeScroll()
    private let empty = NSTextField(labelWithString: "No notes yet")
    private var round: [NSButton] = []
    private var modes: NSSegmentedControl!
    private(set) var items: [FileEntry] = []
    private var place = Place.all, limit = 150
    private let cache = NSCache<NSString, Preview>()
    private var generation = 0
    var theme: Theme!
    var onOpen: ((URL, Bool) -> Void)?
    var onNew: (() -> Void)?, onSearch: (() -> Void)?
    var menuFor: ((URL) -> NSMenu)?
    private var takeAll = false
    /// The chosen cards: with Shift, or all of them.
    var chosen: [URL] {
        get { grid.selectionIndexPaths.map(\.item).sorted().filter(items.indices.contains).map { items[$0].url } }
        set { let p = Set(newValue.map(\.path)); grid.selectionIndexPaths = Set(items.indices.filter { p.contains(items[$0].path) }.map { IndexPath(item: $0, section: 0) }) }
    }
    func selectAll() { (takeAll, limit) = (true, .max); load() }

    /// A round piece of glass with a button in it.
    static func round(_ symbol: String, _ label: String, _ target: AnyObject?, _ a: Selector) -> (NSView, NSButton) {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!, target: target, action: a)
        b.isBordered = false
        b.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        b.toolTip = label
        let g = NSGlassEffectView()
        g.cornerRadius = 18
        g.contentView = b
        g.translatesAutoresizingMaskIntoConstraints = false
        g.widthAnchor.constraint(equalToConstant: 36).isActive = true
        g.heightAnchor.constraint(equalToConstant: 36).isActive = true
        return (g, b)
    }

    override func loadView() {
        view = NSView()
        cache.countLimit = 400
        grid.collectionViewLayout = cards
        grid.dataSource = self
        grid.delegate = self
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.onAll = { [weak self] in self?.selectAll() }
        grid.backgroundColors = [.clear]
        grid.register(CardItem.self, forItemWithIdentifier: .init("card"))
        grid.setDraggingSourceOperationMask([.copy, .move], forLocal: false)
        grid.onOpen = { [weak self] in
            guard let self, let i = self.grid.selectionIndexPaths.first?.item else { return }
            self.onOpen?(self.items[i].url, false)
        }
        cards.heightAt = { [weak self] i, w in
            guard let self, self.items.indices.contains(i) else { return 200 }
            return self.cached(self.items[i])?.height(w) ?? 180
        }
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
        click.delaysPrimaryMouseButtonEvents = false
        grid.addGestureRecognizer(click)
        scroll.documentView = grid
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        let (add, b1) = Self.round("plus", "New Note", self, #selector(new))
        let (find, b2) = Self.round("magnifyingglass", "Search", self, #selector(search))
        let (sort, b3) = Self.round("arrow.up.arrow.down", "Sort", self, #selector(sortMenu(_:)))
        let symbols = [("rectangle.grid.1x2", "Cards"), ("square.grid.2x2", "Grid"), ("list.bullet", "List")]
        modes = NSSegmentedControl(images: symbols.map { NSImage(systemSymbolName: $0.0, accessibilityDescription: $0.1)! }, trackingMode: .selectOne, target: self, action: #selector(mode))
        modes.controlSize = .extraLarge
        modes.borderShape = .capsule
        for (i, s) in symbols.enumerated() { modes.setToolTip(s.1, forSegment: i); modes.setWidth(44, forSegment: i) }
        modes.selectedSegment = Config.shared.layout
        round = [b1, b2, b3]
        let right = NSStackView(views: [modes, sort, find])
        right.spacing = 10
        empty.font = .systemFont(ofSize: 15)
        empty.textColor = .tertiaryLabelColor
        for v in [scroll, add, right, empty] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            add.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 28), add.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            right.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -28), right.centerYAnchor.constraint(equalTo: add.centerYAnchor),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        cards.top = 66
        cards.mode = Config.shared.layout
    }

    private func key(_ e: FileEntry) -> NSString { "\(e.path)|\(e.mtime)|\(theme.key)" as NSString }
    private func cached(_ e: FileEntry) -> Preview? { cache.object(forKey: key(e)) }

    func show(_ p: Place, theme t: Theme) {
        _ = view
        if p != place { limit = 150; grid.deselectAll(nil); scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top)) }
        (place, theme) = (p, t)
        round.forEach { $0.contentTintColor = t.text }
        load()
    }

    /// Reads the previews first, so cards appear at their final size.
    private func load() {
        generation += 1
        let g = generation
        let next = Array(Library.shared.notes(in: place).prefix(limit))
        let missing = next.filter { cached($0) == nil }
        let t = theme!
        let w = CardLayout.columns(max(grid.bounds.width, 400)).1 - 44
        let finish = {
            guard g == self.generation else { return }
            let kept = self.chosen
            self.items = next
            self.empty.isHidden = !next.isEmpty
            self.grid.reloadData()
            if self.takeAll || !kept.isEmpty { self.grid.layoutSubtreeIfNeeded(); self.chosen = self.takeAll ? next.map(\.url) : kept }
            self.takeAll = false
        }
        if missing.isEmpty { return finish() }
        DispatchQueue.global(qos: .userInitiated).async {
            let made = missing.map { (self.key($0), Preview($0, theme: t, width: w)) }
            DispatchQueue.main.async {
                made.forEach { self.cache.setObject($0.1, forKey: $0.0) }
                finish()
            }
        }
    }

    @objc private func scrolled() {
        let c = scroll.contentView.bounds
        if items.count == limit, c.maxY > grid.frame.height - 900 { limit += 150; load() }
    }

    func collectionView(_ v: NSCollectionView, numberOfItemsInSection s: Int) -> Int { items.count }
    func collectionView(_ v: NSCollectionView, itemForRepresentedObjectAt p: IndexPath) -> NSCollectionViewItem {
        let i = v.makeItem(withIdentifier: .init("card"), for: p)
        if let c = i.view as? CardView {
            c.show(items[p.item], cached(items[p.item]), theme, list: cards.mode == 2)
            c.menuFor = menuFor
            c.selected = i.isSelected
        }
        return i
    }
    func collectionView(_ v: NSCollectionView, pasteboardWriterForItemAt p: IndexPath) -> NSPasteboardWriting? { items[p.item].url as NSURL }

    @objc private func clicked(_ g: NSClickGestureRecognizer) {
        guard let p = grid.indexPathForItem(at: g.location(in: grid)), !NSEvent.modifierFlags.contains(.shift) else { return }
        grid.deselectAll(nil)
        onOpen?(items[p.item].url, NSEvent.modifierFlags.contains(.command))
    }
    @objc private func new() { onNew?() }
    @objc private func search() { onSearch?() }
    @objc private func mode() { pickLayout(modes.selectedSegment) }
    func pickLayout(_ n: Int) {
        Config.shared.layout = n
        modes.selectedSegment = n
        cards.mode = n
        grid.reloadData()
        cards.invalidateLayout()
    }
    @objc private func sortMenu(_ b: NSButton) {
        let m = NSMenu()
        for (t, v) in [("Last Edited", false), ("Name", true)] {
            let i = ActionItem(t) { [weak self] in Config.shared.byName = v; self?.load(); Library.shared.onChange?() }
            i.state = Config.shared.byName == v ? .on : .off
            m.addItem(i)
        }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.maxY + 6), in: b)
    }
}

/// Open tasks from every note. Ticking one writes to its file.
final class TaskList: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row { case note(String), task(SearchHit) }
    private let table = NSTableView(), empty = NSTextField(labelWithString: "Nothing to do")
    private var rows: [Row] = [], done = Set<String>(), generation = 0
    var theme: Theme!
    var onOpen: ((URL, Int) -> Void)?
    var beforeWrite: (() -> Void)?

    override func loadView() {
        view = NSView()
        let c = NSTableColumn(identifier: .init("task"))
        table.addTableColumn(c)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        let s = FadeScroll()
        s.documentView = table
        s.drawsBackground = false
        s.hasVerticalScroller = true
        s.scrollerStyle = .overlay
        empty.font = .systemFont(ofSize: 15)
        empty.textColor = .tertiaryLabelColor
        for v in [s, empty] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        let wide = s.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -56)
        wide.priority = .init(200) // below the split view, or it would push the sidebar
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: view.topAnchor), s.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            s.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor), wide, s.widthAnchor.constraint(lessThanOrEqualToConstant: 700),
            empty.centerXAnchor.constraint(equalTo: s.centerXAnchor), empty.centerYAnchor.constraint(equalTo: s.centerYAnchor),
        ])
    }

    func show(theme t: Theme) {
        _ = view
        theme = t
        generation += 1
        let (g, roots) = (generation, Config.shared.roots)
        DispatchQueue.global(qos: .userInitiated).async {
            let hits = Core.tasks(roots)
            DispatchQueue.main.async {
                guard g == self.generation else { return }
                self.rows = []
                self.done = []
                var last = ""
                for h in hits {
                    if h.path != last { self.rows.append(.note(h.path)); last = h.path }
                    self.rows.append(.task(h))
                }
                self.empty.isHidden = !hits.isEmpty
                self.table.reloadData()
            }
        }
    }

    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat {
        guard case .task(let h) = rows[r] else { return 52 }
        let b = (h.text as NSString).boundingRect(with: NSSize(width: max(100, t.bounds.width - 50), height: 400), options: [.usesLineFragmentOrigin], attributes: [.font: NSFont.systemFont(ofSize: 15)])
        return ceil(b.height) + 14
    }

    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
        let v = NSTableCellView()
        let l = NSTextField(wrappingLabelWithString: "")
        l.isSelectable = false
        l.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(l)
        switch rows[r] {
        case .note(let p):
            l.stringValue = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
            l.font = .systemFont(ofSize: 16, weight: .bold)
            l.textColor = theme.text
            NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 2), l.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -7),
                                         l.trailingAnchor.constraint(equalTo: v.trailingAnchor)])
        case .task(let h):
            let on = done.contains("\(h.path):\(h.line)")
            l.stringValue = Preview.plain(h.text)
            l.font = .systemFont(ofSize: 15)
            l.textColor = on ? theme.secondary : theme.text
            let b = NSButton(image: MicaLayout.symbol(on ? "checkmark.circle.fill" : "circle", 17, on ? theme.accent : theme.secondary), target: self, action: #selector(tick(_:)))
            b.isBordered = false
            b.tag = r
            b.setAccessibilityLabel("Complete \(h.text)")
            b.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(b)
            NSLayoutConstraint.activate([
                b.leadingAnchor.constraint(equalTo: v.leadingAnchor), b.centerYAnchor.constraint(equalTo: l.firstBaselineAnchor, constant: -5), b.widthAnchor.constraint(equalToConstant: 24),
                l.leadingAnchor.constraint(equalTo: b.trailingAnchor, constant: 8), l.trailingAnchor.constraint(equalTo: v.trailingAnchor), l.topAnchor.constraint(equalTo: v.topAnchor, constant: 6),
            ])
        }
        return v
    }

    @objc private func tick(_ b: NSButton) {
        guard rows.indices.contains(b.tag), case .task(let h) = rows[b.tag] else { return }
        beforeWrite?()
        guard Disk.tick(h) else { return NSSound.beep() }
        done.insert("\(h.path):\(h.line)")
        table.reloadData(forRowIndexes: [b.tag], columnIndexes: [0])
    }

    @objc private func clicked() {
        guard rows.indices.contains(table.clickedRow) else { return }
        switch rows[table.clickedRow] {
        case .note(let p): onOpen?(URL(filePath: p), 0)
        case .task(let h): onOpen?(URL(filePath: h.path), h.line)
        }
    }
}
