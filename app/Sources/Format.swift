import AppKit

/// One way to format text. The same list feeds the "/" menu and the format button in the toolbar.
struct Format {
    let title: String, symbol: String, hint: String
    /// Other words that find it in the "/" menu.
    let words: String
    let group: Int
    var isOn: ((MicaLine) -> Bool)? = nil
    let run: (MicaTextView) -> Void

    private static func block(_ t: String, _ s: String, _ h: String, _ w: String, _ g: Int, _ tag: Int, _ on: @escaping (MicaLine) -> Bool) -> Format {
        Format(title: t, symbol: s, hint: h, words: w, group: g, isOn: on) { $0.block(tag) }
    }

    static let all: [Format] = [
        block("Title", "textformat.size.larger", "#", "h1 heading titlu", 0, 1) { $0.kind == Kind.heading && $0.level == 1 },
        block("Heading", "textformat.size", "##", "h2 subtitlu", 0, 2) { $0.kind == Kind.heading && $0.level == 2 },
        block("Subheading", "textformat.size.smaller", "###", "h3 subtitlu", 0, 3) { $0.kind == Kind.heading && $0.level == 3 },
        block("Body", "text.alignleft", "", "text plain paragraph normal", 0, 0) { $0.kind == Kind.para && $0.marker == 0 && $0.quote == 0 },
        block("Task", "checkmark.circle", "- [ ]", "todo checkbox check sarcina bifa", 1, 12) { $0.marker >= 3 },
        block("Bulleted List", "list.bullet", "-", "unordered ul lista puncte", 1, 10) { $0.marker == 1 },
        block("Numbered List", "list.number", "1.", "ordered ol lista numerotata", 1, 11) { $0.marker == 2 },
        block("Quote", "text.quote", ">", "blockquote citat", 1, 13) { $0.quote > 0 && $0.callout == 0 },
        Format(title: "Table", symbol: "tablecells", hint: "| |", words: "grid tabel", group: 2) { $0.insertTable() },
        Format(title: "Code Block", symbol: "curlybraces", hint: "```", words: "snippet cod", group: 2) { $0.insertBlock("```\n\n```", at: 4) },
        Format(title: "Callout", symbol: "lightbulb", hint: "[!NOTE]", words: "note tip warning info box nota", group: 2) { $0.insertBlock("> [!NOTE]\n> ", at: 12) },
        Format(title: "Divider", symbol: "minus", hint: "---", words: "line rule separator hr linie", group: 2) { $0.insertBlock("---\n\n", at: 5) },
        Format(title: "Image", symbol: "photo", hint: "![]()", words: "picture poza imagine", group: 2) { $0.choosePicture() },
        Format(title: "Toggle", symbol: "chevron.right.square", hint: "<details>", words: "collapse details fold", group: 2) {
            $0.insertBlock("<details>\n<summary>Title</summary>\n\n\n\n</details>", at: 19, 5)
        },
        Format(title: "Formula", symbol: "function", hint: "$$", words: "math latex equation formula matematica", group: 2) { $0.insertBlock("$$\n\n$$", at: 3) },
        Format(title: "Diagram", symbol: "point.3.connected.trianglepath.dotted", hint: "mermaid", words: "flowchart chart graph schema", group: 2) {
            $0.insertBlock("```mermaid\nflowchart LR\n  A[Idea] --> B[Note]\n```", at: 28, 4)
        },
        Format(title: "Bold", symbol: "bold", hint: "**", words: "strong ingrosat", group: 3) { $0.toggleBold(nil) },
        Format(title: "Italic", symbol: "italic", hint: "*", words: "emphasis cursiv inclinat", group: 3) { $0.toggleItalic(nil) },
        Format(title: "Strikethrough", symbol: "strikethrough", hint: "~~", words: "delete taiat", group: 3) { $0.toggleStrike(nil) },
        Format(title: "Highlight", symbol: "highlighter", hint: "==", words: "mark evidentiat marker", group: 3) { $0.toggleHighlight(nil) },
        Format(title: "Inline Code", symbol: "chevron.left.forwardslash.chevron.right", hint: "`", words: "mono cod", group: 3) { $0.toggleCode(nil) },
        Format(title: "Link", symbol: "link", hint: "[]()", words: "url web legatura", group: 3) { $0.insertLink(nil) },
        Format(title: "Today's Date", symbol: "calendar", hint: "", words: "date day azi data", group: 3) {
            $0.insertText(Date().formatted(date: .long, time: .omitted), replacementRange: $0.selectedRange())
        },
    ]

