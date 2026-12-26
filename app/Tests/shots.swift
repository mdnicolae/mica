import AppKit

// Draws the real window into pictures, also when the screen is locked. Run with ./shots.sh
extension App {
    /// Walks through the app like a person would, on a copy of the folder.
    func flows() {
        for s in [SIGTRAP, SIGABRT, SIGSEGV, SIGILL] { signal(s) { _ in print("FAIL the test program stopped"); fflush(stdout); _exit(1) } } // without the crash window of macOS
        var bad = 0, good = 0
        let fm = FileManager.default, r = Config.shared.roots[0]
        func ok(_ b: Bool, _ s: String) { if b { good += 1 } else { bad += 1; print("FAIL", s) } }
        func has(_ p: String) -> Bool { fm.fileExists(atPath: r + "/" + p) }
        func url(_ p: String) -> URL { URL(filePath: r + "/" + p) }
        func put(_ p: String, _ s: String) { try! fm.createDirectory(at: url(p).deletingLastPathComponent(), withIntermediateDirectories: true); try! Data(s.utf8).write(to: url(p)) }
        func write(_ s: String) { for c in s { if c == "\n" { editor.view.insertNewline(nil) } else { editor.view.insertText(String(c), replacementRange: editor.view.selectedRange()) } } }
        func text(_ p: String) -> String { (try? String(contentsOfFile: r + "/" + p, encoding: .utf8)) ?? "" }
        var steps: [() -> Void] = [], before: [String] = []
        steps.append {
            self.newNote(nil); write("Plan B\nbody"); ok(has("Untitled.md"), "new note is a file right away")
            self.go(.all)
            ok(has("Plan B.md") && !has("Untitled.md"), "named after its title"); ok(text("Plan B.md") == "# Plan B\n\nbody", "saved: " + text("Plan B.md"))
            self.newNote(nil); self.go(.tasks); ok(!has("Untitled.md"), "an empty note goes away"); ok(self.tabs.count == 1, "still one tab")
            self.goBack(nil); ok(self.place == .all, "back skips the empty note")
        }
        steps.append {
            self.go(.note(url("Welcome.md"))); self.editor.view.setSelectedRange(NSRange(location: 300, length: 0))
            self.go(.note(url("Journal.md")), newTab: true); write("X "); ok(self.tabs.count == 2, "second tab")
            self.select(0); ok(self.note.url?.lastPathComponent == "Welcome.md" && self.editor.view.selectedRange().location == 300, "caret comes back")
            ok(text("Journal.md").contains("X "), "switching tabs saves")
            self.newNote(nil); self.close(self.active); ok(!has("Untitled.md") && self.tabs.count == 1, "closing an empty note")
            ok(self.place == .note(url("Journal.md")), "the other tab stays")
        }
        steps.append {
            // Colors and stars follow a move, from here or from outside.
            self.drop([url("Journal.md")], url("Travel"), true)
            ok(has("Travel/Journal.md") && self.note.url?.path == r + "/Travel/Journal.md", "open note follows a move"); ok(self.library.mark(url("Travel/Journal.md")).star == true, "star follows")
            write("Y"); self.note.save(); ok(text("Travel/Journal.md").contains("Y") && !has("Journal.md"), "saves in the new place")
            self.drop([url("Travel/Journal.md")], url("Work"), true); self.drop([url("Travel")], url("Work"), true)
            ok(self.library.mark(url("Work/Travel/Japan.md")).color == 0, "a moved folder keeps the colors inside")
            try! fm.moveItem(at: url("Work/Travel/Japan.md"), to: url("Japan trip.md"))
        }
        steps.append { self.go(.note(url("Recipes/Espresso.md"))); self.pick(ThemeStore.shared.file("Peach Folds")) }
        steps.append {
            // A click on the circle of a task, sent to the window like a real one.
            let v = self.editor.view, w = self.window!
            func click(_ words: String, _ dx: CGFloat, _ dy: CGFloat, count: Int = 1) {
                let at = (v.string as NSString).range(of: words), g = v.layoutManager!.glyphRange(forCharacterRange: at, actualCharacterRange: nil)
                let r = v.layoutManager!.boundingRect(forGlyphRange: g, in: v.textContainer!).offsetBy(dx: v.textContainerOrigin.x, dy: v.textContainerOrigin.y)
                let p = v.convert(NSPoint(x: r.minX - 15 + dx, y: r.midY + dy), to: nil)
                for t in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                    let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
                    if t == .leftMouseUp { NSApp.postEvent(e, atStart: false) } else { w.contentView!.hitTest(w.contentView!.superview!.convert(p, from: nil))?.mouseDown(with: e) }
                }
            }
            func done(_ s: String) -> Bool { v.string.contains("- [x] " + s) }
            for s in ["Clean the grinder", "Weigh every shot", "Try the beans from Ethiopia"] {
                for (dx, dy) in [(0.0, 0.0), (-7, 0), (7, 0), (0, -8), (0, 8), (-7, 6), (5, -7)] {
                    let was = done(s); click(s, dx, dy); ok(done(s) != was, "a click ticks \"\(s)\" at \(dx), \(dy)")
                    if done(s) != was { click(s, 0, 0) }
                }
                v.setSelectedRange(NSRange(location: (v.string as NSString).range(of: s).location, length: 0))
                let old = done(s); click(s, 0, 0); ok(done(s) != old, "also with the caret on that line: \(s)"); click(s, 0, 0)
                let was = done(s); click(s, 0, 0); click(s, 0, 0, count: 2); ok(done(s) == was, "a quick second click takes it back: \(s)")
            }
        }
        steps.append {
            // Dragged through the menu bar to another screen, the window does not jump back.
            let w = self.window as! MainWindow, top = NSScreen.screens[0], was = w.held
            let up = NSRect(x: 100, y: top.frame.maxY - 300, width: 900, height: 600)
            w.held = { true }; ok(w.constrainFrameRect(up, to: top) == up, "stays under the mouse")
            w.held = { false }; ok(w.constrainFrameRect(up, to: top).maxY <= top.visibleFrame.maxY + 1, "below the menu bar once let go: \(w.constrainFrameRect(up, to: top))")
            w.held = was
        }
        steps.append {
            // Every note has its own style.
            let app = Config.shared.look, usual = ThemeStore.shared.file(app.theme).name
            self.go(.note(url("Welcome.md"))); self.pick(ThemeStore.shared.file("Lava"))
            ok(self.editor.theme.name == "Lava" && Config.shared.look == app, "a style is only for its note")
            self.go(.note(url("Japan trip.md"))); ok(self.editor.theme.name == usual, "another note keeps the usual one: \(self.editor.theme.name)")
            ok(self.editor.view.string.count > 5, "and is open"); self.pick(ThemeStore.shared.file("Flow")); self.setLook { $0.font = "mono" }
            self.go(.all); ok(self.editor.theme.name == usual && self.note.url == nil, "lists too")
            self.goBack(nil); ok(self.editor.theme.name == "Flow" && self.look.font == "mono" && self.stage.backdrop?.image == "flow.jpg", "the style is still there")
            self.setGlass(0.3); ok(self.library.mark(url("Japan trip.md")).look?.glass == 0.3 && Config.shared.glass == app.glass, "glass too")
            self.library.change(url("Japan trip.md")) { $0.look = nil }; self.library.change(url("Welcome.md")) { $0.look = nil }; self.applyTheme()
            ok(self.editor.theme.name == usual, "back to the usual style")
            // Pictures go with their notes.
            put("Box/In/assets/a b.png", "one"); put("Box/In/assets/c.png", "two"); put("Box/In/assets/d (1).png", "three"); put("Box/assets/c.png", "other")
            put("Box/In/N.md", "![](assets/a%20b.png) ![](assets/c.png)"); put("Box/In/M.md", "![](assets/c.png) ![](assets/d%20(1).png)"); put("Box/N.md", "taken"); put("Box/In/Deep/x.md", "x")
            self.go(.note(url("Box/In/M.md"))); self.library.change(url("Box/In/M.md")) { $0.color = 2 }
            self.drop([url("Box/In/N.md")], URL(filePath: r, directoryHint: .isDirectory), true)
            ok(text("N.md") == "![](assets/a%20b.png) ![](assets/c.png)" && has("assets/a b.png") && has("assets/c.png"), "a moved note keeps its pictures")
            ok(!has("Box/In/assets/a b.png") && has("Box/In/assets/c.png"), "a shared picture stays for the other note")
            self.takeOut(url("Box/In"), asked: true)
            ok(!has("Box/In") && has("Box/M.md") && has("Box/Deep/x.md") && text("Box/N.md") == "taken", "everything out of a folder")
            ok(text("Box/M.md") == "![](assets/c%202.png) ![](assets/d%20(1).png)" && text("Box/assets/c%202.png".removingPercentEncoding!) == "two" && text("Box/assets/c.png") == "other", "pictures with the same name: \(text("Box/M.md"))")
            ok(self.note.url?.path == r + "/Box/M.md" && self.library.mark(url("Box/M.md")).color == 2, "the open note and its color follow")
            self.takeOut(url("Box"), asked: true); ok(!has("Box") && has("M.md") && has("N 2.md") && has("Deep/x.md"), "and once more")
            ok(self.actions(URL(filePath: r + "/Deep", directoryHint: .isDirectory)).items.contains { $0.title == "Move to" }, "a folder can move from its menu")
            self.go(.all); for x in ["M.md", "N.md", "N 2.md", "Deep", "assets"] { try? fm.removeItem(at: url(x)) }
            // Several notes at once.
            put("Many/A.md", "![](assets/p.png)"); put("Many/B.md", "![](assets/p.png) ![](assets/q.png)"); put("Many/C.md", "![](assets/q.png)"); put("Many/D.md", "d")
            put("Many/assets/p.png", "p"); put("Many/assets/q.png", "q")
            self.go(.folder(url("Many")))
        }
        steps.append {
            ok(self.window.firstResponder is CardGrid, "the cards have the keyboard: \(type(of: self.window.firstResponder!))")
            self.window.firstResponder!.tryToPerform(#selector(NSText.selectAll(_:)), with: nil)
        }
        steps.append {
            ok(self.gallery.chosen.count == 4, "select all: \(self.gallery.chosen.count)")
            // The same notes in the sidebar, below their folder.
            let side = self.sidebar, folder = side.all().first { $0.id == "folder:" + r + "/Many" }
            func names(_ n: Node?) -> [String] { n?.children.compactMap { $0.url?.lastPathComponent } ?? [] }
            ok(names(folder) == self.gallery.items.map { ($0.path as NSString).lastPathComponent }, "the folder opens to its notes, in the same order: \(names(folder))")
            side.outline.collapseItem(folder); let rows = side.outline.numberOfRows
            side.outline.expandItem(folder); ok(side.outline.numberOfRows == rows + 4, "four more rows: \(rows) to \(side.outline.numberOfRows)")
            side.reload(); ok(side.outline.numberOfRows == rows + 4, "and it stays open")
            let d = side.all().first { $0.id == "note:" + r + "/Many/D.md" }
            ok(side.target(d)?.url?.lastPathComponent == "Many", "a drop on a note goes to its folder")
            self.library.change(url("Many/D.md")) { $0.star = true }
            ok(side.all().filter { $0.id == d?.id }.count == 2, "a starred note is in both places")
            let twin = side.outline.row(forItem: side.all().last { $0.id == d?.id }); side.quiet = true
            side.outline.selectRowIndexes([twin], byExtendingSelection: false); side.quiet = false; side.mark(.note(url("Many/D.md")))
            ok(twin > 0 && side.outline.selectedRow == twin, "the clicked row stays marked")
            self.library.change(url("Many/D.md")) { $0.star = nil }; side.mark(self.place)
            ok(self.gallery.menuFor!(url("Many/A.md")).items.first?.title.contains("4 Notes") == true, "menu of several notes")
            self.library.change(url("Many/D.md")) { $0.color = 1 }
            // A real click with Shift takes one card out again.
            let grid = self.gallery.grid, at = self.gallery.items.firstIndex { $0.path.hasSuffix("/D.md") } ?? 0
            let f = grid.layoutAttributesForItem(at: IndexPath(item: at, section: 0))?.frame ?? .zero
            ok(f.width > 0, "card found")
            let p = grid.convert(NSPoint(x: f.midX, y: f.midY), to: nil)
            // The window is in the background here, so the click goes to the cards by hand.
            ok(self.window.contentView!.hitTest(self.window.contentView!.superview!.convert(p, from: nil))?.isDescendant(of: grid) == true, "a click there reaches the card")
            grid.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: .shift, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: self.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        steps.append {
            ok(self.place == .folder(url("Many")), "Shift does not open"); ok(self.gallery.chosen.map(\.lastPathComponent).sorted() == ["A.md", "B.md", "C.md"], "Shift takes one out: \(self.gallery.chosen.map(\.lastPathComponent))")
            self.gallery.chosen = ["A", "B", "C"].map { url("Many/\($0).md") }
            self.menuNeedsUpdate(self.placesMenu); ok(self.placesMenu.items.count > 3, "Move to, in the menu bar")
            self.gather(self.subject, into: url("Many/Three"))
            ok(["A", "B", "C"].allSatisfy { has("Many/Three/\($0).md") } && has("Many/D.md"), "a folder with the chosen notes")
            ok(text("Many/Three/assets/p.png") == "p" && text("Many/Three/assets/q.png") == "q" && !has("Many/assets"), "with their pictures")
            ok(text("Many/Three/B.md") == "![](assets/p.png) ![](assets/q.png)", "and the same text")
            self.go(.all); try? fm.removeItem(at: url("Many"))
            // A note with more pictures than the cache holds.
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1600, pixelsHigh: 1500, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            memset(rep.bitmapData!, 200, rep.bytesPerRow * 1500)
            let png = rep.representation(using: .png, properties: [:])!
            try? fm.createDirectory(at: url("Pics/assets"), withIntermediateDirectories: true)
            for i in 0..<12 { try? png.write(to: url("Pics/assets/\(i).png")) }
            put("Pics/P.md", "# P\n\n" + (0..<12).map { "![](assets/\($0).png)" }.joined(separator: "\n\n") + "\n\nend\n")
            let t = Date(); self.go(.note(url("Pics/P.md"))); print("flows: 12 pictures open in", -t.timeIntervalSinceNow)
        }
        var redraws = 0, tall: CGFloat = 0
        for _ in 0..<2 { steps.append {} }
        steps.append {
            tall = self.editor.view.frame.height; ok(tall > 5000, "all pictures are there: \(tall)")
            let was = Renderer.shared.onChange
            Renderer.shared.onChange = { redraws += 1; was?() }
        }
        for _ in 0..<2 { steps.append {} }
        steps.append {
            ok(redraws == 0, "pictures stay still, redrawn \(redraws) times")
            // A lost cache, then a new width: never a jump to an empty line.
            Renderer.shared.forget(); self.editor.refresh(force: true); self.editor.layout.ensureLayout(for: self.editor.container)
            ok(self.editor.layout.usedRect(for: self.editor.container).height > tall * 0.9, "no blink without the cache")
            for d in [Date(), Date(timeIntervalSince1970: 1e9)] { try? fm.setAttributes([.modificationDate: d], ofItemAtPath: url("Pics/assets/3.png").path) }
            self.editor.refresh(force: true); self.editor.layout.ensureLayout(for: self.editor.container)
            ok(self.editor.layout.usedRect(for: self.editor.container).height > tall * 0.9, "the old picture stays until the new one is ready")
            self.go(.all); try? fm.removeItem(at: url("Pics"))
            put("Two\u{2028}\u{2028}lines-.md", "# Two\u{2028}\u{2028}lines:\n\nTwo\n\nlines:\n\nend\n")
        }
        steps.append {
            self.library.change(url("Two\u{2028}\u{2028}lines-.md")) { $0.color = 2 }
            self.go(.note(url("Two\u{2028}\u{2028}lines-.md"))); self.mendTitles()
        }
        steps.append {
            ok(text("Two.md") == "# Two\n\nlines:\n\nend\n" && !has("Two\u{2028}\u{2028}lines-.md"), "a title of several lines is mended")
            ok(self.place == .note(url("Two.md")) && self.editor.view.string == "# Two\n\nlines:\n\nend\n" && self.library.mark(url("Two.md")).color == 2, "and the open note follows")
            self.go(.all); try? fm.removeItem(at: url("Two.md"))
        }
        steps.append {
            ok(self.library.mark(url("Japan trip.md")).star == true, "color and star survive a move made by an agent")
            self.go(.note(url("Reading.md"))); try! Data("# Reading list\n\nfrom an agent".utf8).write(to: url("Reading.md"))
        }
        steps.append {
            ok(self.editor.view.string.contains("from an agent"), "agent edits show up live")
            try! fm.removeItem(at: url("Reading.md"))
        }
        steps.append {
            ok(!self.tabs.contains { $0.place == .note(url("Reading.md")) }, "a deleted note leaves its tab"); ok(!has("Reading.md"), "and is not written again")
            self.today(nil); ok(self.place.title.hasPrefix("20") && has("Daily"), "today's note")
            self.go(.folder(url("Work"))); self.newNote(nil); write("In work"); self.go(.all); ok(has("Work/In work.md"), "new note goes in the open folder")
            self.menuNeedsUpdate(self.formatMenu); ok(self.formatMenu.items.count > 20, "format menu")
            ok(self.actions(url("Welcome.md")).items.count > 8, "note menu")
            // To iCloud Drive and back, with folders that stand in for the real ones.
            Cloud.folder = URL(filePath: r + "-cloud", directoryHint: .isDirectory); Cloud.local = URL(filePath: r + "-home", directoryHint: .isDirectory)
            try! fm.createDirectory(at: Cloud.folder, withIntermediateDirectories: true)
            try! Data("already there".utf8).write(to: Cloud.folder.appending(path: "Welcome.md"))
            self.library.change(url("Japan trip.md")) { $0.color = 5 }
            before = fm.subpaths(atPath: r)!.filter { !$0.hasSuffix(".DS_Store") }.sorted()
            self.go(.note(url("Work/In work.md"))); self.editor.view.setSelectedRange(NSRange(location: 0, length: 0)); self.editor.view.insertText("Z", replacementRange: NSRange(location: 0, length: 0))
            self.moveHome(toCloud: true, asked: true)
        }
        steps.append {
            let c = Cloud.folder.path
            let now = fm.subpaths(atPath: c)!.filter { !$0.hasSuffix(".DS_Store") }.sorted()
            ok(now.count == before.count + 1 && Set(before).subtracting(now).isEmpty, "every note arrives"); ok(!fm.fileExists(atPath: r), "nothing left behind")
            ok((try? String(contentsOfFile: c + "/Welcome.md", encoding: .utf8)) == "already there" && fm.fileExists(atPath: c + "/Welcome 2.md"), "a note already there is not replaced")
            ok(Config.shared.roots == [c] && Config.shared.cloud == true, "folder in the settings"); ok(self.note.url?.path == c + "/Work/In work.md", "open note follows")
            ok((try? String(contentsOfFile: c + "/Work/In work.md", encoding: .utf8))?.hasPrefix("Z") == true, "unsaved text is saved first")
            ok(self.library.mark(URL(filePath: c + "/Japan trip.md")).color == 5, "color follows")
            self.moveHome(toCloud: false, asked: true)
        }
        steps.append {
            ok(Config.shared.roots == [Cloud.local.path] && fm.fileExists(atPath: Cloud.local.path + "/Work/In work.md"), "and back")
            ok(self.library.mark(Cloud.local.appending(path: "Japan trip.md")).star == true, "star still there")
        }
        // Encryption, on a copy: on, use it, start again, off. Every byte has to come back.
        func files() -> [String: Data] {
            var o: [String: Data] = [:]
            for p in fm.subpaths(atPath: Cloud.local.path)! where !p.hasSuffix(".DS_Store") { if let d = fm.contents(atPath: Cloud.local.path + "/" + p) { o[p] = d } }
            return o
        }
        func at(_ p: String) -> URL { Cloud.local.appending(path: p) }
        func day(_ p: String) -> Date? { (try? fm.attributesOfItem(atPath: at(p).path))?[.modificationDate] as? Date }
        var plain: [String: Data] = [:], when: Date?
        steps.append {
            self.go(.note(at("Welcome.md")))
            plain = files(); when = day("Japan trip.md")
            ok(plain.count > 5 && !plain.values.contains(where: Vault.sealed), "plain at first")
            ok(Vault.enter("parola de probă"), "new password"); self.turn(true)
        }
        steps.append {
            let now = files()
            ok(now.count == plain.count && now.values.allSatisfy(Vault.sealed), "every file is encrypted: \(now.values.filter { !Vault.sealed($0) }.count) left")
            ok(!self.turning, "done"); ok(abs(day("Japan trip.md")!.timeIntervalSince(when!)) < 0.001, "dates stay: \(day("Japan trip.md")!.timeIntervalSince(when!))")
            ok(!(try! Data(contentsOf: Config.file)).contains("parola".data(using: .utf8)!), "no password in the settings")
            self.go(.note(at("Japan trip.md"))); ok(self.editor.storage.string.data(using: .utf8) == plain["Japan trip.md"], "an encrypted note opens")
            self.editor.view.setSelectedRange(NSRange(location: self.editor.storage.length, length: 0)); write(" zebra"); self.note.save()
            let d = fm.contents(atPath: at("Japan trip.md").path)!
            ok(Vault.sealed(d) && String(decoding: try! Vault.read(at("Japan trip.md")), as: UTF8.self).hasSuffix(" zebra"), "saved encrypted")
            ok(Core.search([Cloud.local.path], "zebra", limit: 5).first?.path.hasSuffix("Japan trip.md") == true, "search looks inside")
            ok(Disk.create(Cloud.local, name: "Fresh", text: "abc").map { Vault.sealed(fm.contents(atPath: $0.path)!) } == true, "a new note is encrypted from the start")
            // The folder may be reached through a link.
            let link = fm.temporaryDirectory.appending(path: "mica-link-\(ProcessInfo.processInfo.processIdentifier)")
            try! fm.createSymbolicLink(at: link, withDestinationURL: Cloud.local)
            ok(Disk.create(link, name: "Linked", text: "abc").map { Vault.sealed(fm.contents(atPath: $0.path)!) } == true, "also through a link")
            ok(!Vault.covers(fm.temporaryDirectory.appending(path: "x.md")) && Vault.covers(link.appending(path: "New/Deep/x.md")), "only that folder")
            try? fm.removeItem(at: at("Linked.md")); try? fm.removeItem(at: link)
            try! Data("from outside".utf8).write(to: at("Dropped.md"))
            // Out to a plain folder, and back.
            let other = fm.temporaryDirectory.appending(path: "mica-flow-\(ProcessInfo.processInfo.processIdentifier).md")
            ok(Disk.move(at("Fresh.md"), other), "moved out")
            onMain(after: 0.5) { ok(fm.contents(atPath: other.path) == Data("abc".utf8), "plain outside"); try? fm.removeItem(at: other) }
        }
        steps.append {}
        steps.append {}
        steps.append {
            ok(Vault.sealed(fm.contents(atPath: at("Dropped.md").path)!), "a file from outside gets encrypted")
            self.go(.all); mica_vault_leave() // what a restart leaves
            ok((try? Vault.read(at("Dropped.md"))) == nil && Vault.head(at("Dropped.md"), 99).isEmpty, "nothing opens without the password")
            var opened = false
            let w = LockWindow(Vault.proof()!) { opened = true }
            ok(!w.enter("parola de proba") && !opened && !w.enter(""), "a wrong password does not open")
            ok(w.enter("parola de probă") && opened, "the right one does")
            ok((try? Vault.read(at("Dropped.md"))) == Data("from outside".utf8), "and the notes are back")
            // The same path as Touch ID, with a key that does not ask for a finger.
            let b = Touch.box("parola de probă", finger: false)
            ok(b != nil && b!.sealed.range(of: Data("parola".utf8)) == nil, "password sealed for this Mac")
            if let b {
                Touch.open(b) { ok($0 == "parola de probă", "the Enclave gives it back") }
                var x = b; x.sealed[20] ^= 1; Touch.open(x) { ok($0 == nil, "a changed box does not open") }
                Config.shared.touch = b; ok(!(try! Data(contentsOf: Config.file)).contains("parola".data(using: .utf8)!), "still no password in the settings"); Config.shared.touch = nil
            }
            Config.shared.lock = nil; ok(Vault.proof().map(Vault.sealed) == true, "still locked without the settings")
            ok(Vault.enter("parola de probă", proof: Vault.proof()!), "any note checks the password"); self.turn(false)
        }
        steps.append {}
        steps.append {
            var now = files()
            ok(!self.turning, "done with that too")
            ok(now.removeValue(forKey: "Dropped.md") == Data("from outside".utf8) && !Vault.on, "off again")
            ok(now["Japan trip.md"] == plain["Japan trip.md"]! + Data(" zebra".utf8), "with what was written meanwhile")
            now["Japan trip.md"] = plain["Japan trip.md"]
            ok(now == plain, "every byte is back")
        }
        // Going through every style must not leave memory behind.
        func used() -> Int {
            var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
            _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
            return Int(i.phys_footprint) >> 20
        }
        var marks: [Int] = []
        steps.append { self.go(.note(Cloud.local.appending(path: "Welcome.md"))) }
        for _ in 0..<2 {
            steps.append { marks.append(used()); self.showStyles(nil) }
            for half in 0..<2 { steps.append {
                let all = ThemeStore.shared.all
                for (i, f) in all[(half * all.count / 2)..<((half + 1) * all.count / 2)].enumerated() { DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.08) { self.pick(f) } }
            } }
            steps.append { marks.append(used()); self.styles?.close() }
            steps.append {}
            steps.append {}
        }
        steps.append {
            marks.append(used())
            print("memory, MB: before, with every style shown, twice, after:", marks)
            ok(marks.last! - marks[2] < 15, "memory comes back")
            print("flows: \(good) passed, \(bad) failed"); exit(bad == 0 ? 0 : 1)
        }
        // One after another, so a busy computer only makes it slower.
        func walk(_ i: Int) {
            guard i < steps.count else { return }
            let t = Date()
            steps[i]()
            if -t.timeIntervalSinceNow > 0.7 { print("flows: step \(i) took \(-t.timeIntervalSinceNow) s") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.95) { walk(i + 1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { walk(0) }
    }

    /// Twice the pixels, like on a Retina screen.
    private static func sharp(_ s: NSSize) -> NSBitmapImageRep {
        let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s.width * 2), pixelsHigh: Int(s.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        r.size = s
        return r
    }

    func shots(_ dir: String) {
        if let u = Bundle.main.url(forResource: "Mica", withExtension: "icns"), let i = NSImage(contentsOf: u) { NSApp.applicationIconImage = i; sidebar.reload() }
        var steps: [(String, () -> Void)] = []
        func root(_ s: String) -> URL { URL(filePath: Config.shared.roots[0]).appending(path: s) }
        steps.append(("1-gallery", { for n in self.sidebar.all() where n.isFolder { self.sidebar.outline.expandItem(n) } }))
        steps.append(("2-list", { Config.shared.layout = 2; self.gallery.pickLayout(2) }))
        steps.append(("3-tasks", { self.gallery.pickLayout(0); self.go(.tasks, newTab: true) }))
        steps.append(("4-note", { self.go(.note(root("Welcome.md")), newTab: true) }))
        steps.append(("5-note-end", { let v = self.editor.view; v.scroll(NSPoint(x: 0, y: v.frame.height)) }))
        steps.append(("6-slash", {
            self.newNote(nil)
            for c in "Hello\nworld\n/" { if c == "\n" { self.editor.view.insertNewline(nil) } else { self.editor.view.insertText(String(c), replacementRange: self.editor.view.selectedRange()) } }
        }))
        steps.append(("7-dark", { self.editor.view.closeSlash(); Config.shared.theme = "Dusk"; self.applyTheme(); self.select(0) }))
        steps.append(("8-palette", { self.showPalette(nil) }))
        steps.append(("9-styles", {
            self.closePalette()
            Config.shared.touch = Touch.box("x", finger: false)
            let k = LockWindow(Data()) {}, c = k.contentView!
            Config.shared.touch = nil
            c.layoutSubtreeIfNeeded()
            let q = c.bitmapImageRepForCachingDisplay(in: c.bounds)!
            c.cacheDisplay(in: c.bounds, to: q)
            try! q.representation(using: .png, properties: [:])!.write(to: URL(filePath: "\(dir)/lock.png"))
            let g = self.styleGallery(), v = g.view
            v.layoutSubtreeIfNeeded()
            for (i, y) in [0.0, 420].enumerated() {
                if let s = v.subviews.compactMap({ $0 as? NSScrollView }).first { s.contentView.scroll(to: NSPoint(x: 0, y: y)) }
                let r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                v.cacheDisplay(in: v.bounds, to: r)
                try! r.representation(using: .png, properties: [:])!.write(to: URL(filePath: "\(dir)/styles-\(i).png"))
            }
        }))
        steps.append(("line", { self.go(.note(root("Welcome.md"))) }))
        for f in ThemeStore.shared.all where f.backdrop != nil || f.separator != nil {
            steps.append(("style-" + f.name, { self.go(.note(root("Style.md"))); self.pick(f) }))
        }
        // Two programs share the work: every second style is for the other one.
        let looks = steps.filter { $0.0.hasPrefix("style-") }.enumerated(), other = ProcessInfo.processInfo.environment["MICA_HALF"] != nil
        steps = (other ? [] : steps.filter { !$0.0.hasPrefix("style-") }) + looks.filter { ($0.offset % 2 == 1) == other }.map(\.element)
        if let names = ProcessInfo.processInfo.environment["MICA_SHOW"] { // only the pictures of the README: the sample note in these styles
            steps = names.split(separator: ",").map(String.init).flatMap { n in [("wait", {
                self.window.setContentSize(NSSize(width: 1180, height: 940))
                for n in self.sidebar.all() where n.isFolder { self.sidebar.outline.expandItem(n) }
                self.go(.note(root("Recipes/Espresso.md"))); self.pick(ThemeStore.shared.file(n))
            }), ("show-" + n, {})] }
        }
        func next(_ i: Int) {
            guard i < steps.count else { exit(0) }
            steps[i].1()
            DispatchQueue.main.asyncAfter(deadline: .now() + (i == 3 ? 2.5 : steps[i].0.hasPrefix("style-") ? 0.55 : 0.9)) {
                print(steps[i].0, "side", Int(self.sidebar.view.frame.width), "strip", Int(self.strip.limit), self.window.toolbar!.items.map { "\($0.itemIdentifier.rawValue):\($0.isHidden ? "hidden" : $0.isVisible ? "on" : "OFF")" }.joined(separator: " "))
                let v = self.window.contentView!.superview!
                let r = Self.sharp(v.bounds.size)
                v.cacheDisplay(in: v.bounds, to: r)
                let back = self.stage.isHidden ? nil : self.stage.picture
                let out = NSImage(size: v.bounds.size, flipped: false) { b in
                    // A stand-in for the desktop behind the glass.
                    let dark = self.editor.theme.isDark
                    NSGradient(colors: dark ? [NSColor(hex: "#1B1D2A")!, NSColor(hex: "#3A2D4F")!] : [NSColor(hex: "#CFE3FB")!, NSColor(hex: "#F3E3F0")!])!.draw(in: b, angle: -35)
                    self.editor.theme.background.withAlphaComponent(self.editor.theme.glass).setFill()
                    b.fill(using: .sourceOver)
                    if let back {
                        let q = v.convert(back.1, from: self.stage)
                        NSGraphicsContext.saveGraphicsState()
                        NSBezierPath(roundedRect: q, xRadius: 16, yRadius: 16).addClip()
                        let k = max(q.width / 1200, q.height / 800)
                        NSImage(cgImage: back.0, size: Art.canvas).draw(in: NSRect(x: q.midX - 600 * k, y: q.midY - 400 * k, width: 1200 * k, height: 800 * k))
                        NSGraphicsContext.restoreGraphicsState()
                    }
                    r.draw(in: b, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    return true
                }
                let big = Self.sharp(v.bounds.size)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: big)
                out.draw(in: v.bounds)
                NSGraphicsContext.restoreGraphicsState()
                let png = big.representation(using: .png, properties: [:])!
                try! png.write(to: URL(filePath: "\(dir)/\(steps[i].0).png"))
                next(i + 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { next(0) }
    }
}
