import AppKit

/// Krenaktron fork, development aid (RF_GHOSTS): tiles left behind in the grid. A scratch folder is listed again and again as
/// files arrive, scrolled, left and come back to; after each step the tiles drawn are compared with the ones the grid knows.
/// RF_GHOSTS names the part, each under a minute, so they run side by side: owner, steps, drag, slow-200, slow-fixed-30, again-row,
/// edge-0, random-7, random-fixed-7 (the number is the seed). RF_GHOST_PICTURES: a folder of .jpg, for real thumbnails.
@MainActor
enum GhostTest {
    /// Tiles on screen that are no item of the folder shown: not at the place the layout gives their item, or two for one item.
    static func strays(_ list: FileListController) -> [TileView] {
        let grid = list.tiles
        func all(_ v: NSView) -> [TileView] { v.subviews.flatMap { ($0 as? TileView).map { [$0] } ?? all($0) } }
        var right: Set<ObjectIdentifier> = []
        for section in 0..<grid.numberOfSections {
            for n in 0..<grid.numberOfItems(inSection: section) {
                let at = IndexPath(item: n, section: section)
                guard let item = grid.item(at: at), let place = grid.layoutAttributesForItem(at: at)?.frame else { continue }
                if abs(item.view.frame.minX - place.minX) < 1, abs(item.view.frame.minY - place.minY) < 1 { right.insert(ObjectIdentifier(item.view)) }
            }
        }
        return all(grid).filter { !$0.isHidden && $0.alphaValue > 0 && !right.contains(ObjectIdentifier($0)) }
    }

