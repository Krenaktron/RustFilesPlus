import AppKit

// MARK: - Krenaktron fork: keep disks awake (Settings › Disks, Extras › Keep Disks Awake)

/// External hard disks spin down after a few idle minutes, and the next folder opened on them
/// waits seconds for the disk to wake. While this is on, the app reads a small piece (4 KB) of
/// each disk chosen, every few seconds or minutes, so the disk never goes idle long enough to
/// sleep. Only reads: nothing is ever written (NTFS disks are read-only here anyway).
///
/// The read must reach the disk, not the Mac's memory. On an NTFS disk the reading service reads
/// one block of its MFT from the raw device, which has no cache (`ntfs_touch`): it needs no file
/// and no permission of the app. Elsewhere, or without the service, a piece of a big file is read
/// with the cache turned off for it (`F_NOCACHE`), at a random place, a different file each time.
@MainActor
final class DiskKeepAwake {
    static let shared = DiskKeepAwake()

    /// A disk that can be kept awake: one mounted now, or one chosen earlier and not connected.
    struct Disk: Sendable {
        let id: String
        let name: String
        let url: URL?
        let detail: String
    }

    /// The choices of "Read every", in seconds.
    static let intervals = [15, 30, 60, 120, 300, 600]

    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: "keepAwakeOn") }
        set {
            UserDefaults.standard.set(newValue, forKey: "keepAwakeOn")
            shared.apply()
        }
    }

    static var interval: Int {
        get { UserDefaults.standard.object(forKey: "keepAwakeInterval") as? Int ?? 60 }
        set {
            UserDefaults.standard.set(newValue, forKey: "keepAwakeInterval")
            shared.apply()
        }
    }

    /// The disks chosen, by volume UUID (or "name:" + the disk's name when it has none).
    static var chosen: [String] {
        get { chosenIDs }
        set {
            UserDefaults.standard.set(newValue, forKey: "keepAwakeDisks")
            shared.apply()
        }
    }

    nonisolated static var chosenIDs: [String] { UserDefaults.standard.stringArray(forKey: "keepAwakeDisks") ?? [] }

    static func setChosen(_ id: String, _ on: Bool) {
        var l = chosen.filter { $0 != id }
        if on { l.append(id) }
        chosen = l
    }

    private var timer: DispatchSourceTimer?
    private var activity: NSObjectProtocol?
    private let queue = DispatchQueue(label: "rustfilesplus.keepawake", qos: .utility)
    /// How a disk was read: one block of its MFT through the NTFS service, or a piece of a file.
    enum Way: Sendable { case mft, file }
    /// The last good read of each disk, and how, for the Settings page.
    private(set) var lastRead: [String: (Date, Way)] = [:]
    /// Big files found on each disk, kept while it stays connected (touched only on `queue`).
    nonisolated(unsafe) private static var samples: [String: [String]] = [:]

    /// At launch, and whenever a setting changes: runs while on and with a disk chosen.
    func apply() {
        timer?.cancel()
        timer = nil
        guard Self.isOn, !Self.chosen.isEmpty else {
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            return
        }
        // without it macOS may hold back the timer while the app is in the background (App Nap);
        // the Mac itself still sleeps when idle
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Keeping the chosen disks awake")
        }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: .seconds(max(Self.interval, 5)), leeway: .seconds(1))
        t.setEventHandler(handler: Self.tick)
        timer = t
        t.resume()
    }

    /// One round, on the background queue: each chosen disk that is connected gets its read.
    nonisolated private static let tick: @Sendable () -> Void = {
        let ids = Set(chosenIDs)
        // the NTFS disks and their raw devices ("/dev/rdisk4s2"), for the service
        let ntfs = Dictionary(NtfsDisks.ntfsVolumes().map { ($0.0.standardizedFileURL.path, $0.1) }, uniquingKeysWith: { a, _ in a })
        var done: [(String, Way)] = []
        for d in disks() where ids.contains(d.id) {
            guard let url = d.url else { continue }
            if let way = touch(id: d.id, volume: url, device: ntfs[url.standardizedFileURL.path]) { done.append((d.id, way)) }
        }
        let now = Date()
        Task { @MainActor in
            for (id, way) in done { DiskKeepAwake.shared.lastRead[id] = (now, way) }
        }
    }

    /// Every disk that can be kept awake: the mounted local volumes but the startup disk, then
    /// the chosen ones that are not connected.
    nonisolated static func disks() -> [Disk] {
        let keys: [URLResourceKey] = [
            .volumeNameKey, .volumeUUIDStringKey, .volumeIsLocalKey, .volumeIsInternalKey,
            .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey, .volumeIsRootFileSystemKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var out: [Disk] = []
        for url in urls {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.volumeIsLocal != false,
                v.volumeIsRootFileSystem != true, url.path != "/"
            else { continue }
            let name = v.volumeName ?? url.lastPathComponent
            let size = v.volumeTotalCapacity.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
            let place = v.volumeIsInternal == true ? String(localized: "Internal") : String(localized: "External")
            let detail = [place, v.volumeLocalizedFormatDescription, size].compactMap { $0 }.joined(separator: " · ")
            out.append(Disk(id: v.volumeUUIDString ?? "name:" + name, name: name, url: url, detail: detail))
        }
        out.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for id in chosenIDs where !out.contains(where: { $0.id == id }) {
            let name = id.hasPrefix("name:") ? String(id.dropFirst(5)) : id
            out.append(Disk(id: id, name: name, url: nil, detail: String(localized: "Not connected")))
        }
        return out
    }

    /// One read on the disk at `volume`: a block of its MFT through the service when it is an
    /// NTFS disk (`device`) and the service answers; else 4 KB of a big file, uncached; else, on a
    /// disk with no big file, a listing of its top folder.
    nonisolated private static func touch(id: String, volume: URL, device: String?) -> Way? {
        if let device, (try? ntfsTouch(device: device)) != nil { return .mft }
        return touchFile(id: id, volume: volume) ? .file : nil
    }

    nonisolated private static func touchFile(id: String, volume: URL) -> Bool {
        var files = samples[id] ?? []
        if files.isEmpty {
            files = bigFiles(on: volume)
            samples[id] = files
        }
        if let path = files.randomElement() {
            if readPiece(path) { return true }
            samples[id] = nil  // gone or unreadable: look again next time
        }
        return (try? FileManager.default.contentsOfDirectory(atPath: volume.path)) != nil
    }

    /// Up to 24 files of 8 MB or more, found by a short walk (at most 5 000 items looked at).
    nonisolated private static func bigFiles(on volume: URL) -> [String] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let e = FileManager.default.enumerator(at: volume, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        var found: [String] = []
        var seen = 0
        while let u = e.nextObject() as? URL, seen < 5_000, found.count < 24 {
            seen += 1
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, (v.fileSize ?? 0) >= 8 << 20 else { continue }
            found.append(u.path)
        }
        return found
    }

    nonisolated private static func readPiece(_ path: String) -> Bool {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        _ = fcntl(fd, F_RDAHEAD, 0)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size > 8192 else { return false }
        let blocks = Int64(st.st_size / 4096) - 1
        let offset = off_t(Int64.random(in: 0..<max(blocks, 1)) * 4096)
        var buffer = [UInt8](repeating: 0, count: 4096)
        return pread(fd, &buffer, 4096, offset) > 0
    }

    // MARK: Settings › Disks

    static func openSettings() { AppDelegate.shared.frontController?.openSettings(page: .disks) }

    static func settingsRows() -> [SettingsRow] {
        var rows: [SettingsRow] = [
            .section(String(localized: "Keep disks awake")),
            .card(
                title: String(localized: "Keep disks awake"),
                detail: String(localized: "Reads a small piece of each disk turned on below, from time to time, so it does not go to sleep: a block of its file table (MFT) on NTFS disks, through the reading service, else a piece of a file. Only reads: nothing is written."),
                icon: "hard-drive",
                control: .toggle(get: { isOn }, set: { isOn = $0 })),
            .card(
                title: String(localized: "Read every"),
                detail: String(localized: "Shorter than the time the disk takes to sleep (often 5 to 10 minutes)."),
                icon: "timer",
                control: .choice(
                    options: intervals.map { (String($0), $0 < 60 ? "\($0) s" : "\($0 / 60) min") },
                    get: { String(interval) },
                    set: { interval = Int($0) ?? 60 })),
        ]
        let list = disks()
        if list.isEmpty {
            rows.append(.card(title: String(localized: "No other disk connected"), detail: nil, icon: "hard-drive", control: .none))
        }
        for d in list {
            var detail = d.detail
            if let (t, way) = shared.lastRead[d.id] {
                let ago = RelativeDateTimeFormatter().localizedString(for: t, relativeTo: Date())
                detail += " · " + String(localized: "Last read \(ago)") + " · "
                    + (way == .mft ? String(localized: "from the MFT, through the service") : String(localized: "from a file"))
            }
            rows.append(.card(
                title: d.name, detail: detail, icon: "hard-drive",
                control: .toggle(get: { chosen.contains(d.id) }, set: { setChosen(d.id, $0) })))
        }
        return rows
    }
}
