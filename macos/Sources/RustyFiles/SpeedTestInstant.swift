import AppKit

// Krenaktron fork (owner's request, 2026-12-19): the instant search's own speed test, under the folder listing one. On each
// NTFS disk connected now, on this Mac or on a network computer with RustFilesPlus Server, the same files are looked for in
// the same place twice: by the instant search (the disk's file table, the middle of three runs) and by the standard search,
// which walks the folders. Walking a big disk takes minutes: it is stopped after 20 s, and the result says so. Read only.

@MainActor
final class InstantSpeedTest {
    static let shared = InstantSpeedTest()

    struct Place {
        let name: String
        let path: String
        let indexes: [NtfsIndex]
        let servers: [NetServer]
    }

    struct Row {
        let name: String
        let instant: Double
        let found: Int
        let standard: Double
        /// The standard search went through every folder before the time was up.
        let finished: Bool
        let folders: UInt64
    }

    enum State {
        case idle
        case running(String)
        case done([Row])
    }

    private(set) var state: State = .idle {
        didSet { NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": "speedTest"]) }
    }
    private var cancelled = false

    var isRunning: Bool { if case .running = state { true } else { false } }

    func stop() { cancelled = true }

    nonisolated private static let query = "*.jpg"
    /// How long the standard search may walk a disk, in seconds.
    nonisolated private static let limit = 20.0

    /// What the instant search covers now: this Mac's NTFS disks, then the connected shares that are checked.
    static var places: [Place] {
        NtfsDisks.shared.ready.map { Place(name: URL(fileURLWithPath: $0.mount()).lastPathComponent, path: $0.mount(), indexes: [$0], servers: []) }
            + NetServers.shared.ready.flatMap { s in
                let a = s.address()
                return NetServers.shared.connectedDisks(a).filter { $0.disk.state == "ready" }.flatMap(\.shares)
                    .filter { NetServers.shared.isOn(a, $0) }
                    .compactMap { share in
                        NetServers.shared.mountPath(a, share).map { Place(name: share, path: $0, indexes: [], servers: [s]) }
                    }
            }
    }

    func run() {
        let places = Self.places
        guard !isRunning, !SpeedTest.shared.isRunning, let first = places.first else { return }
        cancelled = false
        state = .running(first.name)
        Task.detached(priority: .userInitiated) {
            var rows: [Row] = []
            for p in places {
                await MainActor.run { InstantSpeedTest.shared.state = .running(p.name) }
                var times: [Double] = []
                var found = 0
                for _ in 0..<3 {
                    let t = Date()
                    let f = ntfsSearch(indexes: p.indexes, servers: p.servers, query: Self.query, under: p.path, subfolders: true, label: "", column: .name, ascending: true, foldersFirst: true, showHidden: false, excluded: [])
                    times.append(Date().timeIntervalSince(t) * 1000)
                    found = Int(f.total())
                }
                let t = Date()
                let job = SearchJob.start(root: p.path, query: Self.query, includeHidden: false, subfolders: true)
                while !job.isDone(), Date().timeIntervalSince(t) < Self.limit {
                    if await MainActor.run(body: { InstantSpeedTest.shared.cancelled }) { break }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                let (finished, walked) = (job.isDone(), Date().timeIntervalSince(t) * 1000)
                let folders = job.foldersSeen()
                job.cancel()
                if await MainActor.run(body: { InstantSpeedTest.shared.cancelled }) {
                    await MainActor.run { InstantSpeedTest.shared.state = .idle }
                    return
                }
                rows.append(Row(name: p.name, instant: times.sorted()[1], found: found, standard: walked, finished: finished, folders: folders))
            }
            let done = rows
            await MainActor.run { InstantSpeedTest.shared.state = .done(done) }
        }
    }

    static func rows() -> [SettingsRow] {
        let t = shared
        let detail: String
        var buttons: [(String, () -> Void)] = [(String(localized: "Run the test"), { t.run() })]
        switch t.state {
        case .running(let name):
            detail = name + "…"
            buttons = [(String(localized: "Stop"), { t.stop() })]
        case .idle where places.isEmpty:
            detail = String(localized: "No NTFS disk connected")
            buttons = []
        case .idle, .done:
            detail = String(localized: "Looks for \(query) on each connected NTFS disk, on this Mac or on a network computer, with the instant search (the disk’s file table) and with the standard search, which walks the folders for 20 seconds at most. Up to half a minute per disk.")
        }
        if SpeedTest.shared.isRunning { buttons = [] }
        var out: [SettingsRow] = [.card(title: String(localized: "Instant search speed"), detail: detail, icon: "zap", control: .buttons(buttons))]
        if case .done(let results) = t.state {
            func time(_ v: Double) -> String { v >= 1000 ? String(format: "%.2f s", v / 1000) : String(format: "%.0f ms", v) }
            out.append(.table(
                title: String(localized: "Results"), detail: nil, icon: nil,
                entries: results.map { r in
                    let x = r.standard / max(r.instant, 0.01)
                    var faster = x >= 1 ? String(localized: "\(String(format: x >= 10 ? "%.0f" : "%.1f", x))× faster") : String(localized: "slower")
                    // the standard search had not finished: at least this much
                    if !r.finished, x >= 1 { faster = "> " + faster }
                    let standard = r.finished ? String(localized: "standard search \(time(r.standard))")
                        : String(localized: "standard search not finished after \(time(r.standard)) (\(r.folders.formatted()) folders)")
                    return (r.name, String(localized: "\(r.found.formatted()) found in \(time(r.instant))") + " · \(standard) · \(faster)", nil)
                },
                empty: "", rowActions: [], buttons: []))
        }
        return out
    }
}
