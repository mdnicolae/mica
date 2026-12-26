import AppKit

struct Tab {
    var place: Place
    var back: [Place] = []
    var scroll: CGFloat = 0
    var selection = NSRange(location: 0, length: 0)
}

/// The pills in the title bar.
final class TabStrip: NSView {
    private final class Pill: NSView {
        let label = NSTextField(labelWithString: ""), icon = NSImageView(), close = NSButton()
        var on = false, only = false, tint = NSColor.labelColor
        var hover = false { didSet { close.isHidden = !hover || only; icon.isHidden = !close.isHidden; needsDisplay = true } }
        var onPick: (() -> Void)?, onClose: (() -> Void)?, onMenu: (() -> NSMenu?)?

        init() {
            super.init(frame: .zero)
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.lineBreakMode = .byTruncatingTail
            icon.symbolConfiguration = .init(pointSize: 12, weight: .medium)
            close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")
            close.symbolConfiguration = .init(pointSize: 9, weight: .bold)
            close.isBordered = false
            close.isHidden = true
            close.target = self
            close.action = #selector(shut)
            [icon, close, label].forEach(addSubview)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
            setAccessibilityElement(true)
            setAccessibilityRole(.radioButton)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var mouseDownCanMoveWindow: Bool { false }
        override func layout() {
            icon.frame = NSRect(x: 11, y: (bounds.height - 16) / 2, width: 16, height: 16)
            close.frame = icon.frame
            let h = label.intrinsicContentSize.height
            label.frame = NSRect(x: 31, y: (bounds.height - h) / 2, width: max(0, bounds.width - 42), height: h)
        }
        override func draw(_ r: NSRect) {
            guard on || hover else { return }
            tint.withAlphaComponent(on ? 0.10 : 0.05).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
        override func mouseEntered(with e: NSEvent) { hover = true }
        override func mouseExited(with e: NSEvent) { hover = false }
        override func mouseDown(with e: NSEvent) { onPick?() }
        override func otherMouseDown(with e: NSEvent) { onClose?() }
        override func menu(for e: NSEvent) -> NSMenu? { onMenu?() }
        override func accessibilityPerformPress() -> Bool { onPick?(); return true }
        @objc private func shut() { onClose?() }
    }

    private var pills: [Pill] = []
    private let add = NSButton()
    private var wide: NSLayoutConstraint!
    var limit: CGFloat = 500 { didSet { if limit != oldValue { fit() } } }
    var onPick: ((Int) -> Void)?, onClose: ((Int) -> Void)?, onNew: (() -> Void)?, onMenu: ((Int) -> NSMenu?)?

    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: 32))
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab")
        add.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        add.isBordered = false
        add.toolTip = "New Tab"
        add.target = self
        add.action = #selector(new)
        addSubview(add)
        translatesAutoresizingMaskIntoConstraints = false
        wide = widthAnchor.constraint(equalToConstant: 200)
        NSLayoutConstraint.activate([wide, heightAnchor.constraint(equalToConstant: 32)])
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func new() { onNew?() }

    func show(_ tabs: [Tab], _ active: Int, tint: NSColor) {
        while pills.count < tabs.count { let p = Pill(); pills.append(p); addSubview(p) }
        while pills.count > tabs.count { pills.removeLast().removeFromSuperview() }
        for (i, t) in tabs.enumerated() {
            let p = pills[i]
            p.label.stringValue = t.place.title
            p.label.textColor = i == active ? tint : tint.withAlphaComponent(0.6)
            p.icon.image = NSImage(systemSymbolName: t.place.symbol, accessibilityDescription: nil)
            p.icon.contentTintColor = p.label.textColor
            (p.on, p.only, p.tint) = (i == active, tabs.count == 1, tint)
            p.toolTip = t.place.url?.path
            p.setAccessibilityLabel(t.place.title)
            p.setAccessibilityValue(i == active)
            p.onPick = { [weak self] in self?.onPick?(i) }
            p.onClose = { [weak self] in self?.onClose?(i) }
            p.onMenu = { [weak self] in self?.onMenu?(i) }
            p.hover = false
        }
        add.contentTintColor = tint.withAlphaComponent(0.7)
        fit()
    }

    private func fit() {
        let want = pills.map { min(190, ceil($0.label.intrinsicContentSize.width) + 46) }
        let room = max(80, limit - 36), k = min(1, room / max(1, want.reduce(0) { $0 + $1 + 4 }))
        var x: CGFloat = 0
        for (p, w) in zip(pills, want) {
            p.frame = NSRect(x: x, y: 0, width: max(30, w * k), height: 32)
            p.needsLayout = true
            p.needsDisplay = true
            x += p.frame.width + 4
        }
        add.frame = NSRect(x: x, y: 2, width: 28, height: 28)
        wide.constant = x + 30
    }
}

enum Ask {
    /// A name, in a sheet.
    static func name(_ w: NSWindow, _ title: String, _ old: String, ok: String, then f: @escaping (String) -> Void) {
        let a = NSAlert()
        a.messageText = title
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "Cancel")
        let t = NSTextField(string: old)
        t.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        a.accessoryView = t
        a.window.initialFirstResponder = t
        a.beginSheetModal(for: w) { r in
            let n = Files.clean(t.stringValue)
            if r == .alertFirstButtonReturn, !n.isEmpty { f(n) }
        }
        t.selectText(nil)
    }
}
