import AppKit

/// Live Markdown on a plain NSTextView. The storage always holds the exact source; syntax is hidden at glyph level and the rest is drawn.
/// Only the blocks that changed are styled again.
final class Editor: NSObject, NSTextViewDelegate, NSLayoutManagerDelegate, NSTextStorageDelegate {
    let storage = NSTextStorage()
    let layout = MicaLayout()
    let container = NSTextContainer(size: NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude))
    let view: MicaTextView
    var theme: Theme { didSet { applyTheme() } }
    var fileURL: URL?
    var plain = false
    var sourceMode = false { didSet { if oldValue != sourceMode { refresh(force: true) } } }
    /// Until the user touches the note, nothing is revealed: it opens as a clean page.
    var touched = false
    weak var copied: Deco?
    var onEdit: (() -> Void)?
    var onOpen: ((URL) -> Void)?
    var onWiki: ((String) -> Void)?

    private(set) var doc = Parsed("")
    private var stale = false
    private var revealed: [NSRange] = []
    private var activeLine = -1, activeLeaf = -1
    private var hasPictures = false
    private var styles: [String: NSParagraphStyle] = [:]
    private let relayout = Debouncer()

    static let clip: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        return p
    }()

    var lineHeight: CGFloat { (theme.size * theme.lineHeight).rounded() }
    var gap: CGFloat { (theme.size * 0.62).rounded() }

    init(theme: Theme) {
        self.theme = theme
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        container.lineFragmentPadding = 0
        view = MicaTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 400), textContainer: container)
        super.init()
        layout.editor = self
        layout.delegate = self
        storage.delegate = self
        view.editor = self
        view.delegate = self
        applyTheme()
    }

    private func applyTheme() {
        styles = [:]
        view.insertionPointColor = theme.accent
        view.selectedTextAttributes = [.backgroundColor: theme.accent.withAlphaComponent(theme.isDark ? 0.32 : 0.22)]
        view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        view.typingAttributes = base
        view.defaultParagraphStyle = base[.paragraphStyle] as? NSParagraphStyle
        refresh(force: true)
    }

    var base: [NSAttributedString.Key: Any] {
        [.font: theme.body, .foregroundColor: theme.text, .paragraphStyle: style(0)]
    }

    private func style(_ x: CGFloat, tail: CGFloat = 0, clip: Bool = false) -> NSParagraphStyle {
        let key = "\(x)|\(tail)|\(clip)"
        if let s = styles[key] { return s }
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = x
        p.headIndent = x
        p.tailIndent = -tail
        p.defaultTabInterval = theme.size * 2
        p.tabStops = []
        if clip { p.lineBreakMode = .byClipping }
        styles[key] = p
        return p
    }

    // MARK: Loading

    func load(_ text: String, url: URL?) {
        fileURL = url
        plain = url?.pathExtension.lowercased() == "txt"
        touched = false
        view.endCell(commit: false)
        view.closeSlash()
        view.undoManager?.removeAllActions()
        layout.allowsNonContiguousLayout = text.utf16.count > 200_000
        storage.setAttributedString(NSAttributedString(string: text, attributes: base))
        view.setSelectedRange(NSRange(location: 0, length: 0))
        refresh(force: true)
        view.scroll(NSPoint(x: 0, y: -(view.enclosingScrollView?.contentInsets.top ?? 0)))
    }

    /// Brings in text changed on disk, touching only the part that differs, so caret, scroll and undo survive.
    func merge(_ text: String) {
        let old = storage.string as NSString, new = text as NSString
        guard let d = TextDiff.change(old, new) else { return }
        view.endCell(commit: false)
        let sel = view.selectedRange()
        let part = new.substring(with: d.new)
        guard view.shouldChangeText(in: d.old, replacementString: part) else { return }
        storage.replaceCharacters(in: d.old, with: NSAttributedString(string: part, attributes: base))
        let delta = d.new.length - d.old.length
        if sel.location >= NSMaxRange(d.old) {
            view.setSelectedRange(NSRange(location: sel.location + delta, length: sel.length))
        } else if NSMaxRange(sel) > d.old.location {
            view.setSelectedRange(NSRange(location: min(sel.location, NSMaxRange(d.new)), length: 0))
        } else {
            view.setSelectedRange(sel)
        }
        view.didChangeText()
        view.breakUndoCoalescing()
    }

    // MARK: Parse and style

    func textStorage(_ s: NSTextStorage, didProcessEditing m: NSTextStorageEditActions, range: NSRange, changeInLength: Int) {
        if m.contains(.editedCharacters) { stale = true }
    }

    func textDidChange(_ n: Notification) {
        touched = true
        refresh()
        onEdit?()
    }

    func refresh(force: Bool = false) {
        let old = doc
        let oldActive = activeLine >= 0 && activeLine < old.lines.count ? old.chunk(line: activeLine) : -1
        doc = Parsed(storage.string)
        stale = false
        let (n, m) = (doc.chunks.count, old.chunks.count)
        var p = 0, s = 0
        if !force {
            while p < min(n, m), doc.chunks[p].hash == old.chunks[p].hash, doc.chunks[p].len == old.chunks[p].len { p += 1 }
            while s < min(n, m) - p, doc.chunks[n - 1 - s].hash == old.chunks[m - 1 - s].hash, doc.chunks[n - 1 - s].len == old.chunks[m - 1 - s].len { s += 1 }
        }
        updateActive()
        var set = IndexSet(integersIn: p..<max(p, n - s))
        if activeLine >= 0 { set.insert(doc.chunk(line: activeLine)) }
        if oldActive >= 0 {
            let k = oldActive < p ? oldActive : oldActive + n - m
            if k >= 0 && k < n { set.insert(k) }
        }
        if force { hasPictures = false; Renderer.shared.begin() }
        storage.beginEditing()
        for i in set where i < n { styleChunk(i) }
        storage.endEditing()
        if force { Renderer.shared.end() }
        revealed = reveals()
        view.typingAttributes = base
        view.needsDisplay = true
    }

    private func updateActive() {
        activeLine = -1
        activeLeaf = -1
        guard touched, !doc.lines.isEmpty else { return }
        let sel = view.selectedRange()
        let l = doc.line(at: min(sel.location, storage.length))
        guard NSMaxRange(sel) <= doc.lines[l].end else { return }
        activeLine = l
        activeLeaf = doc.lines[l].leaf == .max ? -1 : Int(doc.lines[l].leaf)
    }

    func textViewDidChangeSelection(_ n: Notification) {
        if view.slash != nil { view.trackSlash() }
        guard !stale, doc.length == storage.length else { return }
        let (ol, of) = (activeLine, activeLeaf)
        updateActive()
        if ol != activeLine || of != activeLeaf {
            var set = IndexSet()
            for l in [ol, activeLine] where l >= 0 && l < doc.lines.count {
                let k = doc.lines[l].kind
                // Only these change their looks with the caret.
                if [Kind.rule, Kind.fence, Kind.underline, Kind.callout, Kind.image, Kind.math, Kind.html, Kind.code].contains(k) { set.insert(doc.chunk(line: l)) }
            }
            if !set.isEmpty {
                storage.beginEditing()
                for i in set { styleChunk(i) }
                storage.endEditing()
                view.needsDisplay = true
            }
        }
        let new = reveals()
        guard new != revealed else { return }
        let touchedRanges = (revealed + new).filter { NSMaxRange($0) <= storage.length }
        revealed = new
        for r in touchedRanges {
            let lr = (storage.string as NSString).lineRange(for: r)
            layout.invalidateGlyphs(forCharacterRange: lr, changeInLength: 0, actualCharacterRange: nil)
            layout.invalidateLayout(forCharacterRange: lr, actualCharacterRange: nil)
        }
        view.needsDisplay = true
    }

    /// Inline elements touched by the caret or the selection: their syntax is shown.
    private func reveals() -> [NSRange] {
        guard touched, !sourceMode, activeLine >= 0 else { return [] }
        let sel = view.selectedRange()
        let c = doc.chunks[doc.chunk(line: activeLine)]
        var out: [NSRange] = []
        for i in Int(c.span0)..<Int(c.span0 + c.spans) {
            let s = doc.spans[i]
            guard s.kind < 40, s.kind != Inline.cell else { continue }
            if Int(s.start) <= NSMaxRange(sel) && Int(s.start + s.len) >= sel.location { out.append(s.range) }
        }
        return out
    }

    func isRevealed(_ pos: Int) -> Bool { revealed.contains { NSLocationInRange(pos, $0) } }

    var textWidth: CGFloat { container.size.width }

    private func styleChunk(_ index: Int) {
        let c = doc.chunks[index]
        let whole = NSRange(location: Int(c.start), length: Int(c.len))
        guard whole.length > 0 else { return }
        storage.setAttributes(base, range: whole)
        if plain { return stylePlain(whole) }
        let t = theme
        let lines = Int(c.line0)..<Int(c.line0 + c.lines)
        var decos: [Deco] = []
        for i in lines {
            let l = doc.lines[i]
            let d = Deco()
            decos.append(d)
            (d.kind, d.flags, d.quote, d.callout, d.marker, d.indent) = (l.kind, l.flags, l.quote, l.callout, l.marker, l.indent)
            d.ordinal = Int(l.aux)
            d.lineHeight = lineHeight
            d.raw = sourceMode || i == activeLine
            let quoteX: CGFloat = l.callout > 0 ? 18 + CGFloat(l.quote - 1) * 20 : CGFloat(l.quote) * 20
            d.x = quoteX + CGFloat(l.indent) * 28
            if sourceMode { d.x = 0 }
            let full = NSRange(location: Int(l.start), length: min(Int(l.len) + 1, storage.length - Int(l.start)))
            guard full.length > 0 else { continue }
            var tail: CGFloat = l.callout > 0 && !sourceMode ? 16 : 0
            var clip = false
            switch l.kind {
            case Kind.blank:
                if l.flags & 16 != 0 && !sourceMode && l.quote == 0 { d.lineHeight = gap }
            case Kind.heading:
                let f = t.heading(Int(l.level))
                d.font = f
                d.lineHeight = (f.pointSize * 1.28).rounded()
                if i > 0 && l.flags & 1 != 0 && !sourceMode { d.top = (t.size * (l.level < 3 ? 0.9 : 0.55)).rounded() }
                if !sourceMode { d.bottom = 2 }
                storage.addAttribute(.font, value: f, range: full)
                if l.level < 6, t.title != t.text { storage.addAttribute(.foregroundColor, value: t.title, range: full) }
                if l.level == 6 { storage.addAttribute(.foregroundColor, value: t.secondary, range: full) }
            case Kind.underline:
                if !d.raw { d.fixed = 0 }
                storage.addAttribute(.foregroundColor, value: t.secondary, range: full)
            case Kind.code, Kind.fence:
                if !sourceMode { d.x += 16; tail += 16 }
                d.lineHeight = (t.mono.pointSize * 1.5).rounded()
                storage.addAttribute(.font, value: t.mono, range: full)
                let leaf = doc.leaves[Int(l.leaf)]
                if l.kind == Kind.fence {
                    storage.addAttribute(.foregroundColor, value: t.secondary, range: full)
                    if l.flags & 1 != 0, leaf.info_len > 0 { d.label = doc.info(leaf.info, leaf.info_len) }
                    if !d.raw { d.fixed = l.flags & 1 != 0 && d.label != nil ? 26 : 12 }
                } else {
                    // Indented code has no fences to hold the padding.
                    if l.flags & 1 != 0 { d.top = 10 }
                    if l.flags & 2 != 0 { d.bottom = 10 }
                }
            case Kind.meta:
                d.lineHeight = (t.mono.pointSize * 1.45).rounded()
                storage.addAttributes([.font: t.mono, .foregroundColor: t.secondary], range: full)
            case Kind.html, Kind.refdef:
                storage.addAttributes([.font: t.mono, .foregroundColor: t.secondary], range: full)
            case Kind.rowSep:
                storage.addAttributes([.font: t.mono, .foregroundColor: t.secondary], range: full)
            case Kind.rule:
                d.lineHeight = lineHeight
                storage.addAttribute(.foregroundColor, value: d.raw ? t.secondary : .clear, range: full)
            default: break
            }
            if l.kind == Kind.code { clip = false }
            if l.callout > 0 && !sourceMode {
                if l.flags & 4 != 0 { d.top += 10 }
                if l.flags & 8 != 0 { d.bottom += 10 }
            }
            if l.marker == 4 { storage.addAttribute(.foregroundColor, value: t.secondary, range: full) }
            storage.addAttribute(.paragraphStyle, value: style(d.x, tail: tail, clip: clip), range: full)
            storage.addAttribute(.mLine, value: d, range: full)
            if !sourceMode {
                hide(NSRange(location: Int(l.start), length: Int(l.prefix)), Hide.always)
                if d.fixed != nil { collapse(l) }
                if l.kind == Kind.callout && !d.raw { hide(NSRange(location: l.content, length: l.end - l.content), Hide.always) }
            } else if l.prefix > 0 {
                storage.addAttribute(.foregroundColor, value: t.secondary, range: NSRange(location: Int(l.start), length: Int(l.prefix)))
            }
        }
        for i in Int(c.span0)..<Int(c.span0 + c.spans) { styleSpan(doc.spans[i]) }
        guard !sourceMode else { return }
        blocks(lines, decos, spans: Int(c.span0)..<Int(c.span0 + c.spans))
    }

    private func stylePlain(_ r: NSRange) {
        let d = Deco()
        d.kind = Kind.para
        d.lineHeight = lineHeight
        storage.addAttribute(.mLine, value: d, range: r)
    }

    private func hide(_ r: NSRange, _ how: Int) {
        if r.length > 0 { storage.addAttribute(.mHide, value: how, range: r) }
    }

    /// Hides a whole line but keeps one zero-width glyph, so the line still exists for the layout.
    private func collapse(_ l: MicaLine) {
        guard l.len > 0 else { return }
        storage.removeAttribute(.mRepl, range: l.range)
        storage.removeAttribute(.mPill, range: l.range)
        hide(l.range, Hide.always)
        hide(NSRange(location: Int(l.start), length: 1), Hide.blank)
    }

    private func styleSpan(_ s: MicaSpan) {
        let r = s.range
        guard NSMaxRange(r) <= storage.length else { return }
        let t = theme
        let inner = NSRange(location: r.location + Int(s.open), length: max(0, r.length - Int(s.open + s.close)))
        let add = { (k: NSAttributedString.Key, v: Any) in self.storage.addAttribute(k, value: v, range: r) }
        let fonts = { (f: (NSFont) -> NSFont) in
            self.storage.enumerateAttribute(.font, in: r) { v, x, _ in
                if let old = v as? NSFont { self.storage.addAttribute(.font, value: f(old), range: x) }
            }
        }
        guard r.length > 0 else { return }
        switch s.kind {
        case Inline.strong: fonts { t.variant($0, bold: true) }
        case Inline.em:
            fonts { t.variant($0, italic: true) }
            let f = storage.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont
            if f?.fontDescriptor.symbolicTraits.contains(.italic) != true { add(.obliqueness, 0.16) }
        case Inline.strike:
            add(.strikethroughStyle, NSUnderlineStyle.single.rawValue)
            add(.foregroundColor, t.secondary)
        case Inline.code, Inline.kbd:
            fonts { t.variant(t.mono, scale: $0.pointSize / t.size) }
            storage.addAttribute(.mPill, value: t.code, range: inner)
        case Inline.link, Inline.url:
            add(.foregroundColor, t.accent)
            add(.link, doc.info(s.info, s.info_len))
        case Inline.footref:
            fonts { t.variant($0, scale: 0.75) }
            add(.baselineOffset, t.size * 0.32)
            add(.foregroundColor, t.accent)
        case Inline.footdef:
            storage.addAttributes([.foregroundColor: t.accent, .font: t.variant(t.body, bold: true, scale: 0.85)], range: r)
        case Inline.mark: storage.addAttribute(.mPill, value: t.mark, range: inner)
        case Inline.under: add(.underlineStyle, NSUnderlineStyle.single.rawValue)
        case Inline.sup, Inline.sub:
            fonts { t.variant($0, scale: 0.75) }
            add(.baselineOffset, t.size * (s.kind == Inline.sup ? 0.32 : -0.14))
        case Inline.tag:
            fonts { _ in t.mono }
            add(.foregroundColor, t.secondary)
        case Inline.entity:
            if !sourceMode {
                let a = storage.attributes(at: r.location, effectiveRange: nil).filter { $0.key == .font || $0.key == .foregroundColor }
                replace(r, Repl(text: NSAttributedString(string: doc.info(s.info, s.info_len), attributes: a)))
            }
        case Inline.math:
            fonts { _ in t.mono }
            add(.foregroundColor, t.secondary)
            guard !sourceMode, !isWholeLine(s) else { break }
            hasPictures = true
            if case .ready(let p) = Renderer.shared.web("inline", doc.info(s.info, s.info_len), theme: t, width: 0, base: nil) { replace(r, Repl(picture: p)) }
        case Inline.image:
            guard !sourceMode else { add(.foregroundColor, t.accent); break }
            guard !isWholeLine(s) else { break }
            hasPictures = true
            add(.foregroundColor, t.secondary)
            if case .ready(let p) = Renderer.shared.image(doc.info(s.info, s.info_len), base: fileURL, maxWidth: textWidth) {
                replace(r, Repl(picture: Rendered(p.image, p.size, depth: p.size.height > lineHeight ? 4 : max(0, (p.size.height - theme.body.capHeight) / 2))))
                return
            }
        case 40...45:
            let colors = [t.syntax[0], t.syntax[1], t.secondary, t.syntax[2], t.syntax[3], t.accent]
            add(.foregroundColor, colors[Int(s.kind) - 40])
        case 46: add(.foregroundColor, NSColor.systemGreen)
        case 47: add(.foregroundColor, NSColor.systemRed)
        default: break
        }
        guard !sourceMode, s.kind < 40, s.kind != Inline.cell, s.kind != Inline.math, s.kind != Inline.entity else { return }
        for m in [NSRange(location: r.location, length: Int(s.open)), NSRange(location: NSMaxRange(r) - Int(s.close), length: Int(s.close))] where m.length > 0 {
            storage.addAttribute(.foregroundColor, value: t.secondary, range: m)
            storage.addAttribute(.mHide, value: Hide.marker, range: m)
        }
    }

    private func isWholeLine(_ s: MicaSpan) -> Bool {
        let k = doc.lines[doc.line(at: Int(s.start))].kind
        return k == Kind.math || k == Kind.image
    }

    private func replace(_ r: NSRange, _ p: Repl) {
        guard (storage.string as NSString).rangeOfCharacter(from: .newlines, range: r).location == NSNotFound else { return }
        storage.addAttribute(.mHide, value: Hide.marker, range: r)
        storage.addAttribute(.mHide, value: Hide.blankMarker, range: NSRange(location: r.location, length: 1))
        storage.addAttribute(.mRepl, value: p, range: NSRange(location: r.location, length: 1))
    }

    /// Tables, pictures, display math, diagrams and HTML: the source folds away and the result is drawn in its place.
    private func blocks(_ lines: Range<Int>, _ decos: [Deco], spans: Range<Int>) {
        var i = lines.lowerBound
        while i < lines.upperBound {
            let l = doc.lines[i]
            guard l.leaf != .max else { i += 1; continue }
            var j = i + 1
            while j < lines.upperBound, doc.lines[j].leaf == l.leaf { j += 1 }
            let d = Array(decos[(i - lines.lowerBound)..<(j - lines.lowerBound)])
            let width = textWidth - d[0].x - (l.callout > 0 ? 16 : 0)
            if l.kind == Kind.row {
                table(i..<j, d, spans, width)
            } else if let state = picture(i..<j, spans, width) {
                hasPictures = true
                let last = d[d.count - 1]
                let open = activeLeaf == Int(l.leaf)
                var h: CGFloat = 0
                switch state {
                case .ready(let p): last.picture = p; h = p.size.height + 16
                case .waiting: h = 48
                case .failed(let e): if !e.isEmpty { last.note = l.kind == Kind.image ? "\(e): \(caption(i, spans))" : e; h = 52 }
                }
                if case .failed(let e) = state, e.isEmpty { i = j; continue } // nothing to draw: leave the source
                if open {
                    last.bottom += h
                    if let p = last.fixed { last.fixed = p + h }
                } else {
                    for (k, x) in d.enumerated() {
                        x.label = nil
                        (x.top, x.bottom) = (0, 0)
                        x.fixed = k == d.count - 1 ? h : 0
                        collapse(doc.lines[i + k])
                    }
                }
            }
            i = j
        }
    }

    private func caption(_ line: Int, _ spans: Range<Int>) -> String {
        for k in spans where doc.spans[k].kind == Inline.image && doc.line(at: Int(doc.spans[k].start)) == line {
            return doc.info(doc.spans[k].info, doc.spans[k].info_len)
        }
        return ""
    }

    private func source(_ lines: Range<Int>) -> String {
        let s = storage.string as NSString
        return lines.map { s.substring(with: NSRange(location: doc.lines[$0].content, length: doc.lines[$0].end - doc.lines[$0].content)) }.joined(separator: "\n")
    }

    private func picture(_ lines: Range<Int>, _ spans: Range<Int>, _ width: CGFloat) -> RenderState? {
        let l = doc.lines[lines.lowerBound]
        switch l.kind {
        case Kind.image: return Renderer.shared.image(caption(lines.lowerBound, spans), base: fileURL, maxWidth: width)
        case Kind.math:
            guard let s = spans.first(where: { doc.spans[$0].kind == Inline.math && Int(doc.spans[$0].start) >= Int(l.start) }) else { return nil }
            return Renderer.shared.web("block", doc.info(doc.spans[s].info, doc.spans[s].info_len), theme: theme, width: width, base: nil)
        case Kind.fence:
            let leaf = doc.leaves[Int(l.leaf)]
            guard leaf.info_len > 0, doc.info(leaf.info, leaf.info_len).lowercased() == "mermaid", lines.count > 2 else { return nil }
            return Renderer.shared.web("mermaid", source(lines.lowerBound + 1..<lines.upperBound - 1), theme: theme, width: width, base: nil)
        case Kind.html:
            let s = source(lines)
            if s.hasPrefix("<!--") { return nil }
            return Renderer.shared.web("html", s, theme: theme, width: width, base: fileURL?.deletingLastPathComponent())
        default: return nil
        }
    }

    private func table(_ lines: Range<Int>, _ decos: [Deco], _ spans: Range<Int>, _ width: CGFloat) {
        let t = Table()
        var k = spans.lowerBound
        for (n, i) in lines.enumerated() {
            let l = doc.lines[i]
            if l.kind == Kind.row {
                var cells: [TableRow.Cell] = []
                while k < spans.upperBound, Int(doc.spans[k].start) < Int(l.start) { k += 1 }
                while k < spans.upperBound, Int(doc.spans[k].start) <= l.end {
                    let s = doc.spans[k]
                    if s.kind == Inline.cell, NSMaxRange(s.range) <= storage.length {
                        cells.append(.init(text: cell(s, header: n == 0), range: NSRange(location: Int(s.start - l.start), length: Int(s.len)), align: s.arg))
                    }
                    k += 1
                }
                let r = TableRow(t, cells, header: n == 0, last: i == lines.upperBound - 1)
                t.rows.append(r)
                decos[n].row = r
            }
        }
        t.layout(width: width, minRow: theme.body.pointSize * 1.3)
        for (n, i) in lines.enumerated() {
            decos[n].fixed = decos[n].row?.height ?? 0
            collapse(doc.lines[i])
        }
    }

    private func cell(_ s: MicaSpan, header: Bool) -> NSAttributedString {
        let a = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: s.range))
        var cuts: [(NSRange, NSAttributedString?)] = []
        let all = NSRange(location: 0, length: a.length)
        a.enumerateAttribute(.mRepl, in: all) { v, r, _ in
            guard let p = v as? Repl else { return }
            if let q = p.picture {
                let at = NSTextAttachment()
                at.image = q.image
                at.bounds = NSRect(x: 0, y: -q.depth, width: q.size.width, height: q.size.height)
                cuts.append((r, NSAttributedString(attachment: at)))
            } else if let x = p.text { cuts.append((r, x)) }
        }
        a.enumerateAttribute(.mHide, in: all) { v, r, _ in
            if v != nil && a.attribute(.mRepl, at: r.location, effectiveRange: nil) == nil { cuts.append((r, nil)) }
        }
        let str = a.string as NSString
        for tag in ["<br>", "<br/>", "<br />"] {
            var from = 0
            while from < str.length {
                let r = str.range(of: tag, options: .caseInsensitive, range: NSRange(location: from, length: str.length - from))
                if r.location == NSNotFound { break }
                cuts.append((r, NSAttributedString(string: "\n", attributes: base)))
                from = NSMaxRange(r)
            }
        }
        for (r, x) in cuts.sorted(by: { $0.0.location > $1.0.location }) {
            if let x { a.replaceCharacters(in: r, with: x) } else { a.deleteCharacters(in: r) }
        }
        let p = NSMutableParagraphStyle()
        p.alignment = s.arg == 1 ? .center : s.arg == 2 ? .right : .left
        p.lineSpacing = 2
        let rest = NSRange(location: 0, length: a.length)
        a.addAttribute(.paragraphStyle, value: p, range: rest)
        a.enumerateAttribute(.mPill, in: rest) { v, r, _ in if let v { a.addAttribute(.backgroundColor, value: v, range: r) } }
        if header {
            a.enumerateAttribute(.font, in: rest) { v, r, _ in
                if let f = v as? NSFont { a.addAttribute(.font, value: self.theme.variant(f, bold: true), range: r) }
            }
        }
        return a
    }

    func picturesChanged() {
        if hasPictures { refresh(force: true) }
    }

    func widthChanged() {
        relayout.call(after: 0.05) { if self.doc.lines.contains(where: { $0.kind == Kind.row }) || self.hasPictures { self.refresh(force: true) } }
    }

    // MARK: Layout delegate

    func layoutManager(_ lm: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes idx: UnsafePointer<Int>, font: NSFont, forGlyphRange gr: NSRange) -> Int {
        guard !sourceMode, let ts = lm.textStorage else { return 0 }
        var out: [NSLayoutManager.GlyphProperty]?
        var i = 0
        while i < gr.length {
            var eff = NSRange()
            let h = ts.attribute(.mHide, at: idx[i], effectiveRange: &eff) as? Int ?? 0
            let stop = NSMaxRange(eff)
            while i < gr.length && idx[i] < stop {
                if h != 0 {
                    let marker = h == Hide.marker || h == Hide.blankMarker
                    if !(marker && isRevealed(idx[i])) && !props[i].contains(.controlCharacter) || h == Hide.blank {
                        if out == nil { out = Array(UnsafeBufferPointer(start: props, count: gr.length)) }
                        out![i] = h == Hide.blank || h == Hide.blankMarker ? .controlCharacter : .null
                    }
                }
                i += 1
            }
        }
        guard let out else { return 0 }
        out.withUnsafeBufferPointer { lm.setGlyphs(glyphs, properties: $0.baseAddress!, characterIndexes: idx, font: font, forGlyphRange: gr) }
        return gr.length
    }

    func layoutManager(_ lm: NSLayoutManager, shouldUse a: NSLayoutManager.ControlCharacterAction, forControlCharacterAt i: Int) -> NSLayoutManager.ControlCharacterAction {
        let h = storage.attribute(.mHide, at: i, effectiveRange: nil) as? Int
        return h == Hide.blank || h == Hide.blankMarker ? .whitespace : a
    }

    func layoutManager(_ lm: NSLayoutManager, boundingBoxForControlGlyphAt g: Int, for c: NSTextContainer, proposedLineFragment r: NSRect,
                       glyphPosition p: NSPoint, characterIndex i: Int) -> NSRect {
        let w = (storage.attribute(.mRepl, at: i, effectiveRange: nil) as? Repl)?.size.width ?? 0
        return NSRect(x: p.x, y: p.y, width: w, height: 0)
    }

    func layoutManager(_ lm: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>, lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>,
                       baselineOffset base: UnsafeMutablePointer<CGFloat>, in c: NSTextContainer, forGlyphRange gr: NSRange) -> Bool {
        let cr = lm.characterRange(forGlyphRange: gr, actualGlyphRange: nil)
        guard cr.location < storage.length, let d = storage.attribute(.mLine, at: cr.location, effectiveRange: nil) as? Deco else { return false }
        if let f = d.fixed {
            let h = max(f, 0.01)
            rect.pointee.size.height = h
            used.pointee.size.height = h
            base.pointee = min(base.pointee, h)
            return true
        }
        let (first, last) = storage.edges(cr)
        var up = base.pointee, down = rect.pointee.height - base.pointee
        // One symbol from another font (⌘, an emoji) must not move its line.
        if !sourceMode, d.kind != Kind.blank {
            let f = d.kind == Kind.code || d.kind == Kind.fence ? theme.mono : d.font ?? theme.body
            if d.lineHeight >= f.ascender - f.descender { (up, down) = (f.ascender, -f.descender) }
        }
        storage.enumerateAttribute(.mRepl, in: cr) { v, r, _ in
            if let p = v as? Repl, p.picture != nil, !self.isRevealed(r.location) {
                up = max(up, p.size.height - p.depth + 2)
                down = max(down, p.depth + 2)
            }
        }
        let extra = max(0, d.lineHeight - up - down)
        let small = d.lineHeight < up + down && d.kind == Kind.blank
        let h = small ? d.lineHeight : ceil(up + down + extra)
        let top = first ? d.top : 0, bottom = last ? d.bottom : 0
        base.pointee = small ? min(base.pointee, h) : (up + extra / 2).rounded() + top
        rect.pointee.size.height = h + top + bottom
        used.pointee.origin.y = rect.pointee.origin.y + top
        used.pointee.size.height = h
        return true
    }

    // MARK: Caret

    func textView(_ v: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
        guard !sourceMode, !plain, !stale, new.length == 0, doc.length == storage.length, !doc.lines.isEmpty else { return new }
        var pos = new.location
        let back = pos < old.location
        var i = doc.line(at: pos)
        // Tables are edited in place, the caret steps over them.
        if doc.lines[i].kind == Kind.row || doc.lines[i].kind == Kind.rowSep {
            let leaf = doc.lines[i].leaf
            var j = i
            while j >= 0 && j < doc.lines.count && doc.lines[j].leaf == leaf { j += back ? -1 : 1 }
            guard j >= 0 && j < doc.lines.count else { return doc.lines[doc.line(at: old.location)].leaf == leaf ? new : old }
            i = j
            pos = back ? doc.lines[j].end : doc.lines[j].content
        }
        let l = doc.lines[i]
        if pos < l.content && pos >= Int(l.start) {
            pos = back && old.location == l.content && i > 0 ? doc.lines[i - 1].end : l.content
        }
        return NSRange(location: pos, length: 0)
    }

    func textView(_ v: NSTextView, shouldChangeTypingAttributes a: [String: Any], toAttributes b: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] { base }

    func textView(_ v: NSTextView, clickedOnLink link: Any, at i: Int) -> Bool {
        guard let s = link as? String else { return false }
        if isRevealed(i) && !NSEvent.modifierFlags.contains(.command) { return true }
        open(s)
        return true
    }

    func open(_ s: String) {
        if s.hasPrefix("wiki:") { onWiki?(String(s.dropFirst(5))); return }
        if s.hasPrefix("#") { scroll(toHeading: String(s.dropFirst())); return }
        if let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme != "file" {
            if ["http", "https", "mailto", "tel"].contains(scheme) { NSWorkspace.shared.open(u) } else { NSSound.beep() }
            return
        }
        guard let f = Links.file(s, base: fileURL) else { return }
        let target = FileManager.default.fileExists(atPath: f.path) ? f : f.appendingPathExtension("md")
        guard FileManager.default.fileExists(atPath: target.path) else { NSSound.beep(); return }
        // Other kinds of files are only shown in Finder: a note must not be able to launch something.
        if Core.isNote(target) { onOpen?(target) } else { NSWorkspace.shared.activateFileViewerSelecting([Vault.readable(target)]) }
    }

    func scroll(toHeading h: String) {
        let slug = { (s: String) in
            String(s.lowercased().map { $0 == " " ? "-" : $0 }.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        }
        let want = slug(h.removingPercentEncoding ?? h)
        for (i, l) in doc.lines.enumerated() where l.kind == Kind.heading && slug(source(i..<i + 1)) == want {
            return scroll(toLine: i + 1)
        }
    }

    func scroll(toLine n: Int) {
        guard n > 0, n <= doc.lines.count else { return }
        let r = doc.lines[n - 1].range
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(r)))
        let g = layout.glyphRange(forCharacterRange: NSRange(location: r.location, length: max(r.length, 1)), actualCharacterRange: nil)
        let y = layout.boundingRect(forGlyphRange: g, in: container).minY + view.textContainerOrigin.y
        let inset = view.enclosingScrollView?.contentInsets.top ?? 0
        view.scroll(NSPoint(x: 0, y: max(-inset, y - inset - 40)))
        if r.length > 0 { view.showFindIndicator(for: r) }
    }
}

