import AppKit
import Network
import SystemConfiguration

// Krenaktron fork: the computers of the local network in the sidebar (owner's request, 2026-12-19: the Finder shows them,
// the app did not). Windows computers answer a WS-Discovery question (what the Windows Explorer itself asks) and say their
// name by NetBIOS; Macs, NAS and Linux announce their file sharing by Bonjour. Nothing is opened on a computer until it is
// clicked: macOS connects then, with its own window for the name and password.

extension Notification.Name {
    static let rfNetworkPlacesChanged = Notification.Name("rfNetworkPlacesChanged")
}

@MainActor
final class NetworkPlaces {
    static let shared = NetworkPlaces()

    struct Share: Equatable {
        let name: String
        /// Where it is mounted on this Mac, when it is.
        let mount: URL?
    }

    struct Computer: Equatable {
        let name: String
        /// What its smb:// address says: an IP address, or a Bonjour name.
        let host: String
        /// The shares known without asking for a password: the mounted ones, and all of them when it has RustFilesPlus Server.
        let shares: [Share]
        var url: URL? { NetworkPlaces.url(host, nil) }
    }

    private(set) var computers: [Computer] = []

    /// Windows computers by IP address: their name, and the looks in a row they did not answer.
    private var windows: [String: (name: String, misses: Int)] = [:]
    /// The names announced by Bonjour.
    private var announced: [String] = []
    private var browser: NWBrowser?
    private var timer: Timer?
    private var looking = false

