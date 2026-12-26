import AppKit

extension NSAttributedString.Key {
    /// See `Hide`.
    static let mHide = NSAttributedString.Key("mica.hide")
    static let mLine = NSAttributedString.Key("mica.line")
    static let mRepl = NSAttributedString.Key("mica.repl")
    static let mPill = NSAttributedString.Key("mica.pill")
}

/// What happens to a character that belongs to the syntax and not to the text.
enum Hide {
    static let always = 1
    /// Shown again while the caret touches the element.
    static let marker = 2
    /// Zero-width (or `mRepl`-wide) blank that keeps the line alive.
    static let blank = 5
    static let blankMarker = 6
}

/// How a line is drawn. One object per source line, stored as an attribute so it travels with the text while typing.
final class Deco: NSObject {
    var kind: UInt8 = 0, flags: UInt8 = 0, quote: UInt8 = 0, callout: UInt8 = 0, marker: UInt8 = 0, indent: UInt8 = 0
    var ordinal = 0
    /// Left edge of the text.
    var x: CGFloat = 0
    /// Height of one row of text; 0 keeps the natural one.
    var lineHeight: CGFloat = 0
    /// Exact height of the whole line, for collapsed syntax and table rows.
    var fixed: CGFloat?
    var top: CGFloat = 0, bottom: CGFloat = 0
    var picture: Rendered?
    var note: String?
    var label: String?
    var row: TableRow?
    var font: NSFont?
    /// Syntax is visible on this line (caret on it, or source mode).
    var raw = false
}

final class TableRow {
    struct Cell { let text: NSAttributedString; let range: NSRange; let align: UInt8 }
    let table: Table
    let cells: [Cell]
    var height: CGFloat = 0
    let header: Bool, last: Bool
    init(_ t: Table, _ c: [Cell], header: Bool, last: Bool) { (table, cells, self.header, self.last) = (t, c, header, last) }
}

final class Table {
    static let pad = NSSize(width: 14, height: 9)
    var widths: [CGFloat] = []
    var rows: [TableRow] = []

    func layout(width avail: CGFloat, minRow: CGFloat) {
        let n = rows.map(\.cells.count).max() ?? 0
        guard n > 0 else { return }
        var natural = [CGFloat](repeating: 36, count: n), least = natural
        for r in rows {
            for (i, c) in r.cells.enumerated() {
                natural[i] = max(natural[i], ceil(c.text.size().width) + 1)
                for w in c.text.string.split(whereSeparator: \.isWhitespace) where w.count > 3 && CGFloat(w.count) * 5 > least[i] {
                    let f = c.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 14)
                    least[i] = max(least[i], ceil((String(w) as NSString).size(withAttributes: [.font: f]).width) + 2)
                }
            }
        }
        let space = avail - CGFloat(n) * Self.pad.width * 2
        let sum = natural.reduce(0, +)
        if sum <= space {
            widths = natural
        } else {
            least = zip(least, natural).map { min($0, $1, max(space * 0.5, 40)) }
            let l = least.reduce(0, +)
            widths = l >= space
                ? least.map { max(24, $0 * space / l) }
                : zip(least, natural).map { $0 + ($1 - $0) * (space - l) / max(sum - l, 1) }
        }
        widths = widths.map { floor($0 + Self.pad.width * 2) }
        for r in rows {
            let h = r.cells.enumerated().map { i, c in
                c.text.boundingRect(with: NSSize(width: widths[i] - Self.pad.width * 2, height: 1e5), options: [.usesLineFragmentOrigin]).height
            }.max() ?? 0
            r.height = ceil(max(h, minRow)) + Self.pad.height * 2
        }
    }

    var width: CGFloat { widths.reduce(0, +) }

    func column(at x: CGFloat) -> Int? {
        var e: CGFloat = 0
        for (i, w) in widths.enumerated() {
            e += w
            if x < e { return x >= 0 ? i : nil }
        }
        return nil
    }
}

/// Inline stand-in: math, a small picture, an entity.
final class Repl: NSObject {
    var picture: Rendered?
    var text: NSAttributedString?
    let size: NSSize
    let depth: CGFloat
    init(picture p: Rendered) { (picture, size, depth) = (p, p.size, p.depth) }
    init(text t: NSAttributedString) { (text, size, depth) = (t, NSSize(width: ceil(t.size().width), height: 0), 0) }
}

