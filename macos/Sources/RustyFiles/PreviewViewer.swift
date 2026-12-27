import AppKit
import AVFoundation
import ImageIO
import PDFKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Krenaktron fork: the preview pane's picture, drawn by the app itself, so any preview can be
/// zoomed (pinch, or ⌘ / ⌥ with the scroll wheel), moved (drag, or scroll once it is larger than
/// the box) and fitted back (the button, or a double click), and always sits in the middle of
/// its box. Quick Look's view drew in a process of its own: it could not be zoomed from here,
/// put Word files at the box's top, and under Settings › Appearance › Interface scale other
/// than 100 % came out shrunk in a corner, blank, or froze the window.
///
/// - pictures (Photoshop files too): ImageIO, up to 4096 px on the long side
/// - PDFs and Illustrator files: drawn from the page itself (sharp at any zoom), page buttons
/// - Word, RTF and OpenDocument text: their text laid out on A4 pages, page buttons
/// - text and code: the text itself, wrapped to the box
/// - Markdown: formatted (headings, lists, quotes, code, tables, links), without its marks
/// - videos and sounds: the app's own player, with play, a time bar and the time
/// - anything else (Word, Excel, Pages, Keynote, fonts…): the picture macOS makes of it
@MainActor
final class PreviewViewer: FlippedView {
    /// The picture's height / width once known, for the pane's height handle.
    var onAspect: ((CGFloat) -> Void)?
    private(set) var player: AVPlayer?

    private let scroll = ViewerScrollView()
    private let clip = CenteringClipView()
    private let bar = FlippedView()
    /// The line between the picture and the player's controls.
    private let barLine = NSView()
    /// The player's controls sit under the picture, not over it.
    private static let playerHeight: CGFloat = 32
    private let fitButton = IconButton(icon: "scan", size: NSSize(width: 26, height: 26), iconSize: 14)
    private let prevButton = IconButton(icon: "chevron-left", size: NSSize(width: 26, height: 26), iconSize: 14)
    private let nextButton = IconButton(icon: "chevron-right", size: NSSize(width: 26, height: 26), iconSize: 14)
    private let playButton = IconButton(icon: "play", size: NSSize(width: 26, height: 26), iconSize: 14)
    private let pageLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let timeBar = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let autoSwitch = NSSwitch()
    private let autoLabel = NSTextField(labelWithString: String(localized: "Autoplay"))

    private enum Kind { case none, picture, pdf, text, media }
    private var kind = Kind.none
    private var natural = NSSize.zero
    /// How large it is shown: 1 = its own size (text: as wide as the box). Done by sizing the
    /// view, not with NSScrollView's magnification, which under the interface scale drew it
    /// larger than it measured.
    private var zoomLevel: CGFloat = 1
    private var fitted = true
    private var generation = 0
    private var pdf: PDFDocument?
    /// Word, RTF, OpenDocument: the text laid out in A4 pages.
    private var textPages: TextPages?
    private var page = 0
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var lastWidth: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        scroll.contentView = clip
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.viewer = self
        clip.drawsBackground = false
        clip.viewer = self
        addSubview(scroll)
        // ⌥ held: a sheet over the page that takes the drag, so the text never gets it
        clip.shield.isHidden = true
        addSubview(clip.shield)
        bar.wantsLayer = true
        bar.layer?.cornerRadius = Metrics.radius
        bar.layer?.borderWidth = 1
        for b in [fitButton, prevButton, nextButton, playButton] { bar.addSubview(b) }
        for l in [pageLabel, timeLabel] {
            l.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            l.alignment = .center
            bar.addSubview(l)
        }
        barLine.wantsLayer = true
        bar.addSubview(barLine)
        autoSwitch.controlSize = .mini
        autoSwitch.target = self
        autoSwitch.action = #selector(autoplaySwitched(_:))
        autoSwitch.toolTip = String(localized: "Play videos and sounds in the preview pane at once")
        autoLabel.font = NSFont.systemFont(ofSize: 10)
        bar.addSubview(autoSwitch)
        bar.addSubview(autoLabel)
        timeBar.controlSize = .small
        timeBar.target = self
        timeBar.action = #selector(seek(_:))
        bar.addSubview(timeBar)
        addSubview(bar)
        fitButton.toolTip = String(localized: "Fit the whole picture in the box. Zoom: pinch, or ⌘ or ⌥ with the scroll wheel. Move: drag. Double-click: zoom in or fit.")
        prevButton.toolTip = String(localized: "Previous Page")
        nextButton.toolTip = String(localized: "Next Page")
        fitButton.action = { [weak self] _ in self?.fit() }
        prevButton.action = { [weak self] _ in self?.turn(-1) }
        nextButton.action = { [weak self] _ in self?.turn(1) }
        playButton.action = { [weak self] _ in self?.togglePlay() }
        updateBar()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: showing

