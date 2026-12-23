import AppKit

/// Krenaktron fork: how many items a folder holds (Settings › Files › Show the number of items in
/// folders), counted off the main thread and remembered by folder and modification time. Counts what
/// Finder shows: names starting with a dot are left out.
@MainActor
enum ItemCounts {
    private static var known: [String: (modifiedMs: Int64, count: Int)] = [:]
    private static var asked: Set<String> = []
    nonisolated private static let queue = DispatchQueue(label: "rfp.itemcounts", qos: .utility, attributes: .concurrent)

    static func text(_ n: Int) -> String {
        n == 1 ? String(localized: "1 item") : String(localized: "\(n) items")
    }

    static func cached(_ path: String, modifiedMs: Int64) -> Int? {
        guard let k = known[path], k.modifiedMs == modifiedMs else { return nil }
        return k.count
    }

    static func count(_ path: String, modifiedMs: Int64, done: @escaping (Int) -> Void) {
        let key = "\(path)|\(modifiedMs)"
        guard !asked.contains(key) else { return }
        // in a phone it is the phone that counts, one folder at a time (2026-12-23: counted on this Mac's disk, where a phone is not, every folder said "0 items")
        let phone = Phones.place(of: URL(fileURLWithPath: path, isDirectory: true)).flatMap { p in ArchiveStore.cached(p.archive).map { ($0, p.inner) } }
        asked.insert(key)
        (phone == nil ? queue : Phones.queue).async {
            // on a computer with RustFilesPlus Server it is the server that counts
            let counted = phone.map { $0.0.itemCount(inner: $0.1).map(Int.init) } ?? Int(folderItemCount(path: path))
            guard let n = counted else {
                DispatchQueue.main.async { MainActor.assumeIsolated { _ = asked.remove(key) } }
                return
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    asked.remove(key)
                    known[path] = (modifiedMs, n)
                    done(n)
                }
            }
        }
    }
}