extension NSTextStorage {
    /// Whether a line fragment is the first or the last one of its source line. Hidden glyphs at the edges are not part of the fragment.
    func edges(_ r: NSRange) -> (first: Bool, last: Bool) {
        let s = string as NSString
        var (a, b) = (r.location, NSMaxRange(r))
        if b > a, s.character(at: b - 1) == 10 { b -= 1 }
        while a > 0, s.character(at: a - 1) != 10, attribute(.mHide, at: a - 1, effectiveRange: nil) != nil { a -= 1 }
        while b < s.length, s.character(at: b) != 10, attribute(.mHide, at: b, effectiveRange: nil) != nil { b += 1 }
        return (a == 0 || s.character(at: a - 1) == 10, b >= s.length || s.character(at: b) == 10)
    }
}

/// Lets the text fade out under the title bar, where the window is only glass.
final class FadeScroll: NSScrollView {
    private let fade = CAGradientLayer()
    override func layout() {
        super.layout()
        wantsLayer = true
        let top = contentInsets.top
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        fade.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor]
        let h = max(1, bounds.height)
        let stops = [0, top * 0.45, top * 1.05, h].map { NSNumber(value: Double($0 / h)) }
        fade.locations = stops
        // Layers count from the bottom, unless the view is flipped.
        fade.startPoint = CGPoint(x: 0.5, y: layer?.contentsAreFlipped() == true ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: layer?.contentsAreFlipped() == true ? 1 : 0)
        layer?.mask = top > 0 ? fade : nil
        CATransaction.commit()
    }
}

final class MicaLayout: NSLayoutManager {
    weak var editor: Editor?

    override func setExtraLineFragmentRect(_ r: NSRect, usedRect u: NSRect, textContainer c: NSTextContainer) {
        guard let h = editor?.lineHeight, r.height < h else { return super.setExtraLineFragmentRect(r, usedRect: u, textContainer: c) }
        var (r, u) = (r, u)
        r.size.height = h
        u.size.height = h
        super.setExtraLineFragmentRect(r, usedRect: u, textContainer: c)
    }

    private static func box(_ r: NSRect, top: Bool, bottom: Bool, radius: CGFloat) -> NSBezierPath {
        let p = NSBezierPath()
        let (t, b) = (top ? radius : 0, bottom ? radius : 0)
        // Flipped view: minY is the top.
        p.move(to: NSPoint(x: r.minX, y: r.minY + t))
        p.appendArc(from: NSPoint(x: r.minX, y: r.minY), to: NSPoint(x: r.minX + t, y: r.minY), radius: t)
        p.line(to: NSPoint(x: r.maxX - t, y: r.minY))
        p.appendArc(from: NSPoint(x: r.maxX, y: r.minY), to: NSPoint(x: r.maxX, y: r.minY + t), radius: t)
        p.line(to: NSPoint(x: r.maxX, y: r.maxY - b))
        p.appendArc(from: NSPoint(x: r.maxX, y: r.maxY), to: NSPoint(x: r.maxX - b, y: r.maxY), radius: b)
        p.line(to: NSPoint(x: r.minX + b, y: r.maxY))
        p.appendArc(from: NSPoint(x: r.minX, y: r.maxY), to: NSPoint(x: r.minX, y: r.maxY - b), radius: b)
        p.close()
        return p
    }

