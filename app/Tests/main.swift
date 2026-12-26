import AppKit

// Drives the real editor, without a window on screen. Run with ./test.sh
_ = NSApplication.shared
var failed = 0, passed = 0

func check<T: Equatable>(_ a: T, _ b: T, _ what: String, line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("FAIL \(what) (line \(line))\n  got  \(String(reflecting: a))\n  want \(String(reflecting: b))") }
}

let theme = Theme(ThemeFile(name: "Test"), dark: false, zoom: 0, glass: nil)
let ed = Editor(theme: theme)
let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: .titled, backing: .buffered, defer: true)
let scroll = NSScrollView(frame: win.contentLayoutRect)
scroll.documentView = ed.view
win.contentView = scroll
ed.view.frame = NSRect(x: 0, y: 0, width: 900, height: 700)

/// "|" marks the caret in the input and in the result.
func run(_ start: String, _ f: (MicaTextView) -> Void) -> String {
    let at = (start as NSString).range(of: "¦").location
    ed.load(start.replacingOccurrences(of: "¦", with: ""), url: URL(filePath: "/tmp/x.md"))
    ed.touched = true
    if at != NSNotFound { ed.view.setSelectedRange(NSRange(location: at, length: 0)) }
    f(ed.view)
    ed.layout.ensureLayout(for: ed.container)
    let s = NSMutableString(string: ed.view.string)
    s.insert("¦", at: ed.view.selectedRange().location)
    return s as String
}
func type(_ v: MicaTextView, _ s: String) {
    for c in s { if c == "\n" { v.insertNewline(nil) } else { v.insertText(String(c), replacementRange: v.selectedRange()) } }
}

