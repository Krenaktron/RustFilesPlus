import Foundation

// Krenaktron fork: RustFilesPlus 1.0 has its own bundle id, com.krenaktron.rustfilesplus. Before,
// the fork kept rustyfiles' (com.rustyfiles.mac), so the settings of someone who used it are kept
// under that name, and so are the NTFS indexes in Caches. They come over once, on the first launch
// under the new id, before anything reads a setting. The old ones are copied, never deleted:
// rustyfiles itself, if installed, still uses that name.
enum LegacyID {
    static let old = "com.rustyfiles.mac"
    static var current: String { Bundle.main.bundleIdentifier ?? "com.krenaktron.rustfilesplus" }

    private static let doneKey = "rf.migratedFromRustyfilesID"

    static func migrate() {
        let id = current
        guard id != old else { return }
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        // only into an empty start: settings made under the new id are never overwritten
        if (defaults.persistentDomain(forName: id) ?? [:]).isEmpty,
            let previous = defaults.persistentDomain(forName: old), !previous.isEmpty {
            var merged = previous
            merged[doneKey] = true
            defaults.setPersistentDomain(merged, forName: id)
        } else {
            defaults.set(true, forKey: doneKey)
        }
        // the NTFS indexes (hundreds of MB: moved, not copied; the disks rebuild them if lost)
        let fm = FileManager.default
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let from = caches.appendingPathComponent("\(old)/ntfs-index", isDirectory: true)
            let to = caches.appendingPathComponent("\(id)/ntfs-index", isDirectory: true)
            if fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) {
                try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.moveItem(at: from, to: to)
            }
        }
    }
}