    override func drawBackground(forGlyphRange range: NSRange, at o: NSPoint) {
        guard let ts = textStorage, let ed = editor, ts.length > 0, let tc = textContainers.first else {
            return super.drawBackground(forGlyphRange: range, at: o)
        }
        let t = ed.theme
        let full = tc.size.width
        enumerateLineFragments(forGlyphRange: range) { frag, used, _, gr, _ in
            let cr = self.characterRange(forGlyphRange: gr, actualGlyphRange: nil)
            guard cr.location < ts.length, let d = ts.attribute(.mLine, at: cr.location, effectiveRange: nil) as? Deco else { return }
            let (first, last) = ts.edges(cr)
            let r = NSRect(x: o.x, y: o.y + frag.minY, width: full, height: frag.height)
            self.decorate(d, r, first: first, last: last, theme: t, editor: ed)
        }
        let cr = characterRange(forGlyphRange: range, actualGlyphRange: nil)
        ts.enumerateAttribute(.mPill, in: cr) { v, r, _ in
            guard let c = v as? NSColor else { return }
            let f = ts.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont ?? t.body
            let g = self.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            self.enumerateLineFragments(forGlyphRange: g) { frag, used, _, lg, _ in
                let part = NSIntersectionRange(g, lg)
                // Measured between visible glyphs: boundingRect is wrong next to hidden ones.
                let seen = { (from: Int) -> Int in
                    var i = from
                    while i < NSMaxRange(lg), self.propertyForGlyph(at: i).contains(.null) { i += 1 }
                    return i
                }
                let a = seen(part.location), z = seen(NSMaxRange(part))
                guard part.length > 0, a < NSMaxRange(part) else { return }
                let x0 = frag.minX + self.location(forGlyphAt: a).x
                let x1 = z < NSMaxRange(lg) ? frag.minX + self.location(forGlyphAt: z).x : used.maxX
                let base = o.y + frag.minY + self.location(forGlyphAt: a).y
                let h = f.ascender - f.descender + 3
                let box = NSRect(x: o.x + x0 - 2.5, y: base - f.ascender - 1.5, width: x1 - x0 + 5, height: h)
                c.setFill()
                NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
            }
        }
        super.drawBackground(forGlyphRange: range, at: o)
    }

