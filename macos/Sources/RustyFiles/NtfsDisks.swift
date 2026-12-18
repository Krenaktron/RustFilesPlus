import AppKit

// Krenaktron fork: the instant search of NTFS disks (the zap button beside the search's).
// Each NTFS disk's MFT is read once when it is connected, through the reading service
// (crates/rf-mac/src/bin/rf-mft-helper.rs, installed once from Extras); a search then only
// looks through names in memory (crates/rf-mac/src/ntfsindex.rs).

extension Notification.Name {
    /// A disk's index started, finished or failed, or a disk came or went.
    static let rfNtfsIndexChanged = Notification.Name("rfNtfsIndexChanged")
}

@MainActor
final class NtfsDisks {
    static let shared = NtfsDisks()

    /// Where the reading service listens (ntfsindex.rs SOCKET).
    static let socket = "/var/run/com.krenaktron.rustyfiles.mft.sock"

    enum State {
        case reading
        case ready(NtfsIndex, seconds: Double)
        case failed(String)
    }

    struct Disk {
        let mount: URL
        let device: String
        /// The volume's UUID: what Settings and the kept index know the disk by.
        var uuid: String? = nil
        var state: State
        /// Searchable from the index kept on the Mac while the MFT is read again.
        var updating = false
        /// This reading's own mark: a reading the disk has outlived (removed, read again) changes nothing.
        let token = UUID()
    }

    /// The NTFS disks connected now, by mount path.
    private(set) var disks: [String: Disk] = [:]
    private var started = false

    var serviceInstalled: Bool { FileManager.default.fileExists(atPath: Self.socket) }
    /// The service read a disk / was refused one by macOS (it lacks Full Disk Access): AccessSetup.swift.
    var serviceReadOK = false
    var serviceDenied = false

    /// The indexes ready to search.
    var ready: [NtfsIndex] {
        disks.values.sorted { $0.mount.path < $1.mount.path }.compactMap {
            if case .ready(let index, _) = $0.state { return index }
            return nil
        }
    }

    var isReading: Bool {
        disks.values.contains { if case .reading = $0.state { return true } else { return false } }
    }

