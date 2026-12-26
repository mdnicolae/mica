import AppKit

final class MicaTextView: NSTextView {
    weak var editor: Editor?
    var maxWidth: CGFloat = 720 { didSet { fit() } }
    /// Color of the page under the text, when it lies on a backdrop.
    var sheet: NSColor? { didSet { fit(); needsDisplay = true } }
    /// A picture stays in sight above the page, like a cover.
    var cover = false { didSet { if cover != oldValue { fit(); needsDisplay = true } } }
    private var lift: CGFloat { sheet != nil && cover ? 116 : 0 }
    private static let margin: CGFloat = 48
    private var cellEditor: CellEditor?

    private var ns: NSString { string as NSString }
    private var live: Bool { guard let e = editor else { return false }; return !e.sourceMode && !e.plain }

    override init(frame: NSRect, textContainer c: NSTextContainer?) {
        super.init(frame: frame, textContainer: c)
        drawsBackground = false
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        smartInsertDeleteEnabled = false
        writingToolsBehavior = .none // nothing leaves this Mac
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        c?.widthTracksTextView = true
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Keeps the text in a centered column.
    private func fit() {
        let side = max(sheet == nil ? 36 : Self.margin + 14, ((bounds.width - maxWidth) / 2).rounded(.down)), top: CGFloat = sheet == nil ? 28 : 68 + lift
        if abs(textContainerInset.width - side) > 0.5 || textContainerInset.height != top {
            textContainerInset = NSSize(width: side, height: top)
            editor?.widthChanged()
        }
    }

    override func draw(_ r: NSRect) {
        if let sheet {
            let x = textContainerInset.width - Self.margin
            let page = NSBezierPath(roundedRect: NSRect(x: x, y: 26 + lift, width: bounds.width - 2 * x, height: bounds.height + 20), xRadius: 14, yRadius: 14)
            NSColor.black.withAlphaComponent(0.10).setStroke()
            page.lineWidth = 1.5
            page.stroke()
            sheet.setFill()
            page.fill()
        }
        super.draw(r)
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        fit()
    }

    // MARK: Lines

    private struct Here { let line: MicaLine, index: Int, pos: Int }
    private func here() -> Here? {
        guard let e = editor, !e.doc.lines.isEmpty, e.doc.length == ns.length else { return nil }
        let p = selectedRange().location
        let i = e.doc.line(at: p)
        return Here(line: e.doc.lines[i], index: i, pos: p)
    }

    @discardableResult
    func edit(_ r: NSRange, _ s: String, select: NSRange? = nil) -> Bool {
        guard shouldChangeText(in: r, replacementString: s) else { return false }
        textStorage?.replaceCharacters(in: r, with: NSAttributedString(string: s, attributes: editor?.base))
        let after = select ?? NSRange(location: r.location + (s as NSString).length, length: 0)
        didChangeText()
        setSelectedRange(after)
        return true
    }

    private static let token = try! NSRegularExpression(pattern: #"(#{1,6}[ \t]+|(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]?)?|>[ \t]?|[ \t]+)$"#)
    private static let number = try! NSRegularExpression(pattern: #"(\d{1,9})([.)][ \t]+(?:\[[ xX]\] ?)?)$"#)

    override func insertNewline(_ sender: Any?) {
        guard live, selectedRange().length == 0, let h = here() else { return super.insertNewline(sender) }
        let l = h.line
        let prefix = ns.substring(with: NSRange(location: Int(l.start), length: Int(l.prefix)))
        let empty = h.pos <= l.content && l.end <= l.content
        switch l.kind {
        case Kind.code, Kind.html, Kind.meta, Kind.math, Kind.fence:
            let text = ns.substring(with: NSRange(location: l.content, length: max(0, h.pos - l.content)))
            let pad = prefix + text.prefix { $0 == " " || $0 == "\t" }
            if l.kind == Kind.fence, l.flags & 3 == 3 || (l.flags & 1 != 0 && !closed(h.index)) {
                // A new code block: close it right away, otherwise the rest of the note turns into code.
                let mark = text.trimmingCharacters(in: .whitespaces).prefix { $0 == "`" || $0 == "~" }
                let at = h.pos + 1 + (prefix as NSString).length
                edit(selectedRange(), "\n\(prefix)\n\(prefix)\(mark)", select: NSRange(location: at, length: 0))
            } else {
                edit(selectedRange(), "\n" + pad)
            }
        case _ where empty && (l.marker != 0 || l.quote > 0):
            // Enter on an empty item leaves the list or the quote.
            stripToken(l)
        case _ where l.marker != 0:
            var next = prefix.replacingOccurrences(of: "[x]", with: "[ ]").replacingOccurrences(of: "[X]", with: "[ ]")
            if let m = Self.number.firstMatch(in: next, range: NSRange(location: 0, length: (next as NSString).length)) {
                let n = Int((next as NSString).substring(with: m.range(at: 1))) ?? 1
                next = (next as NSString).replacingCharacters(in: m.range(at: 1), with: "\(n + 1)")
            }
            edit(selectedRange(), "\n" + next)
        case Kind.heading:
            edit(selectedRange(), (h.pos == l.content ? "\n" : "\n\n") + container(prefix))
        case Kind.para where l.quote > 0 || l.indent > 0:
            edit(selectedRange(), "\n" + prefix)
        case Kind.para, Kind.image:
            edit(selectedRange(), "\n\n")
        default:
            edit(selectedRange(), "\n")
        }
        scrollRangeToVisible(selectedRange())
    }

    private func closed(_ index: Int) -> Bool {
        guard let d = editor?.doc else { return true }
        let leaf = d.lines[index].leaf
        var j = index + 1
        while j < d.lines.count, d.lines[j].leaf == leaf {
            if d.lines[j].kind == Kind.fence { return true }
            j += 1
        }
        return false
    }

    private func container(_ prefix: String) -> String {
        String(prefix.prefix { $0 == ">" || $0 == " " || $0 == "\t" })
    }

    override func insertLineBreak(_ sender: Any?) {
        guard live, let h = here() else { return super.insertLineBreak(sender) }
        let p = ns.substring(with: NSRange(location: Int(h.line.start), length: Int(h.line.prefix)))
        // Inside a list item the new line lines up under its text.
        edit(selectedRange(), "\n" + (h.line.marker != 0 ? String(p.map { $0 == ">" || $0 == "\t" ? $0 : " " }) : container(p)))
    }

    /// Removes the innermost block marker of a line.
    private func stripToken(_ l: MicaLine) {
        let r = NSRange(location: Int(l.start), length: Int(l.prefix))
        guard let m = Self.token.firstMatch(in: string, range: r) else { return }
        let i = editor!.doc.line(at: Int(l.start))
        let above = i > 0 ? editor!.doc.lines[i - 1] : nil
        // Without an empty line, the text would be glued to the item above.
        let split = l.marker != 0 && above.map { $0.kind != Kind.blank } == true
        edit(m.range, split ? "\n" : "", select: NSRange(location: m.range.location + (split ? 1 : 0), length: 0))
    }

    override func deleteBackward(_ sender: Any?) {
        guard live, selectedRange().length == 0, let h = here() else { return super.deleteBackward(sender) }
        if h.pos == h.line.content && h.line.prefix > 0 { return stripToken(h.line) }
        // Joining two paragraphs also removes the empty line between them.
        if h.pos == Int(h.line.start), h.pos >= 2, ns.substring(with: NSRange(location: h.pos - 2, length: 2)) == "\n\n" {
            edit(NSRange(location: h.pos - 2, length: 2), "")
            return
        }
        super.deleteBackward(sender)
    }

    override func insertTab(_ sender: Any?) {
        guard live, let h = here(), h.line.marker != 0 else {
            return insertText("    ", replacementRange: selectedRange())
        }
        shift(h, +1)
    }

    override func insertBacktab(_ sender: Any?) {
        guard live, let h = here(), h.line.marker != 0 else { return }
        shift(h, -1)
    }

    /// Moves a list item, with everything under it, one level in or out.
    private func shift(_ h: Here, _ way: Int) {
        guard let d = editor?.doc else { return }
        let l = h.line
        var j = h.index + 1
        while j < d.lines.count, d.lines[j].indent > l.indent || (d.lines[j].indent == l.indent && d.lines[j].marker == 0 && d.lines[j].kind != Kind.blank) { j += 1 }
        let c = container(ns.substring(with: NSRange(location: Int(l.start), length: Int(l.prefix))))
        let quote = c.lastIndex(of: ">").map { min(c.distance(from: c.startIndex, to: $0) + 2, c.count) } ?? 0
        let lead = leading(l, quote)
        var step = 2
        if way > 0 {
            guard h.index > 0, d.lines[h.index - 1].indent >= l.indent else { return }
            // The marker of the item above decides how deep a child has to be.
            for k in stride(from: h.index - 1, through: 0, by: -1) where d.lines[k].indent == l.indent && d.lines[k].marker != 0 {
                step = d.lines[k].marker == 2 ? "\(d.lines[k].aux)".count + 2 : 2
                break
            }
        } else {
            guard l.indent > 1 else { return }
            for k in stride(from: h.index - 1, through: 0, by: -1) where d.lines[k].indent == l.indent - 1 && d.lines[k].marker != 0 {
                step = lead - leading(d.lines[k], quote)
                break
            }
        }
        let first = Int(l.start), end = d.lines[j - 1].end
        let text = ns.substring(with: NSRange(location: first, length: end - first))
        var delta = 0
        let out = text.components(separatedBy: "\n").enumerated().map { n, s -> String in
            let (a, b) = (s.prefix(quote), s.dropFirst(quote))
            if way > 0 {
                if n == 0 { delta = step }
                return s.isEmpty ? s : String(a) + String(repeating: " ", count: step) + String(b)
            }
            let cut = min(step, b.prefix { $0 == " " || $0 == "\t" }.count)
            if n == 0 { delta = -cut }
            return String(a) + String(b.dropFirst(cut))
        }.joined(separator: "\n")
        edit(NSRange(location: first, length: end - first), out, select: NSRange(location: max(first, h.pos + delta), length: 0))
    }

    private func leading(_ l: MicaLine, _ skip: Int) -> Int {
        ns.substring(with: NSRange(location: Int(l.start), length: Int(l.prefix))).dropFirst(skip).prefix { $0 == " " || $0 == "\t" }.count
    }

    // MARK: Formatting

    private func wrap(_ a: String, _ b: String? = nil) {
        let b = b ?? a
        let (la, lb) = ((a as NSString).length, (b as NSString).length)
        var r = selectedRange()
        if r.length == 0 { r = selectionRange(forProposedRange: r, granularity: .selectByWord) }
        if ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { r = selectedRange() }
        let outer = NSRange(location: r.location - la, length: r.length + la + lb)
        if outer.location >= 0, NSMaxRange(outer) <= ns.length, ns.substring(with: NSRange(location: outer.location, length: la)) == a,
           ns.substring(with: NSRange(location: NSMaxRange(r), length: lb)) == b {
            edit(outer, ns.substring(with: r), select: NSRange(location: outer.location, length: r.length))
        } else {
            edit(r, a + ns.substring(with: r) + b, select: NSRange(location: r.location + la, length: r.length))
        }
    }

    @objc func toggleBold(_ s: Any?) { wrap("**") }
    @objc func toggleItalic(_ s: Any?) { wrap("*") }
    @objc func toggleStrike(_ s: Any?) { wrap("~~") }
    @objc func toggleCode(_ s: Any?) { wrap("`") }
    @objc func toggleHighlight(_ s: Any?) { wrap("==") }

    @objc func insertLink(_ s: Any?) {
        let r = selectedRange()
        let t = ns.substring(with: r)
        let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let url = clip.hasPrefix("http") && !clip.contains(where: \.isWhitespace) ? clip : ""
        let at = t.isEmpty ? r.location + 1 : r.location + (t as NSString).length + 3
        edit(r, "[\(t)](\(url))", select: NSRange(location: at, length: t.isEmpty ? 0 : (url as NSString).length))
    }

    /// Tag of the menu item: 1...6 heading, 0 body, 10 bullet, 11 numbered, 12 task, 13 quote
    @objc func setBlock(_ s: NSMenuItem) { block(s.tag) }

    func block(_ tag: Int) {
        guard let e = editor, here() != nil else { return }
        let sel = selectedRange()
        let (a, b) = (e.doc.line(at: sel.location), e.doc.line(at: NSMaxRange(sel)))
        let mark = [10: "- ", 11: "1. ", 12: "- [ ] ", 13: "> "][tag] ?? (tag == 0 ? "" : String(repeating: "#", count: tag) + " ")
        var n = 0
        let first = Int(e.doc.lines[a].start)
        let out = (a...b).map { i -> String in
            let l = e.doc.lines[i]
            let body = ns.substring(with: NSRange(location: l.content, length: l.end - l.content))
            if body.isEmpty && a != b { return "" }
            n += 1
            return (tag == 11 ? "\(n). " : mark) + body
        }.joined(separator: "\n")
        edit(NSRange(location: first, length: e.doc.lines[b].end - first), out,
             select: a == b ? NSRange(location: first + (out as NSString).length, length: 0) : NSRange(location: first, length: (out as NSString).length))
    }

    @objc func toggleTask(_ s: Any?) {
        guard let h = here() else { return }
        if h.line.marker >= 3 { check(h.line) } else { block(12) }
    }

    private func check(_ l: MicaLine) {
        let r = NSRange(location: Int(l.start) + Int(l.aux) + 1, length: 1)
        let sel = selectedRange()
        edit(r, l.marker == 4 ? " " : "x", select: sel)
    }

    // MARK: The "/" menu

    private(set) var slash: SlashMenu?
    private var slashAt = 0

    override func insertText(_ s: Any, replacementRange r: NSRange) {
        super.insertText(s, replacementRange: r)
        if s as? String == "/" { openSlash() }
    }

    private func openSlash() {
        closeSlash()
        guard live, isEditable, let host = window?.contentView, let h = here() else { return }
        let at = h.pos - 1
        // Only at the start of a line or after a space, never in code, addresses or paths.
        guard ![Kind.code, Kind.fence, Kind.math, Kind.html, Kind.meta].contains(h.line.kind),
              at == h.line.content || (at > 0 && " \t\n".contains(ns.substring(with: NSRange(location: at - 1, length: 1)))) else { return }
        slashAt = at
        let m = SlashMenu()
        m.onPick = { [weak self] in self?.pickSlash($0) }
        slash = m
        host.addSubview(m)
        trackSlash()
    }

    func closeSlash() {
        slash?.removeFromSuperview()
        slash = nil
    }

    /// Follows what is typed after "/", and goes away when nothing matches.
    func trackSlash() {
        guard let m = slash else { return }
        let p = selectedRange()
        guard p.length == 0, p.location > slashAt, p.location <= ns.length, p.location - slashAt < 24,
              ns.substring(with: NSRange(location: slashAt, length: 1)) == "/" else { return closeSlash() }
        let q = ns.substring(with: NSRange(location: slashAt + 1, length: p.location - slashAt - 1))
        let f = q.contains { $0 == " " && q.first == " " || $0 == "\n" } ? [] : Format.matching(q)
        guard !f.isEmpty else { return closeSlash() }
        if f.map(\.title) != m.items.map(\.title) { m.show(f) }
        placeSlash()
    }

    private func placeSlash() {
        guard let m = slash, let host = m.superview, let lm = layoutManager, let tc = textContainer else { return }
        let g = lm.glyphRange(forCharacterRange: NSRange(location: slashAt, length: 1), actualCharacterRange: nil)
        let c = host.convert(lm.boundingRect(forGlyphRange: g, in: tc).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y), from: self)
        let up = host.isFlipped ? host.bounds.height - c.maxY : c.minY, over = host.isFlipped ? c.minY : host.bounds.height - c.maxY
        // Under the line, or above it when there is more room.
        let below = up > m.wanted + 16 || up >= over
        let h = min(m.wanted, max(60, (below ? up : over) - 16))
        let y = below == host.isFlipped ? c.maxY + 6 : c.minY - 6 - h
        m.frame = NSRect(x: min(max(8, c.minX - 12), host.bounds.width - SlashMenu.width - 8), y: y, width: SlashMenu.width, height: h)
    }

    private func pickSlash(_ f: Format) {
        let end = selectedRange().location
        let at = slashAt
        closeSlash()
        guard end > at, edit(NSRange(location: at, length: end - at), "") else { return }
        f.run(self)
        window?.makeFirstResponder(self)
    }

    override func doCommand(by s: Selector) {
        guard let m = slash else { return super.doCommand(by: s) }
        switch s {
        case #selector(moveDown(_:)): m.move(1)
        case #selector(moveUp(_:)): m.move(-1)
        case #selector(insertNewline(_:)), #selector(insertTab(_:)): m.pick()
        case #selector(cancelOperation(_:)): closeSlash()
        default: super.doCommand(by: s)
        }
    }

    override func resignFirstResponder() -> Bool {
        closeSlash()
        return super.resignFirstResponder()
    }

    override func scrollWheel(with e: NSEvent) {
        closeSlash()
        super.scrollWheel(with: e)
    }

    func insertTable() {
        insertBlock("| Column | Column |\n| --- | --- |\n|   |   |", at: 2)
        guard let ed = editor, window?.isKeyWindow == true else { return }
        let i = ed.doc.line(at: selectedRange().location)
        onMain { [weak self] in self?.open(line: i, 0) }
    }

    // MARK: Mouse

    override func mouseDown(with e: NSEvent) {
        closeSlash()
        endCell(commit: true)
        let p = convert(e.locationInWindow, from: nil)
        if let l = task(p) { return check(l) } // also a quick second click: it takes the first one back
        guard let ed = editor, live, !ed.doc.lines.isEmpty, e.clickCount == 1, !e.modifierFlags.contains(.shift) else {
            editor?.touched = true
            return super.mouseDown(with: e)
        }
        if let (l, d, r) = hit(p) {
            let o = textContainerOrigin
            if let row = d.row, let c = row.table.column(at: p.x - o.x - d.x), c < row.cells.count { return beginCell(l, row, c, r, d) }
            if d.label != nil, !d.raw, p.x > r.maxX - 100, p.y < r.minY + 28 { return copyCode(l, d) }
            if d.fixed != nil, d.picture != nil || d.note != nil {
                window?.makeFirstResponder(self)
                ed.touched = true
                var i = ed.doc.line(at: Int(l.start))
                while i > 0, ed.doc.lines[i - 1].leaf == l.leaf { i -= 1 }
                return setSelectedRange(NSRange(location: ed.doc.lines[i].end, length: 0))
            }
        }
        ed.touched = true
        // Below the text: make room after a table or a picture that ends the note.
        if let last = ed.doc.lines.last, last.len > 0, let d = deco(last), d.fixed != nil, let lm = layoutManager, let tc = textContainer,
           p.y > lm.usedRect(for: tc).maxY + textContainerOrigin.y {
            edit(NSRange(location: ns.length, length: 0), "\n\n")
        }
        super.mouseDown(with: e)
    }

    private func deco(_ l: MicaLine) -> Deco? {
        Int(l.start) < ns.length ? textStorage?.attribute(.mLine, at: Int(l.start), effectiveRange: nil) as? Deco : nil
    }

    /// The task whose circle is under a point. Left of the text the layout may answer with a line next to it, because `- [ ]` is hidden:
    /// so the lines around are measured by their first visible character.
    private func task(_ p: NSPoint) -> MicaLine? {
        guard let ed = editor, live, isEditable, let lm = layoutManager, let tc = textContainer, ns.length > 0 else { return nil }
        let o = textContainerOrigin
        let i = ed.doc.line(at: lm.characterIndexForGlyph(at: lm.glyphIndex(for: NSPoint(x: max(0, p.x - o.x), y: p.y - o.y), in: tc)))
        for l in ed.doc.lines[max(0, i - 2)...min(ed.doc.lines.count - 1, i + 2)] where l.marker >= 3 {
            guard let d = deco(l), p.x < o.x + d.x - 1, p.x > o.x + d.x - 34 else { continue }
            let f = l.content < ns.length ? lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: l.content), effectiveRange: nil) : lm.extraLineFragmentRect
            let y = p.y - o.y - f.minY
            if y >= 0, y < (d.lineHeight > 0 ? d.top + d.lineHeight : f.height) { return l }
        }
        return nil
    }

