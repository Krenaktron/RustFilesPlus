import AppKit

/// Krenaktron fork, development aid (RF_COLUMNS=1): in Columns a new folder and a paste go to the column clicked. In a scratch folder;
/// what is on the clipboard is replaced.
@MainActor
enum ColumnsTest {
    static func run() {
        setbuf(stdout, nil)
        var failed = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "PASS " : "FAIL ") + what)
            if !ok { failed += 1 }
        }
        func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func until(_ s: Double, _ ok: () -> Bool) { let end = Date().addingTimeInterval(s); while !ok(), Date() < end { spin(0.03) } }
        let fm = FileManager.default, env = ProcessInfo.processInfo.environment
        let top = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("rf-columns-\(getpid())", isDirectory: true).standardizedFileURL
        let m = top.appendingPathComponent("M", isDirectory: true), x = m.appendingPathComponent("X", isDirectory: true)
        func reset() {
            try? fm.removeItem(at: top)
            for d in ["M/A", "M/X/In", "M/Z", "Other"] { try? fm.createDirectory(at: top.appendingPathComponent(d), withIntermediateDirectories: true) }
            try? "x".write(to: x.appendingPathComponent("x.txt"), atomically: false, encoding: .utf8)
            try? "f".write(to: m.appendingPathComponent("file.txt"), atomically: false, encoding: .utf8)
        }
        func names(_ d: URL) -> Set<String> { Set((try? fm.contentsOfDirectory(atPath: d.path)) ?? []) }
        reset()
        let was = UserDefaults.standard.object(forKey: "selectionMode")
        for windows in [false, true] {
            UserDefaults.standard.set(windows ? "windows" : "mac", forKey: "selectionMode")
            reset()
            let wc = BrowserWindowController(url: m)
            let w = wc.window!
            w.setContentSize(NSSize(width: 1500, height: 700))
            w.orderBack(nil)
            let list = wc.list
            until(5) { list.url == m }
            list.setViewMode(.columns)
            spin(0.4)
            /// A real press and release at a point of a view.
            func click(_ v: NSView, _ p: NSPoint) {
                let at = v.convert(p, to: nil)
                func event(_ t: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                       eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                guard let hit = w.contentView?.superview?.hitTest(w.contentView!.superview!.convert(at, from: nil)) ?? w.contentView?.hitTest(at) else { return print("  nothing under \(at)") }
                if env["RF_COLUMNS"] == "2" { print("  click at \(at) on \(type(of: hit))") }
                w.postEvent(event(.leftMouseUp), atStart: false)
                hit.mouseDown(with: event(.leftMouseDown))
                if let up = w.nextEvent(matching: .leftMouseUp, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) { hit.mouseUp(with: up) }
                spin(0.7) // (two clicks are not a double click)
            }
            func row(_ name: String) {
                // (AppKit's own part of a click on a row needs the app in front: what it does is done here)
                let i = Int(list.folder!.rowOf(name: name)!)
                list.table.selectRowIndexes([i], byExtendingSelection: false)
                list.pickColumn()
                spin(0.3)
            }
            func empty(_ c: MillerColumn) { click(c.documentView!, NSPoint(x: 100, y: 400)) }
            func home() {
                list.table.window?.endEditing(for: nil)
                reset()
                wc.navigate(to: top.appendingPathComponent("Other"))
                until(4) { list.url?.lastPathComponent == "Other" }
                wc.navigate(to: m)
                until(4) { list.url == m && (list.folder?.count() ?? 0) == 4 }
                spin(0.3)
            }
            let mode = windows ? "Windows" : "Mac"
            func text() {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("words", forType: .string)
            }

            home()
            check(list.workURL == m && !list.millerTarget.isHidden, "\(mode): a folder just opened: here")
            row("X")
            check(list.workURL == x && list.url == m, "\(mode): a folder clicked: into it, its contents at the right")
            check(list.millerTarget.frame.minX == list.millerNext.frame.minX, "\(mode): and the line is over that column")
            list.newFolder()
            var editing = false
            until(4) { editing = editing || list.isRenaming; return list.url == x && editing }
            spin(1.5)
            editing = list.isRenaming
            check(names(x).count == 3 && names(m).count == 4, "\(mode): new folder is in the folder clicked: \(names(x).sorted())")
            check(list.url == x && list.selectedNames.count == 1 && editing, "\(mode): shown there, its name being edited: \(list.selectedNames)")

            home()
            list.newFolder()
            var edited = false
            until(3) { edited = edited || list.isRenaming; return edited }
            spin(1.5)
            edited = list.isRenaming
            check(names(m).count == 5 && list.url == m && edited, "\(mode): with nothing clicked, new folder is in the open one; its name being edited: \(edited)")

            home()
            row("X")
            text()
            list.pasteItems()
            until(4) { list.url == x }
            spin(0.3)
            check(names(x).count == 3 && names(m).count == 4, "\(mode): text pasted into the folder clicked: \(names(x).sorted())")

            home()
            row("X")
            Clipboard.put([m.appendingPathComponent("file.txt")], cut: false)
            list.pasteItems()
            until(4) { list.url == x && names(x).contains("file.txt") }
            spin(0.3)
            check(names(x).contains("file.txt") && names(m).count == 4 && list.selectedNames == ["file.txt"], "\(mode): a file pasted into the folder clicked, and selected")

            home()
            row("X")
            Clipboard.put([x], cut: false)
            list.pasteItems()
            until(4) { names(m).count == 5 }
            check(names(m).count == 5 && names(x).count == 2, "\(mode): a folder copied and pasted while selected: beside itself: \(names(m).sorted())")

            home()
            row("X")
            try? "n".write(to: m.appendingPathComponent("new.txt"), atomically: false, encoding: .utf8)
            until(4) { list.folder?.count() == 5 }
            spin(0.5)
            check(list.workURL == x && list.selectedNames == ["X"], "\(mode): the folder is listed again meanwhile: still the one clicked")
            row("file.txt")
            check(list.workURL == m, "\(mode): a file clicked: its own folder")
            row("X")
            click(list.table, NSPoint(x: 120, y: 300))
            check(list.workURL == m && list.selectedRows.isEmpty && list.url == m, "\(mode): the empty part of the open column: that column")

            home()
            row("X")
            until(3) { list.millerNext.count == 2 }
            empty(list.millerNext)
            until(3) { list.url == x }
            check(list.url == x && list.selectedRows.isEmpty && list.workURL == x, "\(mode): the empty part of the right column: that folder, nothing selected")
            text()
            list.pasteItems()
            until(4) { names(x).count == 3 }
            check(names(x).count == 3 && names(m).count == 4, "\(mode): and a paste goes there")

            home()
            row("Z")
            empty(list.millerNext)
            until(3) { list.url?.lastPathComponent == "Z" }
            check(list.workURL?.lastPathComponent == "Z", "\(mode): an empty folder's column (“Empty”) too")

            home()
            let left = list.millerLeft[1]
            check(left.dir == top, "\(mode): the parent at the left")
            empty(left)
            until(3) { list.url == top }
            spin(0.2)
            check(list.url == top && list.workURL == top, "\(mode): the empty part of a left column: that folder")

            // opened from a side column: its first row is marked by the app, not chosen
            home()
            row("X")
            until(3) { list.millerNext.count == 2 }
            click(list.millerNext.documentView!, NSPoint(x: 60, y: 4 + ColumnMetrics.rowH / 2))
            until(3) { list.url?.lastPathComponent == "In" }
            check(list.url?.lastPathComponent == "In" && list.workURL == list.url, "\(mode): a folder clicked at the right: it is the one worked in")
            click(list.millerLeft[0].documentView!, NSPoint(x: 60, y: 400))
            until(3) { list.url == m }
            wc.navigateTakingKeyboard(to: top, markFirst: true)
            until(3) { list.url == top }
            spin(0.3)
            check(list.selectedNames == ["M"] && list.workURL == top, "\(mode): the first row marked by the app is not where things go")
            row("M")
            check(list.workURL == m, "\(mode): until it is clicked")

            // the other views are as before
            home()
            for v in [ViewMode.details, .tiles, .cards, .list] {
                list.setViewMode(v)
                spin(0.2)
                list.selectNamesForTest(["X"])
                check(list.workURL == m && list.millerTarget.isHidden, "\(mode), \(v): here, whatever is selected")
            }
            list.setViewMode(.columns)
            w.close()
            spin(0.2)
        }
        if let was { UserDefaults.standard.set(was, forKey: "selectionMode") } else { UserDefaults.standard.removeObject(forKey: "selectionMode") }
        try? fm.removeItem(at: top)
        print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