    /// Shows `url` (nil: nothing). `resumeAt`: where a video or sound left off last time.
    func load(_ url: URL?, resumeAt: Double? = nil) {
        generation += 1
        unload()
        guard let url else { return }
        let gen = generation
        let type = UTType(filenameExtension: url.pathExtension.lowercased())
        let ext = url.pathExtension.lowercased()
        if Self.pagedText.contains(ext) {
            loadPaged(url, gen: gen)
        } else if Self.markdownTypes.contains(ext) {
            loadText(url, markdown: true, gen: gen)
        } else if ext == "psb" {
            loadLarge(url, gen: gen)
        } else if ext == "ai" || type?.conforms(to: .pdf) == true {
            DispatchQueue.global(qos: .userInitiated).async {
                let doc = PDFDocument(url: url)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, gen == self.generation else { return }
                        if let doc, doc.pageCount > 0 { self.showPDF(doc) } else { self.loadPicture(url, gen: gen) }
                    }
                }
            }
        } else if type?.conforms(to: .audiovisualContent) == true {
            showMedia(url, resumeAt: resumeAt, gen: gen)
        } else if let type, type.conforms(to: .text), !type.conforms(to: .html) {
            loadText(url, markdown: false, gen: gen)
        } else {
            loadPicture(url, gen: gen)
        }
    }

    private func unload() {
        looking?.end()
        looking = nil
        if let o = timeObserver { player?.removeTimeObserver(o) }
        timeObserver = nil
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        endObserver = nil
        player?.pause()
        player = nil
        pdf = nil
        textPages = nil
        kind = .none
        natural = .zero
        fitted = true
        scroll.documentView = nil
        zoomLevel = 1
        updateBar()
    }

    /// Krenaktron fork: whether a long read in the background is still wanted.
    private final class Look: @unchecked Sendable {
        private let lock = NSLock()
        private var over = false
        func end() { lock.withLock { over = true } }
        var wanted: Bool { lock.withLock { !over } }
    }
    private var looking: Look?

    /// Krenaktron fork: a large Photoshop document: the small picture in it at once, then the whole one, which takes some seconds in a
    /// file of a gigabyte on a share. (Handed such a file, macOS lays out every point of it: gigabytes of memory, and nothing to see.)
    private func loadLarge(_ url: URL, gen: Int) {
        let look = Look()
        looking = look
        DispatchQueue.global(qos: .userInitiated).async {
            var any = false
            for large in [false, true] {
                guard look.wanted else { return }
                let cg = EmbeddedPictures.picture(url, large: large, wanted: { look.wanted })
                any = any || cg != nil
                let none = large && !any
                guard cg != nil || none else { continue }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, gen == self.generation else { return }
                        // (one looked at closely by now is not taken away)
                        if let cg, !large || self.fitted { self.showPicture(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))) }
                        if none { self.loadThumbnail(url, gen: gen) }
                    }
                }
            }
        }
    }

    /// A picture: ImageIO first (pictures, Photoshop files), else the picture macOS makes of
    /// the file (Word, Excel, Pages, fonts…), else its icon.
    private func loadPicture(_ url: URL, gen: Int) {
        DispatchQueue.global(qos: .userInitiated).async {
            // Krenaktron fork: or the one inside the file (EPS, InDesign, CorelDRAW)
            let image = Self.decode(url) ?? EmbeddedPictures.picture(url, large: true).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, gen == self.generation else { return }
                    if let image { return self.showPicture(image) }
                    self.loadThumbnail(url, gen: gen)
                }
            }
        }
    }

    nonisolated private static func decode(_ url: URL) -> NSImage? {
        let type = UTType(filenameExtension: url.pathExtension.lowercased())
        guard type?.conforms(to: .image) == true, let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // an animated GIF keeps its frames (the image view plays them)
        if type?.conforms(to: .gif) == true, CGImageSourceGetCount(src) > 1, let data = try? Data(contentsOf: url) {
            return NSImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private func loadThumbnail(_ url: URL, gen: Int) {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 1600, height: 1600), scale: 2, representationTypes: .all)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            let cg = rep?.cgImage
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, gen == self.generation else { return }
                    if let cg {
                        self.showPicture(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                    } else {
                        let icon = NSWorkspace.shared.icon(forFile: url.path)
                        icon.size = NSSize(width: 256, height: 256)
                        self.showPicture(icon)
                    }
                }
            }
        }
    }

    private func showPicture(_ image: NSImage) {
        let v = PictureView()
        v.imageScaling = .scaleAxesIndependently
        v.animates = true
        v.image = image
        v.frame = NSRect(origin: .zero, size: image.size)
        present(v, kind: .picture, size: image.size)
    }

    private func showPDF(_ doc: PDFDocument) {
        pdf = doc
        page = 0
        present(PageSurface(), kind: .pdf, size: .zero)
        showPage()
    }

    private var pageCount: Int { pdf?.pageCount ?? textPages?.containers.count ?? 0 }

    private func showPage() {
        guard let v = scroll.documentView as? PageSurface else { return }
        let size: NSSize
        if let pdf, let p = pdf.page(at: page) {
            v.pdfPage = p
            let b = p.bounds(for: .cropBox)
            size = p.rotation % 180 == 0 ? b.size : NSSize(width: b.height, height: b.width)
        } else if let t = textPages, page < t.containers.count {
            v.text = (t, page)
            size = TextPages.paper
        } else {
            return
        }
        v.frame = NSRect(origin: .zero, size: size)
        natural = size
        pageLabel.stringValue = "\(page + 1) / \(pageCount)"
        prevButton.isEnabled = page > 0
        nextButton.isEnabled = page < pageCount - 1
        if size.width > 0 { onAspect?(size.height / size.width) }
        updateBar()
        fit()
    }

    /// Word, RTF and OpenDocument text. macOS's own picture of a Word file is only the top of
    /// its text cut to a page's shape, so the pages are laid out here (A4): the line breaks are
    /// the Mac's, not Word's own. A Word file is read through Quick Look's own converter
    /// (`qlmanage -p -o`, the HTML its preview shows, in about 50 ms), which keeps the header and
    /// the fonts; macOS's Word reader drops both. Without it, that reader.
    nonisolated static let pagedText: Set<String> = ["doc", "docx", "dot", "dotx", "odt", "rtf", "rtfd", "wordml"]

    private func loadPaged(_ url: URL, gen: Int) {
        let word = ["doc", "docx", "dot", "dotx", "wordml"].contains(url.pathExtension.lowercased())
        DispatchQueue.global(qos: .userInitiated).async {
            let html = word ? Self.quickLookHTML(url) : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, gen == self.generation else { return }
                    // HTML is read with WebKit, which wants the main thread
                    let fromHTML = html.flatMap {
                        try? NSAttributedString(data: $0, options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil)
                    }
                    DispatchQueue.global(qos: .userInitiated).async {
                        let text = fromHTML ?? (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))
                        let pages = text.map(TextPages.init)
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated { [weak self] in
                                guard let self, gen == self.generation else { return }
                                guard let pages, !pages.containers.isEmpty else { return self.loadThumbnail(url, gen: gen) }
                                self.textPages = pages
                                self.page = 0
                                self.present(PageSurface(), kind: .pdf, size: .zero)
                                self.showPage()
                            }
                        }
                    }
                }
            }
        }
    }

    /// The HTML Quick Look's Word converter makes of `url`, or nil (5 s at most).
    nonisolated private static func quickLookHTML(_ url: URL) -> Data? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rfp-preview-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        // it writes into the folder only if the folder is there
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        p.arguments = ["-p", "-o", dir.path, url.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let deadline = Date().addingTimeInterval(5)
        while p.isRunning, Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return nil }
        let html = dir.appendingPathComponent(url.lastPathComponent + ".qlpreview/Preview.html")
        guard let data = try? Data(contentsOf: html), !data.isEmpty else { return nil }
        return data
    }

    private func turn(_ by: Int) {
        guard pageCount > 0 else { return }
        let to = min(max(page + by, 0), pageCount - 1)
        guard to != page else { return }
        page = to
        showPage()
    }

    nonisolated static let markdownTypes: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn"]

    private func loadText(_ url: URL, markdown: Bool, gen: Int) {
        DispatchQueue.global(qos: .userInitiated).async {
            let text = Self.readText(url, markdown: markdown)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, gen == self.generation else { return }
                    guard let text else { return self.loadThumbnail(url, gen: gen) }
                    self.showText(text, rich: false)
                }
            }
        }
    }

    /// At most 2 MB of it: a preview, not an editor.
    nonisolated private static func readText(_ url: URL, markdown: Bool) -> NSAttributedString? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: 2 << 20) else { return NSAttributedString(string: "") }
        let s = String(data: data, encoding: .utf8)
            ?? (data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) ? String(data: data, encoding: .utf16) : nil)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(decoding: data, as: UTF8.self)
        if markdown, let formatted = Markdown.render(s) { return formatted }
        return NSAttributedString(string: s, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.textColor,
        ])
    }

    private func showText(_ text: NSAttributedString, rich: Bool) {
        let v = NSTextView(frame: NSRect(x: 0, y: 0, width: max(bounds.width, 50), height: 10))
        v.isEditable = false
        v.isSelectable = true
        v.drawsBackground = rich
        v.backgroundColor = .white
        v.textContainerInset = NSSize(width: 8, height: 8)
        v.isVerticallyResizable = true
        v.isHorizontallyResizable = false
        v.textContainer?.widthTracksTextView = true
        v.textStorage?.setAttributedString(text)
        present(v, kind: .text, size: .zero)
        wrapText()
    }

    /// Text is as wide as the box at 100 %; zooming makes it larger, not rewrapped.
    private func wrapText() {
        guard kind == .text, let v = scroll.documentView as? NSTextView else { return }
        let w = max(bounds.width, 50)
        v.frame.size.width = w
        v.setBoundsSize(v.frame.size)
        v.isVerticallyResizable = true
        v.sizeToFit()
        v.isVerticallyResizable = false
        v.frame.size.height = max(v.frame.height, bounds.height)
        natural = v.frame.size
        v.setBoundsSize(natural)
    }

    private func showMedia(_ url: URL, resumeAt: Double?, gen: Int) {
        let p = AVPlayer(url: url)
        player = p
        timeLabel.stringValue = "0:00 / 0:00"
        timeBar.doubleValue = 0
        playButton.icon = "play"
        let surface = PlayerSurface()
        surface.player = p
        present(surface, kind: .media, size: NSSize(width: 16, height: 9) * 40)
        if let resumeAt { p.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
        if AppSettings.previewAutoplay { p.play() }
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTime() }
        }
        // the play button and the clock right away, and again once it has played to the end
        updateTime()
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: p.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTime() }
        }
        let asset = AVURLAsset(url: url)
        Task { [weak self] in
            var size: NSSize?
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
                let (n, t) = try? await track.load(.naturalSize, .preferredTransform)
            {
                let r = CGRect(origin: .zero, size: n).applying(t)
                size = NSSize(width: abs(r.width), height: abs(r.height))
            }
            var art: NSImage?
            if size == nil, let items = try? await asset.load(.commonMetadata),
                let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first,
                let data = try? await item.load(.dataValue)
            {
                art = NSImage(data: data)
            }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else { return }
                if let size, size.width > 0 {
                    surface.frame = NSRect(origin: .zero, size: size)
                    self.natural = size
                    self.onAspect?(size.height / size.width)
                } else {
                    let picture = art ?? {
                        let icon = NSWorkspace.shared.icon(forFile: url.path)
                        icon.size = NSSize(width: 256, height: 256)
                        return icon
                    }()
                    surface.picture = picture
                    surface.frame = NSRect(origin: .zero, size: picture.size)
                    self.natural = picture.size
                }
                self.fit()
            }
        }
    }

    private func present(_ v: NSView, kind: Kind, size: NSSize) {
        self.kind = kind
        if size != .zero { v.frame = NSRect(origin: .zero, size: size) }
        natural = v.frame.size
        clip.centers = kind != .text
        scroll.documentView = v
        if kind == .picture, natural.width > 0 { onAspect?(natural.height / natural.width) }
        updateBar()
        fit()
    }

    // MARK: zoom and move

    /// The whole picture in the box: as wide or as high as the box, whichever its proportions
    /// allow. Text: as wide as the box.
    func fit() {
        fitted = true
        scroll.frame = area
        clip.shield.frame = area
        guard natural.width > 0, natural.height > 0, area.width > 0, area.height > 0 else { return }
        setZoom(fitZoom, around: nil)
    }

    private var fitZoom: CGFloat {
        guard natural.width > 0, natural.height > 0 else { return 1 }
        let a = area
        return kind == .text ? 1 : min(a.width / natural.width, a.height / natural.height)
    }

    /// Where the picture is shown: the box, less the player's controls under it.
    private var area: NSRect {
        let h = kind == .media ? Self.playerHeight : 0
        return NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height - h, 0))
    }

    /// Sizes the shown view for zoom `z`, keeping the point under `at` (a window point) where it
    /// is; nil: centred.
    private func setZoom(_ z: CGFloat, around at: NSPoint?) {
        guard let doc = scroll.documentView, natural.width > 0 else { return }
        let f = fitZoom
        let z = min(max(z, f * 0.25), max(f * 32, 4))
        var keep: (doc: NSPoint, inClip: NSPoint)?
        if let at {
            let c = clip.convert(at, from: nil)
            keep = (NSPoint(x: c.x / zoomLevel, y: c.y / zoomLevel), NSPoint(x: c.x - clip.bounds.minX, y: c.y - clip.bounds.minY))
        }
        zoomLevel = z
        doc.setFrameSize(NSSize(width: natural.width * z, height: natural.height * z))
        // text (and a page of text, with its text view) draws its own size larger; the others
        // draw into whatever size they get
        if kind == .text || (doc as? PageSurface)?.text != nil { doc.setBoundsSize(natural) }
        var origin = NSPoint.zero
        if let keep { origin = NSPoint(x: keep.doc.x * z - keep.inClip.x, y: keep.doc.y * z - keep.inClip.y) }
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
        updateCursor()
    }

    /// An open hand wherever dragging moves the picture (larger than the box); a closed one
    /// while it moves (`CenteringClipView`).
    private func updateCursor() { clip.refreshCursor() }

    /// ⌘ or ⌥ with the scroll wheel (a mouse's notch or a trackpad's swipe), around the pointer.
    fileprivate func zoom(with event: NSEvent) {
        let d = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
        setZoom(zoomLevel * exp(d * 0.01), around: event.locationInWindow)
        fitted = false
    }

    /// A trackpad's pinch, around the fingers.
    fileprivate func pinch(with event: NSEvent) {
        setZoom(zoomLevel * (1 + event.magnification), around: event.locationInWindow)
        fitted = false
    }

    /// A double click: larger around the pointer, or back to fitted once zoomed.
    fileprivate func doubleClick(_ event: NSEvent) {
        guard natural.width > 0 else { return }
        if fitted {
            setZoom(zoomLevel * 2.5, around: event.locationInWindow)
            fitted = false
        } else {
            fit()
        }
    }

    /// Larger than the box (zoomed in): the scroll wheel moves it; otherwise it scrolls the pane.
    fileprivate var overflows: Bool {
        guard let doc = scroll.documentView else { return false }
        let shown = clip.bounds.size
        return doc.frame.width > shown.width + 0.5 || doc.frame.height > shown.height + 0.5
    }

    // a new size alone does not ask AppKit for a layout pass
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scroll.frame = area
        clip.shield.frame = area
        if kind == .text, abs(bounds.width - lastWidth) > 0.5 { wrapText() }
        lastWidth = bounds.width
        if fitted { fit() }
        layoutBar()
    }

    // MARK: the bar

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layoutBar()
    }

    private func updateBar() {
        let pages = kind == .pdf && pageCount > 1
        prevButton.isHidden = !pages
        nextButton.isHidden = !pages
        pageLabel.isHidden = !pages
        playButton.isHidden = kind != .media
        timeBar.isHidden = kind != .media
        timeLabel.isHidden = kind != .media
        autoSwitch.isHidden = kind != .media
        autoLabel.isHidden = kind != .media
        autoSwitch.state = AppSettings.previewAutoplay ? .on : .off
        fitButton.isHidden = kind == .none
        bar.isHidden = kind == .none
        layoutBar()
    }

    private func layoutBar() {
        let media = kind == .media
        let h: CGFloat = media ? Self.playerHeight : 30, pad: CGFloat = 6
        var x: CGFloat = media ? pad : 2
        var items: [(NSView, CGFloat)] = []
        if !playButton.isHidden { items.append((playButton, 26)) }
        if !timeBar.isHidden {
            let autoW = Draw.textWidth(autoLabel.stringValue, font: autoLabel.font!) + 4
            let w = max(bounds.width - 2 * pad - 26 - 26 - 70 - 30 - autoW - 2 * 6, 30)
            items.append((timeBar, w))
            items.append((timeLabel, 70))
            items.append((autoSwitch, 30))
            items.append((autoLabel, autoW))
        }
        if !prevButton.isHidden {
            items.append((prevButton, 26))
            items.append((pageLabel, 56))
            items.append((nextButton, 26))
        }
        items.append((fitButton, 26))
        for (v, w) in items {
            let vh: CGFloat = v is NSTextField ? 14 : (v is NSSlider ? 18 : (v is NSSwitch ? 16 : 26))
            v.frame = NSRect(x: x, y: (h - vh) / 2, width: w, height: vh)
            x += w + 2
        }
        let wide = x
        // the theme's colours: the player's controls are part of the box, under the picture
        // and over its colour; the page buttons float over the page's corner
        let p = Palette.of(self)
        for l in [pageLabel, timeLabel, autoLabel] { l.textColor = p.textSecondary }
        timeBar.trackFillColor = p.accent
        barLine.isHidden = !media
        barLine.layer?.backgroundColor = p.divider.cgColor
        if media {
            bar.frame = NSRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
            barLine.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
            bar.layer?.backgroundColor = NSColor.clear.cgColor
            bar.layer?.borderColor = NSColor.clear.cgColor
            bar.layer?.cornerRadius = 0
        } else {
            bar.frame = NSRect(x: bounds.width - wide - pad, y: bounds.height - h - pad, width: wide, height: h)
            bar.layer?.backgroundColor = p.windowBg.withAlphaComponent(0.88).cgColor
            bar.layer?.borderColor = p.border.cgColor
            bar.layer?.cornerRadius = Metrics.radius
        }
    }

    // MARK: the player

    private func togglePlay() {
        guard let p = player else { return }
        if p.rate == 0 {
            if let d = p.currentItem?.duration.seconds, d.isFinite, p.currentTime().seconds >= d - 0.1 { p.seek(to: .zero) }
            p.play()
        } else {
            p.pause()
        }
        updateTime()
    }

    @objc private func autoplaySwitched(_ sender: NSSwitch) {
        AppSettings.previewAutoplay = sender.state == .on
    }

    /// The setting changed (here, in Settings, or in another window's pane).
    func autoplayChanged() { autoSwitch.state = AppSettings.previewAutoplay ? .on : .off }

    @objc private func seek(_ sender: NSSlider) {
        guard let p = player, let d = p.currentItem?.duration.seconds, d.isFinite else { return }
        p.seek(to: CMTime(seconds: sender.doubleValue * d, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func updateTime() {
        guard let p = player else { return }
        playButton.icon = p.rate == 0 ? "play" : "pause"
        playButton.toolTip = p.rate == 0 ? String(localized: "Play") : String(localized: "Pause")
        let at = p.currentTime().seconds
        let d = p.currentItem?.duration.seconds ?? 0
        func clock(_ s: Double) -> String {
            guard s.isFinite, s >= 0 else { return "0:00" }
            let n = Int(s)
            return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
        }
        timeLabel.stringValue = clock(at) + " / " + clock(d)
        if d.isFinite, d > 0, timeBar.currentEditor() == nil { timeBar.doubleValue = at / d }
    }
}

private func * (s: NSSize, k: CGFloat) -> NSSize { NSSize(width: s.width * k, height: s.height * k) }

/// Keeps what is smaller than the box in its middle.
final class CenteringClipView: NSClipView {
    var centers = true
    weak var viewer: PreviewViewer?
    private var dragFrom: NSPoint?

    override var isFlipped: Bool { true }

    // the hand: a tracking area of its own (the window's cursor rects lose to the app's views)
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas where t.owner === self { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        if !setHand() { super.cursorUpdate(with: event) }
    }

    /// The closed hand while dragging, the open hand while it can be dragged; false: neither.
    @discardableResult private func setHand() -> Bool {
        if dragFrom != nil, viewer?.overflows == true { NSCursor.closedHand.set(); return true }
        if viewer?.overflows == true { NSCursor.openHand.set(); return true }
        return false
    }

    /// After a zoom or a fit, with the pointer already over the picture (and not over text,
    /// which keeps its own cursor).
    func refreshCursor() {
        guard let window, window.isKeyWindow else { return }
        let at = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard visibleRect.contains(at) else { return }
        if !shield.isHidden { (dragFrom != nil ? NSCursor.closedHand : NSCursor.openHand).set(); return }
        if let hit = window.contentView?.hitTest(window.contentView!.convert(window.mouseLocationOutsideOfEventStream, from: nil)), hit is NSTextView {
            if dragFrom == nil { NSCursor.iBeam.set() }
            return
        }
        if !setHand() { NSCursor.arrow.set() }
    }

    /// A plain drag selects text where there is text. ⌥ held puts `shield` over the page at
    /// once (the hand shows, the drag moves the page, the text never gets it); the middle
    /// button (the wheel pressed) always moves. Only a sheet on top is sure: a text view that
    /// is hit first selects whatever its parents' hitTest says.
    let shield = PanShield()

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit != nil, let e = NSApp.currentEvent else { return hit }
        if e.type == .otherMouseDown { return self }
        // ⌥ already down when the press comes (the sheet missed the key): the sheet takes it
        if e.type == .leftMouseDown, e.modifierFlags.contains(.option) {
            shield.isHidden = false
            return shield
        }
        return hit
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        shield.clip = self
        if let flags { NSEvent.removeMonitor(flags); self.flags = nil }
        if window != nil {
            flags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
                self?.optionChanged(e.modifierFlags.contains(.option))
                return e
            }
        }
    }
    private var flags: Any?

    /// ⌥ pressed: the sheet and the open hand at once; let go: the text and its cursor again
    /// (a drag already going ends first).
    func optionChanged(_ down: Bool) {
        guard window?.isKeyWindow == true else { return }
        if down {
            shield.isHidden = false
            if shield.pointerInside { NSCursor.openHand.set() }
        } else if dragFrom == nil {
            shield.isHidden = true
            refreshCursor()
        }
        window?.invalidateCursorRects(for: shield)
    }

    override func otherMouseDown(with event: NSEvent) { dragFrom = event.locationInWindow; setHand() }
    override func otherMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func otherMouseUp(with event: NSEvent) { mouseUp(with: event) }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return r }
        let d = doc.frame
        if centers || r.width > d.width { if r.width > d.width { r.origin.x = (d.width - r.width) / 2 } }
        if centers, r.height > d.height { r.origin.y = (d.height - r.height) / 2 }
        return r
    }

    // dragging moves what is larger than the box; a double click zooms in or fits
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { viewer?.doubleClick(event); return }
        dragFrom = event.locationInWindow
        setHand()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from = dragFrom else { return }
        setHand()
        let now = event.locationInWindow
        // window points into the clip's units (the zoom and the interface scale)
        let a = convert(from, from: nil), b = convert(now, from: nil)
        var o = bounds.origin
        o.x -= b.x - a.x
        o.y -= b.y - a.y
        dragFrom = now
        scroll(to: constrainBoundsRect(NSRect(origin: o, size: bounds.size)).origin)
        (superview as? NSScrollView)?.reflectScrolledClipView(self)
    }

    override func mouseUp(with event: NSEvent) {
        dragFrom = nil
        if !shield.isHidden && !NSEvent.modifierFlags.contains(.option) { shield.isHidden = true }
        refreshCursor()
    }
}

