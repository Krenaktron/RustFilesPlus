// Krenaktron fork (owner's report, 2026-12-19: the wait cursor when a computer's shares are connected): the mounted disks and
// shares as the system already knows them. FileManager's volume list asks every network share for its figures each time, and
// the window waits for the computer at the other end (0.4 s a time with ten shares and an idle PC; much more with a busy one),
// several times for each share connected. The kernel's own list has the same names, addresses and free space and waits for nobody.

import Foundation

enum Mounts {
    struct Mount: Sendable {
        let path: String
        /// "apfs", "ntfs", "smbfs"…
        let type: String
        /// "/dev/disk4s2", "//user@host/share".
        let from: String
        let isLocal: Bool
        /// Shown to the user (not the Mac's own volumes, not the folders macOS connects by itself inside a share).
        let browsable: Bool
        let total: UInt64
        let free: UInt64

        var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
        /// On another computer: nothing may be asked of it on the window's thread.
        var isNetwork: Bool { !isLocal && ["smbfs", "nfs", "afpfs", "webdav"].contains(type) }

        /// An SMB share's computer and name ("192.168.1.20", "Data"); a folder connected inside one, "Data/Projects".
        var smb: (host: String, share: String)? {
            guard type == "smbfs", let c = URLComponents(string: "smb:" + from), let host = c.host else { return nil }
            let share = c.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return share.isEmpty ? nil : (host, share)
        }
    }

    /// What is mounted now, in the order it was mounted.
    static func all() -> [Mount] {
        var list: [statfs] = []
        var n = getfsstat(nil, 0, MNT_NOWAIT)
        while n > 0 {
            // room for a few mounted in between; a full buffer may have left some out
            list = Array(repeating: statfs(), count: Int(n) + 8)
            let got = getfsstat(&list, Int32(MemoryLayout<statfs>.stride * list.count), MNT_NOWAIT)
            guard got >= 0 else { return [] }
            if Int(got) < list.count {
                list.removeLast(list.count - Int(got))
                break
            }
            n = got
        }
        func text<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        let now = list.map { f in
            Mount(path: text(f.f_mntonname), type: text(f.f_fstypename), from: text(f.f_mntfromname),
                  isLocal: f.f_flags & UInt32(MNT_LOCAL) != 0, browsable: f.f_flags & UInt32(MNT_DONTBROWSE) == 0,
                  total: UInt64(f.f_bsize) * f.f_blocks, free: UInt64(f.f_bsize) * f.f_bavail)
        }
        lock.withLock { kept = (now, DispatchTime.now().uptimeNanoseconds) }
        return now
    }

    /// The same, at most a second old: for what is asked row by row.
    static func recent() -> [Mount] {
        let k = lock.withLock { kept }
        return DispatchTime.now().uptimeNanoseconds &- k.at < 1_000_000_000 ? k.list : all()
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: (list: [Mount], at: UInt64) = ([], 0)

    /// The network share that holds `path` (or is mounted there), nil for a place on this Mac.
    static func network(holding path: String) -> Mount? {
        var best: Mount?
        for m in recent() where path == m.path || path.hasPrefix(m.path == "/" ? "/" : m.path + "/") {
            if m.path.utf8.count >= best?.path.utf8.count ?? 0 { best = m }
        }
        return best?.isNetwork == true ? best : nil
    }

    /// `url`'s path in its standard form. Foundation looks at the disk to make it (one question to the computer for each row the
    /// sidebar draws); on a share the path is taken as it is.
    static func path(_ url: URL) -> String {
        let p = url.path
        return p.hasPrefix("/Volumes/") && !p.contains("/../") && network(holding: p) != nil ? p : url.standardizedFileURL.path
    }

    /// A place's name: macOS's own (translated folders), and on a share its last part, with nothing asked of the computer.
    static func title(_ path: String) -> String {
        network(holding: path) == nil ? FileManager.default.displayName(atPath: path) : (path as NSString).lastPathComponent
    }
}

/// The pinned places on network shares: whether each is there and is a folder, asked off the main thread and kept, so the
/// sidebar and Home are drawn with the last answer and once more only if it changed.
@MainActor
enum NetworkPins {
    private static var known: [String: (exists: Bool, isDirectory: Bool)] = [:]
    private static var asking: Set<String> = []

    /// nil: not answered yet.
    static func kind(_ path: String) -> (exists: Bool, isDirectory: Bool)? {
        if asking.insert(path).inserted {
            Task.detached(priority: .utility) {
                var dir: ObjCBool = false
                let there = FileManager.default.fileExists(atPath: path, isDirectory: &dir)
                let now = (exists: there, isDirectory: dir.boolValue)
                await MainActor.run {
                    asking.remove(path)
                    let before = known[path]
                    known[path] = now
                    guard before == nil || before! != now else { return }
                    changed()
                }
            }
        }
        return known[path]
    }

    /// A pin's URL, without Foundation looking at the disk whether it is a folder.
    static func url(_ path: String) -> URL {
        guard Mounts.network(holding: path) != nil else { return URL(fileURLWithPath: path) }
        return URL(fileURLWithPath: path, isDirectory: kind(path)?.isDirectory ?? (path as NSString).pathExtension.isEmpty)
    }

    /// Several answers at once draw the sidebar once.
    private static var telling = false
    private static func changed() {
        guard !telling else { return }
        telling = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            MainActor.assumeIsolated {
                telling = false
                NotificationCenter.default.post(name: .rfPinsChanged, object: nil)
            }
        }
    }
}
