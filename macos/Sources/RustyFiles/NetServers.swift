import AppKit
import Security

// Krenaktron fork: the NTFS disks of other computers of the local network, searched by the instant search through their
// RustFilesPlus Server (crates/rfp-server). The Rust core asks the server and turns each hit into the path of the same file
// under the computer's share mounted on this Mac; this side keeps the list of computers (Settings › Instant search ›
// Network computers), their pairing codes (Keychain) and where their shares are mounted. A computer is added with a
// right click on one of its shares (Include in Instant Search): the pairing is done through that share, nothing to type.

extension Notification.Name {
    /// A network computer's counts or state changed: the search box's hint and Settings follow. Never a settings change: an
    /// unknown setting makes the file lists reload, which closed a rename in progress every time the PC's disks changed.
    static let rfNetServersChanged = Notification.Name("rfNetServersChanged")
}

extension AppSettings {
    /// The computers searched over the network, by address ("192.168.1.20"). Their pairing codes are in the Keychain.
    static var netServers: [String] {
        get { UserDefaults.standard.stringArray(forKey: "netServers") ?? [] }
        set {
            UserDefaults.standard.set(newValue, forKey: "netServers")
            NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": "netServers"])
        }
    }
}

extension AppSettings {
    /// The shares left out of the instant search, as "address|share" ("192.168.1.20|Archive").
    static var netOffShares: [String] {
        get { UserDefaults.standard.stringArray(forKey: "netOffShares") ?? [] }
        set {
            UserDefaults.standard.set(newValue, forKey: "netOffShares")
            NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": "netOffShares"])
        }
    }
}

/// The pairing codes, one Keychain item per computer: they let anyone who has them ask the server for file names.
enum PairingKeychain {
    /// Every use of the Keychain, one after the other and never on the main thread: macOS may ask for the password first (it does
    /// after each new build), and the caller waits until it is answered. The app used to have no window until then (2026-12-23).
    static let queue = DispatchQueue(label: "com.krenaktron.rustfilesplus.keychain", qos: .userInitiated)

    private static let service = "com.krenaktron.rustfilesplus.network"

    private static func query(_ address: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: address]
    }

    static func save(_ code: String, for address: String) -> Bool {
        SecItemDelete(query(address) as CFDictionary)
        var q = query(address)
        q[kSecValueData as String] = Data(code.utf8)
        q[kSecAttrLabel as String] = "RustFilesPlus Server \(address)"
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func load(_ address: String) -> String? {
        var q = query(address)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ address: String) {
        SecItemDelete(query(address) as CFDictionary)
    }
}

@MainActor
final class NetServers {
    static let shared = NetServers()

    struct Computer {
        let server: NetServer
        var status: NetStatus?
        var error: String?
        var asking = false
    }

    private(set) var computers: [String: Computer] = [:]
    /// The computers whose pairing code is still being read from the Keychain (macOS may be asking for the password).
    private var unlocking: Set<String> = []
    private var timer: Timer?
    /// A computer added from one of its shares (right-click › Include in Instant Search): only that share is searched,
    /// the others left out once the computer says which it has.
    private var onlyShare: [String: String] = [:]

    /// The shares connected (mounted) on this Mac now, by computer, in lower case. The one answer to "what is connected":
    /// the search, the box's hint, its disk list and Settings all follow it (owner, 2026-12-19: ejected ones stayed listed).
    private var connected: [String: Set<String>] = [:]

    func isConnected(_ address: String, _ share: String) -> Bool { connected[address]?.contains(share.lowercased()) ?? false }

    /// Where a connected share is mounted ("/Volumes/Data").
    func mountPath(_ address: String, _ share: String) -> String? { paths[address]?[share] }
    private var paths: [String: [String: String]] = [:]

    /// The computers that answered last time and have a share connected here: the instant search asks them.
    var ready: [NetServer] {
        AppSettings.netServers.compactMap { a in
            computers[a].flatMap { $0.error == nil && $0.status != nil && connected[a]?.isEmpty == false ? $0.server : nil }
        }
    }

