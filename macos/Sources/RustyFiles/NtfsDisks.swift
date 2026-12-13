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
        var state: State
    }

    /// The NTFS disks connected now, by mount path.
    private(set) var disks: [String: Disk] = [:]
    private var started = false

    var serviceInstalled: Bool { FileManager.default.fileExists(atPath: Self.socket) }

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

    /// Indexes every NTFS disk not indexed yet (nothing without the service: it would only fail).
    func scan() {
        guard serviceInstalled else {
            NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
            return
        }
        for (mount, device) in Self.ntfsVolumes() where disks[mount.path] == nil {
            read(mount, device)
        }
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

    private func read(_ mount: URL, _ device: String) {
        disks[mount.path] = Disk(mount: mount, device: device, state: .reading)
        NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
        let (path, dev) = (mount.path, device)
        Task.detached(priority: .utility) {
            let t0 = Date()
            let result: Result<NtfsIndex, Error> = Result { try NtfsIndex.load(mount: path, device: dev) }
            let seconds = Date().timeIntervalSince(t0)
            await MainActor.run {
                // the disk may have been removed (or read again) meanwhile
                guard var d = NtfsDisks.shared.disks[path], d.device == dev, case .reading = d.state else { return }
                switch result {
                case .success(let index): d.state = .ready(index, seconds: seconds)
                case .failure(NtfsError.Failed(let message)): d.state = .failed(message)
                case .failure(NtfsError.NoService): d.state = .failed(String(localized: "the NTFS reading service is not installed"))
                case .failure(let e): d.state = .failed(e.localizedDescription)
                }
                NtfsDisks.shared.disks[path] = d
                NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
            }
        }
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
        guard serviceInstalled else {
            return String(localized: "Instant search needs the NTFS reading service: Extras › Install NTFS Reading Service")
        }
        if disks.isEmpty { return String(localized: "Instant search · no NTFS disk connected") }
        let reading = disks.values.filter { if case .reading = $0.state { return true } else { return false } }
        if let d = reading.first {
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
        return String(localized: "Instant search · \(count.formatted()) NTFS disks · \(items.formatted()) items")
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
    private func runAsAdmin(_ command: String) -> Bool {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&error)
        guard let error else { return true }
        // -128: the password window was cancelled
        if (error[NSAppleScript.errorNumber] as? Int) != -128 {
            let alert = NSAlert()
            alert.messageText = String(localized: "The NTFS reading service could not be changed")
            alert.informativeText = (error[NSAppleScript.errorMessage] as? String) ?? ""
            alert.runModal()
        }
        return false
    }

    private static func shellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
