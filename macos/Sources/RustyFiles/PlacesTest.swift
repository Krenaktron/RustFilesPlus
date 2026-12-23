import AppKit

/// Krenaktron fork, development aid (RF_PLACES=1; RF_PLACES_PICTURE=<file.png>: a picture of the sidebar): the Finder's places: Recents, the Trash always in sight and
/// the disks' own, the tags the files have. Nothing is emptied or sent.
@MainActor
enum PlacesTest {
    static func run() {
        setbuf(stdout, nil)
        var failed = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "PASS " : "FAIL ") + what)
            if !ok { failed += 1 }
        }
        func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func until(_ s: Double, _ ok: () -> Bool) { let end = Date().addingTimeInterval(s); while !ok(), Date() < end { spin(0.05) } }
        func find<T: NSView>(_ v: NSView?) -> [T] { v.map { v in ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { find($0) as [T] } } ?? [] }

        let text = """
            /Users/me/Documents/old.txt   kMDItemLastUsedDate = 2026-01-02 10:00:00 +0000
            /Users/me/Library/Caches/x.txt   kMDItemLastUsedDate = 2026-12-23 10:00:00 +0000
            /Users/me/Library/Mobile Documents/com~apple~CloudDocs/a = b.pdf   kMDItemLastUsedDate = 2026-12-22 10:00:00 +0000
            /Users/me/Desktop/never.txt   kMDItemLastUsedDate = (null)
            """
        check(SmartFolder.parseRecents(text, home: "/Users/me").map { ($0.path as NSString).lastPathComponent } == ["a = b.pdf", "old.txt"], "Recents: the last opened first, without the Library")
        typealias Tag = TagStore.Tag
        let mac = [Tag(name: "Gray", color: 1), Tag(name: "Green", color: 2), Tag(name: "Blue", color: 4)]
        let used = [Tag(name: "Azul", color: 4), Tag(name: "Verde", color: 2), Tag(name: "Clientes", color: 0), Tag(name: "Mar", color: 4)]
        check(TagStore.merge(mac, used, own: false).map(\.name) == ["Gray", "Verde", "Azul", "Clientes", "Mar"], "tags: the names the files have")
        check(TagStore.merge(mac, used, own: true).map(\.name) == ["Gray", "Green", "Blue", "Azul", "Verde", "Clientes", "Mar"], "tags: a list of one's own stays, with the ones in use after it")
        check(TagStore.merge(mac, [Tag(name: "Green", color: 2), Tag(name: "Verde", color: 2)], own: false).map(\.name) == ["Gray", "Green", "Blue", "Verde"], "tags: a name in use is not taken away")
        check(TrashBin.disk(of: URL(fileURLWithPath: "/Volumes/Data/.Trashes/501")) == "Data" && TrashBin.disk(of: TrashBin.url) == nil, "a disk's Trash is known by its place")
        check(TrashBin.contains(TrashBin.url) && !TrashBin.contains(URL(fileURLWithPath: "/Volumes/Data/x")), "what is in a Trash")
        check(Shortcuts.conflicts().isEmpty, "no keys on two commands: \(Shortcuts.conflicts().map(\.label))")

        let t0 = Date()
        TagStore.lookForUsed(now: true)
        let wc = BrowserWindowController(url: FileManager.default.homeDirectoryForCurrentUser)
        wc.window?.setContentSize(NSSize(width: 1300, height: 800))
        wc.window?.orderBack(nil)
        spin(2)
        print("     tags: \(TagStore.all.map(\.name)) (\(String(format: "%.1f", Date().timeIntervalSince(t0))) s)")
        let lists: [SidebarListView] = find(wc.window?.contentView)
        guard let top = lists.first(where: { $0.items.first?.kind == .home }), let bottom = lists.first(where: { $0.items.last?.kind == .settings }) else { print("FAIL no sidebar"); exit(1) }
        check(top.items.prefix(3).map(\.kind) == [.home, .recents, .airdrop] && !top.items.contains { $0.kind == .trash }, "Home, Recents and AirDrop come first")
        check(bottom.items.map(\.kind) == [.trash, .settings] && bottom.visibleRect.height >= bottom.contentHeight - 1 && !bottom.isHiddenOrHasHiddenAncestor, "the Trash is over Settings, in sight without scrolling")
        if let to = ProcessInfo.processInfo.environment["RF_PLACES_PICTURE"], let v = bottom.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: to))
        }
        let before = (wc.list.sortKey, wc.list.ascending)
        wc.goRecents(nil)
        until(20) { SmartFolder.isRecents(wc.list.url) }
        spin(0.5)
        let f = wc.list.folder
        let shown = (0..<(f?.count() ?? 0)).compactMap { f?.childPath(row: $0) }
        let dates = shown.compactMap { SmartFolder.openedAt[$0] }
        check(!shown.isEmpty && dates.count == shown.count && dates == dates.sorted(by: >), "Recents: \(shown.count) documents, the last opened first")
        check(wc.list.sortKey == .opened, "sorted by Last opened")
        wc.goUp(nil, alwaysSelecting: false)
        until(3) { wc.current == BrowserTab.homeURL }
        check(wc.current == BrowserTab.homeURL, "up goes Home")
        wc.goDocuments(nil)
        until(5) { wc.list.url?.lastPathComponent == "Documents" }
        check(wc.list.sortKey == before.0 && wc.list.ascending == before.1, "a folder after it has its own order back")
        wc.goTrash(nil)
        until(5) { TrashBin.isTrash(wc.list.url) }
        check(TrashBin.isTrash(wc.list.url) && wc.list.commandBar.trashMode, "the Trash opens, with its command to empty it")
        print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