    /// For the magnifier looking everywhere: the computers that can answer for all their disks now, and where their shares
    /// connected are mounted (the other shares are walked).
    var wholeReady: (servers: [NetServer], mounts: Set<String>) {
        let ok = AppSettings.netServers.filter { a in
            guard let c = computers[a], c.error == nil, let s = c.status, connected[a]?.isEmpty == false else { return false }
            return s.volumes.allSatisfy { $0.state == "ready" }
        }
        return (ok.compactMap { computers[$0]?.server }, Set(ok.flatMap { paths[$0].map { Array($0.values) } ?? [] }))
    }

    /// The disks of a computer that answers, each with its shares connected on this Mac; a disk with none is left out.
    func connectedDisks(_ address: String) -> [(disk: NetVolume, shares: [String])] {
        guard let c = computers[address], c.error == nil else { return [] }
        return (c.status?.volumes ?? []).compactMap { v in
            let here = v.shares.filter { isConnected(address, $0) }
            return here.isEmpty ? nil : (v, here)
        }
    }

    /// The computer is on the network now: it answers, one of its shares is mounted, or the Network section sees it. One that is
    /// off is nowhere in the app until it comes back; its pairing waits in the Keychain (owner, 2026-12-23).
    func isHere(_ address: String) -> Bool {
        if unlocking.contains(address) { return true }
        if let c = computers[address], c.error.map(Self.refuses) ?? true { return true }
        let host = Self.host(of: address)
        return NetworkPlaces.shared.name(ofHost: host) != nil || Mounts.all().contains { $0.smb?.host.lowercased() == host }
    }

    /// The disks a search of this computer looks in: those its connected, checked shares show, directly or through a folder of
    /// theirs that leads to another disk.
    func searchedDisks(_ address: String) -> [NetVolume] {
        guard let c = computers[address], c.error == nil else { return [] }
        return (c.status?.volumes ?? []).filter { v in
            (v.shares + v.through).contains { isConnected(address, $0) && isOn(address, $0) }
        }
    }

    /// The disks a share shows, by name, its own first.
    func diskNames(_ address: String, share: String) -> String {
        let all = computers[address]?.status?.volumes ?? []
        let mine = all.filter { $0.shares.contains(share) } + all.filter { $0.through.contains(share) }
        return mine.map { $0.label.isEmpty ? $0.letter : $0.label }.joined(separator: ", ")
    }

    /// Disks and items of the computers that answered, for the search box's hint ("" when none).
    var hintPart: String {
        // what is searched: the connected shares that are checked
        let ok = AppSettings.netServers.map(searchedDisks).filter { !$0.isEmpty }
        // a computer that no longer lets this Mac in (its Macs were disconnected, or its server installed again) says so,
        // with the way back; one that is only off says nothing (owner, 2026-12-18)
        let refused = AppSettings.netServers.filter { computers[$0]?.error.map(Self.refuses) ?? false }
        let back = refused.map { String(localized: "“\(Self.host(of: $0))” no longer lets this Mac search: right-click one of its shares › Include in Instant Search") }
        let coming = AppSettings.netServers.filter(unlocking.contains).map { String(localized: "Connecting to \(Self.host(of: $0))…") }
        guard !ok.isEmpty else { return (coming + back).joined(separator: " · ") }
        let disks = ok.reduce(0) { $0 + $1.count }
        let items = ok.flatMap { $0 }.reduce(UInt64(0)) { $0 + $1.files + $1.folders }
        let line = String(localized: "\(ok.count.formatted()) network computers · \(disks.formatted()) disks · \(items.formatted()) items")
        // a disk the computer is still reading (its first start: no kept index yet) is not searched yet: said so
        let reading = ok.flatMap { $0 }.filter { $0.state != "ready" }.map(\.letter)
        let all = reading.isEmpty ? line : line + " · " + String(localized: "reading \(reading.joined(separator: " "))…")
        return ([all] + coming + back).joined(separator: " · ")
    }

    /// The computer answered but refused this Mac: a pairing it no longer knows ("not paired") or another certificate (its
    /// server installed again). Including one of its shares again pairs anew.
    nonisolated static func refuses(_ error: String) -> Bool {
        let e = error.lowercased()
        return e.contains("not paired") || e.contains("certificate")
    }

