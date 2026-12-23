import AppKit
import AVFoundation
import AVKit
import ImageIO
import Quartz

/// The preview / details pane at the right of the list (preview.rs): a large picture of the
/// focused item, its name, and its properties. Krenaktron fork: the app draws the picture
/// itself (PreviewViewer), with zoom, move and fit, in place of Quick Look's view; a folder
/// shows its icon and how much is in it. Nothing is read on the main thread.
@MainActor
final class PreviewPane: FlippedView {
    static let minWidth: CGFloat = 220
    static let maxWidth: CGFloat = 720
    static let defaultWidth: CGFloat = 300

    private let visualBox = FlippedView()
    /// Krenaktron fork: drags the picture's height (portrait pictures want more room).
    private let heightHandle = PreviewHeightHandle()
    /// Krenaktron fork: the shown picture's height / width, once read (nil: not a picture or video).
    private var pictureAspect: CGFloat?
    /// Krenaktron fork: draws the preview itself, with zoom, move and fit (in place of Quick
    /// Look's view; see PreviewViewer).
    private let viewer = PreviewViewer()
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(wrappingLabelWithString: "")
    private let rows = FlippedView()
    private let empty = NSTextField(labelWithString: String(localized: "Select an item to preview"))
    private let emptyIcon = NSImageView()
    private let scroll = NSScrollView()
    private let content = FlippedView()
    private var shown: URL?
    private var properties: [(String, String)] = []
    private var generation = 0
    /// The file whose playback last stopped part way, and where (seconds): back on it, the
    /// player is put at that place, so Play goes on from there (issue 326). One for the app,
    /// as the pane of another tab or window may be the one that shows the file next.
    private static var resume: (url: URL, at: Double)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        visualBox.wantsLayer = true
        visualBox.layer?.cornerRadius = Metrics.radius
        visualBox.layer?.masksToBounds = true
        iconView.imageScaling = .scaleProportionallyUpOrDown
        visualBox.addSubview(iconView)
        visualBox.addSubview(viewer)
        viewer.onAspect = { [weak self] aspect in self?.pictureAspect = aspect }
        nameLabel.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        nameLabel.maximumNumberOfLines = 4
        nameLabel.isSelectable = true
        empty.font = Metrics.textSm
        empty.alignment = .center
        emptyIcon.image = Icons.named("panel-right")
        emptyIcon.contentTintColor = .tertiaryLabelColor
        [visualBox, nameLabel, rows, heightHandle].forEach(content.addSubview)
        heightHandle.toolTip = String(localized: "Drag to change the picture's height. Double-click: as large as the pane's width allows.")
        heightHandle.onResize = { [weak self] in self?.needsLayout = true }
        heightHandle.current = { AppSettings.previewPictureHeight }
        heightHandle.fit = { [weak self] in self?.fittedPictureHeight() ?? PreviewPane.defaultPictureHeight }
        scroll.documentView = content
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        [scroll, empty, emptyIcon].forEach(addSubview)
        show(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Under the list (Appearance › Preview pane position): the picture at the left, the
    /// name and properties beside it (preview_wide.rs).
    var atBottom = false { didSet { if atBottom != oldValue { needsLayout = true; needsDisplay = true } } }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let p = Palette.of(self)
        nameLabel.textColor = p.text
        empty.textColor = p.textSecondary
        for pair in rows.subviews.chunked(2) {
            guard pair.count == 2, let key = pair[0] as? NSTextField, let value = pair[1] as? NSTextField else { continue }
            key.textColor = p.textSecondary
            value.textColor = p.text
        }
        needsLayout = true
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // the divider on the side next to the list (`border_l_1`, or `border_t_1` at the bottom)
        let p = Palette.of(self)
        p.divider.setFill()
        (atBottom ? NSRect(x: 0, y: 0, width: bounds.width, height: 1) : NSRect(x: 0, y: 0, width: 1, height: bounds.height)).fill()
    }

    override func layout() {
        super.layout()
        let p = Palette.of(self)
        visualBox.layer?.backgroundColor = p.hover.cgColor
        scroll.frame = atBottom ? NSRect(x: 0, y: 1, width: bounds.width, height: bounds.height - 1) : NSRect(x: 1, y: 0, width: bounds.width - 1, height: bounds.height)
        emptyIcon.frame = NSRect(x: (bounds.width - 32) / 2, y: bounds.height / 2 - 40, width: 32, height: 32)
        empty.frame = NSRect(x: 12, y: bounds.height / 2, width: bounds.width - 24, height: 20)
        empty.textColor = p.textSecondary
        layoutContent()
    }