    /// Source line under a point, with its frame in view coordinates.
    private func hit(_ p: NSPoint) -> (MicaLine, Deco, NSRect)? {
        guard let ed = editor, let lm = layoutManager, let tc = textContainer, ns.length > 0 else { return nil }
        let o = textContainerOrigin
        let g = lm.glyphIndex(for: NSPoint(x: max(0, p.x - o.x), y: p.y - o.y), in: tc)
        let l = ed.doc.lines[ed.doc.line(at: lm.characterIndexForGlyph(at: g))]
        guard let d = deco(l) else { return nil }
        let lr = lm.glyphRange(forCharacterRange: NSRange(location: Int(l.start), length: max(1, Int(l.len))), actualCharacterRange: nil)
        var r = NSRect.null
        lm.enumerateLineFragments(forGlyphRange: lr) { f, _, _, _, _ in r = r.union(f) }
        r = r.offsetBy(dx: o.x, dy: o.y)
        return r.minY <= p.y && p.y <= r.maxY ? (l, d, r) : nil
    }

    override func mouseMoved(with e: NSEvent) {
        super.mouseMoved(with: e)
        let p = convert(e.locationInWindow, from: nil)
        if task(p) != nil { return NSCursor.pointingHand.set() }
        if live, let (_, d, r) = hit(p), d.label != nil, p.x > r.maxX - 100 { NSCursor.pointingHand.set() }
    }

