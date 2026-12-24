import CoreServices
import Foundation

/// Krenaktron fork (owner's idea, 2026-12-23): files cut here and pasted by another program stayed faded for ever. macOS tells nobody that
/// something was pasted (and on a Mac with a clipboard history every reader but the first is hidden), but the pasted files do appear
/// somewhere: while a cut waits, and only then, the file system's own notices are looked through for new items with the cut ones' names.
/// Nothing is read, asked of a disk or polled, and no permission is needed.
final class CutWatch: @unchecked Sendable {
    /// Name (accents with their letters) → the paths cut under it.
    private let cut: [String: Set<String>]
    private let found: @Sendable () -> Void
    private let queue = DispatchQueue(label: "rf.cut-watch", qos: .utility)
    private var stream: FSEventStreamRef?
    private var settled: DispatchWorkItem?

    /// `found` is called, on a queue of its own, once the pasted files stopped arriving.
    init?(_ paths: Set<String>, found: @escaping @Sendable () -> Void) {
        cut = Dictionary(grouping: paths) { ($0 as NSString).lastPathComponent.precomposedStringWithCanonicalMapping }.mapValues(Set.init)
        self.found = found
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagIgnoreSelf
        guard let s = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let me = Unmanaged<CutWatch>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as! [String]
            for i in 0..<count { me.seen(paths[i], Int(flags[i])) }
        }, &context, ["/"] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, FSEventStreamCreateFlags(flags)) else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
    }

    /// Ends it; no call comes after this returns.
    func stop() {
        queue.sync {
            settled?.cancel()
            guard let s = stream else { return }
            stream = nil
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
    }

    private func seen(_ path: String, _ flags: Int) {
        guard flags & (kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed) != 0,
            let from = cut[(path as NSString).lastPathComponent.precomposedStringWithCanonicalMapping]
        else { return }
        // the system disk's files are told of under its real place too
        let place = path.replacingOccurrences(of: "/System/Volumes/Data/", with: "/", options: .anchored)
        let same = { (p: String) in p.precomposedStringWithCanonicalMapping == place.precomposedStringWithCanonicalMapping }
        // (one that left its folder is told of at its old place: it was moved)
        var s = stat()
        guard !from.contains(where: same) || lstat(path, &s) != 0 else { return }
        settled?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.found() }
        settled = work
        queue.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
}