    /// Krenaktron fork: the picture's height in the pane, dragged with the handle under it.
    static let defaultPictureHeight: CGFloat = 232
    static let minPictureHeight: CGFloat = 120
    static let maxPictureHeight: CGFloat = 3000

    /// Krenaktron fork: the height that shows the whole picture as wide as the pane allows; the
    /// default height for what is not a picture or video.
    private func fittedPictureHeight() -> CGFloat {
        // the width without a scroll bar; a picture that makes the pane scroll brings a scroll
        // bar (with a mouse, "legacy" bars take room), so its width is taken off then: the same
        // height comes out whether the bar is already there or not
        let wide = scroll.frame.width - 24
        guard let pictureAspect, wide > 0 else { return Self.defaultPictureHeight }
        var h = wide * pictureAspect
        if scroll.scrollerStyle == .legacy, h + 12 + 160 > scroll.frame.height {
            h = (wide - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)) * pictureAspect
        }
        return min(max(h.rounded(), Self.minPictureHeight), Self.maxPictureHeight)
    }

    /// `p_3 gap_3`: the picture 232 high (Krenaktron fork: as high as its handle was dragged),
    /// the name, then the property rows.
    private func layoutContent() {
        let details = AppSettings.previewDetails
        nameLabel.isHidden = !details
        rows.isHidden = !details
        heightHandle.isHidden = !details || atBottom
        if !details {
            // only the picture, as large as the pane
            let w = scroll.contentSize.width, h = scroll.contentSize.height
            visualBox.frame = NSRect(x: 12, y: 12, width: w - 24, height: h - 24)
            viewer.frame = visualBox.bounds
            iconView.frame = NSRect(x: (w - 24 - 96) / 2, y: (h - 24 - 96) / 2, width: 96, height: 96)
            content.frame = NSRect(x: 0, y: 0, width: w, height: h)
            return
        }
        if atBottom { return layoutWide() }
        let w = scroll.contentSize.width
        let inner = w - 24
        var y: CGFloat = 12
        let visualH = AppSettings.previewPictureHeight
        visualBox.frame = NSRect(x: 12, y: y, width: inner, height: visualH)
        viewer.frame = visualBox.bounds
        iconView.frame = NSRect(x: (inner - 96) / 2, y: (visualH - 96) / 2, width: 96, height: 96)
        // Krenaktron fork: the handle fills the gap under the picture
        heightHandle.frame = NSRect(x: 12, y: y + visualH, width: inner, height: 12)
        y += visualH + 12
        nameLabel.preferredMaxLayoutWidth = inner
        let nh = nameLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        nameLabel.frame = NSRect(x: 12, y: y, width: inner, height: nh)
        y += nh + 12
        let rh = layoutRows(width: inner)
        rows.frame = NSRect(x: 12, y: y, width: inner, height: rh)
        y += rh + 12
        content.frame = NSRect(x: 0, y: 0, width: w, height: max(y, scroll.contentSize.height))
    }

    private func layoutWide() {
        let w = scroll.contentSize.width, h = scroll.contentSize.height
        let side = min(h - 24, 320, w * 0.4)
        visualBox.frame = NSRect(x: 12, y: 12, width: side, height: side)
        viewer.frame = visualBox.bounds
        iconView.frame = NSRect(x: (side - 96) / 2, y: (side - 96) / 2, width: 96, height: 96)
        let x = 12 + side + 16, inner = w - x - 12
        nameLabel.preferredMaxLayoutWidth = inner
        let nh = nameLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        nameLabel.frame = NSRect(x: x, y: 12, width: inner, height: nh)
        let rh = layoutRows(width: inner)
        rows.frame = NSRect(x: x, y: 12 + nh + 10, width: inner, height: rh)
        content.frame = NSRect(x: 0, y: 0, width: w, height: max(12 + nh + 10 + rh + 12, side + 24, h))
    }

    /// Key 92 wide in the secondary colour, the value beside it (`prop_row`).
    private func layoutRows(width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        for pair in rows.subviews.chunked(2) {
            guard pair.count == 2, let key = pair[0] as? NSTextField, let value = pair[1] as? NSTextField else { continue }
            let vw = width - 92 - 8
            value.preferredMaxLayoutWidth = vw
            let h = max(value.sizeThatFits(NSSize(width: vw, height: 400)).height, 16)
            key.frame = NSRect(x: 0, y: y, width: 92, height: 16)
            value.frame = NSRect(x: 100, y: y, width: vw, height: h)
            y += h + 6
        }
        return max(y - 6, 0)
    }

    // MARK: what it shows

    /// Shows `url` (the focused item), or the empty prompt for nil.
    func show(_ url: URL?) {
        guard url != shown || url == nil else { return }
        stopFetchApart()
        rememberPlace()
        shown = url
        generation += 1
        pictureAspect = nil
        let none = url == nil
        scroll.isHidden = none
        empty.isHidden = !none
        emptyIcon.isHidden = !none
        guard let url else {
            viewer.load(nil)
            return
        }
        // Krenaktron fork: on a network share the list already said what it is, and its properties come from the background
        let remote = Mounts.network(holding: url.path) != nil
        let values = remote ? nil : try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let folder = remote
            ? url.hasDirectoryPath && !ItemDisplay.isPackageDirectory(named: url.lastPathComponent)
            : values?.isDirectory == true && values?.isPackage != true
        nameLabel.stringValue = Mounts.title(url.path)

        if folder {
            viewer.isHidden = true
            viewer.load(nil)
            iconView.isHidden = false
            iconView.image = remote ? NSWorkspace.shared.icon(for: .folder) : NSWorkspace.shared.icon(forFile: url.path)
        } else {
            viewer.isHidden = false
            iconView.isHidden = true
            viewer.load(url, resumeAt: Self.resume?.url == url ? Self.resume?.at : nil)
        }
        viewer.frame = visualBox.bounds
        setProperties(remote ? [] : Self.quickProperties(url, folder: folder, Self.quickPropertiesRaw(url)))
        // Krenaktron fork: the picture's proportions, for the handle's double click
        if !folder {
            let aspectGen = generation
            DispatchQueue.global(qos: .userInitiated).async {
                let aspect = Self.pictureAspect(url)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, self.generation == aspectGen else { return }
                        self.pictureAspect = aspect
                    }
                }
            }
        }
        // the slow ones (folder contents, picture size, duration) come when they are known
        let gen = generation
        if remote, !folder, ApartFiles.may(url.path) {
            // Krenaktron fork: one macOS cannot open there is shown from a copy (after a moment: going through a folder with the arrows,
            // only the item stopped at is asked for)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, gen == self.generation else { return }
                var ended = false
                // a large one takes a while: said so
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self, !ended, gen == self.generation else { return }
                    self.setProperties([(String(localized: "Loading…"), "")] + self.properties)
                    self.needsLayout = true
                }
                ApartFiles.copy(url.path, look: true) { [weak self] file in
                    ended = true
                    guard let self, gen == self.generation else { return }
                    guard let file else {
                        self.setProperties(self.properties.filter { $0.0 != String(localized: "Loading…") })
                        self.needsLayout = true
                        return
                    }
                    self.viewer.load(file, resumeAt: Self.resume?.url == url ? Self.resume?.at : nil)
                    self.viewer.frame = self.visualBox.bounds
                    // the copy's figures, and the original's place
                    let place = String(localized: "Location"), others = [String(localized: "Created"), String(localized: "Accessed")]
                    let known = Self.quickProperties(file, folder: false, Self.quickPropertiesRaw(file)).filter { !others.contains($0.0) }.map {
                        $0.0 == place ? (place, url.deletingLastPathComponent().path.replacingOccurrences(of: "/", with: "/\u{200B}")) : $0
                    }
                    self.setProperties(known)
                    self.needsLayout = true
                    DispatchQueue.global(qos: .userInitiated).async {
                        let aspect = Self.pictureAspect(file), more = Self.slowProperties(file, folder: false)
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                guard gen == self.generation else { return }
                                self.pictureAspect = aspect
                                self.setProperties(known + more)
                                self.needsLayout = true
                            }
                        }
                    }
                }
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let late = remote ? Self.quickPropertiesRaw(url) : nil
            let more = Self.slowProperties(url, folder: folder)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let quick = remote ? Self.quickProperties(url, folder: folder, late) : []
                    guard gen == self.generation, !(quick + more).isEmpty else { return }
                    self.setProperties(self.properties + quick + more)
                }
            }
        }
        needsLayout = true
    }

    /// Krenaktron fork: an item of a phone (owner's report, 2026-12-23: the pane stayed empty): what the list knows of it at once, the
    /// phone's small picture of a photo or a video, then the file itself, fetched when it is not too large.
    func show(phone archive: Archive, _ inner: String, _ item: FileItem, at url: URL) {
        guard url != shown else { return }
        rememberPlace()
        shown = url
        generation += 1
        let gen = generation
        pictureAspect = nil
        scroll.isHidden = false
        empty.isHidden = true
        emptyIcon.isHidden = true
        nameLabel.stringValue = item.name
        viewer.load(nil)
        viewer.isHidden = true
        iconView.isHidden = false
        iconView.image = item.isDir ? NSWorkspace.shared.icon(for: .folder) : NSWorkspace.shared.icon(for: UTType(filenameExtension: item.ext) ?? .data)
        var out = [(String(localized: "Type"), item.isDir ? String(localized: "Folder") : UTType(filenameExtension: item.ext)?.localizedDescription ?? item.ext.uppercased())]
        if !item.isDir { out.append((String(localized: "Size"), formatSize(bytes: item.size))) }
        if item.modifiedMs > 0 { out.append((String(localized: "Modified"), ItemDisplay.date(item.modifiedMs, style: AppSettings.dateStyle))) }
        out.append((String(localized: "Location"), url.deletingLastPathComponent().path.dropFirst(Phones.root.count).replacingOccurrences(of: "/", with: "/\u{200B}")))
        setProperties(out)
        needsLayout = true
        if item.isDir {
            Phones.queue.async {
                let n = archive.itemCount(inner: inner)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, gen == self.generation, let n else { return }
                        self.setProperties(self.properties + [(String(localized: "Contains"), ItemCounts.text(Int(n)))])
                        self.needsLayout = true
                    }
                }
            }
            return
        }
        // (going through a folder with the arrows, only the item stopped at is asked for)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, gen == self.generation else { return }
            Phones.picture(archive, inner) { cg in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, gen == self.generation, let cg, self.viewer.isHidden else { return }
                        self.iconView.image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    }
                }
            }
            Phones.previewCopy(archive, inner, size: item.size, modifiedMs: item.modifiedMs) { [weak self] file in
                guard let self, gen == self.generation, let file else { return }
                self.iconView.isHidden = true
                self.viewer.isHidden = false
                self.viewer.load(file, resumeAt: Self.resume?.url == url ? Self.resume?.at : nil)
                self.viewer.frame = self.visualBox.bounds
                self.needsLayout = true
                DispatchQueue.global(qos: .userInitiated).async {
                    let aspect = Self.pictureAspect(file), more = Self.slowProperties(file, folder: false)
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard gen == self.generation else { return }
                            self.pictureAspect = aspect
                            self.setProperties(self.properties + more)
                            self.needsLayout = true
                        }
                    }
                }
            }
        }
    }

    /// The pane's player, when the shown item is a sound or a video.
    private var player: AVPlayer? { viewer.player }

    /// Settings › Appearance or the player's switch changed autoplay.
    func autoplayChanged() { viewer.autoplayChanged() }

    /// Before the pane shows something else: where the shown file's playback stopped. One that
    /// had hardly begun or was at its end starts over next time (preview.rs `left_at`).
    private func rememberPlace() {
        guard let url = shown, let p = player, let item = p.currentItem else { return }
        let at = p.currentTime().seconds, length = item.duration.seconds
        let edge = 2.0
        if length.isFinite, length > 0, at >= edge, at < length - edge {
            Self.resume = (url, at)
        } else if Self.resume?.url == url {
            Self.resume = nil
        }
        p.pause()
    }

    /// Forgets what it showed, so the next `show` reads it again (the file changed).
    func reload() {
        let u = shown
        shown = nil
        show(u)
    }

    private func setProperties(_ list: [(String, String)]) {
        properties = list
        rows.subviews.forEach { $0.removeFromSuperview() }
        let p = Palette.of(self)
        for (k, v) in list {
            let key = NSTextField(labelWithString: k)
            key.font = Metrics.textXs
            key.textColor = p.textSecondary
            key.lineBreakMode = .byTruncatingTail
            let value = NSTextField(wrappingLabelWithString: v)
            value.font = Metrics.textXs
            value.textColor = p.text
            value.isSelectable = true
            rows.addSubview(key)
            rows.addSubview(value)
        }
        needsLayout = true
    }

    // MARK: properties

    private static let keys: Set<URLResourceKey> = [
        .localizedTypeDescriptionKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey,
        .contentAccessDateKey, .isHiddenKey, .isWritableKey,
    ]

    private static func when(_ d: Date?) -> String? {
        guard let d else { return nil }
        return ItemDisplay.date(Int64(d.timeIntervalSince1970 * 1000), style: AppSettings.dateStyle)
    }

    nonisolated private static func quickPropertiesRaw(_ url: URL) -> URLResourceValues? { try? url.resourceValues(forKeys: keys) }

    /// The box shown when the pointer rests on an item (Explorer's info tip, folder_view.rs
    /// `item_tooltip_text`): its name, then type, size, dates and a picture's dimensions.
    static func hoverDetails(_ url: URL, folder: Bool) -> String {
        let v = quickPropertiesRaw(url)
        var lines = [FileManager.default.displayName(atPath: url.path)]
        func add(_ k: String, _ value: String?) { if let value, !value.isEmpty { lines.append("\(k): \(value)") } }
        add(String(localized: "Type"), v?.localizedTypeDescription ?? (folder ? String(localized: "Folder") : nil))
        if !folder { add(String(localized: "Size"), v?.fileSize.map { formatSize(bytes: UInt64($0)) }) }
        if !folder, let src = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        {
            add(String(localized: "Dimensions"), "\(w) × \(h)")
        }
        add(String(localized: "Modified"), when(v?.contentModificationDate))
        add(String(localized: "Created"), when(v?.creationDate))
        return lines.joined(separator: "\n")
    }

    private static func quickProperties(_ url: URL, folder: Bool, _ v: URLResourceValues?) -> [(String, String)] {
        var out: [(String, String)] = []
        out.append((String(localized: "Type"), v?.localizedTypeDescription ?? (folder ? String(localized: "Folder") : "")))
        if !folder, let s = v?.fileSize { out.append((String(localized: "Size"), formatSize(bytes: UInt64(s)))) }
        if let m = when(v?.contentModificationDate) { out.append((String(localized: "Modified"), m)) }
        if let c = when(v?.creationDate) { out.append((String(localized: "Created"), c)) }
        if let a = when(v?.contentAccessDate) { out.append((String(localized: "Accessed"), a)) }
        // zero-width spaces after each "/" let long paths wrap at folder boundaries
        out.append((String(localized: "Location"), url.deletingLastPathComponent().path.replacingOccurrences(of: "/", with: "/\u{200B}")))
        var attrs: [String] = []
        if v?.isHidden == true { attrs.append(String(localized: "Hidden")) }
        if v?.isWritable == false { attrs.append(String(localized: "Read only")) }
        if !attrs.isEmpty { out.append((String(localized: "Attributes"), attrs.joined(separator: ", "))) }
        return out
    }

    /// Read off the main thread: a folder's contents and size; a picture's dimensions; a
    /// recording's length; Finder tags.
    nonisolated private static func slowProperties(_ url: URL, folder: Bool) -> [(String, String)] {
        var out: [(String, String)] = []
        if folder {
            let n = (try? FileManager.default.contentsOfDirectory(atPath: url.path).count) ?? 0
            out.append((String(localized: "Contains"), n == 1 ? String(localized: "1 item") : String(localized: "\(n) items")))
            // a folder at the root of a disk (Users, System, Applications…) is most of the disk:
            // its size waits for "Calculate size", as in the list (issue 324)
            let parent = url.deletingLastPathComponent()
            let atRoot = parent.path == "/" || ((try? parent.resourceValues(forKeys: [.isVolumeKey]).isVolume) ?? false)
            let isVolume = (try? url.resourceValues(forKeys: [.isVolumeKey]).isVolume) ?? false
            if !atRoot && !isVolume {
                out.append((String(localized: "Size"), formatSize(bytes: folderSize(path: url.path))))
            }
        } else if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        {
            out.append((String(localized: "Dimensions"), "\(w) × \(h)"))
            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any], let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                out.append((String(localized: "Taken"), taken))
            }
            if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any], let model = tiff[kCGImagePropertyTIFFModel] as? String {
                out.append((String(localized: "Camera"), model))
            }
        } else {
            let asset = AVURLAsset(url: url)
            let semaphore = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var seconds: Double = 0
            Task.detached {
                if let d = try? await asset.load(.duration), d.isNumeric { seconds = d.seconds }
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + 2)
            if seconds > 0 {
                let s = Int(seconds.rounded())
                let text = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
                out.append((String(localized: "Length"), text))
            }
        }
        if let tags = try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames, !tags.isEmpty {
            out.append((String(localized: "Tags"), tags.joined(separator: ", ")))
        }
        return out
    }
}

