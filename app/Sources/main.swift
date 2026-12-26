import AppKit

final class Tint: NSView {
    var color: NSColor = .clear { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = color.cgColor }
}

/// While it is dragged, the window stays under the mouse. macOS would pull it back below the menu bar, or make it
/// smaller, each time it passes from one screen to another. It still does so once the mouse is up.
final class MainWindow: NSWindow {
    var held: () -> Bool = { NSEvent.pressedMouseButtons & 1 == 1 }
    override func constrainFrameRect(_ f: NSRect, to s: NSScreen?) -> NSRect {
        held() && !inLiveResize ? f : super.constrainFrameRect(f, to: s)
    }
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate, NSMenuDelegate, NSMenuItemValidation, NSPopoverDelegate {
    private var window: NSWindow!
    private let split = NSSplitViewController()
    private let sidebar = Sidebar(), gallery = Gallery(), tasks = TaskList(), strip = TabStrip(frame: .zero)
    private let page = NSViewController(), scroll = FadeScroll()
    private lazy var stage = Stage(scroll)
    private var styles: NSPopover?
    private var editor: Editor!
    private var note: NoteFile!
    private let backdrop = NSVisualEffectView(), tint = Tint()
    private let formatMenu = NSMenu(), noteMenu = NSMenu(), placesMenu = NSMenu(title: "Move to")
    private var bar: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    private var palette: Palette?
    private var watcher: Watcher!, themeWatcher: Watcher!
    private let reloader = Debouncer(), taskReload = Debouncer(), sweeper = Debouncer()
    /// While all notes are being encrypted or decrypted.
    private var turning = false
    private var systemDark: Bool { UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" }
    private var pendingOpen: URL?
    private var tabs = [Tab(place: .all)], active = 0
    private var place: Place { tabs[active].place }
    /// Notes made here that still have no name of their own.
    private var fresh = Set<String>()
    private var library: Library { .shared }

    private var lockWindow: LockWindow?

    func applicationDidFinishLaunching(_ n: Notification) {
        Vault.forget()
        firstRun()
        guard let proof = Vault.proof() else { return start() }
        lockMenu()
        lockWindow = LockWindow(proof) { [weak self] in
            self?.lockWindow = nil
            self?.start()
            Vault.sweep(seal: true)
        }
        lockWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        lockWindow?.useFinger()
    }

    /// Enough to quit, and to paste a password.
    private func lockMenu() {
        let bar = NSMenu()
        for (t, l) in [("Mica", [("Quit Mica", #selector(NSApplication.terminate(_:)), "q")]), ("Edit", [("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])] {
            let i = NSMenuItem(), m = NSMenu(title: t)
            for (n, a, k) in l { m.addItem(withTitle: n, action: a, keyEquivalent: k) }
            i.submenu = m
            bar.addItem(i)
        }
        NSApp.mainMenu = bar
    }

    private func start() {
        editor = Editor(theme: ThemeStore.shared.current(Config.shared.look, systemDark: systemDark))
        note = NoteFile(editor)
        editor.onOpen = { [weak self] in self?.open($0) }
        editor.onWiki = { [weak self] in self?.wiki($0) }
        Renderer.shared.onChange = { [weak self] in self?.editor.picturesChanged() }
        restoreTabs()
        connect()
        buildWindow()
        buildMenu()
        applyTheme()
        library.onChange = { [weak self] in self?.libraryChanged() }
        watcher = Watcher { [weak self] in
            self?.reloader.call(after: 0.03) {
                guard let self else { return }
                self.note.sync()
                self.library.reload { self.checkOpenNote() }
                // Files that came from outside are encrypted too.
                if Vault.on, !self.turning { self.sweeper.call(after: 2) { if Vault.on, !self.turning { Vault.sweep(seal: true, all: false) } } }
            }
        }
        watch()
        try? FileManager.default.createDirectory(at: ThemeStore.userDir, withIntermediateDirectories: true)
        themeWatcher = Watcher { [weak self] in
            ThemeStore.shared.reload()
            self?.applyTheme()
        }
        themeWatcher.watch([ThemeStore.userDir.path])
        DistributedNotificationCenter.default.addObserver(forName: .init("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            onMain(after: 0.1) { self?.applyTheme() }
        }
        NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.applyTheme() }
        library.reload { self.mendTitles(); if let u = self.pendingOpen { self.open(u) } }
        // Notes in the usual folder go to iCloud Drive by themselves, once.
        if Config.shared.cloud == nil, Config.shared.roots == [Cloud.local.path], Cloud.hasDrive { moveHome(toCloud: true, asked: false) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Notes imported with a title of several lines: one title, and a file name on one line.
    private func mendTitles() {
        var any = false
        for n in library.notes where n.path.contains(where: \.isNewline) {
            let u = URL(filePath: n.path)
            guard let old = try? Vault.read(u), let new = NotesHTML.oneTitle(String(decoding: old, as: UTF8.self)) else { continue }
            let day = (try? FileManager.default.attributesOfItem(atPath: n.path))?[.modificationDate]
            guard (try? Vault.write(Data(new.utf8), to: u, .atomic)) != nil else { continue }
            if let day { try? FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: n.path) }
            let name = Files.clean(String(NotesHTML.firstLine(u.deletingPathExtension().lastPathComponent).prefix(80)))
            let to = Files.free(u.deletingLastPathComponent().appending(path: (name.isEmpty ? "Untitled" : name) + ".md"))
            if Disk.move(u, to, pictures: false) { moved(u, to); any = true }
        }
        if any { note.sync(); library.reload() }
    }

    /// The first launch makes ~/Mica, with one note that shows what Markdown can do here.
    private func firstRun() {
        guard Config.shared.roots.isEmpty, !FileManager.default.fileExists(atPath: Config.file.path) else { return }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Mica")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let w = dir.appending(path: "Welcome.md")
        if let src = Bundle.main.url(forResource: "Welcome", withExtension: "md") { try? FileManager.default.copyItem(at: src, to: w) }
        Config.shared.roots = [dir.path]
        library.change(w) { $0.color = 3; $0.star = true }
    }

    private func connect() {
        sidebar.onGo = { [weak self] p, new in self?.go(p, newTab: new, focus: NSApp.currentEvent?.type != .keyDown) }
        sidebar.onToday = { [weak self] in self?.today(nil) }
        sidebar.spaceMenu = { [weak self] in self?.spaceMenu() ?? NSMenu() }
        sidebar.menuFor = { [weak self] p in p.url.flatMap { self?.actions($0) } }
        sidebar.onDrop = { [weak self] urls, dir, inside in self?.drop(urls, dir, inside) }
        gallery.onOpen = { [weak self] u, new in self?.go(.note(u), newTab: new) }
        gallery.onNew = { [weak self] in self?.newNote(nil) }
        gallery.onSearch = { [weak self] in self?.showPalette(nil) }
        gallery.menuFor = { [weak self] u in
            guard let self else { return NSMenu() }
            return gallery.chosen.count > 1 && gallery.chosen.contains(u) ? many(gallery.chosen) : actions(u)
        }
        sidebar.outline.onAll = { [weak self] in if let self, !self.gallery.view.isHidden { self.gallery.selectAll() } }
        tasks.onOpen = { [weak self] u, l in self?.open(u, line: l) }
        tasks.beforeWrite = { [weak self] in self?.note.save() }
        strip.onPick = { [weak self] in self?.select($0) }
        strip.onClose = { [weak self] in self?.close($0) }
        strip.onNew = { [weak self] in self?.newTab(nil) }
        strip.onMenu = { [weak self] i in self.flatMap { s in s.tabs[i].place.url.map { s.actions($0, open: false) } } }
        formatMenu.delegate = self
        noteMenu.delegate = self
    }

    // MARK: Window

    private func buildWindow() {
        window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 560, height: 360)
        window.tabbingMode = .disallowed
        window.depthLimit = .twentyfourBitRGB // half the memory of the deep color default
        window.delegate = self

        backdrop.material = .underWindowBackground
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active

        scroll.documentView = editor.view
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = true
        editor.view.isEditable = false
        page.view = NSView()
        page.addChild(gallery)
        page.addChild(tasks)
        for v in [stage, gallery.view, tasks.view] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.isHidden = true
            page.view.addSubview(v)
            // The gallery and the tasks keep clear of the sidebar by themselves.
            let lead = v === stage ? page.view.safeAreaLayoutGuide.leadingAnchor : page.view.leadingAnchor
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: page.view.topAnchor), v.bottomAnchor.constraint(equalTo: page.view.bottomAnchor),
                v.leadingAnchor.constraint(equalTo: lead), v.trailingAnchor.constraint(equalTo: page.view.trailingAnchor),
            ])
        }

        let side = NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 200
        side.maximumThickness = 340
        side.canCollapse = true
        split.addSplitViewItem(side)
        let main = NSSplitViewItem(viewController: page)
        main.minimumThickness = 320
        split.addSplitViewItem(main)

        let root = NSViewController()
        root.view = NSView(frame: window.contentLayoutRect)
        root.addChild(split)
        for v in [backdrop, tint, split.view] {
            v.frame = root.view.bounds
            v.autoresizingMask = [.width, .height]
            root.view.addSubview(v)
        }
        window.contentViewController = root
        window.setContentSize(NSSize(width: 1180, height: 780))
        let bar = NSToolbar(identifier: "tabs")
        bar.delegate = self
        bar.displayMode = .iconOnly
        window.toolbar = bar
        window.toolbarStyle = .unified
        window.center()
        window.setFrameAutosaveName("main")
        // The width is ours to remember: AppKit restores it before the window has its size.
        onMain { [weak self] in
            guard let self else { return }
            let w = UserDefaults.standard.double(forKey: "sidebar")
            self.split.splitView.setPosition(w > 0 ? w : 240, ofDividerAt: 0)
            NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: self.split.splitView, queue: nil) { [weak self] n in
                guard let self, n.userInfo?["NSSplitViewDividerIndex"] != nil, !self.split.splitViewItems[0].isCollapsed else { return }
                UserDefaults.standard.set(Double(self.sidebar.view.frame.width), forKey: "sidebar")
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(fitTabs), name: NSView.frameDidChangeNotification, object: page.view)
        page.view.postsFrameChangedNotifications = true
        fitTabs()
    }

    @objc private func fitTabs() {
        // Room between the sidebar and the buttons on the right.
        let left = split.splitViewItems[0].isCollapsed ? 150 : max(150, sidebar.view.frame.maxX)
        strip.limit = max(120, window.frame.width - left - (place.isNote ? 250 : 130))
    }

    private static let back = NSToolbarItem.Identifier("back"), strip = NSToolbarItem.Identifier("tabs")
    private static let format = NSToolbarItem.Identifier("format"), look = NSToolbarItem.Identifier("look"), more = NSToolbarItem.Identifier("more")

    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Self.back, Self.strip, .flexibleSpace, Self.format, Self.look, Self.more]
    }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(t) }

    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        func menu(_ label: String, _ symbol: String, _ m: NSMenu) -> NSToolbarItem {
            let i = NSMenuToolbarItem(itemIdentifier: id)
            m.delegate = self
            i.menu = m
            i.showsIndicator = false
            i.label = label
            i.toolTip = label
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            return i
        }
        let i: NSToolbarItem
        switch id {
        case Self.back:
            i = NSToolbarItem(itemIdentifier: id)
            i.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")
            i.label = "Back"
            i.toolTip = "Back"
            i.target = self
            i.action = #selector(goBack(_:))
        case Self.strip:
            i = NSToolbarItem(itemIdentifier: id)
            i.view = strip
            i.label = "Tabs"
            i.isBordered = false
        case Self.format: i = menu("Format", "textformat", formatMenu)
        case Self.look:
            i = NSToolbarItem(itemIdentifier: id)
            i.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: "Styles")
            i.label = "Styles"
            i.toolTip = "Styles"
            i.target = self
            i.action = #selector(showStyles(_:))
        case Self.more: i = menu("Note", "ellipsis", noteMenu)
        default: return nil
        }
        bar[id] = i
        return i
    }

    func windowWillClose(_ n: Notification) { note.save() }
    func windowDidResignKey(_ n: Notification) { note.save() }
    func applicationWillTerminate(_ n: Notification) {
        Vault.forget()
        guard window != nil else { return } // still locked
        leaveNote()
        saveTabs()
    }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows v: Bool) -> Bool {
        (window ?? lockWindow)?.makeKeyAndOrderFront(nil)
        return true
    }
    func applicationSupportsSecureRestorableState(_ a: NSApplication) -> Bool { true }

    // MARK: Tabs

    private func restoreTabs() {
        let d = UserDefaults.standard
        let saved = (d.stringArray(forKey: "tabs") ?? []).map { Place(code: $0) }.filter { $0.url.map { FileManager.default.fileExists(atPath: $0.path) } ?? true }
        if !saved.isEmpty { tabs = saved.map { Tab(place: $0) }; active = min(max(0, d.integer(forKey: "tab")), tabs.count - 1) }
    }

    private func saveTabs() {
        UserDefaults.standard.set(tabs.map(\.place.code), forKey: "tabs")
        UserDefaults.standard.set(active, forKey: "tab")
    }

    private func refreshTabs() {
        guard window != nil else { return }
        strip.show(tabs, active, tint: editor.theme.text)
        window.title = place.title
        bar[Self.back]?.isHidden = tabs[active].back.isEmpty
        bar[Self.format]?.isHidden = !place.isNote
        bar[Self.more]?.isHidden = !place.isNote
        fitTabs()
        saveTabs()
    }

    /// Remembers where the current tab was, before showing something else.
    private func stash() {
        guard note.url != nil, place.isNote else { return }
        tabs[active].scroll = scroll.contentView.bounds.minY
        tabs[active].selection = editor.view.selectedRange()
    }

    private func go(_ p: Place, newTab: Bool = false, line: Int = 0, focus: Bool = true) {
        if case .note(let u) = p, !FileManager.default.isReadableFile(atPath: u.path) { return NSSound.beep() }
        if p == place, !newTab {
            showPage(line: line)
        } else {
            stash()
            if newTab {
                tabs.insert(Tab(place: p), at: active + 1)
                active += 1
            } else {
                let old = place
                tabs[active].back = Array((tabs[active].back + [old]).suffix(30))
                (tabs[active].place, tabs[active].scroll, tabs[active].selection) = (p, 0, NSRange(location: 0, length: 0))
            }
            refreshTabs()
            showPage(line: line)
        }
        if focus { takeKeys() }
    }

    /// The keyboard goes to the open note, or to the cards.
    private func takeKeys() { window.makeFirstResponder(place.isNote ? editor.view : gallery.view.isHidden ? nil : gallery.grid) }

    private func select(_ i: Int) {
        guard tabs.indices.contains(i), i != active else { return }
        stash()
        active = i
        refreshTabs()
        showPage()
        takeKeys()
    }

    private func close(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        guard tabs.count > 1 else {
            if place == .all { window.performClose(nil) } else { go(.all) }
            return
        }
        tabs.remove(at: i)
        if active > i || active == tabs.count { active -= 1 }
        refreshTabs()
        showPage()
    }

    @objc func goBack(_ s: Any?) {
        guard let p = tabs[active].back.popLast() else { return }
        stash()
        (tabs[active].place, tabs[active].scroll) = (p.url.map { FileManager.default.fileExists(atPath: $0.path) } ?? true ? p : .all, 0)
        refreshTabs()
        showPage()
    }
    @objc func newTab(_ s: Any?) { go(.all, newTab: true) }
    @objc func closeTab(_ s: Any?) { close(active) }
    @objc func nextTab(_ s: Any?) { select((active + 1) % tabs.count) }
    @objc func previousTab(_ s: Any?) { select((active + tabs.count - 1) % tabs.count) }

    /// Shows what the active tab holds. There is one editor for all tabs.
    private func showPage(line: Int = 0) {
        guard window != nil else { return }
        if look != worn {
            // The note that goes away is closed first, so only the new one is laid out.
            if let u = note.url, u.path != place.url?.path { leaveNote(); note.close() }
            dress()
        }
        var p = place
        if case .note(let u) = p, note.url?.path != u.path {
            leaveNote()
            if note.open(u) {
                let t = tabs[active]
                if t.scroll != 0 || t.selection.location > 0 {
                    let n = (editor.view.string as NSString).length
                    editor.view.setSelectedRange(NSRange(location: min(t.selection.location, n), length: 0))
                    editor.layout.ensureLayout(for: editor.container)
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: t.scroll))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            } else {
                tabs[active].place = .all
                p = .all
                refreshTabs()
            }
        }
        if !p.isNote, note.url != nil { leaveNote(); note.close() }
        stage.isHidden = !p.isNote
        tasks.view.isHidden = p != .tasks
        gallery.view.isHidden = p.isNote || p == .tasks
        let t = editor.theme
        switch p {
        case .tasks: tasks.show(theme: t)
        case .all, .folder:
            gallery.show(p, theme: t)
            library.reload()
        case .note: if line > 0 { onMain { self.editor.scroll(toLine: line) } }
        }
        sidebar.mark(p)
        watch()
    }

    private func libraryChanged() {
        sidebar.reload()
        switch place {
        case .all, .folder: gallery.show(place, theme: editor.theme)
        case .tasks: taskReload.call(after: 0.9) { if self.place == .tasks { self.tasks.show(theme: self.editor.theme) } }
        case .note: break
        }
    }

    // MARK: Theme

    private func applyTheme() {
        dress()
        showPage()
    }

    /// The style of the open note, or of the app when a list is open.
    private var look: Config.Look {
        get { place.isNote ? place.url.flatMap { library.mark($0).look } ?? Config.shared.look : Config.shared.look }
        set { if case .note(let u) = place { library.change(u, quiet: true) { $0.look = newValue } } else { Config.shared.look = newValue } }
    }

    private func dress() {
        let l = look, t = ThemeStore.shared.current(l, systemDark: systemDark)
        worn = l
        window.appearance = NSAppearance(named: t.isDark ? .darkAqua : .aqua)
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        tint.color = t.background.withAlphaComponent(solid ? 1 : t.glass)
        backdrop.isHidden = t.glass >= 1 || solid
        editor.theme = t
        editor.view.maxWidth = t.width
        stage.backdrop = t.backdrop
        editor.view.cover = t.backdrop?.image != nil
        editor.view.sheet = t.backdrop == nil ? nil : t.background.withAlphaComponent(1)
        sidebar.theme = t
        // The sidebar takes the color of the page, on top of its own glass.
        sidebar.view.wantsLayer = true
        sidebar.view.layer?.backgroundColor = t.background.withAlphaComponent(t.backdrop == nil ? 0 : 0.5).cgColor
        sidebar.reload()
        refreshTabs()
    }
    private var worn: Config.Look?

    private func pick(_ f: ThemeFile) { setLook { $0 = Config.Look(theme: f.name) } }

    @objc func showStyles(_ s: Any?) {
        if let p = styles, p.isShown { return p.close() }
        let g = styleGallery(), p = NSPopover()
        p.contentViewController = g
        p.behavior = .transient
        p.delegate = self
        p.appearance = window.appearance
        styles = p
        if let i = bar[Self.look], i.isVisible { p.show(relativeTo: i) } else {
            let v = window.contentView!
            p.show(relativeTo: NSRect(x: v.bounds.maxX - 60, y: v.bounds.maxY - 40, width: 1, height: 1), of: v, preferredEdge: .minY)
        }
    }

    func popoverDidClose(_ n: Notification) { styles?.contentViewController = nil; styles = nil; Self.trim() }

    /// Hands freed memory back to the system, after something that used a lot of it.
    static func trim() { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { malloc_zone_pressure_relief(nil, 0) } }

    private func styleGallery() -> StyleGallery {
        let g = StyleGallery(dark: systemDark, note: place.isNote) { [weak self] in self?.look ?? Config.shared.look }
        g.onPick = { [weak self] f in self?.pick(f); self?.styles?.appearance = self?.window.appearance }
        g.onFont = { [weak self] f in self?.setLook { $0.font = f } }
        g.onSeparator = { [weak self] s in self?.setLook { $0.separator = s } }
        g.onReset = { [weak self] in
            guard let self, case .note(let u) = self.place else { return }
            self.library.change(u, quiet: true) { $0.look = nil }
            self.applyTheme()
        }
        g.onGlass = { [weak self] v in self?.setGlass(1 - v) }
        g.onNew = { [weak self] in self?.styles?.close(); self?.newTheme() }
        return g
    }

    private func setLook(_ change: (inout Config.Look) -> Void) {
        change(&look)
        applyTheme()
    }

    private func setTheme(_ change: (inout Config) -> Void) {
        change(&Config.shared)
        applyTheme()
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        if m === formatMenu { return fillFormats(m) }
        if m === placesMenu {
            let us = subject
            if !us.isEmpty { fillPlaces(m, us) }
            return
        }
        if m === noteMenu {
            guard let u = note.url else { return }
            let from = actions(u, open: false)
            while let i = from.items.first { from.removeItem(i); m.addItem(i) }
            return
        }
        for f in ThemeStore.shared.all {
            let i = ActionItem(f.name) { [weak self] in self?.pick(f) }
            i.image = Self.swatch(Theme(f, dark: systemDark, zoom: 0, glass: 1))
            i.state = f.name == look.theme ? .on : .off
            m.addItem(i)
        }
        m.addItem(.separator())
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 30))
        let l = NSTextField(labelWithString: "Glass")
        l.frame = NSRect(x: 16, y: 6, width: 50, height: 18)
        l.font = .menuFont(ofSize: 0)
        let s = NSSlider(value: 1 - Double(ThemeStore.shared.current(look, systemDark: systemDark).glass), minValue: 0, maxValue: 1, target: self, action: #selector(glass(_:)))
        s.frame = NSRect(x: 70, y: 4, width: 134, height: 22)
        s.autoresizingMask = .width
        row.autoresizingMask = .width
        row.addSubview(l)
        row.addSubview(s)
        let it = NSMenuItem()
        it.view = row
        m.addItem(it)
        m.addItem(.separator())
        m.addItem(ActionItem("New Custom Theme") { [weak self] in self?.newTheme() })
        m.addItem(ActionItem("Show Themes in Finder") { NSWorkspace.shared.open(ThemeStore.userDir) })
    }

    @objc private func glass(_ s: NSSlider) { setGlass(1 - s.doubleValue) }

    /// While dragging, only the tint moves.
    private func setGlass(_ v: Double) {
        look.glass = v
        worn = look
        let t = ThemeStore.shared.current(look, systemDark: systemDark)
        tint.color = t.background.withAlphaComponent(t.glass)
        backdrop.isHidden = t.glass >= 1
    }

    /// The same formats as in the "/" menu, with a check mark on the current one.
    private func fillFormats(_ m: NSMenu) {
        let v = editor.view, d = editor.doc
        let line = d.lines.isEmpty ? nil : d.lines[d.line(at: v.selectedRange().location)]
        var group = 0
        for f in Format.all {
            if f.group != group { m.addItem(.separator()); group = f.group }
            let i = ActionItem(f.title, symbol: f.symbol) { [weak self] in
                guard let self, self.editor.view.isEditable, !self.editor.sourceMode || f.group < 4 else { return NSSound.beep() }
                self.window.makeFirstResponder(self.editor.view)
                self.editor.touched = true
                f.run(self.editor.view)
            }
            i.state = line.flatMap { l in f.isOn?(l) } == true ? .on : .off
            m.addItem(i)
        }
    }

    private static func swatch(_ t: Theme) -> NSImage {
        NSImage(size: NSSize(width: 26, height: 18), flipped: false) { r in
            let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
            t.background.withAlphaComponent(1).setFill()
            p.fill()
            NSColor.gray.withAlphaComponent(0.4).setStroke()
            p.stroke()
            NSAttributedString(string: "a", attributes: [.font: t.variant(t.body, scale: 0.75), .foregroundColor: t.text]).draw(at: NSPoint(x: 5, y: 1.5))
            t.accent.setFill()
            NSBezierPath(ovalIn: NSRect(x: 16, y: 6.5, width: 5, height: 5)).fill()
            return true
        }
    }

    /// Copies the current theme to a file the user can edit. Every save shows up right away.
    private func newTheme() {
        var f = ThemeStore.shared.file(look.theme)
        let u = Files.free(ThemeStore.userDir.appending(path: "My Theme.json"))
        f.name = u.deletingPathExtension().lastPathComponent
        f.order = nil
        f.glass = Double(editor.theme.glass)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let d = try? e.encode(f), (try? d.write(to: u)) != nil else { return NSSound.beep() }
        ThemeStore.shared.reload()
        pick(f)
        NSWorkspace.shared.open([u], withApplicationAt: URL(filePath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func zoomIn(_ s: Any?) { setTheme { $0.zoom = min($0.zoom + 1, 16) } }
    @objc func zoomOut(_ s: Any?) { setTheme { $0.zoom = max($0.zoom - 1, -6) } }
    @objc func zoomReset(_ s: Any?) { setTheme { $0.zoom = 0 } }
    @objc func toggleSource(_ s: Any?) { editor.view.endCell(commit: true); editor.sourceMode.toggle() }

    // MARK: Notes

    func application(_ a: NSApplication, open urls: [URL]) {
        for u in urls {
            if window == nil { if !u.hasDirectoryPath { pendingOpen = u } } else if u.hasDirectoryPath { addRoot(u) } else { open(u) }
        }
        window?.makeKeyAndOrderFront(nil)
    }

    /// Opens a note in its tab, if it has one.
    func open(_ u: URL, line: Int = 0) {
        let p = Place.note(u.standardizedFileURL)
        if let i = tabs.firstIndex(where: { $0.place == p }), i != active { select(i); if line > 0 { editor.scroll(toLine: line) } } else { go(p, line: line) }
    }

    /// A new note takes its name from its title. One that was left empty goes away.
    private func leaveNote() {
        note.save()
        guard let u = note.url, fresh.contains(u.path) else { return }
        let text = editor.view.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text == "#" {
            fresh.remove(u.path)
            note.close()
            tabs = tabs.map { t in var t = t; t.back.removeAll { $0 == .note(u) }; return t }
            // Only if the file really has nothing in it.
            if let d = try? Vault.read(u), d.count <= 4 { try? FileManager.default.removeItem(at: u) }
            library.reload()
            return
        }
        nameFresh(u)
    }

    private func nameFresh(_ u: URL) {
        let first = editor.view.string.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        let name = Files.clean(String(first.drop { $0 == "#" || $0 == " " }.prefix(80)))
        guard !name.isEmpty else { return }
        fresh.remove(u.path)
        let to = Files.free(u.deletingLastPathComponent().appending(path: name + ".md"))
        if Disk.move(u, to) { moved(u, to); library.reload() }
    }

    /// Something moved here: tabs and the open note follow.
    private func moved(_ a: URL, _ b: URL) {
        func new(_ p: Place) -> Place {
            guard let u = p.url, u.path == a.path || u.path.hasPrefix(a.path + "/") else { return p }
            let v = URL(filePath: b.path + u.path.dropFirst(a.path.count), directoryHint: p.isNote ? .notDirectory : .isDirectory)
            return p.isNote ? .note(v) : .folder(v)
        }
        if let o = note.url, case .note(let v) = new(.note(o)), v != o { note.moved(to: v) }
        for i in tabs.indices { tabs[i].place = new(tabs[i].place); tabs[i].back = tabs[i].back.map(new) }
        refreshTabs()
    }

    /// An agent may have moved or deleted what a tab shows.
    private func checkOpenNote() {
        let gone = { (p: Place) in p.url.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false }
        guard tabs.contains(where: { gone($0.place) }) else { return }
        onMain(after: 0.5) { self.dropTabs(gone) }
    }

    private func dropTabs(_ gone: (Place) -> Bool) {
        guard tabs.contains(where: { gone($0.place) }) else { return }
        if gone(place) { note.close() }
        let keep = gone(place) ? nil : place
        tabs = tabs.filter { !gone($0.place) }
        if tabs.isEmpty { tabs = [Tab(place: .all)] }
        active = keep.flatMap { k in tabs.firstIndex { $0.place == k } } ?? min(active, tabs.count - 1)
        refreshTabs()
        showPage()
    }

    private func wiki(_ name: String) {
        let target = name.components(separatedBy: "#")[0]
        let want = (target as NSString).lastPathComponent.lowercased()
        if let hit = library.notes.first(where: { $0.title.lowercased() == want || ($0.path as NSString).lastPathComponent.lowercased() == want }) {
            open(hit.url)
        } else if !target.isEmpty { create(named: target, in: note.url?.deletingLastPathComponent()) }
    }

    private var targetFolder: URL? {
        switch place {
        case .folder(let u): u
        case .note(let u): u.deletingLastPathComponent()
        default: Config.shared.roots.first.map { URL(filePath: $0, directoryHint: .isDirectory) }
        }
    }

    private func create(named n: String, in dir: URL? = nil) {
        guard let d = dir ?? targetFolder, let u = Disk.create(d, name: n, text: "# \(n)\n\n") else { return }
        library.reload()
        go(.note(u))
        editor.view.setSelectedRange(NSRange(location: (editor.view.string as NSString).length, length: 0))
    }

    private func newNote(in dir: URL?) {
        guard let d = dir ?? targetFolder, let u = Disk.create(d, name: "Untitled", text: "# ") else { return }
        fresh.insert(u.path)
        library.reload()
        go(.note(u))
        editor.touched = true
        editor.view.setSelectedRange(NSRange(location: 2, length: 0))
    }

    @objc func newNote(_ s: Any?) { newNote(in: nil) }
    @objc func newFolder(_ s: Any?) { newFolder(in: nil) }
    private func newFolder(in dir: URL?) {
        guard let d = dir ?? targetFolder else { return }
        Ask.name(window, "New Folder", "", ok: "Create") { n in
            let u = Files.free(d.appending(path: n, directoryHint: .isDirectory))
            do { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) } catch { return Disk.fail(error) }
            self.library.reload { self.go(.folder(u)) }
        }
    }

    /// The note of the day: Daily/2026-12-26.md
    @objc func today(_ s: Any?) {
        guard let r = Config.shared.roots.first else { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let dir = URL(filePath: r).appending(path: "Daily"), name = f.string(from: Date())
        let u = dir.appending(path: name + ".md")
        if FileManager.default.fileExists(atPath: u.path) { return open(u) }
        guard let made = Disk.create(dir, name: name, text: "# \(Date().formatted(date: .long, time: .omitted))\n\n") else { return }
        library.reload()
        go(.note(made))
        editor.view.setSelectedRange(NSRange(location: (editor.view.string as NSString).length, length: 0))
    }

    @objc func revealNote(_ s: Any?) { if let u = place.url { NSWorkspace.shared.activateFileViewerSelecting([u]) } }

    /// "Move to", with every folder.
    private func places(_ us: [URL]) -> NSMenuItem {
        let to = NSMenuItem(title: "Move to", action: nil, keyEquivalent: "")
        to.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        let m = NSMenu()
        to.submenu = m
        fillPlaces(m, us)
        return to
    }
    private func fillPlaces(_ m: NSMenu, _ us: [URL]) {
        let inside = { (d: URL) in us.contains { (d.path + "/").hasPrefix($0.path + "/") } }
        for (r, entries) in library.scans {
            let base = URL(filePath: r, directoryHint: .isDirectory)
            for (d, depth) in [(base, 0)] + entries.filter({ $0.isDir && $0.title != "assets" && !inside($0.url) }).map({ ($0.url, $0.depth + 1) }) {
                let it = ActionItem(d.lastPathComponent, symbol: "folder") { self.drop(us, d, true) }
                it.indentationLevel = depth
                it.state = us.allSatisfy { $0.deletingLastPathComponent().path == d.path } ? .on : .off
                m.addItem(it)
            }
        }
    }

    /// What the menu bar works on: the chosen cards, or the open note.
    private var subject: [URL] {
        if case .note(let u) = place { return [u] }
        return gallery.view.isHidden ? [] : gallery.chosen
    }

    /// Menu of several notes.
    private func many(_ us: [URL]) -> NSMenu {
        let m = NSMenu()
        m.addItem(ActionItem("New Folder with \(us.count) Notes…", symbol: "folder.badge.plus") { self.gather(us) })
        m.addItem(places(us))
        m.addItem(.separator())
        m.addItem(ActionItem("Move \(us.count) Notes to Trash", symbol: "trash") {
            NSWorkspace.shared.recycle(us) { _, e in
                if let e { Disk.fail(e) }
                self.dropTabs { $0.url.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false }
                self.library.reload()
            }
        })
        return m
    }

    @objc private func gatherChosen(_ s: Any?) { gather(subject) }
    private func gather(_ us: [URL]) {
        guard !us.isEmpty, let r = targetFolder else { return }
        Ask.name(window, "New Folder", "", ok: "Create") { self.gather(us, into: r.appending(path: $0, directoryHint: .isDirectory)) }
    }
    private func gather(_ us: [URL], into d: URL) {
        do { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) } catch { return Disk.fail(error) }
        drop(us, d, true)
        library.reload { if !self.place.isNote { self.go(.folder(d)) } }
    }

    /// Menu of a note or a folder, the same everywhere.
    private func actions(_ u: URL, open: Bool = true) -> NSMenu {
        let m = NSMenu(), dir = u.hasDirectoryPath, root = Config.shared.roots.contains(u.path)
        func add(_ t: String, _ s: String, _ f: @escaping () -> Void) { m.addItem(ActionItem(t, symbol: s, f)) }
        if open { add("Open in New Tab", "plus.square.on.square") { self.go(dir ? .folder(u) : .note(u), newTab: true) } }
        if dir {
            add("New Note", "square.and.pencil") { self.newNote(in: u) }
            add("New Folder", "folder.badge.plus") { self.newFolder(in: u) }
        } else {
            let k = library.mark(u)
            add(k.star == true ? "Remove Star" : "Star", k.star == true ? "star.slash" : "star") { self.library.change(u) { $0.star = k.star == true ? nil : true } }
            let c = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
            c.image = NSImage(systemSymbolName: "paintbrush", accessibilityDescription: nil)
            c.submenu = NSMenu()
            for (i, p) in ([nil] + Paper.all.map { Optional($0) }).enumerated() {
                let it = ActionItem(p?.name ?? "None") { self.library.change(u) { $0.color = p == nil ? nil : i - 1 } }
                it.state = k.color == (p == nil ? nil : i - 1) ? .on : .off
                let dark = editor.theme.isDark
                it.image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
                    if let p { p.draw(r.insetBy(dx: 1, dy: 1), radius: 5, border: 2.5, dark: dark) } else {
                        NSColor.gray.setStroke()
                        NSBezierPath(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), xRadius: 5, yRadius: 5).stroke()
                    }
                    return true
                }
                c.submenu?.addItem(it)
            }
            m.addItem(c)
        }
        if !root {
            m.addItem(places([u]))
        }
        if dir, !root { add("Take Everything Out", "tray.and.arrow.up") { self.takeOut(u) } }
        m.addItem(.separator())
        if !root {
            add("Rename…", "pencil") {
                Ask.name(self.window, dir ? "Rename Folder" : "Rename Note", dir ? u.lastPathComponent : u.deletingPathExtension().lastPathComponent, ok: "Rename") { n in
                    self.note.save()
                    let v = u.deletingLastPathComponent().appending(path: dir ? n : n + "." + u.pathExtension, directoryHint: dir ? .isDirectory : .notDirectory)
                    if v.path != u.path, Disk.move(u, v) { self.fresh.remove(u.path); self.moved(u, v); self.library.reload() }
                }
            }
        }
        if !dir {
            add("Duplicate", "plus.square.on.square") {
                self.note.save()
                let v = Files.free(u), k = self.library.mark(u)
                do { try FileManager.default.copyItem(at: u, to: v) } catch { return Disk.fail(error) }
                self.library.change(v, quiet: true) { ($0.color, $0.look) = (k.color, k.look) }
                self.library.reload()
            }
        }
        add("Show in Finder", "finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        add("Copy Path", "document.on.document") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(u.path, forType: .string)
        }
        m.addItem(.separator())
        if root { add("Remove from Mica", "minus.circle") { self.removeRoot(u) } } else {
            add("Move to Trash", "trash") {
                self.note.save()
                NSWorkspace.shared.recycle([u]) { _, e in
                    if let e { return Disk.fail(e) }
                    self.dropTabs { $0.url.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false }
                    self.library.reload()
                }
            }
        }
        return m
    }

    /// The notes of a folder move one level up, and the folder goes away.
    private func takeOut(_ u: URL, asked: Bool = false) {
        let up = u.deletingLastPathComponent().lastPathComponent
        let go = { [self] in
            note.save()
            for (a, b) in Disk.unpack(u) { moved(a, b) }
            if place == .folder(u) { self.go(.all) }
            dropTabs { $0 == .folder(u) }
            library.reload()
        }
        if asked { return go() }
        let a = NSAlert()
        a.messageText = "Take everything out of \"\(u.lastPathComponent)\"?"
        a.informativeText = "Notes, folders and pictures move to \"\(up)\", and the empty folder goes away."
        a.addButton(withTitle: "Take Out")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { go() } }
    }

    /// Notes and folders dropped on a folder: moved when they come from here, copied when they come from Finder.
    private func drop(_ urls: [URL], _ dir: URL, _ inside: Bool) {
        note.save()
        var done: [(URL, URL)] = []
        for u in urls {
            let to = dir.appending(path: u.lastPathComponent)
            if to.standardizedFileURL.path == u.standardizedFileURL.path || (dir.path + "/").hasPrefix(u.path + "/") { continue }
            if inside { if Disk.move(u, to, pictures: false) { moved(u, to); done.append((u, to)) } } else if u.hasDirectoryPath { addRoot(u) } else if Core.isNote(u) {
                do { try FileManager.default.copyItem(at: u, to: Files.free(to)) } catch { Disk.fail(error) }
            }
        }
        Disk.carry(done.filter { Core.isNote($0.1) })
        library.reload()
    }

    // MARK: Folders

    private func spaceMenu() -> NSMenu {
        let m = NSMenu()
        for r in Config.shared.roots {
            let u = URL(filePath: r, directoryHint: .isDirectory)
            let i = NSMenuItem(title: u.lastPathComponent, action: nil, keyEquivalent: "")
            i.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            i.submenu = NSMenu()
            i.submenu?.addItem(ActionItem("Show in Finder", symbol: "finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) })
            i.submenu?.addItem(ActionItem("Remove from Mica", symbol: "minus.circle") { self.removeRoot(u) })
            m.addItem(i)
        }
        m.addItem(.separator())
        if let r = Config.shared.roots.first, Cloud.hasDrive {
            let on = Cloud.holds(r), i = ActionItem("Sync with iCloud Drive", symbol: "icloud") { self.moveHome(toCloud: !on, asked: true) }
            i.state = on ? .on : .off
            m.addItem(i)
        }
        if let r = Config.shared.roots.first, Vault.covers(URL(filePath: r).appending(path: "x")) {
            let i = ActionItem("Encrypt with a Password…", symbol: "lock") { self.encrypt(!Vault.on) }
            i.state = Vault.on ? .on : .off
            m.addItem(i)
        }
        m.addItem(ActionItem("Add Folder…", symbol: "plus") { self.openFolder(nil) })
        m.addItem(ActionItem("New Folder…", symbol: "folder.badge.plus") { self.newFolder(in: Config.shared.roots.first.map { URL(filePath: $0) }) })
        m.addItem(.separator())
        m.addItem(ActionItem("Import from Apple Notes…", symbol: "square.and.arrow.down") { self.importNotes(nil) })
        m.addItem(ActionItem("Connect an Agent…", symbol: "sparkles") { self.connectAgent(nil) })
        return m
    }

    @objc private func toggleEncryption(_ s: Any?) { encrypt(!Vault.on) }

    private func encrypt(_ on: Bool) {
        guard !turning, importer == nil else { return NSSound.beep() }
        if on {
            Ask.password(window, "Encrypt your notes", "Choose a password now. Mica asks for it, or for your finger, every time it starts. Keep it somewhere safe: Touch ID works only on this Mac, and without the password nobody can bring the notes back.",
                         ok: "Encrypt", new: true, check: { Vault.enter($0) ? nil : "It did not work. Try again." }) { p, finger in
                Config.shared.touch = finger ? Touch.box(p) : nil
                self.turn(true)
            }
        } else {
            let p = Config.shared.lock ?? Data()
            Ask.password(window, "Turn off encryption?", "The notes will be plain Markdown files again, that anyone on this Mac can read.",
                         ok: "Turn Off", new: false, check: { Vault.enter($0, proof: p) ? nil : "That is not the password." }) { _, _ in self.turn(false) }
        }
    }

    private func turn(_ on: Bool, then f: (() -> Void)? = nil) {
        note.save()
        turning = true
        let sheet = Progress(on ? "Encrypting your notes" : "Decrypting your notes", "One moment…")
        window.beginSheet(sheet)
        Vault.sweep(seal: on, progress: { sheet.show($0, $1) }) { failed in
            self.turning = false
            self.window.endSheet(sheet)
            // The password stays needed for as long as one file is still encrypted.
            if !on, failed == 0 { Vault.leave() }
            self.note.sync()
            self.library.reload()
            f?()
            guard failed > 0 else { return }
            let a = NSAlert()
            a.messageText = "\(failed) \(failed == 1 ? "file" : "files") could not be \(on ? "encrypted" : "decrypted")"
            a.informativeText = on ? "Mica will try again the next time it starts." : "They stay encrypted, and nothing is lost. Try again in a moment."
            a.beginSheetModal(for: self.window)
        }
    }

    /// Copies everything from Apple Notes, with the same folders.
    @objc func importNotes(_ s: Any?) {
        guard importer == nil, !turning, let r = Config.shared.roots.first else { return }
        let dir = URL(filePath: r, directoryHint: .isDirectory)
        let job = NotesImport(root: dir)
        job.startOver(unless: Set(library.notes.map { ($0.path as NSString).lastPathComponent }))
        let sheet = Progress("Importing from Apple Notes", "Waiting for Apple Notes…")
        importer = job
        sheet.onCancel = { job.cancel() }
        window.beginSheet(sheet)
        job.run(progress: { sheet.show($0, $1) }) { r, fault in
            self.importer = nil
            Self.trim()
            self.window.endSheet(sheet)
            let a = NSAlert()
            func n(_ c: Int) -> String { c == 1 ? "1 note" : "\(c) notes" }
            if let fault {
                a.alertStyle = .warning
                a.messageText = "Could not read Apple Notes"
                a.informativeText = fault.contains("-1743") ? "Allow Mica to use Notes in System Settings → Privacy & Security → Automation, then try again." : String(fault.prefix(400))
            } else {
                a.messageText = r.added == 0 ? "Nothing new in Apple Notes" : "Imported \(n(r.added))"
                a.informativeText = [r.same > 0 ? "\(n(r.same)) already here." : nil, r.locked > 0 ? "\(n(r.locked)) locked with a password, skipped." : nil,
                                     r.failed > 0 ? "\(n(r.failed)) with something that could not be copied." : nil].compactMap { $0 }.joined(separator: "\n")
            }
            if Vault.on { Vault.sweep(seal: true) }
            self.note.sync()
            self.library.reload { if r.added > 0 { self.go(.all) } }
            a.beginSheetModal(for: self.window)
        }
    }
    private var importer: NotesImport?

    /// Moves the first folder into iCloud Drive, or back to ~/Mica. Tabs, colors and stars follow.
    private func moveHome(toCloud: Bool, asked: Bool) {
        guard let r = Config.shared.roots.first else { return }
        let from = URL(filePath: r, directoryHint: .isDirectory), to = toCloud ? Cloud.folder : Cloud.local
        guard from.path != to.path else { return }
        Cloud.reach(to) { e in
            guard Config.shared.roots.first == r else { return }
            if let e {
                Config.shared.cloud = !toCloud
                guard asked else { return }
                let a = NSAlert(error: e)
                a.informativeText = "Your notes stay where they are. To use iCloud Drive, allow Mica in System Settings → Privacy & Security → Files & Folders."
                a.runModal()
                return
            }
            self.note.save()
            self.watcher.stop()
            self.watched = []
            do {
                try Cloud.pour(from, to) { a, b in
                    self.library.moved(a, b)
                    self.moved(a, b)
                }
                Config.shared.roots = [to.path] + Config.shared.roots.dropFirst().filter { $0 != to.path }
                Config.shared.cloud = toCloud
            } catch {
                // Some notes are already in the new place: show both folders, nothing is lost.
                if !Config.shared.roots.contains(to.path) { Config.shared.roots.append(to.path) }
                Disk.fail(error)
            }
            self.moved(from, to)
            self.watch()
            self.library.reload()
        }
    }

    private func watch() {
        var p = Config.shared.roots
        // A note opened from outside the folders is followed too.
        if let u = note.url, !p.contains(where: { u.path.hasPrefix($0 + "/") }) { p.append(u.deletingLastPathComponent().path) }
        if p != watched, watcher != nil { watched = p; watcher.watch(p) }
    }
    private var watched: [String] = []

    func addRoot(_ u: URL) {
        let p = u.standardizedFileURL.path
        if !Config.shared.roots.contains(p) { Config.shared.roots.append(p) }
        guard window != nil else { return }
        watch()
        library.reload()
    }

    func removeRoot(_ u: URL) {
        Config.shared.roots.removeAll { $0 == u.path }
        watch()
        library.reload()
    }

    @objc func openFolder(_ s: Any?) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.allowsMultipleSelection = true
        p.canCreateDirectories = true
        p.beginSheetModal(for: window) { r in
            guard r == .OK else { return }
            for u in p.urls { if u.hasDirectoryPath { self.addRoot(u) } else if Core.isNote(u) { self.open(u) } }
        }
    }

    @objc func showPalette(_ s: Any?) {
        if palette != nil { return closePalette() }
        note.save()
        let p = Palette { Library.shared.folder(of: $0) }
        guard let host = window.contentView else { return }
        p.frame = host.bounds
        p.autoresizingMask = [.width, .height]
        p.onClose = { [weak self] in self?.closePalette() }
        p.onPick = { [weak self] h in self?.closePalette(); self?.open(URL(filePath: h.path), line: h.line) }
        p.onCreate = { [weak self] q in self?.closePalette(); self?.create(named: Files.clean(q)) }
        host.addSubview(p)
        palette = p
        p.focus()
    }

    private func closePalette() {
        palette?.removeFromSuperview()
        palette = nil
        takeKeys()
    }

    @objc func connectAgent(_ s: Any?) {
        let bin = Bundle.main.bundleURL.appending(path: "Contents/MacOS/mica-mcp").path
        let cmd = "claude mcp add --scope user mica -- \"\(bin)\""
        let a = NSAlert()
        a.messageText = "Connect an agent"
        a.informativeText = "Agents reach your notes through a small local program, only inside the folders opened here. Mica does not have to be running.\(Vault.on ? " While the notes are encrypted, agents see only their names." : "")\n\nClaude Code:\n\(cmd)\n\nAny other MCP client: use this command, with no arguments.\n\(bin)"
        a.addButton(withTitle: "Copy for Claude Code")
        a.addButton(withTitle: "Copy Path")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in
            guard r != .alertThirdButtonReturn else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(r == .alertFirstButtonReturn ? cmd : bin, forType: .string)
        }
    }

    // MARK: Menu

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(toggleSource(_:)): i.state = editor.sourceMode ? .on : .off
        case #selector(toggleEncryption(_:)):
            i.title = Vault.on ? "Turn Off Encryption…" : "Encrypt with a Password…"
            return !turning && Config.shared.roots.first.map { Vault.covers(URL(filePath: $0).appending(path: "x")) } == true
        case #selector(gatherChosen(_:)): return !subject.isEmpty
        case #selector(revealNote(_:)): return place.url != nil
        case #selector(goBack(_:)): return !tabs[active].back.isEmpty
        case #selector(nextTab(_:)), #selector(previousTab(_:)): return tabs.count > 1
        default: break
        }
        return true
    }

    private func buildMenu() {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title)
            items.forEach { m.addItem($0) }
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            i.submenu = m
            bar.addItem(i)
            return m
        }
        func item(_ t: String, _ a: Selector?, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0, to: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods
            i.tag = tag
            i.target = to
            return i
        }
        let sep = { NSMenuItem.separator() }
        _ = menu("Mica", [
            item("About Mica", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), sep(),
            item("Connect an Agent…", #selector(connectAgent(_:)), to: self), item("Encrypt with a Password…", #selector(toggleEncryption(_:)), to: self), sep(),
            item("Hide Mica", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), sep(),
            item("Quit Mica", #selector(NSApplication.terminate(_:)), "q"),
        ])
        let move = NSMenuItem(title: "Move to", action: nil, keyEquivalent: "")
        move.submenu = placesMenu
        placesMenu.delegate = self
        _ = menu("File", [
            item("New Note", #selector(newNote(_:)), "n", to: self), item("New Folder…", #selector(newFolder(_:)), "n", [.command, .shift], to: self),
            item("Today", #selector(today(_:)), "d", to: self), item("New Tab", #selector(newTab(_:)), "t", to: self),
            item("Open…", #selector(openFolder(_:)), "o", to: self), item("Search…", #selector(showPalette(_:)), "p", to: self), sep(),
            item("New Folder with Selection…", #selector(gatherChosen(_:)), "n", [.command, .control], to: self), move, sep(),
            item("Import from Apple Notes…", #selector(importNotes(_:)), to: self), sep(),
            item("Show in Finder", #selector(revealNote(_:)), "r", [.command, .shift], to: self), item("Close Tab", #selector(closeTab(_:)), "w", to: self),
        ])
        let find = { (t: String, k: String, a: NSTextFinder.Action, m: NSEvent.ModifierFlags) in
            item(t, #selector(NSTextView.performFindPanelAction(_:)), k, m, tag: a.rawValue)
        }
        _ = menu("Edit", [
            item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), sep(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"), item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"), sep(),
            find("Find…", "f", .showFindInterface, .command), find("Find Next", "g", .nextMatch, .command),
            find("Find Previous", "g", .previousMatch, [.command, .shift]), find("Replace…", "f", .showReplaceInterface, [.command, .option]),
        ])
        let block = { (t: String, k: String, n: Int) in item(t, #selector(MicaTextView.setBlock(_:)), k, [.command, .option], tag: n) }
        _ = menu("Format", [
            item("Bold", #selector(MicaTextView.toggleBold(_:)), "b"), item("Italic", #selector(MicaTextView.toggleItalic(_:)), "i"),
            item("Strikethrough", #selector(MicaTextView.toggleStrike(_:)), "x", [.command, .shift]),
            item("Highlight", #selector(MicaTextView.toggleHighlight(_:)), "h", [.command, .shift]),
            item("Code", #selector(MicaTextView.toggleCode(_:)), "e"), item("Link", #selector(MicaTextView.insertLink(_:)), "k"), sep(),
            block("Title", "1", 1), block("Heading", "2", 2), block("Subheading", "3", 3), block("Body", "0", 0), sep(),
            block("Bulleted List", "8", 10), block("Numbered List", "7", 11), block("Quote", "9", 13),
            item("Task", #selector(MicaTextView.toggleTask(_:)), "l"),
        ])
        let themes = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        themes.submenu = NSMenu(title: "Theme")
        themes.submenu?.delegate = self
        _ = menu("View", [
            themes, sep(), item("Markdown Source", #selector(toggleSource(_:)), "/", to: self), sep(),
            item("Bigger", #selector(zoomIn(_:)), "+", to: self), item("Smaller", #selector(zoomOut(_:)), "-", to: self),
            item("Actual Size", #selector(zoomReset(_:)), "0", to: self), sep(),
            item("Back", #selector(goBack(_:)), "[", to: self), item("Next Tab", #selector(nextTab(_:)), "\t", .control, to: self),
            item("Previous Tab", #selector(previousTab(_:)), "\t", [.control, .shift], to: self),
            item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
        ])
        NSApp.windowsMenu = menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:)))])
        NSApp.mainMenu = bar
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