    /// Reads the disks connected now and follows the ones connected and removed later.
    func start() {
        guard !started else { return }
        started = true
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NtfsDisks.shared.scan() }
        }
        nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { note in
            let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { NtfsDisks.shared.removed(url) }
        }
        scan()
    }

    /// Indexes every NTFS disk not indexed yet (and not left out in Settings). Without the service
    /// only the indexes kept on the Mac are there.
    func scan() {
        var known = AppSettings.instantKnownDisks
        let disabled = Set(AppSettings.instantDisabledDisks)
        for (mount, device) in Self.ntfsVolumes() {
            let uuid = Self.uuid(of: mount)
            if let uuid, known[uuid] != mount.lastPathComponent { known[uuid] = mount.lastPathComponent }
            guard disks[mount.path] == nil, !(uuid.map(disabled.contains) ?? false) else { continue }
            read(mount, device, fresh: serviceInstalled)
        }
        if known != AppSettings.instantKnownDisks { AppSettings.instantKnownDisks = known }
        NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
    }

    nonisolated static func uuid(of mount: URL) -> String? {
        try? mount.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    /// A disk taken into the instant search or left out of it (Settings, or the disk button in the box).
    /// Left out, its index leaves memory; taken in, it is read (from the index kept on the Mac first).
    func setEnabled(_ uuid: String, _ on: Bool) {
        var off = AppSettings.instantDisabledDisks.filter { $0 != uuid }
        if !on { off.append(uuid) }
        AppSettings.instantDisabledDisks = off
        if on {
            scan()
        } else {
            for (path, d) in disks where d.uuid == uuid { disks.removeValue(forKey: path) }
            NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
        }
    }

    struct KnownDisk {
        let uuid: String
        let name: String
        let connected: Bool
        let enabled: Bool
    }

    /// Every NTFS disk seen, connected ones first, by name.
    static var knownDisks: [KnownDisk] {
        let connected = Set(shared.disks.values.compactMap(\.uuid)).union(ntfsVolumes().compactMap { uuid(of: $0.0) })
        let off = Set(AppSettings.instantDisabledDisks)
        return AppSettings.instantKnownDisks
            .map { KnownDisk(uuid: $0.key, name: $0.value, connected: connected.contains($0.key), enabled: !off.contains($0.key)) }
            .sorted { ($0.connected ? 0 : 1, $0.name.lowercased()) < ($1.connected ? 0 : 1, $1.name.lowercased()) }
    }

    /// Reads every disk again (Extras › Read NTFS Disks Again).
    func rescan() {
        disks.removeAll()
        scan()
        NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
    }

    private func removed(_ url: URL?) {
        guard let url else { return }
        // the disk's index goes with it: it holds memory for millions of names
        if disks.removeValue(forKey: url.standardizedFileURL.path) != nil
            || disks.removeValue(forKey: url.path) != nil
        {
            NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
        }
    }

    /// The index kept on the Mac comes first (a fraction of a second), so the disk is searchable at
    /// once; then the MFT is read again (seconds: the disk may have changed on another computer)
    /// and that index replaces it and is kept in its turn.
    private func read(_ mount: URL, _ device: String, fresh: Bool) {
        let disk = Disk(mount: mount, device: device, uuid: Self.uuid(of: mount), state: .reading)
        disks[mount.path] = disk
        let (path, dev, token) = (mount.path, device, disk.token)
        let kept = Self.keptIndex(for: mount)
        Task.detached(priority: .utility) {
            if let kept, FileManager.default.fileExists(atPath: kept.path), let index = try? NtfsIndex.saved(mount: path, path: kept.path) {
                await MainActor.run {
                    guard var d = NtfsDisks.shared.disks[path], d.token == token, case .reading = d.state else { return }
                    d.state = .ready(index, seconds: 0)
                    d.updating = fresh
                    NtfsDisks.shared.disks[path] = d
                    NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
                }
            }
            guard fresh else {
                await MainActor.run {
                    guard var d = NtfsDisks.shared.disks[path], d.token == token, case .reading = d.state else { return }
                    d.state = .failed(String(localized: "the NTFS reading service is not installed"))
                    NtfsDisks.shared.disks[path] = d
                }
                return
            }
            let t0 = Date()
            // Krenaktron fork: with a kept index, only what the change journal says changed is read (the core keeps the new
            // index and the journal's position); without one, the whole MFT
            let result: Result<NtfsIndex, Error> = Result {
                guard let kept else { return try NtfsIndex.load(mount: path, device: dev) }
                try? FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
                return try NtfsIndex.update(mount: path, device: dev, kept: kept.path)
            }
            let seconds = Date().timeIntervalSince(t0)
            await MainActor.run {
                // the disk may have been removed (or read again) meanwhile
                guard var d = NtfsDisks.shared.disks[path], d.token == token else { return }
                d.updating = false
                var searchable = false
                if case .ready = d.state { searchable = true }
                switch result {
                case .success: NtfsDisks.shared.serviceReadOK = true; NtfsDisks.shared.serviceDenied = false
                case .failure(NtfsError.Failed(let message)) where message.contains("not permitted"): NtfsDisks.shared.serviceDenied = true
                default: break
                }
                switch result {
                case .success(let index): d.state = .ready(index, seconds: seconds)
                // the kept index stays when the disk cannot be read now
                case .failure where searchable: break
                case .failure(NtfsError.Failed(let message)): d.state = .failed(message)
                case .failure(NtfsError.NoService): d.state = .failed(String(localized: "the NTFS reading service is not installed"))
                case .failure(let e): d.state = .failed(e.localizedDescription)
                }
                NtfsDisks.shared.disks[path] = d
                NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
            }
        }
    }

    /// Where a disk's index is kept on the Mac (Caches, by the volume's UUID: the same disk under
    /// another name finds it, another disk with the same name does not).
    nonisolated static func keptIndex(for mount: URL) -> URL? {
        guard let id = try? mount.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString,
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return nil }
        return caches.appendingPathComponent("\(LegacyID.current)/ntfs-index/\(id).idx")
    }

    /// The mounted NTFS volumes and their raw devices ("/dev/rdisk4s2"). Apple's NTFS reports
    /// "ntfs"; other drivers name it their way ("ufsd_NTFS", "tuxera_ntfs").
    nonisolated static func ntfsVolumes() -> [(URL, String)] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            var s = statfs()
            guard statfs(url.path, &s) == 0 else { return nil }
            let type = withUnsafeBytes(of: &s.f_fstypename) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            let from = withUnsafeBytes(of: &s.f_mntfromname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            guard type.lowercased().contains("ntfs"), from.hasPrefix("/dev/disk") else { return nil }
            return (url, "/dev/r" + from.dropFirst("/dev/".count))
        }
    }

    /// The search box's text while the instant search is on: what it searches, or why it cannot yet.
    var hint: String {
        // Krenaktron fork: the network computers that answer are searched too
        let net = NetServers.shared.hintPart
        if !net.isEmpty && (ready.isEmpty && !isReading) {
            return String(localized: "Instant search") + " · " + net
        }
        guard serviceInstalled || !ready.isEmpty else {
            return String(localized: "Instant search needs the NTFS reading service: Extras › Install NTFS Reading Service")
        }
        if disks.isEmpty { return String(localized: "Instant search · no NTFS disk connected") }
        let reading = disks.values.filter { if case .reading = $0.state { return true } else { return false } }
        if ready.isEmpty, let d = reading.first {
            return String(localized: "Reading the MFT of “\(d.mount.lastPathComponent)”…")
        }
        // a disk the service could not read says why (macOS refuses it until the service has Full Disk Access)
        if ready.isEmpty, let (mount, why) = disks.values.lazy.compactMap({ d -> (URL, String)? in
            if case .failed(let why) = d.state { return (d.mount, why) } else { return nil }
        }).first {
            if why.contains("not permitted") {
                return String(localized: "“\(mount.lastPathComponent)” was not read: give the reading service Full Disk Access (System Settings › Privacy & Security), then Extras › Read NTFS Disks Again")
            }
            return String(localized: "“\(mount.lastPathComponent)” was not read: \(why)")
        }
        let items = ready.reduce(UInt64(0)) { $0 + $1.files() + $1.folders() }
        let count = ready.count
        let line = String(localized: "Instant search · \(count.formatted()) NTFS disks · \(items.formatted()) items")
        // a disk searched from its kept index (or not searchable yet) while its MFT is read
        if let d = disks.values.sorted(by: { $0.mount.path < $1.mount.path }).first(where: {
            if case .reading = $0.state { return true } else { return $0.updating }
        }) {
            return line + (net.isEmpty ? "" : " · " + net) + " · " + String(localized: "updating “\(d.mount.lastPathComponent)”…")
        }
        return net.isEmpty ? line : line + " · " + net
    }

    // MARK: the reading service

    /// Installs (or installs again) the reading service: macOS asks for the password in its own window.
    func installService() {
        guard let script = Bundle.main.url(forResource: "install", withExtension: "sh", subdirectory: "ntfs-service") else { return }
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/rf-mft-helper").path
        let ok = runAsAdmin("/bin/bash \(Self.shellQuoted(script.path)) \(Self.shellQuoted(helper)) \(getuid())")
        guard ok else { return }
        // the service makes its socket a moment after it starts
        waitForService(tries: 20)
    }

    func removeService() {
        guard let script = Bundle.main.url(forResource: "uninstall", withExtension: "sh", subdirectory: "ntfs-service") else { return }
        guard runAsAdmin("/bin/bash \(Self.shellQuoted(script.path))") else { return }
        disks.removeAll()
        NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
    }

    private func waitForService(tries: Int) {
        if serviceInstalled || tries == 0 { return rescan() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.waitForService(tries: tries - 1) }
    }

    /// Runs `command` as root after macOS' own password window (the password never passes
    /// through the app). False when it was cancelled or failed.
    func runAsAdmin(_ command: String, failure: String = String(localized: "The NTFS reading service could not be changed")) -> Bool {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&error)
        guard let error else { return true }
        // -128: the password window was cancelled
        if (error[NSAppleScript.errorNumber] as? Int) != -128 {
            let alert = NSAlert()
            alert.messageText = failure
            alert.informativeText = (error[NSAppleScript.errorMessage] as? String) ?? ""
            alert.runModal()
        }
        return false
    }

    static func shellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
