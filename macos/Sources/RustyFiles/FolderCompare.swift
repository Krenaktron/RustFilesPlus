import AppKit

/// Krenaktron fork, development aid (RF_COMPARE_FOLDERS="/Volumes/Data:/Volumes/Archive"): folders of those shares listed by
/// RustFilesPlus Server and by macOS, item by item, each difference printed. RF_COMPARE_COUNT: how many folders of each share
/// (120). Reads only.
@MainActor
enum FolderCompare {
    static func run(_ roots: [String]) {
        setvbuf(stdout, nil, _IONBF, 0)
        let want = ProcessInfo.processInfo.environment["RF_COMPARE_COUNT"].flatMap(Int.init) ?? 120
        // the computers this Mac already has access to, with its own key
        let known = TagColors.knownColors()
        let servers = AppSettings.netServers.compactMap { a in PairingKeychain.load(a).map { (a, NetServer(address: a, pairing: $0)) } }
        let mounted = Mounts.all().compactMap { m in m.smb.map { (host: $0.host.lowercased(), share: $0.share, path: m.path) } }
        Task.detached {
            for (address, s) in servers {
                do {
                    let shares = Set(try s.refresh().volumes.flatMap(\.shares).map { $0.lowercased() })
                    let mine = mounted.filter { $0.host == NetServers.host(of: address) && shares.contains($0.share.lowercased()) }
                    s.setMounts(mounts: Dictionary(mine.map { ($0.share, $0.path) }, uniquingKeysWith: { a, _ in a }))
                } catch { print("FAIL \(NetServers.text(error))") }
            }
            var different = 0
            for root in roots {
                // the folders of the first levels, then some of them spread over all
                var all = [root], at = 0
                while at < all.count, all.count < want * 25 {
                    let dir = all[at]
                    at += 1
                    guard let f = try? Folder.open(path: dir, column: .name, ascending: true, foldersFirst: true, showHidden: true) else { continue }
                    all += (0..<f.count()).compactMap { f.item(row: $0) }.filter { $0.isDir && !$0.link }.map { dir + "/" + $0.name }
                }
                let step = max(1, all.count / want)
                var (n, server, here, items, unlisted) = (0, 0.0, 0.0, UInt64(0), 0)
                var (tagsServer, tagsHere, tagged) = (0.0, 0.0, 0)
                for dir in stride(from: 0, to: all.count, by: step).map({ all[$0] }) {
                    let c = compareFolder(path: dir)
                    n += 1
                    if !c.byServer {
                        unlisted += 1
                        print("NOT BY THE SERVER \(dir) (\(c.items) items)")
                    }
                    (server, here, items) = (server + c.serverMs, here + c.macosMs, items + UInt64(c.items))
                    // the Finder tags too, as dots, and as search results ask for them
                    let u = URL(fileURLWithPath: dir)
                    if c.byServer, c.items <= 400 {
                        let t0 = Date()
                        let a = TagColors.folder(u, known: known)
                        let t1 = Date()
                        let b = TagColors.folderHere(u, known: known)
                        (tagsServer, tagsHere, tagged) = (tagsServer + t1.timeIntervalSince(t0) * 1000, tagsHere + Date().timeIntervalSince(t1) * 1000, tagged + b.count)
                        let many = itemTags(paths: b.keys.map { dir + "/" + $0 })
                        if a != b || many.found.count != b.count || !many.left.isEmpty {
                            different += 1
                            print("TAGS DIFFERENT \(dir): server \(a) / macOS \(b) / one by one \(many.found.count), \(many.left.count) left")
                        }
                    }
                    if !c.differences.isEmpty {
                        different += 1
                        print("DIFFERENT \(dir)")
                        for d in c.differences.prefix(6) { print("    \(d)") }
                    }
                }
                print("\(root): \(n) folders, \(items) items, \(unlisted) not by the server; server \(Int(server)) ms, macOS \(Int(here)) ms; \(tagged) tagged, tags: server \(Int(tagsServer)) ms, macOS \(Int(tagsHere)) ms")
            }
            print(different == 0 ? "ALL THE SAME" : "\(different) DIFFERENT")
            exit(different == 0 ? 0 : 1)
        }
    }
}
