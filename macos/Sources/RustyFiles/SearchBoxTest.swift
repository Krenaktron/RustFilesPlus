import AppKit

/// Krenaktron fork, development aid (RF_BOX=1): the search box in a real window: × leaves the search, and the text typed goes along from
/// one search to the other.
@MainActor
enum SearchBoxTest {
    static func run() {
        setbuf(stdout, nil)
        let fm = FileManager.default
        let base = URL(fileURLWithPath: "/Users/Shared/rfp-box-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? fm.createDirectory(at: base.appendingPathComponent("deeper"), withIntermediateDirectories: true)
        for n in ["apple.txt", "banana.txt", "deeper/apple pie.txt"] { try? "x".write(to: base.appendingPathComponent(n), atomically: true, encoding: .utf8) }
        let kept = (AppSettings.searchBoxKind, AppSettings.searchBoxAlwaysOpen, AppSettings.instantLive)

        func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func until(_ s: Double, _ ok: () -> Bool) { let end = Date().addingTimeInterval(s); while !ok(), Date() < end { spin(0.05) } }
        var failed = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "PASS " : "FAIL ") + what)
            if !ok { failed += 1 }
        }
        func find<T: NSView>(_ v: NSView?) -> T? { v.flatMap { v in (v as? T) ?? v.subviews.lazy.compactMap { find($0) }.first } }

        for (open, live) in [(true, false), (false, false), (true, true)] {
            AppSettings.searchBoxAlwaysOpen = open
            AppSettings.instantLive = live
            AppSettings.searchBoxKind = .filter
            print("— box always open: \(open), search as you type: \(live)")
            let wc = BrowserWindowController(url: base)
            wc.window?.setContentSize(NSSize(width: 1300, height: 700))
            wc.window?.orderBack(nil)
            func names() -> [String] {
                guard let f = wc.list.folder else { return [] }
                return (0..<f.count()).compactMap { f.item(row: $0)?.name }.sorted()
            }
            until(4) { names().count == 3 }
            guard let o: OmnibarView = find(wc.window?.contentView) else { print("FAIL no search box"); exit(1) }
            func press(_ b: IconButton) { b.action?(b); spin(0.1) }
            func type(_ s: String) {
                o.field.stringValue = s
                o.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: o.field))
            }
            var text: String { o.field.stringValue }
            let all = names()

            press(o.searchButton)
            type("apple")
            press(o.instantButton)
            check(o.mode == .instant && text == "apple", "magnifier to ⚡ keeps the text: “\(text)”")
            press(o.searchButton)
            check(o.mode == .filter && text == "apple", "⚡ to magnifier keeps the text: “\(text)”")
            type("")
            check(o.clearButton.isHidden, "nothing typed, no results: no ×")
            type("apple")
            o.goButton.action?()
            until(4) { names() == ["apple pie.txt", "apple.txt"] }
            spin(0.5)
            check(names() == ["apple pie.txt", "apple.txt"], "the magnifier's results: \(names())")
            check(text == "apple", "the box shows the search whose results are on screen: “\(text)”")
            if !open { press(o.searchButton) }
            check(!o.clearButton.isHidden, "× is there with results shown")
            press(o.instantButton)
            check(text == "apple", "from the results to ⚡, the text goes along: “\(text)”")
            o.goButton.action?()
            until(3) { wc.current.absoluteString.contains("instant") }
            spin(0.4)
            check(wc.current.absoluteString.contains("instant") && text == "apple", "⚡ searched it")
            press(o.clearButton)
            until(3) { names() == all }
            spin(0.3)
            check(wc.current.path == base.path && names() == all, "× goes back to the folder, past both searches: \(names())")
            check(text.isEmpty && o.clearButton.isHidden && o.mode == .breadcrumb, "the box is empty and at rest")
            check(wc.list.filter.isEmpty, "nothing is filtered")
            wc.goForward(nil)
            until(3) { names() == ["apple pie.txt", "apple.txt"] }
            check(names() == ["apple pie.txt", "apple.txt"] && text == "apple", "Forward shows the results again")
            wc.goBack(nil)
            until(3) { names() == all }
            check(text.isEmpty, "Back leaves the box empty too")
            // typed but not searched: only cleared
            press(o.searchButton)
            type("ban")
            press(o.clearButton)
            spin(0.3)
            check(text.isEmpty && o.mode == .filter && wc.current.path == base.path && names() == all, "× on a text not searched only clears it")
            o.end()
            wc.window?.close()
            // a tab that began on results
            let w2 = BrowserWindowController(url: BrowserTab.searchURL(root: base, query: "apple"))
            w2.window?.orderBack(nil)
            spin(1)
            if let o2: OmnibarView = find(w2.window?.contentView) {
                o2.clearButton.action?(o2.clearButton)
                until(3) { w2.current.path == base.path }
                check(w2.current.path == base.path, "a window opened on results: × shows the folder searched")
            }
            w2.window?.close()
        }
        (AppSettings.searchBoxKind, AppSettings.searchBoxAlwaysOpen, AppSettings.instantLive) = kept
        try? fm.removeItem(at: base)
        print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