    func start() {
        let b = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: nil), using: NWParameters())
        b.browseResultsChangedHandler = { results, _ in
            let names = results.compactMap { r -> String? in
                if case .service(let name, _, _, _) = r.endpoint { name } else { nil }
            }
            MainActor.assumeIsolated {
                NetworkPlaces.shared.announced = Array(Set(names)).sorted()
                NetworkPlaces.shared.settle()
            }
        }
        b.start(queue: .main)
        browser = b
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { NetworkPlaces.shared.settle() } }
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { NetworkPlaces.shared.look() } }
        for name in [Notification.Name.rfNetServersChanged, .rfNtfsIndexChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { NetworkPlaces.shared.settle() } }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NetworkPlaces.shared.look() }
        }
        // one small question a minute, only while the app is in front and the section is shown
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { if NSApp.isActive { NetworkPlaces.shared.look() } }
        }
        look()
    }

    /// The name of the computer at `host`, once the network said it.
    func name(ofHost host: String) -> String? { computers.first { $0.host.lowercased() == host.lowercased() }?.name }

    /// Asks the network which Windows computers are there (3 s, off the main thread).
    func look() {
        guard !looking, AppSettings.showsSection(.network) else { return }
        looking = true
        let known = windows.mapValues(\.name)
        Task.detached(priority: .utility) {
            let found = WindowsDiscovery.computers(known: known)
            await MainActor.run {
                let me = NetworkPlaces.shared
                me.looking = false
                for (ip, name) in found { me.windows[ip] = (name, 0) }
                // a computer that misses one answer is not gone: three in a row
                for ip in me.windows.keys where found[ip] == nil { me.windows[ip]?.misses += 1 }
                me.windows = me.windows.filter { $0.value.misses < 3 }
                me.settle()
            }
        }
    }

    /// Makes the list from what is known now; the sidebars are told only when it changed.
    private func settle() {
        let mounted = Self.mountedShares()
        var out: [Computer] = []
        func add(_ name: String, host: String, also: [String]) {
            let names = Set(([host] + also).map { $0.lowercased() })
            let mine = mounted.filter { names.contains($0.host) }
            var shares = mine.map { Share(name: $0.share, mount: $0.url) }
            for s in NetServers.shared.shares(ofHosts: names) where !shares.contains(where: { $0.name.caseInsensitiveCompare(s) == .orderedSame }) {
                shares.append(Share(name: s, mount: nil))
            }
            shares.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            out.append(Computer(name: name, host: mine.first?.host ?? host, shares: shares))
        }
        var taken = Set<String>()
        for (ip, c) in windows {
            taken.insert(c.name.lowercased())
            add(c.name, host: ip, also: [c.name, c.name + ".local"])
        }
        let me = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? ""
        for n in announced where n != me && !taken.contains(n.lowercased()) {
            add(n, host: n + "._smb._tcp.local", also: [n, n + ".local"])
        }
        // a share mounted from a computer that does not announce itself: the computer is there all the same
        let seen = Set(out.flatMap { c in c.shares.compactMap { $0.mount?.path } })
        for host in Set(mounted.filter { !seen.contains($0.url.path) }.map(\.host)) { add(host, host: host, also: []) }
        out.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard out != computers else { return }
        computers = out
        NotificationCenter.default.post(name: .rfNetworkPlacesChanged, object: nil)
    }

    private static func mountedShares() -> [(host: String, share: String, url: URL)] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeURLForRemountingKey], options: [.skipHiddenVolumes]) ?? []).compactMap { url in
            guard let r = try? url.resourceValues(forKeys: [.volumeURLForRemountingKey]).volumeURLForRemounting,
                  r.scheme?.lowercased().hasPrefix("smb") == true, let host = r.host else { return nil }
            let share = r.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return share.isEmpty ? nil : (host.lowercased(), share, url)
        }
    }

    nonisolated static func url(_ host: String, _ share: String?) -> URL? {
        var c = URLComponents()
        c.scheme = "smb"
        c.host = host
        if let share { c.path = "/" + share }
        return c.url
    }

    // MARK: the sidebar's rows

    /// The computers opened in the sidebar, by name, kept across starts.
    private static var open: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "networkExpanded") ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: "networkExpanded") }
    }

    static func toggle(_ item: SidebarView.Item) {
        if open.contains(item.title) { open.remove(item.title) } else { open.insert(item.title) }
        NotificationCenter.default.post(name: .rfNetworkPlacesChanged, object: nil)
    }

    static func items() -> [SidebarView.Item] {
        shared.computers.flatMap { c -> [SidebarView.Item] in
            let isOpen = open.contains(c.name) && !c.shares.isEmpty
            var out = [SidebarView.Item(kind: .network, title: c.name, icon: "monitor", url: c.url, expandable: !c.shares.isEmpty, expanded: isOpen)]
            if isOpen {
                out += c.shares.map { s in
                    var i = SidebarView.Item(kind: .network, title: s.name, icon: "server", url: s.mount ?? url(c.host, s.name), depth: 1)
                    i.away = s.mount == nil
                    return i
                }
            }
            return out
        }
    }

    /// A click on a row that is not a folder yet: a computer whose shares are known opens and closes; one whose shares are
    /// not is connected to (macOS asks which share); a share not mounted is mounted and shown.
    static func clicked(_ item: SidebarView.Item, window: NSWindow?, then show: @escaping (URL) -> Void) {
        if item.expandable { return toggle(item) }
        guard let url = item.url else { return }
        ConnectServer.mount(url, window: window, then: show)
    }

    /// The menu of a computer, and of a share not mounted.
    static func menu(_ item: SidebarView.Item, window: NSWindow?, then show: @escaping (URL) -> Void) -> NSMenu? {
        guard let url = item.url else { return nil }
        let b = MenuBuilder()
        b.add(String(localized: "Connect"), "server") { ConnectServer.mount(url, window: window, then: show) }
        b.add(String(localized: "Copy path"), "clipboard-copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
        b.separator()
        b.add(String(localized: "Refresh"), "refresh-cw") { shared.look() }
        return b.done()
    }
}

/// The Windows computers (and the NAS that answer like one) of the local network: a WS-Discovery question to every
/// computer, then the NetBIOS name of each that says it is a computer. Blocking: call it off the main thread.
enum WindowsDiscovery {
    /// IP address → name. A name already `known` is not asked again.
    nonisolated static func computers(known: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for ip in probe() { out[ip] = known[ip].flatMap { $0 == ip ? nil : $0 } ?? netbiosName(ip) ?? ip }
        return out
    }