    private func copyCode(_ l: MicaLine, _ d: Deco) {
        guard let ed = editor else { return }
        var i = ed.doc.line(at: Int(l.start)) + 1
        var out: [String] = []
        while i < ed.doc.lines.count, ed.doc.lines[i].leaf == l.leaf, ed.doc.lines[i].kind == Kind.code {
            let x = ed.doc.lines[i]
            out.append(ns.substring(with: NSRange(location: x.content, length: x.end - x.content)))
            i += 1
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(out.joined(separator: "\n"), forType: .string)
        ed.copied = d
        needsDisplay = true
        onMain(after: 1.2) { ed.copied = nil; self.needsDisplay = true }
    }

    // MARK: Table cells

    private func beginCell(_ l: MicaLine, _ row: TableRow, _ col: Int, _ r: NSRect, _ d: Deco) {
        guard let ed = editor else { return }
        let c = row.cells[col]
        let x = r.minX + d.x + row.table.widths[0..<col].reduce(0, +)
        let abs = NSRange(location: Int(l.start) + c.range.location, length: c.range.length)
        let f = NSRect(x: x + 2, y: r.minY + 2, width: row.table.widths[col] - 4, height: row.height - 5)
        let v = CellEditor(frame: f, theme: ed.theme, text: ns.substring(with: abs), range: abs, align: c.align, bold: row.header)
        v.line = ed.doc.line(at: Int(l.start))
        v.column = col
        v.owner = self
        addSubview(v)
        cellEditor = v
        window?.makeFirstResponder(v.text)
        v.text.selectAll(nil)
    }

    func endCell(commit: Bool) {
        guard let c = cellEditor else { return }
        cellEditor = nil
        let had = window?.firstResponder === c.text
        c.removeFromSuperview()
        if commit, let s = c.result, NSMaxRange(c.range) <= ns.length { edit(c.range, s, select: selectedRange()) }
        if had { window?.makeFirstResponder(self) }
    }

    /// Tab, Shift-Tab and Enter walk through the table. Tab in the last cell adds a row.
    fileprivate func moveCell(_ from: CellEditor, dx: Int, dy: Int) {
        guard let ed = editor else { return }
        let (line, col) = (from.line, from.column)
        endCell(commit: true)
        guard line < ed.doc.lines.count, let d = deco(ed.doc.lines[line]), let row = d.row else { return }
        var (l, c) = (line, col + dx)
        let step = { (n: Int) -> Int in ed.doc.lines.indices.contains(l + n) && ed.doc.lines[l + n].kind == Kind.rowSep ? n * 2 : n }
        if c >= row.cells.count { c = 0; l += step(1) } else if c < 0 { l += step(-1); c = row.cells.count - 1 } else { l += dy == 0 ? 0 : step(dy) }
        guard l >= 0, l < ed.doc.lines.count, ed.doc.lines[l].leaf == ed.doc.lines[line].leaf else {
            if dx > 0 {
                addRow(after: line)
                open(line: line + 1, 0)
            }
            return
        }
        open(line: l, c)
    }

    private func open(line: Int, _ col: Int) {
        guard let ed = editor, line < ed.doc.lines.count, let lm = layoutManager else { return }
        let l = ed.doc.lines[line]
        guard let d = deco(l), let row = d.row, col < row.cells.count else { return }
        let g = lm.glyphIndexForCharacter(at: Int(l.start))
        let r = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        beginCell(l, row, col, r, d)
        scrollToVisible(r)
    }

    private func addRow(after line: Int) {
        guard let ed = editor else { return }
        let l = ed.doc.lines[line]
        guard let row = deco(l)?.row else { return }
        let p = ns.substring(with: NSRange(location: Int(l.start), length: Int(l.prefix)))
        edit(NSRange(location: l.end, length: 0), "\n" + p + "|" + String(repeating: "   |", count: row.table.widths.count))
    }

    private struct TableSpot { let line: Int, row: TableRow, col: Int, first: Int, last: Int }
    private var spot: TableSpot?

    override func menu(for e: NSEvent) -> NSMenu? {
        spot = nil
        let p = convert(e.locationInWindow, from: nil)
        guard live, let ed = editor, let (l, d, _) = hit(p), let row = d.row, let c = row.table.column(at: p.x - textContainerOrigin.x - d.x) else {
            return super.menu(for: e)
        }
        endCell(commit: true)
        let i = ed.doc.line(at: Int(l.start))
        var (a, b) = (i, i)
        while a > 0, ed.doc.lines[a - 1].leaf == l.leaf { a -= 1 }
        while b + 1 < ed.doc.lines.count, ed.doc.lines[b + 1].leaf == l.leaf { b += 1 }
        spot = TableSpot(line: i, row: row, col: c, first: a, last: b)
        let m = NSMenu()
        for (n, t) in ["Add Row Below", "Add Column After", "-", "Delete Row", "Delete Column", "Delete Table"].enumerated() {
            if t == "-" { m.addItem(.separator()); continue }
            let it = m.addItem(withTitle: t, action: #selector(tableAction(_:)), keyEquivalent: "")
            it.tag = n
            it.target = self
        }
        return m
    }

    @objc private func tableAction(_ s: NSMenuItem) {
        guard let t = spot, let ed = editor else { return }
        let d = ed.doc
        switch s.tag {
        case 0: addRow(after: t.row.header && t.last > t.first ? t.first + 1 : t.line)
        case 3 where !t.row.header:
            let l = d.lines[t.line]
            edit(NSRange(location: Int(l.start) - 1, length: Int(l.len) + 1), "")
        case 5:
            let r = NSRange(location: Int(d.lines[t.first].start), length: d.lines[t.last].end - Int(d.lines[t.first].start))
            edit(r, "")
        case 1, 4:
            // Rewrite the table row by row, from the cells the parser found.
            var out: [String] = []
            for i in t.first...t.last {
                let l = d.lines[i]
                let p = ns.substring(with: NSRange(location: Int(l.start), length: Int(l.prefix)))
                var cells: [String]
                if let r = deco(l)?.row {
                    cells = r.cells.map { ns.substring(with: NSRange(location: Int(l.start) + $0.range.location, length: $0.range.length)) }
                } else {
                    cells = ns.substring(with: NSRange(location: l.content, length: l.end - l.content))
                        .trimmingCharacters(in: CharacterSet(charactersIn: "| \t")).components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                }
                if s.tag == 1 { cells.insert(d.lines[i].kind == Kind.rowSep ? "---" : " ", at: min(t.col + 1, cells.count)) } else if t.col < cells.count { cells.remove(at: t.col) }
                if cells.isEmpty { return }
                out.append(p + "| " + cells.joined(separator: " | ") + " |")
            }
            let r = NSRange(location: Int(d.lines[t.first].start), length: d.lines[t.last].end - Int(d.lines[t.first].start))
            edit(r, out.joined(separator: "\n"), select: selectedRange())
        default: break
        }
    }

    // MARK: Pictures from the clipboard or from Finder

    override func paste(_ s: Any?) {
        let pb = NSPasteboard.general
        if live, let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], insertPictures(urls) { return }
        if live, pb.string(forType: .string) == nil, let i = NSImage(pasteboard: pb), let t = i.tiffRepresentation,
           let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH.mm.ss"
            if let link = store(png, "Image \(f.string(from: Date())).png") { insertText(link, replacementRange: selectedRange()) }
            return
        }
        // A link pasted over a selection turns the selection into a link.
        if live, selectedRange().length > 0, let u = pb.string(forType: .string), u.hasPrefix("http"), !u.contains(where: \.isWhitespace),
           !ns.substring(with: selectedRange()).contains("\n") {
            edit(selectedRange(), "[\(ns.substring(with: selectedRange()))](\(u))")
            return
        }
        pasteAsPlainText(s)
    }

