import AppKit

/// A theme is one JSON file. Built-in ones live in the app, custom ones in ~/Library/Application Support/Mica/Themes.
struct ThemeFile: Codable {
    struct Colors: Codable {
        var background: String, text: String, secondary: String, accent: String, code: String
        var mark: String?
        /// Color of the headings, when it is not the text color.
        var title: String?
        var syntax: [String]?
    }
    var name: String
    var order: Int?
    /// Where the style stands in the gallery: Digital, Photos, Plain or any other name.
    var group: String?
    var section: String { group ?? (backdrop?.image == nil ? "Plain" : "Photos") }
    /// system, serif, rounded, mono or the name of an installed font
    var font: String?
    var headingFont: String?
    var codeFont: String?
    var size: Double?
    var lineHeight: Double?
    var width: Double?
    /// 0 = clear glass, 1 = solid background
    var glass: Double?
    var backdrop: Backdrop?
    var separator: Separator?
    var light: Colors?
    var dark: Colors?
}

extension NSColor {
    /// #RGB, #RRGGBB, #RRGGBBAA or "system" for the accent color of the Mac
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("#") else { return nil }
        s.removeFirst()
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        if s.count == 6 { s += "FF" }
        guard s.count == 8, let v = UInt32(s, radix: 16) else { return nil }
        let f = { (n: UInt32) in CGFloat((v >> n) & 255) / 255 }
        self.init(srgbRed: f(24), green: f(16), blue: f(8), alpha: f(0))
    }

    static func theme(_ s: String?, _ fallback: NSColor) -> NSColor {
        guard let s else { return fallback }
        if s == "system" { return .controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue }
        return NSColor(hex: s) ?? fallback
    }

    var css: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "rgba(%d,%d,%d,%.3f)", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255), c.alphaComponent)
    }
}

final class Theme {
    let name: String
    let isDark: Bool
    let background, text, title, secondary, accent, code, mark: NSColor
    let backdrop: Backdrop?, separator: Separator?
    /// Tells apart two looks of the same theme, for the caches.
    let key: String
    let syntax: [NSColor]
    let size, lineHeight, width, glass: CGFloat
    let body, mono: NSFont
    private let headingName: String
    private var cache: [String: NSFont] = [:]

    init(_ f: ThemeFile, dark: Bool, zoom: Int, glass: Double?, font: String? = nil, separator: String? = nil) {
        name = f.name
        let useDark = f.dark != nil && (dark || f.light == nil)
        isDark = useDark
        let c = (useDark ? f.dark : f.light) ?? ThemeFile.Colors(
            background: "#FFFFFF", text: "#1C1C1E", secondary: "#1C1C1E8C", accent: "system", code: "#0000000D")
        background = .theme(c.background, useDark ? .black : .white)
        text = .theme(c.text, .labelColor)
        title = .theme(c.title ?? c.text, .labelColor)
        backdrop = f.backdrop
        var rule = f.separator
        if let separator, separator != rule?.style { rule = Separator(style: separator, color: rule?.color, ink: rule?.ink, pattern: rule?.pattern ?? "stripes") }
        if var r = rule, r.style == "tape", r.color == nil {
            r.ink = c.background
            r.pattern = r.pattern ?? "stripes"
            rule = r
        }
        self.separator = rule
        key = "\(f.name)|\(useDark)|\(font ?? "")"
        secondary = .theme(c.secondary, .secondaryLabelColor)
        accent = .theme(c.accent, .controlAccentColor)
        code = .theme(c.code, .quaternarySystemFill)
        mark = .theme(c.mark, .systemYellow.withAlphaComponent(0.4))
        let base: [NSColor] = useDark
            ? [NSColor(hex: "#FF7AB2")!, NSColor(hex: "#A5D6A0")!, NSColor(hex: "#F0B86C")!, NSColor(hex: "#7CC7FF")!]
            : [NSColor(hex: "#AD3DA4")!, NSColor(hex: "#2F7D3B")!, NSColor(hex: "#A65A00")!, NSColor(hex: "#1F6FB8")!]
        syntax = (0..<4).map { i in .theme(c.syntax.flatMap { i < $0.count ? $0[i] : nil }, base[i]) }
        size = max(10, CGFloat(f.size ?? 16) + CGFloat(zoom))
        lineHeight = CGFloat(min(max(f.lineHeight ?? 1.55, 1), 2.5))
        width = CGFloat(f.width ?? 720) * size / CGFloat(f.size ?? 16)
        self.glass = CGFloat(min(max(glass ?? f.glass ?? 0.5, 0), 1))
        body = Self.font(font ?? f.font ?? "system", size, .regular)
        mono = Self.font(f.codeFont ?? "mono", (size * 0.88).rounded(), .regular)
        headingName = font ?? f.headingFont ?? f.font ?? "system"
    }

