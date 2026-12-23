import AppKit

/// Krenaktron fork, development aid (RF_PHONE_TEST=1, a core built with RF_CORE_FEATURES=virtual-phone; RF_PHONE_PICTURE=<file.png>: a picture of the window): a folder of this Mac as a
/// phone, browsed and changed in a real window. No phone is needed, and none is touched.
@MainActor
enum PhoneTest {
    static func run() {
        setbuf(stdout, nil)
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("rf-phone-test-\(ProcessInfo.processInfo.processIdentifier)")
        let dev = base.appendingPathComponent("dev"), mac = base.appendingPathComponent("mac")
        for d in ["dev/DCIM/Camera", "dev/Músicas", "mac"] { try? fm.createDirectory(at: base.appendingPathComponent(d), withIntermediateDirectories: true) }
        for (n, t) in [("dev/DCIM/Camera/foto.txt", "foto"), ("dev/Músicas/canção.txt", "la"), ("mac/envio.txt", "oi")] { try? t.write(to: base.appendingPathComponent(n), atomically: true, encoding: .utf8) }
        func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func until(_ s: Double, _ ok: () -> Bool) { let end = Date().addingTimeInterval(s); while !ok(), Date() < end { spin(0.05) } }
        var failed = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "PASS " : "FAIL ") + what)
            if !ok { failed += 1 }
        }
        func find<T: NSView>(_ v: NSView?) -> [T] { v.map { v in ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { find($0) as [T] } } ?? [] }
        // RF_PHONE_TEST=real: the phone on the cable, only read: what each view shows of its storages
        if ProcessInfo.processInfo.environment["RF_PHONE_TEST"] == "real" {
            let wc = BrowserWindowController(url: BrowserTab.homeURL)
            wc.window?.setContentSize(NSSize(width: 1300, height: 800))
            wc.window?.orderBack(nil)
            Phones.shared.start()
            until(5) { !Phones.shared.list.isEmpty }
            guard let p = Phones.shared.list.first else { print("FAIL no phone"); exit(1) }
            // two folders deep, in the tiles, which say how many items each folder holds
            UserDefaults.standard.set(true, forKey: "folderItemCount")
            func open(_ path: String) -> Int {
                let u = URL(fileURLWithPath: path, isDirectory: true)
                wc.navigate(to: u)
                until(10) { wc.list.url?.path == u.path && wc.list.archive != nil && wc.list.folder?.path().hasSuffix((path as NSString).lastPathComponent) == true }
                if wc.list.viewMode != .tiles { wc.list.setViewMode(.tiles) }
                spin(0.25)
                return Int(wc.list.folder?.count() ?? 0)
            }
            func dirs() -> [String] { (0..<(wc.list.folder?.count() ?? 0)).compactMap { r in wc.list.folder?.item(row: r)?.isDir == true ? wc.list.folder?.childPath(row: r) : nil } }
            _ = open(Phones.url(p).path)
            for top in dirs() {
                _ = open(top)
                let inside = dirs()
                print("\((top as NSString).lastPathComponent): \(inside.count) folders")
                var said: [String: Int] = [:]
                for d in inside { ItemCounts.count(d, modifiedMs: -1) { said[d] = $0 } }
                until(20) { said.count == inside.count }
                if let to = ProcessInfo.processInfo.environment["RF_PHONE_PICTURE"], let v = wc.window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    spin(1)
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: to.replacingOccurrences(of: ".png", with: "-\(inside.count).png")))
                }
                // in columns, the folder selected is listed at the right, and the ones above it at the left
                wc.list.setViewMode(.columns)
                spin(0.4)
                for (row, d) in inside.enumerated() {
                    guard let at = (0..<(wc.list.folder?.count() ?? 0)).first(where: { wc.list.folder?.childPath(row: $0) == d }) else { continue }
                    wc.list.table.selectRowIndexes([Int(at)], byExtendingSelection: false)
                    until(8) { wc.list.millerNext.dir?.path == URL(fileURLWithPath: d).path && wc.list.millerNext.folder != nil }
                    let left = wc.list.millerLeft.map(\.count)
                    check(wc.list.millerNext.count == said[d] && left == [0, 2], "columns, \((d as NSString).lastPathComponent): \(wc.list.millerNext.count) at the right, \(left) at the left")
                    _ = row
                }
                for d in inside {
                    let n = open(d)
                    check(said[d] == n && wc.list.tiles.visibleItems().count == min(n, wc.list.tiles.visibleItems().count) && (n == 0) == wc.list.tiles.visibleItems().isEmpty, "\((d as NSString).lastPathComponent): \(n) shown, \(said[d] ?? -1) said")
                }
            }
            print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
            closePhones()
            exit(failed == 0 ? 0 : 1)
        }
        guard tryPhone(name: "Pixel Test", dir: dev.path) else { print("FAIL this core has no pretend phone: RF_CORE_FEATURES=virtual-phone"); exit(1) }

        let wc = BrowserWindowController(url: BrowserTab.homeURL)
        wc.window?.setContentSize(NSSize(width: 1300, height: 800))
        wc.window?.orderBack(nil)
        Phones.shared.start()
        until(5) { Phones.shared.list.contains { $0.name == "Pixel Test" } }
        spin(0.5)
        check(Phones.shared.list.contains { $0.name == "Pixel Test" }, "the phone is found: \(Phones.shared.list.map(\.name))")
        let lists: [SidebarListView] = find(wc.window?.contentView)
        let row = lists.flatMap(\.items).first { $0.kind == .phone && $0.title == "Pixel Test" }
        check(row?.title == "Pixel Test" && row?.icon == "smartphone", "it is in the sidebar, among the drives")
        func names() -> [String] {
            guard let f = wc.list.folder else { return [] }
            return (0..<f.count()).compactMap { f.item(row: $0)?.name.precomposedStringWithCanonicalMapping }
        }
        func select(_ n: String) {
            if wc.list.viewMode != .details { wc.list.setViewMode(.details); spin(0.2) }
            wc.list.table.selectRowIndexes(IndexSet(names().firstIndex(of: n).map { [$0] } ?? []), byExtendingSelection: false)
        }
        func go(_ path: String, _ want: [String], _ what: String) {
            wc.navigate(to: URL(fileURLWithPath: Phones.root + "Pixel Test" + path, isDirectory: true))
            until(5) { names() == want }
            check(names() == want, "\(what): \(names())")
        }
        let top = "/Internal shared storage"
        go("", ["Internal shared storage"], "its storages")
        check(!wc.list.archiveEditable, "which cannot be touched")
        go(top, ["DCIM", "Músicas"], "a storage")
        select("Músicas")
        wc.list.openSelected()
        until(5) { names() == ["canção.txt"] }
        check(names() == ["canção.txt"], "a folder with an accent, opened as with a double click")
        go(top, ["DCIM", "Músicas"], "back to the storage")
        wc.list.setViewMode(.columns)
        spin(0.3)
        wc.list.table.selectRowIndexes([0], byExtendingSelection: false)
        until(5) { wc.list.millerNext.count == 1 }
        check(wc.list.millerNext.count == 1 && wc.list.millerLeft.map(\.count) == [0, 1], "in columns, what is in the folder selected is at its right")
        go(top + "/DCIM/Camera", ["foto.txt"], "a folder")
        if let to = ProcessInfo.processInfo.environment["RF_PHONE_PICTURE"], let v = wc.window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: to))
        }
        // the preview pane, and a search
        wc.list.previewShown = true
        select("foto.txt")
        let boxes: [PreviewViewer] = find(wc.window?.contentView)
        until(5) { boxes.contains { !$0.isHidden } }
        check(boxes.contains { !$0.isHidden }, "the preview pane shows a file of the phone")
        AppSettings.searchScope = .tree
        wc.navigate(to: URL(fileURLWithPath: Phones.root + "Pixel Test", isDirectory: true))
        spin(0.5)
        wc.runSearch("cancao")
        until(5) { names() == ["canção.txt"] }
        check(names() == ["canção.txt"] && wc.list.innerPath(0) == "Internal shared storage/Músicas/canção.txt".decomposedStringWithCanonicalMapping || wc.list.innerPath(0) == "Internal shared storage/Músicas/canção.txt", "a search in the phone finds it: \(names())")
        go(top + "/DCIM/Camera", ["foto.txt"], "back in the folder")
        wc.list.addToArchive([mac.appendingPathComponent("envio.txt")])
        until(5) { names() == ["envio.txt", "foto.txt"] }
        check(names() == ["envio.txt", "foto.txt"] && (try? String(contentsOf: dev.appendingPathComponent("DCIM/Camera/envio.txt"), encoding: .utf8)) == "oi", "a file sent: \(names())")
        wc.list.newFolder()
        until(5) { names().count == 3 }
        check(names().count == 3 && wc.list.folder?.item(row: 0)?.isDir == true, "a new folder: \(names())")
        wc.window?.makeFirstResponder(nil)
        spin(0.3)
        select("foto.txt")
        let out = mac.appendingPathComponent("saida")
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        if let a = wc.list.archive { wc.list.extractArchive(a, to: out, onlySelected: true) }
        until(5) { fm.fileExists(atPath: out.appendingPathComponent("foto.txt").path) }
        check((try? String(contentsOf: out.appendingPathComponent("foto.txt"), encoding: .utf8)) == "foto", "a file copied to a folder of the Mac")
        spin(0.5)
        check(wc.current.lastPathComponent == "saida", "which is then shown")
        wc.navigate(to: URL(fileURLWithPath: Phones.root + "Pixel Test", isDirectory: true))
        spin(0.5)
        wc.goUp(nil, alwaysSelecting: false)
        until(3) { wc.current == BrowserTab.homeURL }
        check(wc.current == BrowserTab.homeURL, "up from the phone goes Home")
        wc.navigate(to: URL(fileURLWithPath: Phones.root + "Other phone", isDirectory: true))
        spin(1)
        check(wc.list.folder == nil && Phones.text(ArchiveError.PhoneGone, "Other phone").contains("Other phone"), "a phone that is not there says so")
        try? fm.removeItem(at: base)
        print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
