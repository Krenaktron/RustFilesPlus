import AppKit
import QuickLookThumbnailing

/// Krenaktron fork (owner's report, 2026-12-26): the thumbnails still to be made. Every tile that went by used to be asked of macOS at
/// once and for good: after scrolling past forty layered files on a share, the first picture of the next search came 27 seconds later
/// (0.5 with the old requests cancelled, measured). Now a few are asked for at a time, the tiles on screen first, and what no tile
/// waits for any more is cancelled.
@MainActor
final class ThumbnailQueue {
    /// Who makes the picture. Each kind of work has its own places, so a slow one does not hold up the others.
    private enum Stage { case quickLook, apart, phone }

    private final class Job {
        let path: String, key: String, scale: CGFloat
        let phone: (archive: Archive, inner: String)?
        var stage: Stage
        var waiting: [(item: () -> TileItem?, done: (NSImage) -> Void)] = []
        var running = false
        /// Scrolled past by Auto scroll, which is there to have every thumbnail made: done all the same, after what is on screen.
        var kept = false
        /// Grows when the work is given up: a late "there is none" of the old work says nothing about the file.
        var turn = 0
        var request: QLThumbnailGenerator.Request?

        init(_ path: String, _ key: String, _ scale: CGFloat, _ phone: (archive: Archive, inner: String)?) {
            (self.path, self.key, self.scale, self.phone) = (path, key, scale, phone)
            stage = phone == nil ? .quickLook : .phone
        }

        /// The tiles that still show this file, whether on screen or not.
        var items: [TileItem] { waiting.compactMap { $0.item() }.filter { $0.thumbKey == key } }
        var onScreen: Bool {
            items.contains { $0.viewIfLoaded.map { $0.window != nil && $0.superview != nil && !$0.visibleRect.isEmpty } ?? false }
        }
        /// In a grid, on screen or about to be; a tile the grid put aside is not.
        var inGrid: Bool { items.contains { $0.viewIfLoaded?.superview != nil } }
    }

    /// In the order they were asked for.
    private var jobs: [Job] = []
    private var byKey: [String: Job] = [:]
    /// When the queue is looked at next.
    private var due: Date?

    /// How many at once: macOS makes no more of them per second with twelve than with four (measured on a share).
    private static func places(_ stage: Stage) -> Int { stage == .quickLook ? 6 : 1 }

    var count: Int { jobs.count }
    func has(_ key: String) -> Bool { byKey[key] != nil }

    func add(_ path: String, key: String, scale: CGFloat, item: TileItem, phone: (archive: Archive, inner: String)?, done: @escaping (NSImage) -> Void) {
        let job = byKey[key] ?? {
            let j = Job(path, key, scale, phone)
            byKey[key] = j
            jobs.append(j)
            return j
        }()
        job.waiting.removeAll { $0.item() == nil || $0.item() === item }
        if AutoScroller.shared.isRunning { job.kept = true }
        job.waiting.append(({ [weak item] in item }, done))
        // (the tile is not in the grid yet)
        pump(after: 0.02)
    }

    private func pump(after seconds: Double) {
        let at = Date().addingTimeInterval(seconds)
        if let due, due <= at { return }
        due = at
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated {
            guard self.due == at else { return }
            self.due = nil
            self.pump()
        } }
    }

    private func pump() {
        for job in jobs where job.items.isEmpty && !job.kept && (!job.running || job.stage == .quickLook) {
            giveUp(job)
            remove(job)
        }
        guard !jobs.isEmpty else { return }
        let seen = Set(jobs.filter(\.onScreen).map(\.key))
        for stage in [Stage.quickLook, .apart, .phone] {
            let mine = jobs.filter { $0.stage == stage }
            var free = Self.places(stage) - mine.count(where: \.running)
            var wanted = mine.filter { !$0.running && seen.contains($0.key) }
            // a file scrolled away makes room for one on screen, and waits again
            if stage == .quickLook, wanted.count > free {
                for job in mine.filter({ $0.running && !seen.contains($0.key) }).prefix(wanted.count - free) {
                    giveUp(job)
                    free += 1
                }
            }
            if wanted.count < free { wanted += mine.filter { !$0.running && !seen.contains($0.key) && $0.inGrid } }
            if wanted.count < free { wanted += mine.filter { !$0.running && !seen.contains($0.key) && !$0.inGrid && $0.kept } }
            for job in wanted.prefix(max(free, 0)) { start(job) }
        }
        // scrolling back brings tiles on screen without asking again: looked at while anything waits
        if jobs.contains(where: { !$0.running }) { pump(after: 0.25) }
    }

    private func giveUp(_ job: Job) {
        guard job.running else { return }
        if let r = job.request { QLThumbnailGenerator.shared.cancel(r) }
        job.request = nil
        job.running = false
        job.turn += 1
    }

    private func remove(_ job: Job) {
        byKey[job.key] = nil
        jobs.removeAll { $0 === job }
    }

    private func start(_ job: Job) {
        job.running = true
        let turn = job.turn
        let answer: @MainActor (CGImage?) -> Void = { [weak self] cg in self?.made(cg, job, turn) }
        switch job.stage {
        case .quickLook:
            job.request = Self.quickLook(URL(fileURLWithPath: job.path, isDirectory: false), job.scale, done: answer)
        case .phone:
            guard let phone = job.phone else { return answer(nil) }
            Phones.picture(phone.archive, phone.inner) { cg in Task { @MainActor in answer(cg) } }
        case .apart:
            ApartFiles.copy(job.path, look: false) { file in
                guard let file else { return answer(nil) }
                _ = Self.quickLook(file, job.scale, done: answer)
            }
        }
    }

    private func made(_ cg: CGImage?, _ job: Job, _ turn: Int) {
        // (a picture that came all the same is kept)
        guard cg != nil || job.turn == turn else { return }
        defer { pump(after: 0) }
        // a file macOS lists on a Windows share but cannot open (ApartFiles.swift)
        if cg == nil, job.stage == .quickLook, ApartFiles.may(job.path) {
            job.stage = .apart
            job.running = false
            job.request = nil
            return
        }
        let image = ThumbnailCache.shared.arrived(cg, job.key, job.scale)
        if byKey[job.key] === job { remove(job) }
        if let image { job.waiting.forEach { $0.done(image) } }
    }

    private static func quickLook(_ file: URL, _ scale: CGFloat, done: @escaping @MainActor (CGImage?) -> Void) -> QLThumbnailGenerator.Request {
        let side = TileMetrics.visual
        let request = QLThumbnailGenerator.Request(
            fileAt: file, size: CGSize(width: side, height: side), scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            // (none: the program that wrote the file may have left one in it)
            let cg = rep?.cgImage ?? EmbeddedPictures.thumbnail(file, side: side * scale)
            Task { @MainActor in done(cg) }
        }
        return request
    }
}