    static func font(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let sys = NSFont.systemFont(ofSize: size, weight: weight)
        let design: NSFontDescriptor.SystemDesign
        switch name {
        case "system": return sys
        case "serif": design = .serif
        case "rounded": design = .rounded
        case "mono": return .monospacedSystemFont(ofSize: size, weight: weight)
        default:
            let d = NSFontDescriptor(fontAttributes: [.family: name, .traits: [NSFontDescriptor.TraitKey.weight: weight]])
            return NSFont(descriptor: d, size: size) ?? sys
        }
        return sys.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? sys
    }

    func heading(_ level: Int) -> NSFont {
        let scale: [CGFloat] = [1.9, 1.45, 1.22, 1.08, 1, 0.92]
        let key = "h\(level)"
        if let f = cache[key] { return f }
        let f = Self.font(headingName, (size * scale[min(max(level, 1), 6) - 1]).rounded(), level < 3 ? .bold : .semibold)
        cache[key] = f
        return f
    }

    /// The same font with another weight, slant or size.
    func variant(_ f: NSFont, bold: Bool = false, italic: Bool = false, scale: CGFloat = 1) -> NSFont {
        let key = "\(f.fontName)|\(f.pointSize)|\(bold)|\(italic)|\(scale)"
        if let c = cache[key] { return c }
        var r = f
        if bold { r = NSFontManager.shared.convert(r, toHaveTrait: .boldFontMask) }
        if italic { r = NSFontManager.shared.convert(r, toHaveTrait: .italicFontMask) }
        if scale != 1 { r = NSFont(descriptor: r.fontDescriptor, size: (r.pointSize * scale).rounded()) ?? r }
        cache[key] = r
        return r
    }

    func callout(_ k: UInt8) -> (color: NSColor, symbol: String, title: String) {
        switch k {
        case 2: (.systemGreen, "lightbulb", "Tip")
        case 3: (.systemPurple, "exclamationmark.bubble", "Important")
        case 4: (.systemOrange, "exclamationmark.triangle", "Warning")
        case 5: (.systemRed, "xmark.octagon", "Caution")
        default: (.systemBlue, "info.circle", "Note")
        }
    }
}

final class ThemeStore {
    static let shared = ThemeStore()
    static let userDir = Config.dir.appending(path: "Themes")
    private(set) var all: [ThemeFile] = []

    init() { reload() }

    func reload() {
        let fm = FileManager.default
        let dirs = [Bundle.main.resourceURL?.appending(path: "Themes"), Self.userDir].compactMap { $0 }
        var byName: [String: ThemeFile] = [:]
        for d in dirs {
            for u in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "json" {
                if let data = try? Data(contentsOf: u), let t = try? JSONDecoder().decode(ThemeFile.self, from: data) { byName[t.name] = t }
            }
        }
        all = byName.values.sorted { ($0.order ?? 99, $0.name) < ($1.order ?? 99, $1.name) }
    }

    func file(_ name: String) -> ThemeFile {
        all.first { $0.name == name } ?? all.first ?? ThemeFile(name: "Glass")
    }

    func current(_ c: Config.Look, systemDark: Bool) -> Theme {
        Theme(file(c.theme), dark: systemDark, zoom: Config.shared.zoom, glass: c.glass, font: c.font, separator: c.separator)
    }
}
