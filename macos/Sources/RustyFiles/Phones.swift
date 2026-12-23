import AppKit

// Krenaktron fork: Android phones (and other MTP devices) on the USB cable (owner's request, 2026-12-23), which neither the Finder nor
// macOS shows but for their photos. The Rust core speaks to them (crates/rf-mac/src/phone.rs, with mtp-rs). A phone is a place like an
// archive: /Phones/<name>/<storage>/…, a path that is not on this Mac; its files are written out when they are opened, copied or
// dragged, and files are sent into the folder shown.

extension Notification.Name {
    static let rfPhonesChanged = Notification.Name("rfPhonesChanged")
}

@MainActor
final class Phones {
    static let shared = Phones()
    nonisolated static let root = "/Phones/"

    /// The phones on the cable now.
    private(set) var list: [PhoneInfo] = []

    func start() {
        // RF_PHONE=<folder> (development, a core built with RF_CORE_FEATURES=virtual-phone): that folder as a phone
        if let dir = ProcessInfo.processInfo.environment["RF_PHONE"] { _ = tryPhone(name: "Pixel Test", dir: dir) }
        // (what the last run fetched for previews)
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: Self.previews) }
        look()
        Thread.detachNewThread {
            guard let watch = try? PhoneWatch.start() else { return }
            while watch.next() {
                // (several pieces of news may come for one phone)
                DispatchQueue.main.async { MainActor.assumeIsolated { Phones.shared.look() } }
            }
        }
    }

    private var looking = false, again = false

    func look() {
        guard !looking else { again = true; return }
        looking = true
        Task.detached(priority: .utility) {
            let now = phones()
            await MainActor.run {
                let me = Phones.shared
                me.looking = false
                me.settle(now)
                if me.again { me.again = false; me.look() }
            }
        }
    }

    private func settle(_ now: [PhoneInfo]) {
        guard now != list else { return }
        let gone = list.filter { !now.contains($0) }
        list = now
        for p in gone {
            // the windows showing it go Home, as for a disk pulled out
            ArchiveStore.forget(Self.url(p))
            for c in AppDelegate.shared.controllers { c.volumeDidUnmount(Self.url(p)) }
        }
        NotificationCenter.default.post(name: .rfPhonesChanged, object: nil)
    }

    nonisolated static func url(_ p: PhoneInfo) -> URL { URL(fileURLWithPath: root + p.name, isDirectory: true) }

    /// Whether `url` is in a phone, and the phone's own place.
    nonisolated static func place(of url: URL) -> ArchivePlace? {
        guard url.isFileURL, url.path.hasPrefix(root) else { return nil }
        let parts = url.path.dropFirst(root.count).split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let name = parts.first else { return nil }
        return ArchivePlace(archive: URL(fileURLWithPath: root + name, isDirectory: true), inner: parts.dropFirst().joined(separator: "/"))
    }

    /// Opens the phone and lists the folder. Waits for the phone: off the main thread.
    nonisolated static func open(_ place: ArchivePlace, cached: Archive?) throws -> Archive {
        let name = place.archive.lastPathComponent
        if let cached {
            try cached.prepare(inner: place.inner)
            return cached
        }
        guard let p = phones().first(where: { url($0).path == place.archive.path || $0.name.compare(name) == .orderedSame }) else { throw ArchiveError.PhoneGone }
        let a = try Archive.phone(id: p.id, path: place.archive.path)
        try a.prepare(inner: place.inner)
        return a
    }

    /// What went wrong, in words.
    nonisolated static func text(_ e: Error, _ name: String) -> String {
        switch e as? ArchiveError {
        case .PhoneBusy: String(localized: "“\(name)” is being used by another app. Close it, or unplug the phone and plug it in again.")
        case .PhoneLocked: String(localized: "Unlock “\(name)” and choose “File transfer” in its USB notification, then refresh.")
        case .PhoneGone: String(localized: "“\(name)” is no longer connected.")
        case .PhoneStuck: String(localized: "“\(name)” stopped answering. Unplug it, plug it in again and choose “File transfer”.")
        case .Failed(let message): message
        default: e.localizedDescription
        }
    }

    /// Pictures the phone keeps of its photos and videos, asked one at a time, the last wanted first (the one on screen now).
    nonisolated static let queue = DispatchQueue(label: "rf-phone-pictures", qos: .userInitiated)
    nonisolated private static let pictured: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "dng", "mp4", "mov", "mkv", "3gp", "webm", "avi", "m4v"]

    nonisolated static func picture(_ archive: Archive, _ inner: String, done: @escaping @Sendable (CGImage?) -> Void) {
        guard pictured.contains((inner as NSString).pathExtension.lowercased()) else { return done(nil) }
        queue.async {
            let image = archive.thumbnail(inner: inner).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap {
                CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 512] as CFDictionary)
            }
            done(image)
        }
    }

    // MARK: previews

    /// The largest file fetched by itself for the preview pane (about three seconds); a larger one shows the phone's small picture.
    nonisolated static let previewLimit: UInt64 = 100 << 20
    nonisolated private static let previews = FileManager.default.temporaryDirectory.appendingPathComponent("rustyfiles-phone-previews", isDirectory: true)
    private static var fetched: [(key: String, file: URL, size: UInt64)] = []

    /// A copy of the phone's file on this Mac, for the preview pane: the one made before, or a new one; nil when there is none, or
    /// another was asked for meanwhile. The last ones are kept, half a gigabyte at most.
    static func previewCopy(_ archive: Archive, _ inner: String, size: UInt64, modifiedMs: Int64, done: @escaping (URL?) -> Void) {
        let key = "\(inner)|\(size)|\(modifiedMs)"
        if let f = fetched.first(where: { $0.key == key }), FileManager.default.fileExists(atPath: f.file.path) { return done(f.file) }
        guard size <= previewLimit else { return done(nil) }
        DispatchQueue.global(qos: .userInitiated).async {
            let dir = previews.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let file = dir.appendingPathComponent((inner as NSString).lastPathComponent)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let ok = (try? archive.peek(inner: inner, dest: file.path, max: previewLimit)) != nil
            if !ok { try? FileManager.default.removeItem(at: dir) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if ok {
                        fetched.append((key, file, size))
                        while fetched.count > 1, fetched.reduce(0, { $0 + $1.size }) > 512 << 20 {
                            try? FileManager.default.removeItem(at: fetched.removeFirst().file.deletingLastPathComponent())
                        }
                    }
                    done(ok ? file : nil)
                }
            }
        }
    }

    /// Does `work` (a copy from or to the phone) off the main thread, with a card that shows how far it is and can stop it.
    static func copying<T: Sendable>(_ archive: Archive, _ title: String, _ name: String, _ work: @escaping @Sendable () throws -> T,
                                     failed: @escaping (String) -> Void, done: @escaping (T) -> Void) {
        var card: StatusCenter.Card?
        // (a short one ends before its card would be read)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                if card == nil { card = StatusCenter.shared.add(title: title, folder: nil) { archive.stopCopy() } }
                let c = archive.copied()
                card?.update(done: c.done, total: c.total)
            }
        }
        Task.detached(priority: .userInitiated) {
            let result = Result { try work() }
            await MainActor.run {
                timer.invalidate()
                switch result {
                case .success(let v):
                    card?.succeed()
                    done(v)
                case .failure(ArchiveError.Stopped): card?.cancelled()
                case .failure(let e):
                    let t = text(e, name)
                    card?.fail(t)
                    failed(t)
                }
            }
        }
    }
}

extension ArchivePlace {
    var isPhone: Bool { archive.path.hasPrefix(Phones.root) }
}
