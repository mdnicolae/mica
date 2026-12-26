import AppKit

/// Search and quick open: one field on a sheet of glass.
final class Palette: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let glass = NSGlassEffectView()
    private let field = NSTextField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var hits: [SearchHit] = []
    private var height: NSLayoutConstraint!
    private var generation = 0
    private let queue = DispatchQueue(label: "mica.search", qos: .userInitiated)
    private let folder: (String) -> String
    var onPick: ((SearchHit) -> Void)?
    var onCreate: ((String) -> Void)?
    var onClose: (() -> Void)?

    init(folder: @escaping (String) -> String) {
        self.folder = folder
        super.init(frame: .zero)
        glass.cornerRadius = 24
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        let box = NSView()
        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 17, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20)
        field.placeholderString = "Search or create"
        field.delegate = self
        field.cell?.isScrollable = true
        let c = NSTableColumn(identifier: .init("hit"))
        table.addTableColumn(c)
        table.headerView = nil
        table.style = .inset
        table.backgroundColor = .clear
        table.rowHeight = 46
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        table.target = self
        table.action = #selector(clicked)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        for v in [icon, field, scroll] { v.translatesAutoresizingMaskIntoConstraints = false; box.addSubview(v) }
        glass.contentView = box
        height = scroll.heightAnchor.constraint(equalToConstant: 0)
        let w = glass.widthAnchor.constraint(equalToConstant: 580)
        w.priority = .defaultHigh
        NSLayoutConstraint.activate([
            glass.centerXAnchor.constraint(equalTo: centerXAnchor), glass.topAnchor.constraint(equalTo: topAnchor, constant: 96), w,
            glass.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
            icon.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 20), icon.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12), field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -20),
            field.topAnchor.constraint(equalTo: box.topAnchor, constant: 16),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 14), scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10), height,
        ])
        search()
    }

    required init?(coder: NSCoder) { fatalError() }

    func focus() { window?.makeFirstResponder(field) }

    override func mouseDown(with e: NSEvent) {
        if !glass.frame.contains(convert(e.locationInWindow, from: nil)) { onClose?() }
    }

    private var query: String { field.stringValue.trimmingCharacters(in: .whitespaces) }
    private var canCreate: Bool {
        !query.isEmpty && !hits.contains { ($0.path as NSString).lastPathComponent.lowercased() == query.lowercased() + ".md" }
    }

    private func search() {
        generation += 1
        let (g, q, roots) = (generation, field.stringValue, Config.shared.roots)
        queue.async {
            guard g == self.generation else { return }
            let h = Core.search(roots, q, limit: 40)
            DispatchQueue.main.async {
                guard g == self.generation else { return }
                self.hits = h
                self.table.reloadData()
                let n = self.numberOfRows(in: self.table)
                self.height.constant = CGFloat(min(n, 8)) * 46 + (n > 0 ? 20 : 0)
                if n > 0 { self.table.selectRowIndexes([0], byExtendingSelection: false); self.table.scrollRowToVisible(0) }
            }
        }
    }

    func controlTextDidChange(_ n: Notification) { search() }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        let n = numberOfRows(in: table)
        switch s {
        case #selector(moveDown(_:)) where n > 0: select(min(table.selectedRow + 1, n - 1))
        case #selector(moveUp(_:)) where n > 0: select(max(table.selectedRow - 1, 0))
        case #selector(insertNewline(_:)): pick(table.selectedRow)
        case #selector(cancelOperation(_:)): onClose?()
        default: return false
        }
        return true
    }

    private func select(_ i: Int) {
        table.selectRowIndexes([i], byExtendingSelection: false)
        table.scrollRowToVisible(i)
    }

    @objc private func clicked() { pick(table.clickedRow) }

    private func pick(_ i: Int) {
        if i >= 0 && i < hits.count { onPick?(hits[i]) } else if canCreate { onCreate?(query) }
    }

    func numberOfRows(in t: NSTableView) -> Int { hits.count + (canCreate ? 1 : 0) }

    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let v = NSTableCellView()
        let create = row >= hits.count
        let a = NSTextField(labelWithString: create ? "Create \"\(query)\"" : ((hits[row].path as NSString).lastPathComponent as NSString).deletingPathExtension)
        a.font = .systemFont(ofSize: 14, weight: .medium)
        let detail = create ? "New note" : hits[row].text.isEmpty ? folder(hits[row].path) : hits[row].text
        let b = NSTextField(labelWithString: detail)
        b.font = .systemFont(ofSize: 12)
        b.textColor = .secondaryLabelColor
        for f in [a, b] {
            f.lineBreakMode = .byTruncatingTail
            f.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(f)
            f.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 8).isActive = true
            f.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -8).isActive = true
        }
        a.topAnchor.constraint(equalTo: v.topAnchor, constant: 6).isActive = true
        b.topAnchor.constraint(equalTo: a.bottomAnchor, constant: 1).isActive = true
        return v
    }
}