// Typing
check(run("¦") { type($0, "# Hi\nText") }, "# Hi\n\nText¦", "heading then text")
check(run("¦") { type($0, "one\ntwo") }, "one\n\ntwo¦", "paragraphs")
check(run("¦") { type($0, "- a\nb\n\nc") }, "- a\n- b\n\nc¦", "leave a list with Enter")
check(run("¦") { type($0, "1. a\nb\nc") }, "1. a\n2. b\n3. c¦", "numbered list")
check(run("- [x] a¦") { type($0, "\nb") }, "- [x] a\n- [ ] b¦", "next task is open")
check(run("> a¦") { type($0, "\nb") }, "> a\n> b¦", "quote goes on")
check(run("¦") { type($0, "```swift\nlet a") }, "```swift\nlet a¦\n```", "code block closes itself")
check(run("```\n  a¦\n```") { type($0, "\nb") }, "```\n  a\n  b¦\n```", "code keeps indentation")
check(run("a¦\n\nb") { type($0, "\nx") }, "a\n\nx¦\n\nb", "paragraph in the middle")
check(run("¦") { type($0, "ăîș 🎉 **țâ**\nx") }, "ăîș 🎉 **țâ**\n\nx¦", "unicode")
// The "/" menu
func slash(_ start: String, _ typed: String, _ keys: [Selector] = [#selector(NSResponder.insertNewline(_:))]) -> String {
    run(start) { v in
        for c in typed { v.insertText(String(c), replacementRange: v.selectedRange()) }
        keys.forEach { v.doCommand(by: $0) }
    }
}
check(slash("¦", "/"), "# ¦", "first format is the title")
check(slash("a\n\n¦\n\nb", "/", [#selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:))]), "a\n\n## ¦\n\nb", "arrows choose")
check(slash("hello ¦", "/quote"), "> hello ¦", "format the current line")
check(slash("¦", "/bold"), "**¦**", "bold at the caret")
check(slash("a ¦", "/lista"), "- a ¦", "Romanian words work too")
check(slash("¦", "/tab"), "| ¦Column | Column |\n| --- | --- |\n|   |   |", "table")
check(slash("a¦\nb", " /code b"), "a \n\n```\n¦\n```\n\nb", "code block under the text")
check(slash("a\n\n¦\nb", "/div"), "a\n\n---\n\n¦\n\nb", "divider")
check(slash("- a\n- ¦", "/diagram").hasPrefix("- a\n\n```mermaid\nflowchart LR\n  A[¦Idea]"), true, "diagram after a list")
check(slash("```\n¦\n```", "/bold"), "```\n/bold\n¦\n```", "no menu in code")
check(slash("and¦", "/or"), "and/or\n\n¦", "no menu inside a word")
check(slash("¦", "/zzz"), "/zzz\n\n¦", "nothing found: just text")
check(slash("¦", "/", [#selector(NSResponder.cancelOperation(_:))]), "/¦", "Esc keeps the slash")
check(slash("¦", "/ta", [#selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteBackward(_:))]), "¦", "deleting the slash")
check(ed.view.slash == nil, true, "menu is gone")
for f in Format.all where f.title != "Image" && f.title != "Link" {
    for s in ["¦", "text ¦", "a\n\n¦\n\nb", "- x\n- ¦", "> ¦", "```\n¦\n```", "| a |\n|---|\n| ¦b |"] {
        let before = run(s) { _ in }.replacingOccurrences(of: "¦", with: "")
        var changed = false
        let after = run(s) { v in
            f.run(v)
            changed = v.string != before
            for _ in 0..<5 where v.undoManager?.canUndo == true { v.undoManager?.undo() }
        }.replacingOccurrences(of: "¦", with: "")
        check(after, before, "undo \(f.title) on \(s.debugDescription)")
        check(changed || f.isOn != nil, true, "\(f.title) does something on \(s.debugDescription)")
    }
}
// Cards
do {
    let u = URL(filePath: NSTemporaryDirectory()).appending(path: "card-\(getpid()).md")
    try! Data("# Trip\n\nHello **bold** and `code` [link](x)\n\n- [x] done\n- [ ] open\n1. one\n\n| a | b |\n|---|---|\n| *1* | **2** `x` |\n".utf8).write(to: u)
    let p = Preview(FileEntry(depth: 0, isDir: false, mtime: 0, path: u.path), theme: theme, width: 200)
    check(p.title, "Trip", "card title")
    check(p.body.string, "Hello bold and code link\n\u{FFFC}\tdone\n\u{FFFC}\topen\n1.\tone\na   b\n1   2 x", "card text")
    check(Disk.tick(SearchHit(path: u.path, line: 6, text: "open")), true, "tick from the task list")
    check(Disk.tick(SearchHit(path: u.path, line: 6, text: "open")), false, "tick only once")
    check(try! String(contentsOf: u, encoding: .utf8).contains("- [x] open"), true, "tick is in the file")
    try? FileManager.default.removeItem(at: u)
}
// Backspace
check(run("a\n\n## ¦b") { $0.deleteBackward(nil) }, "a\n\n¦b", "heading to text")
check(run("- a\n- ¦b") { $0.deleteBackward(nil) }, "- a\n\n¦b", "item to text")
check(run("- [ ] ¦b") { $0.deleteBackward(nil) }, "¦b", "task to text")
check(run("a\n\n¦b") { $0.deleteBackward(nil) }, "a¦b", "join paragraphs")
check(run("> ¦b") { $0.deleteBackward(nil) }, "¦b", "quote to text")
// Indentation
check(run("- a\n- b¦") { $0.insertTab(nil) }, "- a\n  - b¦", "indent")
check(run("1. a\n2. b¦\n   - c") { $0.insertTab(nil) }, "1. a\n   2. b¦\n      - c", "indent with children")
check(run("- a\n  - b¦\n    - c") { $0.insertBacktab(nil) }, "- a\n- b¦\n  - c", "outdent with children")
check(run("- a¦") { $0.insertTab(nil) }, "- a¦", "first item stays")
check(run("> - a\n> - b¦") { $0.insertTab(nil) }, "> - a\n>   - b¦", "indent in quote")
// Formatting
check(run("one two¦") { $0.toggleBold(nil) }, "one ¦**two**".replacingOccurrences(of: "¦**", with: "**¦"), "bold a word")
check(run("one **tw¦o**") { $0.toggleBold(nil) }, "one ¦two", "bold off")
check(run("- [ ] a¦") { $0.toggleTask(nil) }, "- [x] a¦", "check a task")
check(run("a¦") { $0.toggleTask(nil) }, "- [ ] a¦", "line to task")
// The caret never lands inside hidden syntax
check(run("## ab¦") { v in for _ in 0..<2 { v.moveLeft(nil) } }, "## ¦ab", "caret stops at the text")
check(run("x\n## ¦ab") { $0.moveLeft(nil) }, "x¦\n## ab", "caret jumps to the line above")
check(run("a¦\n\n|x|y|\n|-|-|\n|1|2|\n\nb") { v in for _ in 0..<2 { v.moveRight(nil) } }, "a\n\n|x|y|\n|-|-|\n|1|2|\n¦\nb", "caret steps over a table")
// Undo gives back the exact text
check(run("- a¦") { v in type(v, "\nb"); while v.undoManager?.canUndo == true { v.undoManager?.undo() } }.replacingOccurrences(of: "¦", with: ""), "- a", "undo")
// Changes from an agent
check(run("# T\n\nmine¦ here\n\nend") { _ in ed.merge("# New title\n\nmine here\n\nend") }, "# New title\n\nmine¦ here\n\nend", "external change keeps the caret")
check(TextDiff.merge(base: "a\nb\nc\n", mine: "a!\nb\nc\n", theirs: "a\nb\nc?\n"), "a!\nb\nc?\n", "merge")
check(TextDiff.merge(base: "a b", mine: "a x", theirs: "a y"), nil, "conflict")
check(TextDiff.merge(base: "x🎉", mine: "x🎊", theirs: "x🎉"), "x🎊", "surrogates")

// Autosave, live sync and conflicts on real files
let dir = FileManager.default.temporaryDirectory.appending(path: "mica-ui-\(getpid())")
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let f = dir.appending(path: "n.md")
let read = { (u: URL) in (try? String(contentsOf: u, encoding: .utf8)) ?? "-" }
let note = NoteFile(ed)
try! Data("one\r\ntwo\r\n".utf8).write(to: f)
note.open(f)
ed.view.setSelectedRange(NSRange(location: 3, length: 0))
type(ed.view, "!")
note.save()
check(read(f), "one!\r\ntwo\r\n", "Windows line endings survive")
try! Data("one!\r\ntwo\r\nagent\r\n".utf8).write(to: f)
type(ed.view, "?")
note.save()
check(read(f), "one!?\r\ntwo\r\nagent\r\n", "agent and user edits are merged")
try! Data("ONE\n".utf8).write(to: f)
ed.view.selectAll(nil)
type(ed.view, "mine")
note.save()
check(read(f), "mine", "conflict keeps the open text")
check(read(dir.appending(path: "n (other version).md")), "ONE\n", "conflict keeps the other version")
try! Data([0x61, 0xE9, 0x62]).write(to: f)
note.open(f)
check(note.readOnly, true, "not UTF-8 is read only")
note.close()
try? FileManager.default.removeItem(at: dir)

// A symbol from another font keeps the line where it is
ed.load("- one\n- press ⌘ **⌘P** 🙂 now\n- three\n", url: nil)
ed.layout.ensureLayout(for: ed.container)
let ys = [2, 8, 32].map { ed.layout.lineFragmentRect(forGlyphAt: ed.layout.glyphIndexForCharacter(at: $0), effectiveRange: nil).minY + ed.layout.location(forGlyphAt: ed.layout.glyphIndexForCharacter(at: $0)).y }
check(abs((ys[1] - ys[0]) - (ys[2] - ys[1])) < 0.6, true, "even lines: \(ys)")

// Apple Notes
func html(_ s: String, _ t: String = "T") -> String { NotesHTML.markdown(s, title: t) { "assets/p\($0).png" } }
check(html("<div><h1>T</h1></div>\n<div>one</div>\n<div>two</div>\n<div><br></div>\n<div>three</div>\n"), "# T\n\none  \ntwo\n\nthree\n", "lines")
check(html("<div><b><span style=\"font-size: 24px\">T</span></b></div><div><b>bold </b>and <i>it</i> <u>u</u> <strike>s</strike> <tt>x_y</tt></div>"), "# T\n\n**bold** and *it* <u>u</u> ~~s~~ `x_y`\n", "styles")
check(html("<div>T</div><ul>\n<li>a</li>\n<li>b</li>\n<ul><li>c</li></ul></ul><ol><li>x</li><li>y</li></ol><div>end</div>"), "# T\n\n- a\n- b\n  - c\n\n1. x\n2. y\n\nend\n", "lists")
check(html("<div>T</div><div><object><table><tbody><tr><td><div>A</div></td><td><div>B|</div></td></tr><tr><td><div>1</div></td><td><div><br></div></td></tr></tbody></table></object><br></div><div>z</div>"),
      "# T\n\n| A | B\\| |\n| --- | --- |\n| 1 |  |\n\nz\n", "table")
check(html("<div>T</div><div>a <a href=\"https://x.ro/a b\">site</a> &amp; <a href=\"https://x.ro\">https://x.ro</a>&nbsp;2*3 my_file _x_ 5 &lt; 6 &lt;b&gt;</div>"),
      "# T\n\na [site](https://x.ro/a%20b) & <https://x.ro> 2\\*3 my_file \\_x\\_ 5 < 6 \\<b>\n", "links, signs")
check(html("<div>T</div><div><img src=\"mica:0\"></div><div>t</div>"), "# T\n\n![](assets/p0.png)\n\nt\n", "image")
check(html("<div>Other</div>", "Name"), "# Name\n\nOther\n", "title added")
check(html("<div>T</div>\n<div>web\n\n<a href=\"http://a.ro\">a.ro</a>\nkey</div>\n<div><br></div>\n<div>x\u{2028}<b>y\u{2028}\u{2028}z</b>\n</div>\n<div>\nend</div>\n"),
      "# T\n\nweb\n\n[a.ro](http://a.ro)  \nkey\n\nx  \n**y**\n\n**z**  \nend\n", "newlines inside a block")
check(html("<ul>\n<li>a\nb</li>\n<li>c</li>\n</ul>\n<div><table>\n<tr>\n<td><div>1\n2</div>\n</td>\n</tr>\n</table>\n</div>"), "# T\n\n- a\n  b\n- c\n\n| 1 2 |\n| --- |\n", "newlines in lists and tables")
check(NotesHTML.markdown("<div>T</div>\n<div>web<a href=\"http://a.ro\">a.ro</a>key: <b>v</b></div>\n<div><br></div>\n<div>ios:<b><span style=\"\">1</span></b><b><a href=\"http://b.ro\"><span>b</span></a></b> bo<b>ld</b></div>\n<ul><li>x<b>y</b></li><li>x <b>y</b></li></ul><table><tr><td>m<b>n</b></td></tr></table>",
      plain: "T\nweb\u{2028}\u{2028}a.ro\u{2028}key: v\n\nios:\u{2028}1\u{2028}b bold\nx\u{2028}y\nx y\nm\u{2028}n\n", title: "T") { _ in nil },
      "# T\n\nweb\n\n[a.ro](http://a.ro)  \nkey: **v**\n\nios:  \n**1**  \n[**b**](http://b.ro) bo**ld**\n\n- x\n  **y**\n- x **y**\n\n| m **n** |\n| --- |\n", "newlines that Notes lost")
check(html("<div>T</div><div>a =&gt b &ltx&gt; &amp&amp c &amper R&D</div>"), "# T\n\na => b \\<x> && c &er R&D\n", "signs without a semicolon")
// A title of several lines
check(html("<div><b><span style=\"font-size: 24px\">A\u{2028}\u{2028}B: x\u{2028}C</span></b></div><div>end</div>", "A\u{2028}\u{2028}B: x\u{2028}C"), "# A\n\n# B: x\n\n# C\n\nend\n", "only the first line of a title")
check(NotesHTML.oneTitle("# A\u{2028}\u{2028}B: x\u{2028}C\n\nA\n\nB: x  \n**C**\n\nend\n") ?? "nil", "# A\n\nB: x  \n**C**\n\nend\n", "a doubled title")
check(NotesHTML.oneTitle("# A\u{2028}B\n\nA  \nBC and more\n") ?? "nil", "# A\n\nBC and more\n", "a cut title")
for s in ["# A\n\nA\n", "# A\u{2028}B\n\nA\n\nx\n", "# A\u{2028}B\n", "", "A\u{2028}B\nA\nB\n"] { check(NotesHTML.oneTitle(s) ?? "nil", "nil", "left alone") }
check(Files.clean(" a\u{2028}\u{2028}b/c\nd "), "a b-c d", "a name on one line")
check(html("", "Empty"), "# Empty\n", "empty note")
check(html("<div><h2>Sub</h2></div><div>ăîșț 🙂 it's</div>"), "## Sub\n\năîșț 🙂 it's\n", "heading, letters")
do {
    let fm = FileManager.default, base = fm.temporaryDirectory.appending(path: "mica-import-\(UUID().uuidString)"), png = Data([1, 2, 3]).base64EncodedString()
    let dest = base.appending(path: "Apple Notes"), led = base.appending(path: "ledger.json"), stage = base.appending(path: "stage")
    try! fm.createDirectory(at: stage, withIntermediateDirectories: true); try! Data("pdf".utf8).write(to: stage.appending(path: "0.0-Bill.pdf"))
    func item(_ id: String, _ name: String, _ body: String, _ t: Double = 1_700_000_000, locked: Bool = false, files: [String] = []) -> NotesImport.Item {
        .init(id: id, name: name, folder: ["Work", "A/B"], made: t - 50, changed: t, locked: locked, body: body, plain: nil, files: files) }
    let a = item("1", "Plan: x/y", "<div>Plan: x/y</div><div><img src=\"data:image/png;base64,\(png)\"></div>", files: ["0.0-Bill.pdf"])
    func go(_ l: [NotesImport.Item]) -> NotesImport.Result { let j = NotesImport(root: dest, ledger: led); l.forEach { j.take($0, staging: stage) }; j.finish(); return j.result }
    var r = go([a, item("2", "Same", "<div>Same</div><div>1</div>"), item("3", "Same", "<div>Same</div><div>2</div>"), item("4", "Secret", "", locked: true)])
    check([r.added, r.same, r.locked, r.failed], [3, 0, 1, 0], "first import")
    let d = dest.appending(path: "Work/A-B"), f = d.appending(path: "Plan- x-y.md")
    check((try? String(contentsOf: f, encoding: .utf8)) ?? "", "# Plan: x/y\n\n![](assets/Plan-%20x-y%201.png)\n\n[Bill.pdf](assets/Bill.pdf)\n", "picture and file")
    check((try? Data(contentsOf: d.appending(path: "assets/Plan- x-y 1.png"))) ?? Data(), Data([1, 2, 3]), "picture data")
    check(fm.fileExists(atPath: d.appending(path: "Same 2.md").path), true, "two notes with one name")
    check((try! fm.attributesOfItem(atPath: f.path)[.modificationDate] as! Date).timeIntervalSince1970, 1_700_000_000, "date kept")
    r = go([a]); check([r.added, r.same], [0, 1], "second import adds nothing")
    try! Data("mine".utf8).write(to: d.appending(path: "Same 2.md"))
    r = go([item("2", "Same", "<div>Same</div><div>new</div>", 1_700_000_100), item("3", "Same", "<div>Same</div><div>new3</div>", 1_700_000_100)])
    check((try? String(contentsOf: d.appending(path: "Same.md"), encoding: .utf8)) ?? "", "# Same\n\nnew\n", "newer version replaces an untouched file")
    check((try? String(contentsOf: d.appending(path: "Same 2.md"), encoding: .utf8)) ?? "", "mine", "edits made here stay")
    check(fm.fileExists(atPath: d.appending(path: "Same 3.md").path), true, "the newer one comes next to them")
    // A better conversion replaces what nobody touched, and uses the same picture.
    let before = try! String(contentsOf: led, encoding: .utf8).replacingOccurrences(of: "\"v\":3", with: "\"v\":1")
    try! before.write(to: led, atomically: true, encoding: .utf8); try! Data("pdf".utf8).write(to: stage.appending(path: "0.0-Bill.pdf"))
    let text = try! String(contentsOf: f, encoding: .utf8), count = try! fm.contentsOfDirectory(atPath: d.appending(path: "assets").path).count
    r = go([a, item("3", "Same", "<div>Same</div><div>new3</div>", 1_700_000_100)]); check([r.added, r.same], [2, 0], "read again after a new version")
    check(try! String(contentsOf: f, encoding: .utf8), text, "same links"); check(try! fm.contentsOfDirectory(atPath: d.appending(path: "assets").path).count, count, "no picture twice")
    check(fm.fileExists(atPath: d.appending(path: "Same 4.md").path), false, "no note twice")
    r = go([a]); check([r.added, r.same], [0, 1], "and only once")
    for (names, n) in [(["Same.md", "x.md"], 0), (["x.md"], 1), ([], 1)] as [(Set<String>, Int)] {
        try! Data("pdf".utf8).write(to: stage.appending(path: "0.0-Bill.pdf"))
        try! fm.removeItem(at: d); let j = NotesImport(root: dest, ledger: led); j.startOver(unless: names); j.take(a, staging: stage); j.finish()
        check(j.result.added, n, "import after deleting"); check(fm.fileExists(atPath: f.path), n == 1, "deleted notes come back only when all are gone")
        try! fm.createDirectory(at: d, withIntermediateDirectories: true)
    }
    try? fm.removeItem(at: base)
}

// Every feature through layout and drawing, in every theme, in both modes
let sample = try! String(contentsOfFile: "app/Resources/Welcome.md", encoding: .utf8)
let nasty = ["", "\n", "|a|\n|-|", "|a|b|\n|-|-|\n||", "```", "$$\nx", "![](nope.png)", "**", "# ", "- ", "> ", "a\n-", "&copy; &amp;", "<b>x</b>", "---", "- [ ]", "[^1]: ", "**a**"]
for file in (try! FileManager.default.contentsOfDirectory(atPath: "app/Resources/Themes")) {
    let t = try! JSONDecoder().decode(ThemeFile.self, from: Data(contentsOf: URL(filePath: "app/Resources/Themes/\(file)")))
    for dark in [false, true] { ed.theme = Theme(t, dark: dark, zoom: 0, glass: nil) }
    for s in [sample] + nasty {
        for source in [false, true] {
            ed.sourceMode = source
            ed.load(s, url: URL(filePath: "/tmp/x.md"))
            ed.touched = true
            for p in stride(from: 0, through: (s as NSString).length, by: max(1, (s as NSString).length / 40)) { ed.view.setSelectedRange(NSRange(location: p, length: 0)) }
            ed.layout.ensureLayout(for: ed.container)
            let r = ed.view.bitmapImageRepForCachingDisplay(in: ed.view.bounds)!
            ed.view.cacheDisplay(in: ed.view.bounds, to: r)
            check(ed.view.string, s, "text is never changed by drawing")
        }
    }
}
ed.sourceMode = false
ed.theme = theme
ed.view.isEditable = true

// Speed
func ms(_ f: () -> Void) -> Double {
    let t = DispatchTime.now().uptimeNanoseconds
    f()
    return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
}
func draw() {
    ed.layout.ensureLayout(forBoundingRect: ed.view.visibleRect, in: ed.container)
}
let prose = sample.components(separatedBy: "Math sits")[0]
for (name, n) in [("typical note, 10 KB", 8), ("long, 100 KB", 82), ("huge, 1 MB", 820)] {
    let text = String(repeating: prose + "\n", count: n)
    let load = ms { ed.load(text, url: URL(filePath: "/tmp/x.md")); draw() }
    ed.view.setSelectedRange(NSRange(location: (prose as NSString).range(of: "Text can").location, length: 0))
    var keys: [Double] = []
    for _ in 0..<30 { keys.append(ms { type(ed.view, "a"); draw() }) }
    check((ed.view.string as NSString).length, (text as NSString).length + 30, "keystrokes really reach the text")
    keys.sort()
    print(String(format: "%@: open %.0f ms, keystroke median %.1f ms, worst %.1f ms", name, load, keys[15], keys[29]))
}
print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
