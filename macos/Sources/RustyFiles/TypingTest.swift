import AppKit

/// Krenaktron fork, development aid (RF_TYPING=details, columns, tiles, cards or list; groups-… the same in groups, one of them folded): letters
/// typed in the list and the item selected after each word. Real key events, given to the view itself (nothing goes to another app).
@MainActor
enum TypingTest {
    static func run() {
        setbuf(stdout, nil)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rf-typing-\(UUID().uuidString)")
        try? fm.createDirectory(at: root.appendingPathComponent("Casa"), withIntermediateDirectories: true)
        for n in ["Alpha.txt", "Ana.txt", "anb.md", "Árvore.txt", "Beta.md", "Carta 1.txt", "Carta 2.txt", "Delta.md", "Foto 2.txt", "Foto 10.txt", "zebra.txt"]
            + (0..<300).map({ String(format: "Item %03d.txt", $0) }) {
            try? "x".write(to: root.appendingPathComponent(n), atomically: true, encoding: .utf8)
        }
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1000, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let list = FileListController()
        window.contentView = list.card
        window.orderBack(nil)
        func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func key(_ s: String, _ flags: NSEvent.ModifierFlags = []) {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: s, charactersIgnoringModifiers: s.lowercased(), isARepeat: false, keyCode: 0) else { return }
            (list.viewMode.isGrid ? list.tiles as NSView : list.table).keyDown(with: e)
        }
        var failed = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "PASS " : "FAIL ") + what)
            if !ok { failed += 1 }
        }
        func now() -> String { list.selectedURLs.map(\.lastPathComponent).joined(separator: ", ").precomposedStringWithCanonicalMapping }
        func word(_ w: String, _ want: String, _ where_: String) {
            spin(FileListController.typingPause + 0.05)
            for c in w { key(String(c)); spin(0.03) }
            check(now() == want, "\(where_): “\(w)” selects \(want)" + (now() == want ? "" : ", not “\(now())”"))
        }
        func seen() -> Bool {
            guard let row = list.selectedRows.first else { return false }
            guard list.viewMode.isGrid else { return list.table.rows(in: list.table.visibleRect).contains(row) }
            return list.tiles.layoutAttributesForItem(at: list.gridPath(row)).map { list.tiles.visibleRect.intersects($0.frame) } ?? false
        }
        let part = ProcessInfo.processInfo.environment["RF_TYPING"] ?? ""
        let groups = part.hasPrefix("groups-")
        for mode in [ViewMode.details, .columns, .tiles, .cards, .list] where part.hasSuffix("\(mode)") {
            list.testLayout(mode)
            // sorted backwards: the order typed for is the names', not the list's
            let f = try! Folder.open(path: root.path, column: .name, ascending: false, foldersFirst: true, showHidden: false)
            list.show(f, at: root, selecting: [])
            spin(0.2)
            let at = part
            if groups {
                list.groupBy = .type
                list.toggleAllGroups()
                list.toggleAllGroups()
                // the .md files' group folded: they cannot be selected
                if let md = f.rowOf(name: "Beta.md").flatMap({ f.item(row: $0) }) { list.toggleGroup(Grouping.title(md, by: .type, display: ItemDisplay())) }
                spin(0.2)
                word("b", "Carta 1.txt", at)
            }
            word("a", "Alpha.txt", at)
            word("AN", "Ana.txt", at)
            word("arv", "Árvore.txt", at)
            word("carta 2", "Carta 2.txt", at)
            word("cas", "Casa", at)
            word("e", "Foto 2.txt", at)
            word("item 150", "Item 150.txt", at)
            spin(0.1)
            check(seen(), "\(at): the item selected is on screen")
            word("c", "Carta 1.txt", at)
            word("c", "Carta 2.txt", at)
            // F2, as a keyboard sends it: the name in a field, without its extension selected
            for m in [SelectionMode.windows, .mac] {
                AppSettings.selectionMode = m
                key(String(Character(UnicodeScalar(NSF2FunctionKey)!)), .function)
                spin(0.2)
                let editor = window.firstResponder as? NSTextView
                check(editor?.string == "Carta 2.txt" && editor.map { ($0.string as NSString).substring(with: $0.selectedRange()) } == "Carta 2", "\(at), \(m): F2 edits the name")
                window.makeFirstResponder(list.viewMode.isGrid ? list.tiles as NSView : list.table)
                spin(0.3)
            }
            list.selectNoItems()
            check(list.selectedRows.isEmpty, "\(at): Deselect All")
            word("cas", "Casa", at)
        }
        let bar = MainMenu.make(install: false)
        func keys(_ action: Selector) -> String? { Shortcuts.commands().first { $0.selector == NSStringFromSelector(action) }?.combo?.label }
        check(keys(#selector(BrowserWindowController.selectNone(_:))) == "⇧⌘A" && keys(#selector(BrowserWindowController.goApplications(_:))) == "⌥⌘A", "⇧⌘A is Deselect All, ⌥⌘A Applications")
        check(keys(#selector(BrowserWindowController.rename(_:))) == "F2", "F2 is Edit › Rename")
        check(!bar.items.isEmpty && Shortcuts.conflicts().isEmpty, "no keys on two commands: \(Shortcuts.conflicts().map(\.label))")
        try? fm.removeItem(at: root)
        if list.selectedURLs.isEmpty { failed += 1; print("FAIL no such part: \(part)") }
        print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
