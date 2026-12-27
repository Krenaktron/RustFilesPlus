import AppKit

/// Krenaktron fork, development aid (RF_THUMBS=1): the thumbnails on screen come first, what was scrolled past does not hold up the next
/// folder, and no tile is left without its picture. RF_THUMBS_HEAVY and RF_THUMBS_LIGHT: two real folders to use (only read) in place of
/// pictures made for the test.
@MainActor
enum ThumbnailTest {
    static func run() {
        setbuf(stdout, nil)
        var failed = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "PASS " : "FAIL ") + what)
            if !ok { failed += 1 }
        }
        func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        @discardableResult func until(_ s: Double, _ ok: () -> Bool) -> Double {
            let from = Date()
            while !ok(), Date().timeIntervalSince(from) < s { spin(0.03) }
            return Date().timeIntervalSince(from)
        }
        let env = ProcessInfo.processInfo.environment, fm = FileManager.default
        let top = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("rf-thumbs-\(getpid())", isDirectory: true)
        func made(_ name: String, count: Int, side: Int) -> URL {
            let dir = top.appendingPathComponent(name, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var bytes = [UInt8](repeating: 0, count: side * side * 4)
            arc4random_buf(&bytes, bytes.count)
            let ctx = CGContext(data: &bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            let first = dir.appendingPathComponent("0000.jpg")
            let to = CGImageDestinationCreateWithURL(first as CFURL, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(to, ctx.makeImage()!, nil)
            CGImageDestinationFinalize(to)
            // (each a file of its own for macOS, which keeps thumbnails by file)
            for i in 1..<count { try? fm.copyItem(at: first, to: dir.appendingPathComponent(String(format: "%04d.jpg", i))) }
            return dir
        }
        let heavy = env["RF_THUMBS_HEAVY"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? made("heavy", count: 900, side: 5000)
        let light = env["RF_THUMBS_LIGHT"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? made("light", count: 40, side: 64)
        let patience = env["RF_THUMBS_HEAVY"] == nil ? 20.0 : 60.0
        let wc = BrowserWindowController(url: heavy)
        wc.window?.setContentSize(NSSize(width: 1100, height: 700))
        wc.window?.orderBack(nil)
        until(10) { (wc.list.folder?.count() ?? 0) > 0 }
        let list = wc.list
        // (a folder may open in the view it was last shown in, a moment later)
        spin(1.5)
        list.setViewMode(.tiles)
        func open(_ dir: URL) {
            wc.navigate(to: dir)
            until(10) { (list.folder?.count() ?? 0) > 0 && list.folder?.childPath(row: 0)?.hasPrefix(dir.path + "/") == true }
            if list.viewMode != .tiles { list.setViewMode(.tiles) }
        }
        func seen() -> [TileItem] {
            list.tiles.visibleItems().compactMap { $0 as? TileItem }.filter { !$0.view.visibleRect.isEmpty && !$0.thumbKey.isEmpty && !URL(fileURLWithPath: $0.path).hasDirectoryPath }
        }
        func pictured() -> Int { seen().count(where: { $0.tile.isThumbnail }) }
        // (in a real folder some files have no picture: answered is enough)
        let real = env["RF_THUMBS_HEAVY"] != nil
        func whole() -> Bool { !seen().isEmpty && seen().allSatisfy { $0.tile.isThumbnail || real && !ThumbnailCache.shared.isWaiting($0.thumbKey) } }
        func scroll(_ part: Double) {
            let clip = list.tiles.enclosingScrollView!.contentView
            clip.scroll(to: NSPoint(x: 0, y: (list.tiles.frame.height - clip.bounds.height) * part))
            list.tiles.enclosingScrollView!.reflectScrolledClipView(clip)
        }
        spin(0.3)
        for step in 1...60 { scroll(Double(step) / 60); spin(0.03) }
        let asked = ThumbnailCache.shared.waiting
        print("scrolled through \(list.folder?.count() ?? 0) files: \(asked) waiting")
        let bottom = until(patience) { whole() }
        check(whole(), String(format: "where the scrolling stopped: %d of %d pictures, %.1f s", pictured(), seen().count, bottom))
        for step in 1...60 { scroll(1 - Double(step) / 60); spin(0.03) }
        let back = until(patience) { whole() }
        check(whole(), String(format: "back at the top: %d of %d pictures, %.1f s", pictured(), seen().count, back))
        for step in 1...30 { scroll(Double(step) / 60); spin(0.03) }
        open(light)
        spin(0.05)
        let first = until(patience) { pictured() > 0 }
        let all = until(patience) { whole() }
        check(first < 2, String(format: "the next folder, first picture: %.2f s", first))
        check(whole(), String(format: "the next folder: %d of %d pictures, %.1f s more", pictured(), seen().count, all))
        let rest = until(patience) { ThumbnailCache.shared.waiting == 0 }
        check(ThumbnailCache.shared.waiting == 0, String(format: "nothing left waiting: %d, %.1f s", ThumbnailCache.shared.waiting, rest))
        // files macOS makes no picture of: a large Photoshop document with only its flattened picture, and a JPEG called HEIC
        let odd = top.appendingPathComponent("odd", isDirectory: true)
        try? fm.createDirectory(at: odd, withIntermediateDirectories: true)
        var psb = Data("8BPS".utf8) + [0, 2, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 40, 0, 0, 0, 60, 0, 8, 0, 3]
        psb += Data(count: 4 + 4 + 8) // no colour table, resources or layers
        psb += [0, 0] + Data(repeating: 255, count: 2400) + Data(count: 4800) // red
        try? psb.write(to: odd.appendingPathComponent("a.psb"))
        try? fm.copyItem(at: made("jpeg", count: 1, side: 64).appendingPathComponent("0000.jpg"), to: odd.appendingPathComponent("b.heic"))
        try? "%!PS-Adobe-3.0 EPSF-3.0".write(to: odd.appendingPathComponent("c.eps"), atomically: false, encoding: .utf8)
        open(odd)
        until(8) { pictured() == 2 && ThumbnailCache.shared.waiting == 0 }
        let with = seen().filter(\.tile.isThumbnail).map { ($0.path as NSString).lastPathComponent }.sorted()
        check(with == ["a.psb", "b.heic"], "pictures inside files: \(with)")
        if let cg = EmbeddedPictures.picture(odd.appendingPathComponent("a.psb"), large: true), let c = NSBitmapImageRep(cgImage: cg).colorAt(x: 30, y: 20) {
            check(cg.width == 60 && cg.height == 40 && c.redComponent > 0.9 && c.greenComponent < 0.1, "the PSB in its own size and colour")
        } else { check(false, "the PSB in its own size and colour") }
        // Auto scroll: a thumbnail of every file that passed
        let pass = made("pass", count: 400, side: 1200)
        open(pass)
        let speed = UserDefaults.standard.object(forKey: "autoScrollSpeed")
        UserDefaults.standard.set(4000.0, forKey: "autoScrollSpeed")
        AutoScroller.shared.start { list.tiles.enclosingScrollView }
        let clip = list.tiles.enclosingScrollView!.contentView
        until(20) { clip.bounds.maxY >= list.tiles.frame.height - 1 }
        AutoScroller.shared.stop()
        if let speed { UserDefaults.standard.set(speed, forKey: "autoScrollSpeed") } else { UserDefaults.standard.removeObject(forKey: "autoScrollSpeed") }
        let left = ThumbnailCache.shared.waiting
        until(40) { ThumbnailCache.shared.waiting == 0 }
        let f = list.folder!, have = (0..<f.count()).count(where: { r in
            guard let e = f.item(row: r), let p = f.childPath(row: r) else { return false }
            return ThumbnailCache.shared.cached(ThumbnailCache.key(p, size: e.size, modifiedMs: e.modifiedMs)) != nil
        })
        check(have == Int(f.count()), "auto scroll: \(have) of \(f.count()) files have their picture (\(left) were waiting when it stopped)")
        try? fm.removeItem(at: top)
        print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