/// The smallest changed region between two texts, and a merge of two edits that do not overlap.
enum TextDiff {
    static func change(_ a: NSString, _ b: NSString) -> (old: NSRange, new: NSRange)? {
        let (n, m) = (a.length, b.length)
        var x = [unichar](repeating: 0, count: n), y = [unichar](repeating: 0, count: m)
        a.getCharacters(&x, range: NSRange(location: 0, length: n))
        b.getCharacters(&y, range: NSRange(location: 0, length: m))
        var p = 0, s = 0
        while p < min(n, m), x[p] == y[p] { p += 1 }
        if p == n && p == m { return nil }
        while s < min(n, m) - p, x[n - 1 - s] == y[m - 1 - s] { s += 1 }
        // Never cut a surrogate pair in half.
        if p > 0, UTF16.isLeadSurrogate(x[p - 1]) { p -= 1 }
        if s > 0, UTF16.isTrailSurrogate(x[n - s]) { s -= 1 }
        return (NSRange(location: p, length: n - s - p), NSRange(location: p, length: m - s - p))
    }

    static func merge(base: String, mine: String, theirs: String) -> String? {
        let (b, m, t) = (base as NSString, mine as NSString, theirs as NSString)
        guard let dm = change(b, m) else { return theirs }
        guard let dt = change(b, t) else { return mine }
        guard NSMaxRange(dm.old) < dt.old.location || NSMaxRange(dt.old) < dm.old.location else { return nil }
        let out = NSMutableString(string: base)
        let edits = [(dm.old, m.substring(with: dm.new)), (dt.old, t.substring(with: dt.new))].sorted { $0.0.location > $1.0.location }
        for (r, s) in edits { out.replaceCharacters(in: r, with: s) }
        return out as String
    }
}
