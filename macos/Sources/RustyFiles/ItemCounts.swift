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
        asked.insert(key)
        queue.async {
            var n = 0
            if let dir = opendir(path) {
                while let e = readdir(dir) {
                    if e.pointee.d_name.0 != 46 { n += 1 } // 46 = "."
                }
                closedir(dir)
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
