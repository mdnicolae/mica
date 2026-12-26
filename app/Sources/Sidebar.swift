import AppKit

final class Node: NSObject {
    enum Kind { case place(Place), today, section(String) }
    let kind: Kind, id: String
    var children: [Node] = []
    init(_ k: Kind, _ id: String) { (kind, self.id) = (k, id) }
    var url: URL? { if case .place(let p) = kind { return p.url }; return nil }
    var isFolder: Bool { if case .place(.folder) = kind { return true }; return false }
}

/// A quiet selection, in the text color of the theme.
final class SoftRow: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override var isSelected: Bool { didSet { needsDisplay = true } }
    override func drawSelection(in r: NSRect) {}
    override func drawBackground(in r: NSRect) {
        guard isSelected else { return }
        NSColor.labelColor.withAlphaComponent(0.09).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 0), xRadius: 9, yRadius: 9).fill()
    }
}

final class Outline: NSOutlineView {
    var onAll: (() -> Void)?
    override func selectAll(_ s: Any?) { onAll?() }
    override func frameOfOutlineCell(atRow r: Int) -> NSRect {
        // The arrow of a folder sits at the end of its row.
        var f = super.frameOfOutlineCell(atRow: r)
        if f.width > 0 { f.origin.x = bounds.width - f.width - 16 }
        return f
    }
}

