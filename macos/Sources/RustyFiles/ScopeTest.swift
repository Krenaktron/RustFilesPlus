import AppKit

/// Krenaktron fork, development aid (RF_SCOPE=1; RF_SCOPE_MFT=<a disk's MFT file> tries ⚡ too): where the search box looks, this
/// folder or everything, in a real window. RF_SCOPE_PICTURE=<file.png>: a picture of the box in each state.
@MainActor
enum ScopeTest {
    static func run() {
        setbuf(stdout, nil)
        let fm = FileManager.default
        let word = "zqscope\(ProcessInfo.processInfo.processIdentifier)"
        // in the home folder: the temporary one is among what macOS hides
        let base = fm.homeDirectoryForCurrentUser.appendingPathComponent("rf-\(word)-test")
        let inside = base.appendingPathComponent("inside"), outside = base.appendingPathComponent("outside")
        for d in [inside.appendingPathComponent("deeper"), outside] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
        try? "x".write(to: inside.appendingPathComponent("deeper/\(word) in.txt"), atomically: true, encoding: .utf8)
        try? "x".write(to: outside.appendingPathComponent("\(word) out.txt"), atomically: true, encoding: .utf8)
        let kept = (AppSettings.searchScope, AppSettings.instantScope, AppSettings.searchBoxKind)
        // the choice of two of the version before is understood
        let d = UserDefaults.standard
        for k in ["searchScope", "instantScope"] { d.removeObject(forKey: k) }
        let old = (AppSettings.searchScope, AppSettings.instantScope)
        d.set(true, forKey: "searchEverywhere")
        d.set(true, forKey: "instantInFolder")
        let then = (AppSettings.searchScope, AppSettings.instantScope)
        for k in ["searchEverywhere", "instantInFolder"] { d.removeObject(forKey: k) }
        AppSettings.searchScope = .tree
        AppSettings.instantScope = .all
        AppSettings.searchBoxKind = .filter

        func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func until(_ s: Double, _ ok: () -> Bool) { let end = Date().addingTimeInterval(s); while !ok(), Date() < end { spin(0.05) } }
        var failed = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "PASS " : "FAIL ") + what)
            if !ok { failed += 1 }
        }
        let wc = BrowserWindowController(url: inside)
        wc.window?.setContentSize(NSSize(width: 1300, height: 700))
        wc.window?.orderBack(nil)
        spin(1)
        func find<T: NSView>(_ v: NSView?) -> T? { v.flatMap { v in (v as? T) ?? v.subviews.lazy.compactMap { find($0) }.first } }
        guard let omni: OmnibarView = find(wc.window?.contentView) else { print("FAIL no search box"); exit(1) }
        var shots = 0
        func picture() {
            guard let to = ProcessInfo.processInfo.environment["RF_SCOPE_PICTURE"], let rep = omni.bitmapImageRepForCachingDisplay(in: omni.bounds) else { return }
            omni.layoutSubtreeIfNeeded()
            omni.cacheDisplay(in: omni.bounds, to: rep)
            shots += 1
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: to.replacingOccurrences(of: ".png", with: "-\(shots).png")))
        }
        func names() -> [String] {
            guard let f = wc.list.folder else { return [] }
            return (0..<f.count()).compactMap { f.item(row: $0)?.name }.filter { $0.contains(word) }.sorted()
        }
        func scope(_ s: SearchScope) { AppSettings.searchScope = s; omni.onScope?(false) }
        check(old == (.tree, .all) && then == (.all, .tree), "the choices made before are kept")

        picture()
        check(omni.scopeButton.icon == "folders" && !omni.scopeButton.isHidden, "the magnifier looks in this folder at first")
        wc.runSearch(word + " txt")
        until(5) { names().count == 1 }
        spin(0.6)
        check(names() == ["\(word) in.txt"], "this folder: only what is in it, \(names())")
        scope(.folder)
        until(3) { names().isEmpty }
        spin(0.6)
        check(names().isEmpty && omni.scopeButton.icon == "folder", "only this folder: the one in a subfolder is not there, \(names())")
        scope(.all)
        let t0 = Date()
        until(40) { names().count == 2 }
        print("     everywhere: both found after \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        spin(1)
        check(names() == ["\(word) in.txt", "\(word) out.txt"], "everywhere: the other folder's too, each once, \(names())")
        check(omni.scopeButton.icon == "monitor", "the button shows it")
        picture()
        scope(.tree)
        until(5) { names().count == 1 }
        spin(0.6)
        check(names() == ["\(word) in.txt"], "back to this folder: the one the search was asked from")
        wc.goUp(nil, alwaysSelecting: false)
        until(3) { wc.current == inside }
        check(wc.current.path == inside.path, "up goes to the folder searched")

        omni.begin(.instant)
        AppSettings.instantScope = .tree
        spin(0.1)
        picture()
        check(omni.scopeButton.icon == "folders" && !omni.disksButton.isHidden, "⚡ in this folder: its button, and the disks still at hand")
        check(omni.instantHint?().contains("inside") == true, "the box says so: \(omni.instantHint?() ?? "-")")
        omni.end()
        if let mft = ProcessInfo.processInfo.environment["RF_SCOPE_MFT"], let ix = try? NtfsIndex.fromMftFile(mount: "/Volumes/TEST", path: mft) {
            func total(_ root: String?) -> [String] {
                let f = ntfsSearch(indexes: [ix], servers: [], query: ".psd", under: root, subfolders: true, label: "x", column: .name, ascending: true, foldersFirst: true, showHidden: false, excluded: [])
                return (0..<f.count()).compactMap { f.childPath(row: $0) }
            }
            let all = total(nil)
            let one = all.lazy.compactMap { p -> String? in let c = p.split(separator: "/"); return c.count > 4 ? "/" + c.prefix(3).joined(separator: "/") : nil }.first ?? ""
            let some = total(one)
            let straight = ntfsSearch(indexes: [ix], servers: [], query: "*", under: one, subfolders: false, label: "x", column: .name, ascending: true, foldersFirst: true, showHidden: false, excluded: [])
            let below = (0..<straight.count()).compactMap { straight.childPath(row: $0) }
            check(!below.isEmpty && below.allSatisfy { ($0 as NSString).deletingLastPathComponent == one }, "⚡ in only one folder: \(below.count) items, all straight in it")
            check(!some.isEmpty && some.count < all.count && some.count == all.filter { $0.hasPrefix(one + "/") }.count, "⚡ in one folder: \(some.count) of \(all.count)")
        }
        (AppSettings.searchScope, AppSettings.instantScope, AppSettings.searchBoxKind) = kept
        try? fm.removeItem(at: base)
        print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