    func insertPictures(_ urls: [URL]) -> Bool {
        let types: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "avif", "tiff"]
        let links = urls.filter { types.contains($0.pathExtension.lowercased()) }.compactMap { u in (try? Vault.read(u)).flatMap { store($0, u.lastPathComponent) } }
        guard !links.isEmpty else { return false }
        insertText(links.joined(separator: "\n\n"), replacementRange: selectedRange())
        return true
    }

    /// Saves a picture in `assets`, next to the note.
    private func store(_ d: Data, _ name: String) -> String? {
        guard let dir = editor?.fileURL?.deletingLastPathComponent().appending(path: "assets") else { NSSound.beep(); return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = Files.free(dir.appending(path: name))
        guard (try? Vault.write(d, to: u, .withoutOverwriting)) != nil else { NSSound.beep(); return nil }
        let path = "assets/\(u.lastPathComponent)".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? u.lastPathComponent
        return "![](\(path.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")))"
    }

    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        if live, let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let p = convert(s.draggingLocation, from: nil)
            setSelectedRange(NSRange(location: characterIndexForInsertion(at: p), length: 0))
            if insertPictures(urls) { return true }
            if let u = urls.first(where: Core.isNote) { editor?.onOpen?(u); return true }
        }
        return super.performDragOperation(s)
    }

    override func keyDown(with e: NSEvent) {
        editor?.touched = true
        super.keyDown(with: e)
    }
}