/// Name of the space, the main views, starred notes and folders.
final class Sidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    let outline = Outline()
    private let space = NSButton()
    private var top: [Node] = []
    var quiet = false
    private var expanded = Set(UserDefaults.standard.stringArray(forKey: "expanded") ?? ["starred", "folders"])
    private var current: Place?
    var theme: Theme?
    var onGo: ((Place, Bool) -> Void)?, onToday: (() -> Void)?
    var spaceMenu: (() -> NSMenu)?, menuFor: ((Place) -> NSMenu?)?
    var onDrop: (([URL], URL, Bool) -> Void)?

    override func loadView() {
        view = NSView()
        let c = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(c)
        outline.outlineTableColumn = c
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .custom
        outline.backgroundColor = .clear
        outline.selectionHighlightStyle = .none
        outline.indentationPerLevel = 14
        outline.intercellSpacing = NSSize(width: 0, height: 1)
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.registerForDraggedTypes([.fileURL])
        let m = NSMenu()
        m.delegate = self
        outline.menu = m
        let s = NSScrollView()
        s.documentView = outline
        s.hasVerticalScroller = true
        s.drawsBackground = false
        s.scrollerStyle = .overlay
        s.automaticallyAdjustsContentInsets = false
        space.isBordered = false
        space.imagePosition = .imageLeading
        space.imageHugsTitle = true
        space.alignment = .left
        space.lineBreakMode = .byTruncatingTail
        space.target = self
        space.action = #selector(openSpace)
        for v in [space, s] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            space.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6), space.heightAnchor.constraint(equalToConstant: 32),
            space.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18), space.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
            s.topAnchor.constraint(equalTo: space.bottomAnchor, constant: 8), s.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            s.leadingAnchor.constraint(equalTo: view.leadingAnchor), s.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    @objc private func openSpace() { spaceMenu?().popUp(positioning: nil, at: NSPoint(x: 0, y: space.bounds.maxY + 6), in: space) }

    /// The app's own icon, without the empty margin macOS keeps around it.
    private static let badge = NSImage(size: NSSize(width: 26, height: 26), flipped: false) { r in
        NSGraphicsContext.current?.imageInterpolation = .high
        NSApp.applicationIconImage.draw(in: r.insetBy(dx: -r.width * 0.1, dy: -r.height * 0.1))
        return true
    }

    // MARK: Data

    func reload() {
        _ = view
        let roots = Config.shared.roots
        let name = roots.count == 1 ? (roots[0] as NSString).lastPathComponent : "My Space"
        space.image = Self.badge
        space.attributedTitle = NSAttributedString(string: "  " + name, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.labelColor])

        let place = { (p: Place) in Node(.place(p), p.code) }
        top = [place(.all), place(.tasks), Node(.today, "today")]
        let stars = Library.shared.starred
        if !stars.isEmpty {
            let s = Node(.section("Starred"), "starred")
            s.children = stars.map { place(.note($0)) }
            top.append(s)
        }
        let folders = Node(.section("Folders"), "folders")
        for (root, entries) in Library.shared.scans {
            let r = roots.count == 1 ? folders : place(.folder(URL(filePath: root, directoryHint: .isDirectory)))
            var stack = [r]
            var inside: [String: Node] = [:]
            for (i, e) in entries.enumerated() where e.isDir {
                stack.removeLast(max(0, stack.count - e.depth - 1))
                let n = place(.folder(e.url))
                // Folders with only pictures are not interesting here.
                let empty = i + 1 == entries.count || entries[i + 1].depth <= e.depth
                if !(empty && e.title == "assets") { stack.last?.children.append(n) }
                stack.append(n)
                inside[e.url.path] = n
            }
            if roots.count > 1 { inside[r.url?.path ?? root] = r }
            // The notes of a folder come after its folders, in the order of the cards.
            for e in sorted(entries) { inside[(e.path as NSString).deletingLastPathComponent]?.children.append(place(.note(e.url))) }
            if roots.count > 1 { folders.children.append(r) }
        }
        if !folders.children.isEmpty { top.append(folders) }
        quiet = true
        outline.reloadData()
        for n in all() where expanded.contains(n.id) { outline.expandItem(n) }
        quiet = false
        if let current { mark(current) }
    }

    private func sorted(_ e: [FileEntry]) -> [FileEntry] { Library.order(e.filter { !$0.isDir }) }

    func all() -> [Node] {
        func walk(_ n: Node) -> [Node] { [n] + n.children.flatMap(walk) }
        return top.flatMap(walk)
    }

    func mark(_ p: Place) {
        current = p
        quiet = true
        defer { quiet = false }
        // A note can be here twice, starred and in its folder: stay on the row that was clicked.
        if outline.selectedRow >= 0, (outline.item(atRow: outline.selectedRow) as? Node)?.id == p.code { return }
        // The first match: a starred note, or the main views.
        for r in 0..<outline.numberOfRows where (outline.item(atRow: r) as? Node)?.id == p.code {
            return outline.selectRowIndexes([r], byExtendingSelection: false)
        }
        outline.deselectAll(nil)
    }

    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem i: Any?) -> Int { (i as? Node)?.children.count ?? top.count }
    func outlineView(_ o: NSOutlineView, child i: Int, ofItem it: Any?) -> Any { (it as? Node)?.children[i] ?? top[i] }
    func outlineView(_ o: NSOutlineView, isItemExpandable i: Any) -> Bool { !((i as? Node)?.children.isEmpty ?? true) }
    func outlineView(_ o: NSOutlineView, shouldSelectItem i: Any) -> Bool { if case .section? = (i as? Node)?.kind { return false }; return true }
    func outlineView(_ o: NSOutlineView, heightOfRowByItem i: Any) -> CGFloat { if case .section? = (i as? Node)?.kind { return 38 }; return 32 }
    func outlineViewItemDidExpand(_ n: Notification) { remember(n, true) }
    func outlineViewItemDidCollapse(_ n: Notification) { remember(n, false) }
    private func remember(_ x: Notification, _ open: Bool) {
        guard !quiet, let n = x.userInfo?["NSObject"] as? Node else { return }
        if open { expanded.insert(n.id) } else { expanded.remove(n.id) }
        UserDefaults.standard.set(Array(expanded), forKey: "expanded")
    }
    func outlineView(_ o: NSOutlineView, rowViewForItem i: Any) -> NSTableRowView? { SoftRow() }

    func outlineView(_ o: NSOutlineView, viewFor c: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? Node else { return nil }
        let v = NSTableCellView()
        let t = NSTextField(labelWithString: "")
        t.lineBreakMode = .byTruncatingTail
        t.font = .systemFont(ofSize: 14)
        t.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(t)
        v.textField = t
        var symbol = ""
        switch n.kind {
        case .section(let s):
            t.stringValue = s
            t.font = .systemFont(ofSize: 12, weight: .semibold)
            t.textColor = .secondaryLabelColor
            NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 2), t.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -6)])
            return v
        case .today: (t.stringValue, symbol) = ("Today", "calendar")
        case .place(let p): (t.stringValue, symbol) = (p.title, p.symbol)
        }
        let i = NSImageView()
        if case .place(.note(let u)) = n.kind, let theme {
            i.image = NSImage(size: NSSize(width: 18, height: 21), flipped: true) { r in CardView.page(r.insetBy(dx: 1, dy: 1), theme, Paper.of(u)); return true }
        } else {
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            i.symbolConfiguration = .init(pointSize: 14, weight: .regular)
            i.contentTintColor = .labelColor
        }
        i.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(i)
        NSLayoutConstraint.activate([
            i.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 1), i.centerYAnchor.constraint(equalTo: v.centerYAnchor), i.widthAnchor.constraint(equalToConstant: 22),
            t.leadingAnchor.constraint(equalTo: i.trailingAnchor, constant: 8), t.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -20),
            t.centerYAnchor.constraint(equalTo: v.centerYAnchor),
        ])
        return v
    }

    @objc private func clicked() {
        guard outline.clickedRow >= 0, let n = outline.item(atRow: outline.clickedRow) as? Node else { return }
        go(n)
    }
    private func go(_ n: Node) {
        switch n.kind {
        case .place(let p): onGo?(p, NSEvent.modifierFlags.contains(.command))
        case .today: onToday?()
        case .section: outline.isItemExpanded(n) ? outline.collapseItem(n) : outline.expandItem(n)
        }
    }
    func outlineViewSelectionDidChange(_ x: Notification) {
        // Arrow keys. Clicks come through the action.
        guard !quiet, NSApp.currentEvent?.type == .keyDown, let n = outline.item(atRow: outline.selectedRow) as? Node else { return }
        go(n)
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        guard outline.clickedRow >= 0, case .place(let p)? = (outline.item(atRow: outline.clickedRow) as? Node)?.kind, let from = menuFor?(p) else { return }
        while let i = from.items.first { from.removeItem(i); m.addItem(i) }
    }

    // MARK: Drag and drop

    func outlineView(_ o: NSOutlineView, pasteboardWriterForItem i: Any) -> NSPasteboardWriting? { (i as? Node)?.url as NSURL? }

    /// A folder, or "Folders" itself: outside of every folder. The empty space below means the same.
    func target(_ i: Any?) -> Node? {
        if let n = i as? Node, n.isFolder { return n }
        if let n = i as? Node, let up = outline.parent(forItem: n) as? Node, up.isFolder { return up } // on a note: its folder
        guard Config.shared.roots.count == 1, i == nil || (i as? Node)?.id == "folders" else { return nil }
        return top.first { $0.id == "folders" }
    }

    func outlineView(_ o: NSOutlineView, validateDrop s: NSDraggingInfo, proposedItem i: Any?, proposedChildIndex x: Int) -> NSDragOperation {
        guard let n = target(i) else { return [] }
        o.setDropItem(n, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return s.draggingSource == nil ? .copy : .move
    }

    func outlineView(_ o: NSOutlineView, acceptDrop s: NSDraggingInfo, item: Any?, childIndex: Int) -> Bool {
        guard let n = item as? Node, let dir = n.url ?? (n.id == "folders" ? Config.shared.roots.first.map { URL(filePath: $0, directoryHint: .isDirectory) } : nil) else { return false }
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        onDrop?(urls, dir, s.draggingSource != nil)
        return true
    }
}

final class ActionItem: NSMenuItem {
    private let run: () -> Void
    init(_ t: String, symbol: String? = nil, key: String = "", _ f: @escaping () -> Void) {
        run = f
        super.init(title: t, action: #selector(go), keyEquivalent: key)
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func go() { run() }
}