    static func matching(_ q: String) -> [Format] {
        if q.isEmpty { return all }
        let fold = { (s: String) in s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }
        let k = fold(q)
        // The name first, then the other words.
        let name = all.filter { fold($0.title).hasPrefix(k) }
        let rest = all.filter { f in !name.contains { $0.title == f.title } && (fold(f.title) + " " + f.words).split(separator: " ").contains { $0.hasPrefix(k) } }
        return name + rest
    }
}

/// The list that opens after typing "/".
final class SlashMenu: NSView, NSTableViewDataSource, NSTableViewDelegate {
    static let width: CGFloat = 270, row: CGFloat = 32
    private let glass = NSGlassEffectView(), table = NSTableView(), scroll = NSScrollView()
    private(set) var items: [Format] = []
    var onPick: ((Format) -> Void)?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))
        glass.cornerRadius = 18
        glass.frame = bounds
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
        table.addTableColumn(NSTableColumn(identifier: .init("format")))
        table.headerView = nil
        table.style = .inset
        table.backgroundColor = .clear
        table.rowHeight = Self.row
        table.intercellSpacing = .zero
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        glass.contentView = scroll
        setAccessibilityLabel("Formats")
    }
    required init?(coder: NSCoder) { fatalError() }

    var wanted: CGFloat { min(CGFloat(items.count), 9.5) * Self.row + 12 }

    func show(_ f: [Format]) {
        items = f
        table.reloadData()
        select(0)
    }

    private func select(_ i: Int) {
        table.selectRowIndexes([i], byExtendingSelection: false)
        table.scrollRowToVisible(i)
        if i == 0 { scroll.contentView.scroll(to: NSPoint(x: 0, y: -6)) }
    }
    func move(_ n: Int) { select((table.selectedRow + n + items.count) % items.count) }
    func pick() { if items.indices.contains(table.selectedRow) { onPick?(items[table.selectedRow]) } }
    @objc private func clicked() { if items.indices.contains(table.clickedRow) { onPick?(items[table.clickedRow]) } }

    func numberOfRows(in t: NSTableView) -> Int { items.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let v = NSTableCellView(), f = items[row]
        let i = NSImageView(image: NSImage(systemSymbolName: f.symbol, accessibilityDescription: nil) ?? NSImage())
        i.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        i.contentTintColor = .labelColor
        let a = NSTextField(labelWithString: f.title), b = NSTextField(labelWithString: f.hint)
        a.font = .systemFont(ofSize: 13.5)
        b.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        b.textColor = .tertiaryLabelColor
        for x in [i, a, b] {
            x.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(x)
            x.centerYAnchor.constraint(equalTo: v.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            i.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 2), i.widthAnchor.constraint(equalToConstant: 22),
            a.leadingAnchor.constraint(equalTo: i.trailingAnchor, constant: 9), b.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
        ])
        return v
    }
}

extension MicaTextView {
    /// Puts a block on the empty line of the caret, or under the current block.
    func insertBlock(_ text: String, at: Int, _ length: Int = 0) {
        guard let e = editor, isEditable, !e.doc.lines.isEmpty else { return }
        let d = e.doc
        var i = d.line(at: selectedRange().location)
        let solid: Set<UInt8> = [Kind.code, Kind.fence, Kind.math, Kind.row, Kind.rowSep, Kind.html, Kind.meta, Kind.image]
        let inside = solid.contains(d.lines[i].kind)
        if inside { while i + 1 < d.lines.count, d.lines[i + 1].leaf == d.lines[i].leaf { i += 1 } }
        let l = d.lines[i]
        let post = i + 1 < d.lines.count && d.lines[i + 1].len > 0 ? "\n" : ""
        let free = !inside && l.content >= l.end
        let pre = free ? (i > 0 && d.lines[i - 1].len > 0 ? "\n" : "") : "\n\n"
        let r = free ? l.range : NSRange(location: l.end, length: 0)
        edit(r, pre + text + post, select: NSRange(location: r.location + (pre as NSString).length + at, length: length))
        scrollRangeToVisible(selectedRange())
    }

    func choosePicture() {
        guard let w = window else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.allowsMultipleSelection = true
        p.beginSheetModal(for: w) { [weak self] r in if r == .OK { _ = self?.insertPictures(p.urls) } }
    }
}