/// Over the preview while ⌥ is held: takes every press and drag for the box under it, which
/// moves the page; the open hand, the closed one while dragging.
final class PanShield: NSView {
    weak var clip: CenteringClipView?
    private var dragging = false

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var pointerInside: Bool {
        guard let window else { return false }
        return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas where t.owner === self { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func resetCursorRects() { addCursorRect(visibleRect, cursor: dragging ? .closedHand : .openHand) }
    override func cursorUpdate(with event: NSEvent) { (dragging ? NSCursor.closedHand : NSCursor.openHand).set() }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        NSCursor.closedHand.set()
        clip?.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        NSCursor.closedHand.set()
        clip?.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        dragging = false
        clip?.mouseUp(with: event)
        if !isHidden { NSCursor.openHand.set() }
    }

    override func scrollWheel(with event: NSEvent) { clip?.superview?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { clip?.superview?.magnify(with: event) }
}

/// A picture that leaves the mouse to the box (`CenteringClipView`): an image view would keep
/// the drag for itself.
final class PictureView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// ⌘ or ⌥ with the wheel zooms; the plain wheel moves a zoomed picture, or scrolls the pane.
final class ViewerScrollView: NSScrollView {
    weak var viewer: PreviewViewer?

    override func magnify(with event: NSEvent) { viewer?.pinch(with: event) }

    override func scrollWheel(with event: NSEvent) {
        if !event.modifierFlags.intersection([.command, .option]).isEmpty {
            viewer?.zoom(with: event)
        } else if viewer?.overflows == true {
            super.scrollWheel(with: event)
        } else if let outer = superview?.enclosingScrollView {
            outer.scrollWheel(with: event)
        }
    }
}

/// The text of a Word, RTF or OpenDocument file, laid out in A4 pages.
final class TextPages: @unchecked Sendable {
    static let paper = NSSize(width: 595, height: 842)
    /// Quick Look's Word page: 70 at the sides, about 2 cm above and below.
    static let marginX: CGFloat = 70
    static let marginY: CGFloat = 56
    let layout = NSLayoutManager()
    private let storage: NSTextStorage
    private(set) var containers: [NSTextContainer] = []
    /// One per page once shown: the page's text, selectable (and copied with ⌘C).
    private var views: [Int: NSTextView] = [:]

    static var textRect: NSRect {
        NSRect(x: marginX, y: marginY, width: paper.width - 2 * marginX, height: paper.height - 2 * marginY)
    }

    @MainActor func view(_ index: Int) -> NSTextView {
        if let v = views[index] { return v }
        // the whole page: a drag that starts in the margin selects too (⌥ or the middle button moves)
        let v = NSTextView(frame: NSRect(origin: .zero, size: Self.paper), textContainer: containers[index])
        v.isEditable = false
        v.isSelectable = true
        v.drawsBackground = false
        v.textContainerInset = NSSize(width: Self.marginX, height: Self.marginY)
        v.isVerticallyResizable = false
        v.isHorizontallyResizable = false
        v.autoresizingMask = []
        views[index] = v
        return v
    }

    init(_ text: NSAttributedString) {
        storage = NSTextStorage(attributedString: text)
        storage.addLayoutManager(layout)
        let inner = NSSize(width: Self.paper.width - 2 * Self.marginX, height: Self.paper.height - 2 * Self.marginY)
        let glyphs = { self.layout.numberOfGlyphs }
        // at most 2000 pages: a preview
        while containers.count < 2000 {
            let c = NSTextContainer(size: inner)
            c.lineFragmentPadding = 0
            layout.addTextContainer(c)
            containers.append(c)
            let r = layout.glyphRange(for: c)
            if NSMaxRange(r) >= glyphs() || r.length == 0 { break }
        }
    }
}

/// A PDF or Illustrator page, drawn from the page at whatever size it is shown, so it stays
/// sharp; or a page of laid-out text.
final class PageSurface: NSView {
    var pdfPage: PDFPage? { didSet { needsDisplay = true } }
    var text: (pages: TextPages, index: Int)? {
        didSet {
            subviews.forEach { $0.removeFromSuperview() }
            if let text { addSubview(text.pages.view(text.index)) }
            needsDisplay = true
        }
    }

    // text is drawn top-down
    override var isFlipped: Bool { text != nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        // a page of text: its text view draws the text (the bounds are the paper's size)
        if text != nil { return }
        guard let page = pdfPage, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let b = page.bounds(for: .cropBox)
        let size = page.rotation % 180 == 0 ? b.size : NSSize(width: b.height, height: b.width)
        guard size.width > 0, size.height > 0 else { return }
        ctx.saveGState()
        ctx.scaleBy(x: bounds.width / size.width, y: bounds.height / size.height)
        page.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()
    }
}

/// A video's picture (AVPlayerLayer), or a sound's artwork.
final class PlayerSurface: NSView {
    private let playerLayer = AVPlayerLayer()
    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }
    var picture: NSImage? {
        didSet {
            playerLayer.isHidden = picture != nil
            layer?.contents = picture
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }
}