    func start() {
        load()
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { NetServers.shared.updateMounts() }
            }
        }
        // a computer turned on later, a disk plugged into it, a disk read: asked again every 20 s (one short question)
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in
            MainActor.assumeIsolated { NetServers.shared.refreshAll() }
        }
    }

    /// The computers of the settings, each made once its code is read from the Keychain, and asked for their disks. The app
    /// does not wait for it: until then only the network part of the instant search is missing, and the box says so.
    private func load() {
        for address in AppSettings.netServers where computers[address] == nil && unlocking.insert(address).inserted {
            PairingKeychain.queue.async {
                let code = PairingKeychain.load(address)
                DispatchQueue.main.async { MainActor.assumeIsolated { NetServers.shared.unlocked(address, code) } }
            }
        }
    }

    private func unlocked(_ address: String, _ code: String?) {
        unlocking.remove(address)
        // removed, or paired again, in the meantime: this code is no longer the one
        if let code, computers[address] == nil, AppSettings.netServers.contains(address) {
            computers[address] = Computer(server: NetServer(address: address, pairing: code))
            applyOffShares()
            updateMounts()
            refresh(address)
        }
        NotificationCenter.default.post(name: .rfNetServersChanged, object: nil)
    }

    func refreshAll() {
        for address in AppSettings.netServers { refresh(address) }
    }

    /// Asks one computer for its disks (off the main thread); the instant search and Settings follow.
    func refresh(_ address: String) {
        guard var c = computers[address], !c.asking else { return }
        c.asking = true
        computers[address] = c
        let server = c.server
        Task.detached(priority: .utility) {
            let result = Result { try server.refresh() }
            await MainActor.run {
                guard var c = NetServers.shared.computers[address] else { return }
                let before = (c.status, c.error)
                c.asking = false
                switch result {
                case .success(let s): (c.status, c.error) = (s, nil)
                case .failure(let e): c.error = NetServers.text(e)
                }
                NetServers.shared.computers[address] = c
                if case .success(let st) = result, let only = NetServers.shared.onlyShare.removeValue(forKey: address) {
                    let others = st.volumes.flatMap(\.shares).filter { $0.caseInsensitiveCompare(only) != .orderedSame }
                    AppSettings.netOffShares = Array(Set(AppSettings.netOffShares + others.map { "\(address)|\($0)" })).sorted()
                    NetServers.shared.applyOffShares()
                    NetServers.shared.changed()
                }
                NetServers.shared.updateMounts() // the shares are known now
                // the search shown is run again only when what can be searched changed (a computer came or went, a disk, a
                // share or its state); counts that move with every file saved on the PC only update the hint
                if before.1 != c.error || Self.shape(before.0) != Self.shape(c.status) {
                    NetServers.shared.changed()
                } else if before.0 != c.status {
                    NotificationCenter.default.post(name: .rfNetServersChanged, object: nil)
                }
            }
        }
    }

    private func changed() {
        NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
        NotificationCenter.default.post(name: .rfNetServersChanged, object: nil)
    }

    /// What can be searched on a computer: its disks, their states and shares, without the counts.
    nonisolated static func shape(_ s: NetStatus?) -> [String] {
        (s?.volumes ?? []).map { "\($0.letter)|\($0.state)|\($0.shares.joined(separator: ","))|\($0.through.joined(separator: ","))" }
    }

    /// Where this Mac has each computer's shares mounted. A share mounted from the same address wins; otherwise one with
    /// the same share name (the share may have been mounted by the computer's name instead of its address).
    func updateMounts() {
        let mounted = Mounts.all().filter(\.browsable).compactMap { m in
            m.smb.map { (host: $0.host.lowercased(), share: $0.share.lowercased(), path: m.path) }
        }
        var now: [String: Set<String>] = [:]
        for (address, c) in computers {
            let host = Self.host(of: address)
            var map: [String: String] = [:]
            for v in c.status?.volumes ?? [] {
                for share in v.shares {
                    let s = share.lowercased()
                    if let m = mounted.first(where: { $0.host == host && $0.share == s }) ?? mounted.first(where: { $0.share == s }) {
                        map[share] = m.path
                    }
                }
            }
            c.server.setMounts(mounts: map)
            paths[address] = map
            now[address] = Set(map.keys.map { $0.lowercased() })
        }
        guard now != connected else { return }
        connected = now
        applyOffShares()
        changed() // a search on screen is run again: what was ejected leaves it, what was connected comes in
    }

    /// "192.168.1.20:47800" → "192.168.1.20".
    nonisolated static func host(of address: String) -> String {
        let a = address.trimmingCharacters(in: .whitespaces).lowercased()
        if let i = a.lastIndex(of: ":"), a[a.index(after: i)...].allSatisfy(\.isNumber), a.filter({ $0 == ":" }).count == 1 {
            return String(a[..<i])
        }
        return a
    }

    // MARK: choosing the shares

    /// Gives each computer the shares left out: the ones unchecked (Settings, the disk list, the right-click menu) and the
    /// ones not connected on this Mac, whose files could not be opened.
    func applyOffShares() {
        let off = AppSettings.netOffShares
        for (address, c) in computers {
            let unchecked = off.compactMap { e -> String? in
                let p = e.split(separator: "|", maxSplits: 1).map(String.init)
                return p.count == 2 && p[0] == address ? p[1] : nil
            }
            let away = (c.status?.volumes ?? []).flatMap(\.shares).filter { !isConnected(address, $0) }
            c.server.setOffShares(shares: unchecked + away)
        }
    }

    func isOn(_ address: String, _ share: String) -> Bool {
        computers[address] != nil && !AppSettings.netOffShares.contains { $0.caseInsensitiveCompare("\(address)|\(share)") == .orderedSame }
    }

    func setShare(_ address: String, _ share: String, on: Bool) {
        var off = AppSettings.netOffShares.filter { $0.caseInsensitiveCompare("\(address)|\(share)") != .orderedSame }
        if !on { off.append("\(address)|\(share)") }
        AppSettings.netOffShares = off.sorted()
        applyOffShares()
        NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
        if on { refresh(address) } // what the computer has now, at once
    }

    /// The computer and share a place on this Mac is on, and where that share is mounted ("/Volumes/Data/Projetos" →
    /// ("192.168.1.20", "Data", "/Volumes/Data")), when it is on a network share.
    nonisolated static func share(of url: URL) -> (host: String, share: String, mount: String)? {
        guard url.isFileURL, let m = Mounts.network(holding: url.path), let (host, share) = m.smb else { return nil }
        return (host, share, m.path)
    }

    /// The shares a computer with RustFilesPlus Server says it has now, by any of its addresses and names. None when it does not
    /// answer: what cannot be reached is not listed.
    func shares(ofHosts names: Set<String>) -> [String] {
        computers.filter { names.contains(Self.host(of: $0.key)) && $0.value.error == nil }.flatMap { $0.value.status?.volumes.flatMap(\.shares) ?? [] }
    }

    /// What went wrong, in words (the core's errors carry their message).
    nonisolated static func text(_ e: Error) -> String {
        if let e = e as? NtfsError, case .Failed(let message) = e { return message }
        return (e as? NtfsError).map { "\($0)" } ?? e.localizedDescription
    }

    /// The computer already added for `host`, if any.
    func address(forHost host: String) -> String? {
        AppSettings.netServers.first { Self.host(of: $0) == host.lowercased() }
    }

    /// Right-click on a network share (or anything in it): Include “share” in Instant Search, checked when it is.
    static func menu(_ b: MenuBuilder, for url: URL?) {
        guard let url, let (host, share, mount) = share(of: url) else { return }
        let known = shared.address(forHost: host)
        // checked only while the computer lets this Mac in: refused, it is not searched, whatever the settings say
        let on = known.map { shared.isOn($0, share) && shared.computers[$0]?.error.map(refuses) != true } ?? false
        b.add(String(localized: "Include “\(share)” in Instant Search"), "zap", checked: on) {
            if let a = known, shared.computers[a]?.error == nil {
                shared.setShare(a, share, on: !on)
            } else {
                // not paired yet, or no longer (its server was installed again): paired through this share
                pair(host: known ?? host, share: share, mount: mount)
            }
        }
    }

    /// Pairs with the computer through one of its shares, then searches that share. A computer whose disks are still being
    /// read (just started) is asked again every 15 s, for 3 minutes.
    static func pair(host: String, share: String, mount: String, tries: Int = 0) {
        if tries == 0 { UndoNotice.show(String(localized: "Connecting to \(host)…")) }
        Task.detached(priority: .userInitiated) {
            let result = Result { try netPair(address: host, share: share, mount: mount) }
            await MainActor.run {
                switch result {
                case .success(let code):
                    let known = shared.computers[host] != nil
                    shared.add(address: host, code: code, only: known ? nil : share)
                    if known { shared.setShare(host, share, on: true) }
                    UndoNotice.show(String(localized: "“\(share)” is in Instant Search"))
                case .failure(let e):
                    let why = text(e)
                    if why.hasPrefix("busy"), tries < 12 {
                        if tries == 0 { UndoNotice.show(String(localized: "\(host) is still reading its disks: trying again shortly")) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { pair(host: host, share: share, mount: mount, tries: tries + 1) }
                        return
                    }
                    let a = NSAlert()
                    a.messageText = String(localized: "“\(share)” was not included in Instant Search")
                    a.informativeText = String(localized: "\(why)\n\nThe computer needs RustFilesPlus Server installed and running.")
                    a.runModal()
                }
            }
        }
    }

    // MARK: adding and removing

    func add(address: String, code: String, only share: String? = nil) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, code.hasPrefix("rfp1:") else { return }
        PairingKeychain.queue.async {
            guard PairingKeychain.save(code, for: address) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { NetServers.shared.added(address, code, only: share) } }
        }
    }

    private func added(_ address: String, _ code: String, only share: String?) {
        computers[address] = Computer(server: NetServer(address: address, pairing: code))
        if let share { onlyShare[address] = share }
        if !AppSettings.netServers.contains(address) { AppSettings.netServers.append(address) }
        applyOffShares()
        refresh(address)
    }

    func remove(_ address: String) {
        PairingKeychain.queue.async { PairingKeychain.delete(address) }
        computers[address] = nil
        AppSettings.netOffShares.removeAll { $0.hasPrefix("\(address)|") }
        AppSettings.netServers.removeAll { $0 == address }
        NotificationCenter.default.post(name: .rfNtfsIndexChanged, object: nil)
    }

    // MARK: Settings › Instant search

    static func settingsRows() -> [SettingsRow] {
        var rows: [SettingsRow] = [.section(String(localized: "Network computers"))]
        for address in AppSettings.netServers where shared.isHere(address) {
            let c = shared.computers[address]
            let detail: String
            if c == nil, shared.unlocking.contains(address) {
                detail = String(localized: "Asking…")
            } else if c == nil {
                detail = String(localized: "Not paired: right-click one of its shares › Include in Instant Search")
            } else if let e = c?.error {
                detail = String(localized: "Not answering: \(e)")
            } else if let s = c?.status {
                // only the disks and shares connected on this Mac
                let here = s.volumes.filter { ($0.shares + $0.through).contains { shared.isConnected(address, $0) } }
                detail = here.isEmpty ? String(localized: "Not connected") : here.map { v in
                    let name = v.label.isEmpty ? v.letter : "\(v.letter) \(v.label)"
                    let share = (v.shares + v.through).filter { shared.isConnected(address, $0) }.map { shared.isOn(address, $0) ? $0 : String(localized: "\($0) (not searched)") }.joined(separator: ", ")
                    return v.state == "ready"
                        ? "\(name) · \((v.files + v.folders).formatted()) · \(share)"
                        : "\(name) · \(v.state)"
                }.joined(separator: "\n")
            } else {
                detail = String(localized: "Asking…")
            }
            rows.append(.card(
                title: address, detail: detail, icon: "monitor",
                control: .buttons([
                    (String(localized: "Ask again"), { shared.refresh(address) }),
                    (String(localized: "Remove"), { shared.remove(address) }),
                ])))
            // each share: searched or not (the same choice as the disk button in the search box)
            for v in c?.status?.volumes ?? [] {
                for share in v.shares where shared.isConnected(address, share) {
                    rows.append(.card(
                        title: share,
                        detail: String(localized: "\(v.letter) \(v.label) on \(address)"),
                        icon: "hard-drive",
                        control: .toggle(get: { shared.isOn(address, share) }, set: { shared.setShare(address, share, on: $0) })))
                }
            }
        }
        rows.append(.card(
            title: String(localized: "Adding a network computer"),
            detail: String(localized: "Right-click one of its shares, in the sidebar or inside it: Include in Instant Search. The computer needs RustFilesPlus Server; its disks are then searched with this Mac's."),
            icon: "monitor",
            control: .none))
        return rows
    }
}