    private func decorate(_ d: Deco, _ r: NSRect, first: Bool, last: Bool, theme t: Theme, editor ed: Editor) {
        let co = t.callout(d.callout)
        if d.quote > 0 && !ed.sourceMode {
            if d.callout > 0 {
                co.color.withAlphaComponent(t.isDark ? 0.16 : 0.10).setFill()
                Self.box(r, top: first && d.flags & 4 != 0, bottom: last && d.flags & 8 != 0, radius: 12).fill()
            }
            for i in 0..<Int(d.quote) where d.callout == 0 || i > 0 {
                (d.callout > 0 ? co.color : t.accent).withAlphaComponent(0.55).setFill()
                Self.box(NSRect(x: r.minX + CGFloat(i) * 20 + 2, y: r.minY, width: 3, height: r.height),
                         top: first && d.flags & 4 != 0, bottom: last && d.flags & 8 != 0, radius: 1.5).fill()
            }
        }
        if (d.kind == Kind.code || d.kind == Kind.fence) && !ed.sourceMode && d.picture == nil && d.fixed != 0 {
            t.code.setFill()
            let b = NSRect(x: r.minX + d.x - 16, y: r.minY, width: r.width - d.x + 16, height: r.height)
            Self.box(b, top: first && d.flags & 1 != 0, bottom: last && d.flags & 2 != 0, radius: 12).fill()
            if let l = d.label, !d.raw {
                let a = NSAttributedString(string: ed.copied === d ? "Copied" : l, attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: t.secondary])
                a.draw(at: NSPoint(x: b.maxX - a.size().width - 14, y: r.minY + 7))
            }
        }
        if let row = d.row, first {
            var x = r.minX + d.x
            for (i, c) in row.cells.enumerated() where i < row.table.widths.count {
                let w = row.table.widths[i] - Table.pad.width * 2
                c.text.draw(with: NSRect(x: x + Table.pad.width, y: r.minY + Table.pad.height, width: w, height: row.height), options: [.usesLineFragmentOrigin])
                x += row.table.widths[i]
            }
            if !row.last {
                t.text.withAlphaComponent(row.header ? 0.28 : 0.10).setFill()
                NSRect(x: r.minX + d.x, y: r.minY + row.height - 1, width: row.table.width, height: 1).fill()
            }
        }
        if last {
            if let p = d.picture {
                let q = pictureRect(d, p, r)
                NSGraphicsContext.saveGraphicsState()
                if d.kind == Kind.image { NSBezierPath(roundedRect: q, xRadius: 10, yRadius: 10).addClip() }
                p.image.draw(in: q, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
                NSGraphicsContext.restoreGraphicsState()
            } else if let n = d.note {
                let b = NSRect(x: r.minX + d.x, y: r.maxY - 44, width: r.width - d.x, height: 36)
                t.code.setFill()
                NSBezierPath(roundedRect: b, xRadius: 10, yRadius: 10).fill()
                NSAttributedString(string: n, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: t.secondary, .paragraphStyle: Editor.clip])
                    .draw(in: b.insetBy(dx: 14, dy: 9))
            }
        }
        guard first, !ed.sourceMode else { return }
        if d.kind == Kind.rule && !d.raw {
            Art.separator(t.separator, NSRect(x: r.minX + d.x, y: r.minY, width: r.width - d.x, height: r.height), theme: t)
        }
        let f = d.font ?? t.body
        let row = NSRect(x: r.minX + d.x, y: r.minY + d.top, width: 0, height: d.lineHeight)
        if d.kind == Kind.callout && !d.raw {
            let a = NSMutableAttributedString(string: "  " + co.title, attributes: [.font: t.variant(t.body, bold: true), .foregroundColor: co.color])
            let icon = Self.symbol(co.symbol, t.size, co.color)
            icon.draw(in: NSRect(x: row.minX, y: row.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
            a.draw(at: NSPoint(x: row.minX + icon.size.width, y: row.midY - a.size().height / 2))
        }
        switch d.marker {
        case 1:
            let s = (t.size * 0.34).rounded()
            let b = NSBezierPath(ovalIn: NSRect(x: row.minX - 15 - s / 2, y: row.midY - s / 2, width: s, height: s))
            if d.indent % 2 == 1 { t.accent.setFill(); b.fill() } else { t.accent.setStroke(); b.lineWidth = 1.3; b.stroke() }
        case 2:
            let a = NSAttributedString(string: "\(d.ordinal).", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: f.pointSize, weight: .medium), .foregroundColor: t.accent])
            a.draw(at: NSPoint(x: row.minX - 8 - a.size().width, y: row.midY - a.size().height / 2))
        case 3, 4:
            let i = Self.symbol(d.marker == 4 ? "checkmark.circle.fill" : "circle", t.size * 1.08, d.marker == 4 ? t.accent : t.secondary)
            i.draw(in: NSRect(x: row.minX - 6 - i.size.width, y: row.midY - i.size.height / 2, width: i.size.width, height: i.size.height))
        default: break
        }
    }

    func pictureRect(_ d: Deco, _ p: Rendered, _ r: NSRect) -> NSRect {
        let centered = d.kind == Kind.math || d.kind == Kind.code || d.kind == Kind.fence
        let x = centered ? max(d.x, (r.width + d.x - p.size.width) / 2) : d.x
        return NSRect(x: r.minX + x, y: r.maxY - 8 - p.size.height, width: p.size.width, height: p.size.height)
    }

    private static var symbols: [String: NSImage] = [:]
    static func symbol(_ n: String, _ size: CGFloat, _ c: NSColor) -> NSImage {
        let key = "\(n)|\(size)|\(c.css)"
        if let i = symbols[key] { return i }
        let conf = NSImage.SymbolConfiguration(pointSize: size, weight: .regular).applying(.init(paletteColors: n.hasPrefix("checkmark") && n.hasSuffix(".fill") ? [.white, c] : [c]))
        let i = NSImage(systemSymbolName: n, accessibilityDescription: nil)?.withSymbolConfiguration(conf) ?? NSImage()
        symbols[key] = i
        return i
    }

    override func drawGlyphs(forGlyphRange range: NSRange, at o: NSPoint) {
        super.drawGlyphs(forGlyphRange: range, at: o)
        guard let ts = textStorage, let ed = editor, ts.length > 0 else { return }
        let cr = characterRange(forGlyphRange: range, actualGlyphRange: nil)
        ts.enumerateAttribute(.mRepl, in: cr) { v, r, _ in
            guard let p = v as? Repl, !ed.isRevealed(r.location) else { return }
            let g = self.glyphIndexForCharacter(at: r.location)
            let frag = self.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let at = self.location(forGlyphAt: g)
            let base = NSPoint(x: o.x + frag.minX + at.x, y: o.y + frag.minY + at.y)
            if let pic = p.picture {
                pic.image.draw(in: NSRect(x: base.x, y: base.y - p.size.height + p.depth, width: p.size.width, height: p.size.height),
                               from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else if let t = p.text {
                let f = t.length > 0 ? t.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil
                t.draw(at: NSPoint(x: base.x, y: base.y - (f?.ascender ?? 0)))
            }
        }
    }
}