/// Small field placed over a table cell. It edits the Markdown source of that cell.
final class CellEditor: NSView, NSTextViewDelegate {
    let text: NSTextView
    let range: NSRange
    var line = 0, column = 0
    weak var owner: MicaTextView?
    private let original: String
    private let accent: NSColor

    init(frame: NSRect, theme t: Theme, text s: String, range: NSRange, align: UInt8, bold: Bool) {
        original = s
        self.range = range
        accent = t.accent
        text = NSTextView(frame: NSRect(x: 0, y: 0, width: max(frame.width, 120), height: frame.height))
        super.init(frame: NSRect(x: frame.minX, y: frame.minY, width: max(frame.width, 120), height: frame.height))
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1.5
        layer?.borderColor = t.accent.cgColor
        layer?.backgroundColor = t.background.withAlphaComponent(1).cgColor
        text.string = s.replacingOccurrences(of: "\\|", with: "|").replacingOccurrences(of: "<br>", with: "\n")
        text.font = bold ? t.variant(t.body, bold: true) : t.body
        text.textColor = t.text
        text.insertionPointColor = t.accent
        text.drawsBackground = false
        text.isRichText = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.alignment = align == 1 ? .center : align == 2 ? .right : .left
        text.textContainer?.lineFragmentPadding = 0
        text.textContainerInset = NSSize(width: Table.pad.width - 2, height: Table.pad.height - 2)
        text.autoresizingMask = [.width, .height]
        text.delegate = self
        addSubview(text)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// nil when nothing changed
    var result: String? {
        let s = text.string.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: "<br>")
        if s == original { return nil }
        return original.isEmpty ? " \(s) " : s
    }

    func textDidChange(_ n: Notification) {
        guard let lm = text.layoutManager, let c = text.textContainer else { return }
        lm.ensureLayout(for: c)
        let h = lm.usedRect(for: c).height + Table.pad.height * 2 - 2
        if h > frame.height { setFrameSize(NSSize(width: frame.width, height: h)) }
    }

    func textView(_ v: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(NSResponder.insertTab(_:)): owner?.moveCell(self, dx: 1, dy: 0)
        case #selector(NSResponder.insertBacktab(_:)): owner?.moveCell(self, dx: -1, dy: 0)
        case #selector(NSResponder.insertNewline(_:)): owner?.moveCell(self, dx: 0, dy: 1)
        case #selector(NSResponder.cancelOperation(_:)): owner?.endCell(commit: false)
        default: return false
        }
        return true
    }

    func textDidEndEditing(_ n: Notification) { onMain { self.owner?.endCell(commit: true) } }
}
