import AppKit

/// Krenaktron fork (owner's report, 2026-12-23): files on a Windows computer that macOS lists but cannot open. Their names are kept on the
/// disk with an accent apart from its letter (copied there from an old Mac); macOS asks the share for the accent with its letter, and
/// Windows says there is no such file. RustFilesPlus Server sends them, for the thumbnail and the preview pane only: the copies here are
/// for looking at, and nothing done to them reaches the originals.
@MainActor
enum ApartFiles {
    /// The largest file fetched: as for a phone's.
    nonisolated static let limit: UInt64 = 100 << 20
    nonisolated private static let copies: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rustyfiles-apart", isDirectory: true)
        // (what the last run fetched)
        try? FileManager.default.removeItem(at: dir)
        return dir
    }()
    /// One after the other: they share a connection, and a folder of them must not keep the disk busy with many at once.
    nonisolated private static let queue = DispatchQueue(label: "rf.apart", qos: .userInitiated)
    private static var fetched: [(path: String, file: URL, size: UInt64)] = []
    private static var waiting: [String: [(URL?) -> Void]] = [:]

    /// Whether the file may be one of these, from its path alone.
    nonisolated static func may(_ path: String) -> Bool { path.hasPrefix("/Volumes/") && !path.utf8.allSatisfy { $0 < 128 } }

    /// A copy of the file at `path` on this Mac; nil when macOS opens the file itself, or no server sends it. The last copies are kept,
    /// half a gigabyte at most.
    static func copy(_ path: String, done: @escaping (URL?) -> Void) {
        guard may(path) else { return done(nil) }
        if let f = fetched.first(where: { $0.path == path }), FileManager.default.fileExists(atPath: f.file.path) { return done(f.file) }
        if waiting[path] != nil {
            waiting[path]?.append(done)
            return
        }
        waiting[path] = [done]
        queue.async {
            let dir = copies.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let file = dir.appendingPathComponent((path as NSString).lastPathComponent)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let ok = fetchApart(path: path, dest: file.path, max: limit)
            if !ok { try? FileManager.default.removeItem(at: dir) }
            let size = ok ? (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0 : 0
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if ok {
                        fetched.append((path, file, UInt64(size)))
                        while fetched.count > 1, fetched.reduce(0, { $0 + $1.size }) > 512 << 20 {
                            try? FileManager.default.removeItem(at: fetched.removeFirst().file.deletingLastPathComponent())
                        }
                    }
                    for w in waiting.removeValue(forKey: path) ?? [] { w(ok ? file : nil) }
                }
            }
        }
    }

    /// Forgets the copies of a folder's files (they changed, or are asked for anew).
    static func forget(under prefix: String) {
        for f in fetched where f.path.hasPrefix(prefix) { try? FileManager.default.removeItem(at: f.file.deletingLastPathComponent()) }
        fetched.removeAll { $0.path.hasPrefix(prefix) }
    }
}