    private static func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    static func run() {
        setbuf(stdout, nil)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rf-ghosts-\(UUID().uuidString)")
        let big = root.appendingPathComponent("big"), small = root.appendingPathComponent("small")
        try? fm.createDirectory(at: big, withIntermediateDirectories: true)
        try? fm.createDirectory(at: small.appendingPathComponent("only"), withIntermediateDirectories: true)
        func add(_ n: Int) { try? "x".write(to: big.appendingPathComponent(String(format: "IMG_%04d.txt", n)), atomically: true, encoding: .utf8) }
        for n in 0..<120 { add(n) }
        // pictures, so the thumbnails are made as in a real folder
        for f in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: ProcessInfo.processInfo.environment["RF_GHOST_PICTURES"] ?? "/nonexistent"), includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "jpg" {
            try? fm.copyItem(at: f, to: big.appendingPathComponent(f.lastPathComponent))
        }
        func open(_ u: URL) -> Folder { try! Folder.open(path: u.path, column: .name, ascending: false, foldersFirst: true, showHidden: false) }

        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: ProcessInfo.processInfo.arguments.contains("-tileSize") ? 2250 : 1100, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let list = FileListController()
        window.contentView = list.card
        window.setFrameOrigin(NSPoint(x: 2580, y: 100))
        window.orderBack(nil)
        list.testLayout(.tiles)
        list.show(open(big), at: big, selecting: [])
        spin(0.5)
        var failed = 0, next = 9000
        func step(_ what: String) {
            let n = strays(list).count
            print((n == 0 ? "PASS " : "FAIL ") + what + ": \(n) strays, \(list.tiles.visibleItems().count) known")
            if n > 0 { failed += 1; strays(list).forEach { $0.removeFromSuperview() } }
        }
        func scroll(_ y: CGFloat) {
            let c = list.tileScroll.contentView
            c.scroll(to: NSPoint(x: 0, y: y)); list.tileScroll.reflectScrolledClipView(c)
        }
        /// The mouse wheel, or a trackpad's fingers, over the grid.
        func wheel(_ dy: Int32, smooth: Bool, first: Bool) {
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: smooth ? .pixel : .line, wheelCount: 1, wheel1: smooth ? dy : dy / 30, wheel2: 0, wheel3: 0) else { return }
            if smooth { e.setIntegerValueField(.scrollWheelEventScrollPhase, value: first ? 1 : 2) }
            if let n = NSEvent(cgEvent: e) { list.tileScroll.scrollWheel(with: n) }
        }
        /// A row of tiles on screen dragged and let go: what the grid and the app do to them, without the mouse.
        func drag(moved: Bool, first: Int) {
            let seen = list.tiles.indexPathsForVisibleItems().sorted()
            let some = Set(seen.dropFirst(first * 3).prefix(8))
            guard !some.isEmpty else { return }
            list.tiles.selectionIndexPaths = some
            for i in some { list.tiles.item(at: i)?.view.isHidden = true }
            spin(0.02)
            for i in some { list.tiles.item(at: i)?.view.isHidden = false; list.tiles.item(at: i)?.view.alphaValue = 0.4 }
            spin(0.05)
            list.endTileDrag(some, moved: moved, by: .zero)
        }
        let part = ProcessInfo.processInfo.environment["RF_GHOSTS"] ?? "steps"
        func hidden() -> Int { list.tiles.subviews.filter { $0 is TileView && $0.isHidden }.count }
        if part == "drag" {
            // a drag ends after the folder was scrolled, or listed again as files arrive
            scroll(900); spin(0.2); scroll(0); spin(0.2)
            print("hidden tiles kept by the grid: \(hidden())")
            list.showTilesAfterDrag([IndexPath(item: 0, section: 0)]); spin(0.1); step("drag ended after scrolling")
            for n in 0..<10 { scroll(CGFloat(n * 120)); add(7000 + n); list.show(open(big), at: big, selecting: [], scrollTo: list.scrollY); spin(0.03) }
            spin(0.3); print("hidden tiles kept by the grid: \(hidden())")
            list.showTilesAfterDrag([IndexPath(item: 0, section: 0)]); spin(0.1); step("drag ended after files arrived")
            for (moved, wait) in [(false, 0.0), (false, 0.1), (false, 0.24), (false, 0.27), (false, 0.4), (true, 0.0), (true, 0.5), (true, 0.98), (true, 1.05)] {
                list.show(open(big), at: big, selecting: []); scroll(240); spin(0.3)
                drag(moved: moved, first: 2); spin(wait)
                list.show(open(small), at: small, selecting: []); spin(1.3)
                step("\(moved ? "moved" : "copied"), another folder \(wait) s after the drag")
                list.show(open(big), at: big, selecting: []); scroll(240); spin(0.3)
                drag(moved: moved, first: 2); spin(wait)
                add(8000 + Int(wait * 100) + (moved ? 500 : 0)); list.show(open(big), at: big, selecting: [], scrollTo: list.scrollY); spin(1.3)
                step("\(moved ? "moved" : "copied"), a file arrives \(wait) s after the drag")
            }
            list.show(open(small), at: small, selecting: []); spin(0.3)
            print("hidden tiles kept by the grid: \(hidden())")
            list.showTilesAfterDrag([IndexPath(item: 0, section: 0)]); spin(0.1); step("drag ended in a folder of one item")
        }
        if part.hasPrefix("again") {
            // the folder read again while it is scrolled, as the window does when a file arrives: with the selection kept
            let kind = part.split(separator: "-").last.map(String.init) ?? "none"
            window.makeKeyAndOrderFront(nil)
            for legacy in [false, true] {
                list.tileScroll.scrollerStyle = legacy ? .legacy : .overlay
                for y in [300.0, 520, 1300, 99999] {
                    list.show(open(big), at: big, selecting: []); spin(0.1)
                    scroll(y == 99999 ? list.tiles.frame.height - list.tileScroll.frame.height : y); spin(0.15)
                    let seen = list.tiles.indexPathsForVisibleItems().sorted()
                    let names: [String] = (kind == "none" ? [] : kind == "top" ? Array(seen.prefix(2)) : kind == "row" ? Array(seen.prefix(12)) : Array(seen.suffix(3)))
                        .compactMap { list.folder?.item(row: UInt32($0.item))?.name }
                    list.focus()
                    if !names.isEmpty { list.show(open(big), at: big, selecting: names, scrollTo: list.scrollY); spin(0.1) }
                    for n in 0..<8 {
                        if n % 2 == 0 { add(next + n) }
                        list.show(open(big), at: big, selecting: names, scrollTo: list.scrollY); spin([0, 0.02, 0.1][n % 3])
                    }
                    next += 10; spin(0.3)
                    step("\(kind) selected, \(legacy ? "fixed" : "floating") bar, scrolled \(Int(y)), read again 8 times (\(list.tiles.subviews.count) views)")
                }
            }
        }
        if part == "owner" {
            // what was found in the running app: the item let go, its view left in the grid
            for _ in 0..<5 { autoreleasepool { let i = TileItem(); i.view.frame = NSRect(x: 200, y: 300, width: 164, height: 226); list.tiles.addSubview(i.view) } }
            print("tiles left without an item: \(strays(list).count)")
            spin(0.2); step("a tile goes with its item")
            let before = list.tiles.visibleItems().count
            list.show(open(small), at: small, selecting: []); spin(0.1); list.show(open(big), at: big, selecting: []); spin(0.3)
            print((list.tiles.visibleItems().count == before && before > 5 ? "PASS" : "FAIL") + " the folder's own tiles stay: \(before)")
            // columns: left-aligned, the usual gap, whatever the scroll bar
            for (bar, w) in [(NSScroller.Style.overlay, 1100.0), (.legacy, 1100), (.overlay, 1033), (.legacy, 1033), (.overlay, 871), (.legacy, 871), (.legacy, 640), (.overlay, 640)] {
                window.setContentSize(NSSize(width: w + (list.tileScroll.frame.width < 1600 && window.frame.width > 2000 ? 700 : 0), height: 800))
                list.tileScroll.scrollerStyle = bar; list.scrollBarsChanged(); spin(0.2)
                let xs = (0..<2).compactMap { list.tiles.item(at: IndexPath(item: $0, section: 0))?.view.frame.minX }
                let gap = xs.count == 2 ? xs[1] - xs[0] - ViewMode.tiles.cellSize.width : -1
                print((abs(gap - TileMetrics.gap) < 0.6 ? "PASS" : "FAIL") + " gap between tiles, \(bar == .legacy ? "fixed" : "floating") bar: \(gap), grid \(list.tiles.frame.width), area \(list.tileScroll.frame.width), inset \((list.tiles.collectionViewLayout as? NSCollectionViewFlowLayout)?.sectionInset.right ?? -1), cell \(ViewMode.tiles.cellSize.width), x \(xs)")
                if abs(gap - TileMetrics.gap) >= 0.6 { failed += 1 }
            }
        }
        if part.hasPrefix("slow") {
            // a folder that takes a while (a network share): the old tiles held, "Loading…" with an empty grid, then the list where it
            // was scrolled to; gone back and forward
            let fixed = part.contains("fixed"), wait = Double(part.split(separator: "-").last ?? "") ?? 200
            list.tileScroll.scrollerStyle = fixed ? .legacy : .overlay
            window.makeKeyAndOrderFront(nil)
            func slowly(_ u: URL, _ names: [String], _ y: CGFloat?) {
                list.holdWhileLoading(); spin(0.05)
                list.showLoading(); spin(wait / 1000)
                list.show(open(u), at: u, selecting: names, scrollTo: y); spin(0.15)
            }
            for y in [0.0, 520, 1300, 99999] {
                slowly(big, [], 0)
                scroll(y == 99999 ? list.tiles.frame.height - list.tileScroll.frame.height : y); spin(0.15)
                for n in 0..<4 {
                    let at = list.scrollY, names = n % 2 == 0 ? [] : ["IMG_0050.txt", "IMG_0051.txt"]
                    slowly(small, [], 0)
                    slowly(big, names, at)
                }
                step("slow folder, \(fixed ? "fixed" : "floating") bar, scrolled \(Int(y)), back and forward 4 times (\(list.tiles.subviews.count) views)")
            }
        }
        if part.hasPrefix("edge") {
            // the scroll bar changes kind while a folder is open (a mouse connected or used: macOS does it), at widths where one
            // more column fits only without a fixed bar
            let start = Double(part.split(separator: "-").last ?? "") ?? 0
            var bad: [String] = [], turns = 0, thin = 0
            func x1() -> CGFloat { list.tiles.item(at: IndexPath(item: 1, section: 0))?.view.frame.minX ?? 0 }
            for w in stride(from: 2170.0 + start * 6, to: 2360, by: 24) {
                window.setContentSize(NSSize(width: w, height: 800))
                for y in [0.0, 300, 900] {
                    list.tileScroll.scrollerStyle = .overlay
                    list.show(open(big), at: big, selecting: []); scroll(y); spin(0.1)
                    let before = x1()
                    list.tileScroll.scrollerStyle = .legacy; spin(0.1)
                    if list.tiles.frame.width < list.tileScroll.frame.width - 5 { thin += 1 }
                    scroll(y + 200); spin(0.06); scroll(y); spin(0.06)
                    if before != x1() { turns += 1 }
                    let n1 = strays(list).count
                    list.show(open(small), at: small, selecting: []); spin(0.15)
                    list.tileScroll.scrollerStyle = .overlay; spin(0.1)
                    let n2 = strays(list).count
                    if n1 + n2 > 0 { bad.append("width \(Int(w)), scrolled \(Int(y)): \(n1) in the folder, \(n2) in the next"); strays(list).forEach { $0.removeFromSuperview() } }
                }
            }
            print("narrower with the fixed bar: \(thin) times")
            print("columns made again while open: \(turns) times")
            print((bad.isEmpty ? "PASS" : "FAIL") + " widths at the edge: \(bad.count) left strays"); bad.prefix(6).forEach { print("     " + $0) }
            if !bad.isEmpty { failed += 1 }
        }
        if part == "steps" {
        step("first listing")
        for (i, wait) in [0.0, 0.01, 0.05, 0.3].enumerated() {
            scroll(CGFloat(300 * (i + 1))); spin(0.1)
            for n in 0..<15 { add(1000 + i * 100 + n); list.show(open(big), at: big, selecting: [], scrollTo: list.scrollY); spin(wait) }
            spin(0.4); step("listed again 15 times, \(wait) s apart, scrolled")
        }
        for _ in 0..<6 {
            scroll(500); spin(0.05)
            let y = list.scrollY
            list.show(open(small), at: small, selecting: []); spin(0.05)
            list.show(open(big), at: big, selecting: [], scrollTo: y); spin(0.05)
        }
        spin(0.4); step("back and forward, scrolled")
        scroll(300); spin(0.2)
        list.cutChanged(); list.show(open(small), at: small, selecting: []); spin(0.5); step("tiles redrawn, then another folder at once")
        list.show(open(big), at: big, selecting: []); spin(0.3)
        list.cutChanged(); spin(0.05); list.show(open(small), at: small, selecting: []); spin(0.5); step("tiles redrawn, another folder 0.05 s later")
        list.show(open(big), at: big, selecting: []); spin(0.3)
        for n in 0..<8 { list.cutChanged(); add(3000 + n); list.show(open(big), at: big, selecting: [], scrollTo: list.scrollY); spin(0.03) }
        spin(0.5); step("tiles redrawn while the folder is listed again")
        for w in [900.0, 700, 1000, 1100] { window.setContentSize(NSSize(width: w, height: 800)); list.show(open(big), at: big, selecting: [], scrollTo: list.scrollY); spin(0.03) }
        spin(0.4); step("window resized while listed again")
        for m in [ViewMode.cards, .list, .tiles, .details, .tiles] { list.testLayout(m); list.show(open(big), at: big, selecting: [], scrollTo: 200); spin(0.05) }
        spin(0.4); step("layouts changed")
        }
        // the same, at random: what the app does in any order, from a fixed seed (RF_GHOSTS=random-7, random-fixed-7)
        if part.hasPrefix("random") {
            let legacy = part.contains("fixed")
            list.tileScroll.scrollerStyle = legacy ? .legacy : .overlay
            var seed = UInt64(part.split(separator: "-").last ?? "") ?? 42, trail: [String] = [], found: [String: Int] = [:]
            next = 5000
            func pick(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
            var here = big
            for _ in 0..<350 {
                let what: String
                switch pick(15) {
                case 0: what = "scroll"; scroll(CGFloat(pick(2500)))
                case 1: what = "same folder, new file"; add(next); next += 1; list.show(open(here), at: here, selecting: [], scrollTo: list.scrollY)
                case 2: what = "other folder"; here = here == big ? small : big; list.show(open(here), at: here, selecting: [])
                case 3: what = "other folder, scrolled"; here = here == big ? small : big; list.show(open(here), at: here, selecting: [], scrollTo: CGFloat(pick(2000)))
                case 4: what = "redrawn"; list.cutChanged()
                case 5: what = "width"; window.setContentSize(NSSize(width: (ProcessInfo.processInfo.arguments.contains("-tileSize") ? 1900 : 700) + pick(500), height: 800))
                case 6: what = "loading"; list.holdWhileLoading(); if pick(2) == 0 { list.showLoading() }; list.show(open(here), at: here, selecting: [], scrollTo: list.scrollY)
                case 7: what = "selected"; list.show(open(here), at: here, selecting: [String(format: "IMG_%04d.txt", pick(120))])
                case 8: what = "layout"; list.testLayout([.tiles, .cards, .list, .details][pick(4)]); list.show(open(here), at: here, selecting: [], scrollTo: list.scrollY); list.testLayout(.tiles)
                case 11, 12, 13:
                    what = "wheel"
                    let down = pick(2) == 0
                    for k in 0..<(3 + pick(10)) {
                        wheel(down ? -Int32(40 + pick(260)) : Int32(40 + pick(260)), smooth: pick(2) == 0, first: k == 0)
                        spin(0.008)
                        if pick(6) == 0 { add(next); next += 1; list.show(open(here), at: here, selecting: [], scrollTo: list.scrollY) }
                    }
                case 10: what = "scroll bar"; list.tileScroll.scrollerStyle = list.tileScroll.scrollerStyle == .legacy ? .overlay : .legacy
                case 9:
                    let moved = pick(3) == 0
                    what = moved ? "drag moved" : "drag copied"
                    drag(moved: moved, first: pick(5))
                default: what = "wait"; spin(0.12)
                }
                trail.append(what)
                spin([0, 0, 0.01, 0.04][pick(4)])
                if trail.count % 5 == 0 {
                    spin(0.35)
                    let left = strays(list)
                    if !left.isEmpty {
                        found[trail.suffix(5).joined(separator: " > "), default: 0] += left.count
                        left.forEach { $0.removeFromSuperview() }
                        list.show(open(here), at: here, selecting: []); spin(0.2)
                    }
                }
            }
            let n = found.count
            print((n == 0 ? "PASS " : "FAIL ") + "at random, \(legacy ? "fixed" : "floating") scroll bar: \(n) of 70 rounds left strays")
            found.sorted { $0.value > $1.value }.prefix(8).forEach { print("     \($0.value): \($0.key)") }
            if n > 0 { failed += 1 }
        }
        try? fm.removeItem(at: root)
        print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