    nonisolated private static func address(_ ip: String, _ port: UInt16) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = inet_addr(ip)
        return a
    }

    nonisolated private static func send(_ fd: Int32, _ bytes: [UInt8], to ip: String, _ port: UInt16) {
        var a = address(ip, port)
        _ = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }

    /// One answer, or nil when none came within the socket's time.
    nonisolated private static func receive(_ fd: Int32) -> (bytes: [UInt8], from: String)? {
        var buf = [UInt8](repeating: 0, count: 65536)
        var a = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = withUnsafeMutablePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
        }
        guard n > 0, let from = inet_ntoa(a.sin_addr) else { return nil }
        return (Array(buf[0..<n]), String(cString: from))
    }

    nonisolated private static func udp(wait ms: Int32) -> Int32? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        var t = timeval(tv_sec: Int(ms / 1000), tv_usec: (ms % 1000) * 1000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    /// The addresses that answer "I am a computer" (printers and cameras answer too, with another type).
    nonisolated private static func probe() -> Set<String> {
        guard let fd = udp(wait: 500) else { return [] }
        defer { close(fd) }
        let ask = """
            <?xml version="1.0" encoding="utf-8"?><soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope" \
            xmlns:wsa="http://schemas.xmlsoap.org/ws/2004/08/addressing" xmlns:wsd="http://schemas.xmlsoap.org/ws/2005/04/discovery" \
            xmlns:wsdp="http://schemas.xmlsoap.org/ws/2006/02/devprof"><soap:Header>\
            <wsa:To>urn:schemas-xmlsoap-org:ws:2005:04:discovery</wsa:To>\
            <wsa:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</wsa:Action>\
            <wsa:MessageID>urn:uuid:\(UUID().uuidString.lowercased())</wsa:MessageID></soap:Header>\
            <soap:Body><wsd:Probe><wsd:Types>wsdp:Device</wsd:Types></wsd:Probe></soap:Body></soap:Envelope>
            """
        // twice: a multicast question can be lost
        for _ in 0..<2 { send(fd, Array(ask.utf8), to: "239.255.255.250", 3702) }
        var out = Set<String>()
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            guard let r = receive(fd) else { continue }
            if isComputer(String(decoding: r.bytes, as: UTF8.self)) { out.insert(r.from) }
        }
        return out
    }

    /// `<wsd:Types>wsdp:Device pub:Computer</wsd:Types>`, whatever the prefixes are.
    nonisolated static func isComputer(_ answer: String) -> Bool {
        guard let open = answer.range(of: "Types>"), let close = answer.range(of: "</", range: open.upperBound..<answer.endIndex) else { return false }
        return answer[open.upperBound..<close.lowerBound].split(separator: " ").contains { $0.hasSuffix(":Computer") }
    }

    nonisolated private static func netbiosName(_ ip: String) -> String? {
        guard let fd = udp(wait: 700) else { return nil }
        defer { close(fd) }
        // a node status question (RFC 1002 4.2.17) for the name "*"
        let ask: [UInt8] = [0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0x20] + Array("CK".utf8) + [UInt8](repeating: 0x41, count: 30) + [0, 0, 0x21, 0, 1]
        for _ in 0..<2 {
            send(fd, ask, to: ip, 137)
            if let r = receive(fd), r.from == ip, let name = name(inStatus: r.bytes) { return name }
        }
        return nil
    }

    /// The computer's name in a node status answer: the first unique name of kind 0 (the group is the workgroup).
    nonisolated static func name(inStatus b: [UInt8]) -> String? {
        guard b.count > 57 else { return nil }
        for i in 0..<Int(b[56]) {
            let at = 57 + i * 18
            guard at + 18 <= b.count else { return nil }
            let group = b[at + 16] & 0x80 != 0
            if b[at + 15] == 0, !group {
                let n = String(decoding: b[at..<at + 15], as: UTF8.self).trimmingCharacters(in: .whitespaces.union(.controlCharacters))
                return n.isEmpty ? nil : n
            }
        }
        return nil
    }
}