/// The pane's left edge: drag to resize (the pane grows to the left).
@MainActor
final class PreviewResizeHandle: FlippedView {
    var onDrag: ((CGFloat) -> Void)?
    var currentWidth: () -> CGFloat = { PreviewPane.defaultWidth }
    private var start: (x: CGFloat, width: CGFloat)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { start = (event.locationInWindow.x, currentWidth()) }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        onDrag?(min(max(start.width - (event.locationInWindow.x - start.x), PreviewPane.minWidth), PreviewPane.maxWidth))
    }

    override func mouseUp(with event: NSEvent) { start = nil }
}

extension Array {
    func chunked(_ n: Int) -> [[Element]] {
        stride(from: 0, to: count, by: n).map { Array(self[$0..<Swift.min($0 + n, count)]) }
    }
}

// MARK: - Krenaktron fork: the picture's height, dragged under it

extension PreviewPane {
    /// Height / width of a picture (its EXIF orientation applied) or a video; nil for anything else.
    nonisolated static func pictureAspect(_ url: URL) -> CGFloat? {
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0
        {
            // orientations 5 to 8 turn the picture a quarter: width and height swap
            let turned = ((props[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
            return CGFloat(turned ? w / h : h / w)
        }
        // PDFs and Illustrator files (a PDF inside): the first page, its rotation applied
        if let doc = CGPDFDocument(url as CFURL), let page = doc.page(at: 1) {
            let box = page.getBoxRect(.cropBox)
            if box.width > 0, box.height > 0 {
                return page.rotationAngle % 180 == 0 ? box.height / box.width : box.width / box.height
            }
        }
        let asset = AVURLAsset(url: url)
        if let track = asset.tracks(withMediaType: .video).first {
            let size = track.naturalSize.applying(track.preferredTransform)
            let w = abs(size.width), h = abs(size.height)
            if w > 0, h > 0 { return h / w }
        }
        return nil
    }
}

extension AppSettings {
    /// Krenaktron fork: the preview pane's picture height (Settings › backup carries it).
    static var previewPictureHeight: CGFloat {
        get {
            let v = UserDefaults.standard.double(forKey: "previewPictureHeight")
            return v > 0 ? min(max(CGFloat(v), PreviewPane.minPictureHeight), PreviewPane.maxPictureHeight) : PreviewPane.defaultPictureHeight
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: "previewPictureHeight") }
    }
}

/// Krenaktron fork: the bar under the preview pane's picture. Dragged, it makes the picture
/// taller or shorter (portrait pictures want more room); a double click makes it as large as
/// the pane's width allows, and back to the usual height when it already is.
@MainActor
final class PreviewHeightHandle: FlippedView {
    var onResize: (() -> Void)?
    var current: (() -> CGFloat)?
    var fit: (() -> CGFloat)?
    private var start: (y: CGFloat, height: CGFloat)?
    /// The height the last double click gave: a double click while it is still that height goes back.
    private var fittedTo: CGFloat?
    private var hovering = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(t)
        tracking = t
        if start == nil, let w = window {
            let over = bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil))
            if over != hovering { hovering = over }
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { if start == nil { hovering = false } }

    override func mouseDown(with event: NSEvent) {
        let now = current?() ?? PreviewPane.defaultPictureHeight
        if event.clickCount == 2 {
            start = nil
            let target = fit?() ?? PreviewPane.defaultPictureHeight
            let back = abs(target - now) < 1 || fittedTo.map { abs($0 - now) < 1 } == true
            AppSettings.previewPictureHeight = back ? PreviewPane.defaultPictureHeight : target
            fittedTo = back ? nil : AppSettings.previewPictureHeight
            onResize?()
            return
        }
        start = (event.locationInWindow.y, now)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        // the window counts y upwards: dragging down makes the picture taller
        let h = start.height + (start.y - event.locationInWindow.y)
        AppSettings.previewPictureHeight = min(max(h, PreviewPane.minPictureHeight), PreviewPane.maxPictureHeight).rounded()
        onResize?()
    }

    override func mouseUp(with event: NSEvent) {
        start = nil
        hovering = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func draw(_ dirtyRect: NSRect) {
        // a short grip always, the accent line across while under the pointer or dragged
        let p = Palette.of(self)
        if hovering || start != nil {
            p.accent.setFill()
            NSRect(x: 0, y: bounds.midY - 1, width: bounds.width, height: 2).fill()
        } else {
            p.textTertiary.withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect: NSRect(x: bounds.midX - 14, y: bounds.midY - 1.5, width: 28, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}


