import AppKit

/// Krenaktron fork, development aid (RF_CUT=1): files cut here keep their selection and are shown as cut until another program copies or
/// moves them somewhere. In a scratch folder; what is on the clipboard is replaced.
@MainActor
enum CutTest {
    static func run() {
        setbuf(stdout, nil)
        var failed = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "PASS " : "FAIL ") + what)
            if !ok { failed += 1 }
        }
        func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func until(_ s: Double, _ ok: () -> Bool) { let end = Date().addingTimeInterval(s); while !ok(), Date() < end { spin(0.05) } }
        func other(_ tool: String, _ args: [String]) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            try? p.run()
            p.waitUntilExit()
        }
        let fm = FileManager.default
        let top = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("rf-cut-\(getpid())", isDirectory: true)
        let from = top.appendingPathComponent("from", isDirectory: true), to = top.appendingPathComponent("to", isDirectory: true)
        try? fm.createDirectory(at: from, withIntermediateDirectories: true)
        let names = ["Ana.txt", "Coração.txt", "Zebra.txt", "fica.txt"], cut = Array(names.prefix(3))
        for n in names { try? "x".write(to: from.appendingPathComponent(n), atomically: false, encoding: .utf8) }
        let wc = BrowserWindowController(url: from)
        wc.window?.setContentSize(NSSize(width: 1100, height: 700))
        wc.window?.orderBack(nil)
        until(5) { wc.list.folder?.count() == 4 }
        let list = wc.list
        let plain = { (s: [String]) in s.map(\.precomposedStringWithCanonicalMapping).sorted() }
        let paths = cut.map { from.appendingPathComponent($0) }
        for mode in [ViewMode.tiles, .cards, .list, .details, .columns] {
            list.testLayout(mode)
            let f = try! Folder.open(path: from.path, column: .name, ascending: true, foldersFirst: true, showHidden: false)
            list.show(f, at: from, selecting: list.selectedNames)
            spin(0.2)
            list.show(f, at: from, selecting: (0..<f.count()).compactMap { f.item(row: $0)?.name }.filter { plain(cut).contains($0.precomposedStringWithCanonicalMapping) })
            spin(0.2)
            func dim() -> Int { (0..<(list.folder?.count() ?? 0)).filter { r in list.folder?.item(row: r).map { list.faded($0, row: Int(r)) } ?? false }.count }
            func drawn() -> Int { list.tiles.visibleItems().filter { $0.view.alphaValue < 0.9 }.count }
            Clipboard.put(list.selectedURLs, cut: true)
            spin(0.3)
            check(plain(list.selectedNames) == plain(cut), "\(mode): cut, and still selected: \(list.selectedNames)")
            check(dim() == 3 && (!mode.isGrid || drawn() == 3), "\(mode): the three are shown as cut")
            spin(1.5)
            check(Clipboard.cutPaths.count == 3, "\(mode): and stay so while nothing is pasted")
            try? fm.createDirectory(at: to, withIntermediateDirectories: true)
            other("/bin/cp", paths.map(\.path) + [to.path])
            until(8) { Clipboard.cutPaths.isEmpty }
            spin(0.3)
            check(Clipboard.cutPaths.isEmpty && dim() == 0 && drawn() == 0 && list.folder?.count() == 4, "\(mode): copied by another program, no longer shown as cut")
            check(plain(list.selectedNames) == plain(cut), "\(mode): and still selected")
            try? fm.removeItem(at: to)
        }
        try? fm.createDirectory(at: to, withIntermediateDirectories: true)
        Clipboard.put(paths, cut: true)
        spin(0.5)
        other("/bin/mv", paths.map(\.path) + [to.path])
        until(8) { Clipboard.cutPaths.isEmpty && list.folder?.count() == 1 }
        check(Clipboard.cutPaths.isEmpty && list.folder?.count() == 1, "moved by another program: gone from the folder")
        try? fm.removeItem(at: top)
        print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
