import AppKit
import Quartz
import QuickLookThumbnailing

/// The grid view's Tiles style, sized as on Windows at its default size (folder_view.rs
/// `GRID_SIZES[2]`): tiles 124 wide in rows 150 high with 4 between them, the picture asked
/// for at 128 and drawn at 96, the label `text_xs`, centred, at most two lines.
enum TileMetrics {
    /// folder_view.rs `GRID_SIZES`: (tile width, row height, picture asked for), smallest first.
    static let sizes: [(CGFloat, CGFloat, CGFloat)] = [(76, 94, 64), (92, 112, 80), (124, 150, 128), (172, 204, 192), (236, 276, 272)]
    /// The size chosen in the Layout flyout (0…4, 2 by default).
    static var size: Int {
        let v = UserDefaults.standard.object(forKey: "tileSize") as? Int ?? 2
        return min(max(v, 0), sizes.count - 1)
    }
    /// Settings › Appearance › Compact items: tiles closer together, names closer to their pictures.
    static var compact: Bool { UserDefaults.standard.bool(forKey: "compactItems") }
    static var width: CGFloat { sizes[size].0 - (compact ? 8 : 0) }
    /// Lines of a name under a tile (2 to 4; Windows' tile_name_lines, issue 452): the row grows
    /// by a line for each one past two.
    static var nameLines: Int { min(max(UserDefaults.standard.object(forKey: "tileNameLines") as? Int ?? 2, 2), 4) }
    static var rowHeight: CGFloat {
        sizes[size].1 + CGFloat(nameLines - 2) * lineHeight - (compact ? 4 : 0)
            + (UserDefaults.standard.bool(forKey: "folderItemCount") ? lineHeight : 0) // Krenaktron fork: item count line
    }
    /// One line of `text_xs` (12 pt).
    static let lineHeight: CGFloat = 15
    static let gap: CGFloat = 4
    /// The picture drawn: three quarters of the one asked for.
    static var visual: CGFloat { sizes[size].2 * 0.75 }
    /// The grid's own padding (`py_2`, `px 6`).
    static let padX: CGFloat = 6
    static let padY: CGFloat = 8
}

/// Thumbnails from Quick Look, made off the main thread. They are kept up to 256 MB, the
/// least recently made going first (issue 324: kept for the whole session, a long one of
/// picture folders ran into tens of GB). A file Quick Look can't picture keeps its icon.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let images: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = 256 << 20
        return c
    }()
    private var failed: Set<String> = []
    /// The paths pictures were kept for (NSCache can't be walked): `forget(under:)` finds a
    /// folder's among them without listing the folder again (issue 1693).
    private var keys: Set<String> = []
    private var pending: [String: [(NSImage) -> Void]] = [:]

    /// What a picture is kept under: the path with the size and modification time the listing
    /// has, so a file replaced in place (Finder's Replace) is pictured again and not shown with
    /// its old picture until the folder is left (issue 1976). Starts with the path, which
    /// `forget(under:)` relies on. A replacement with the same size and time keeps the old one.
    nonisolated static func key(_ path: String, size: UInt64, modifiedMs: Int64) -> String {
        "\(path)\u{0}\(size)\u{0}\(modifiedMs)"
    }

    func cached(_ key: String) -> NSImage? { images.object(forKey: key as NSString) }

    /// Calls `done` with the thumbnail of the file at `path` when there is one (not at all when
    /// there is none). `key` comes from `key(_:size:modifiedMs:)`.
    /// `phone`: the file is in one (Krenaktron fork): its own small picture is asked for.
    func request(_ path: String, key: String, scale: CGFloat, phone: (archive: Archive, inner: String)? = nil, done: @escaping (NSImage) -> Void) {
        if let image = cached(key) { return done(image) }
        guard !failed.contains(key) else { return }
        if pending[key] != nil {
            pending[key]?.append(done)
            return
        }
        pending[key] = [done]
        if let phone {
            Phones.picture(phone.archive, phone.inner) { cg in Task { @MainActor in ThumbnailCache.shared.arrived(cg, key, scale) } }
            return
        }
        generate(URL(fileURLWithPath: path, isDirectory: false), scale) { cg in
            // Krenaktron fork: a file macOS lists on a Windows share but cannot open (ApartFiles.swift)
            guard cg == nil, ApartFiles.may(path) else { return ThumbnailCache.shared.arrived(cg, key, scale) }
            ApartFiles.copy(path, max: ApartFiles.thumbnailLimit) { file in
                guard let file else { return ThumbnailCache.shared.arrived(nil, key, scale) }
                ThumbnailCache.shared.generate(file, scale) { ThumbnailCache.shared.arrived($0, key, scale) }
            }
        }
    }

    private func generate(_ file: URL, _ scale: CGFloat, done: @escaping @MainActor (CGImage?) -> Void) {
        let side = TileMetrics.visual
        let request = QLThumbnailGenerator.Request(
            fileAt: file, size: CGSize(width: side, height: side), scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            let cg = rep?.cgImage
            Task { @MainActor in done(cg) }
        }
    }

    private func arrived(_ cg: CGImage?, _ key: String, _ scale: CGFloat) {
        let waiting = pending.removeValue(forKey: key) ?? []
        guard let cg else {
            failed.insert(key)
            return
        }
        let image = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
        images.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
        keys.insert(key)
        waiting.forEach { $0(image) }
    }

    /// Forgets every thumbnail (Advanced › Cache › Clear).
    func clear() {
        images.removeAllObjects()
        failed = []
        keys = []
    }

    /// Forgets a folder's thumbnails (its files changed). Only the paths kept are looked at: the
    /// folder is not listed again, which on a slow share held up the window (issue 1693).
    func forget(under dir: String) {
        let prefix = dir.hasSuffix("/") ? dir : dir + "/"
        let gone = keys.filter { $0.hasPrefix(prefix) }
        for path in gone { images.removeObject(forKey: path as NSString) }
        keys.subtract(gone)
        ApartFiles.forget(under: prefix)
        failed = failed.filter { !$0.hasPrefix(prefix) }
    }
}

/// One tile (folder_view.rs, grid): radius 8, `p_1`, the picture in a box 4 larger than it,
/// the name under it. Selected: selection fill and a 1 px `selection_border`; hover: hover fill.
final class TileView: HoverView, NSViewToolTipOwner {
    /// Settings › Files › Show details on hover: the text, asked for only when the tip shows.
    var detailTip: (() -> String?)? { didSet { needsLayout = true } }

    nonisolated func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        MainActor.assumeIsolated { detailTip?() ?? "" }
    }

    let picture = ListIconView()
    // Krenaktron fork: NameField cuts the name by Extras › Name Truncation
    let label = NameField(wrappingLabelWithString: "")
    /// Krenaktron fork: Finder tag colours, at the picture's corner in Tiles and after the name
    /// in Cards and List (Extras.swift).
    let tagDots = TagDotsView()
    var tagColors: [Int] = [] { didSet { tagDots.colors = tagColors; needsLayout = true } }
    /// Cards: the type, size and date beside the picture.
    let facts = NSTextField(wrappingLabelWithString: "")
    /// Krenaktron fork: Tiles: how many items a folder holds, under its name (`folderItemCount`).
    let itemInfo = NSTextField(labelWithString: "")
    /// The folder the item count was asked for: a count that arrives late for a reused tile is dropped.
    var itemInfoPath = ""
    /// Tiles, Cards or List (folder_view.rs `GridStyle`).
    var style: ViewMode = .tiles {
        didSet {
            guard style != oldValue else { return }
            applyStyle()
            needsLayout = true
        }
    }
    var isSelected = false { didSet { needsDisplay = true } }
    /// Krenaktron fork: a dragged item hovers over this folder: the drop goes into it, so it is
    /// outlined (the grid drew nothing, and a folder dropped there seemed to vanish).
    var isDropTarget = false { didSet { if isDropTarget != oldValue { needsDisplay = true } } }
    /// Appearance › Alternating row colors, in List: whether the tile stands on a shaded line.
    /// Asked when the tile draws, since the line a tile is on changes with the layout.
    var onStripedLine: (() -> Bool)?
    /// (a tile moved by the layout may now be on the other kind of line)
    override var frame: NSRect { didSet { if style == .list && frame.origin != oldValue.origin { needsDisplay = true } } }
    var isThumbnail = false { didSet { picture.layer?.cornerRadius = isThumbnail ? 4 : 0 } }
    /// A small play mark on a video's picture, so it is told from a photo (Windows' video_badge).
    let badge = ListIconView()
    var isVideo = false { didSet { if isVideo != oldValue { applyStyle(); needsLayout = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        picture.layer?.masksToBounds = true
        label.font = Metrics.textXs
        label.alignment = .center
        // two lines at most (Settings › Name lines in the grid), the last ending in "…"
        label.maximumNumberOfLines = TileMetrics.nameLines
        label.lineBreakMode = .byWordWrapping
        label.cell?.truncatesLastVisibleLine = true
        label.cell?.lineBreakMode = .byWordWrapping
        facts.font = Metrics.textXs
        facts.maximumNumberOfLines = 3
        facts.isHidden = true
        addSubview(picture)
        addSubview(label)
        addSubview(facts)
        itemInfo.font = .systemFont(ofSize: 9) // the owner: very small
        itemInfo.alignment = .center
        itemInfo.lineBreakMode = .byTruncatingTail
        itemInfo.isHidden = true
        addSubview(itemInfo)
        badge.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.white, NSColor.black.withAlphaComponent(0.55)]))
        badge.imageScaling = .scaleProportionallyUpOrDown
        badge.isHidden = true
        addSubview(badge)
        tagDots.isHidden = true
        addSubview(tagDots)
    }

    /// Krenaktron fork: the tag dots right after a one-line name (Cards, List), the name made
    /// narrower for them.
    private func placeDotsAfterLabel() {
        guard !tagColors.isEmpty else { return }
        tagDots.diameter = 9
        let w = tagDots.fittingWidth
        var f = label.frame
        f.size.width = max(f.width - w - 6, 0)
        label.frame = f
        let textW = ceil((label.stringValue as NSString).size(withAttributes: [.font: label.font ?? Metrics.textSm]).width) + 4
        tagDots.frame = NSRect(x: f.minX + min(textW, f.width) + 4, y: f.midY - 6, width: w, height: 12)
    }

    private func applyStyle() {
        switch style {
        case .cards:
            label.font = Metrics.textSmMedium
            label.alignment = .left
            label.maximumNumberOfLines = 1
            label.cell?.lineBreakMode = .byTruncatingTail
            facts.isHidden = false
        case .list:
            label.font = Metrics.textSm
            label.alignment = .left
            label.maximumNumberOfLines = 1
            label.cell?.lineBreakMode = .byTruncatingTail
            facts.isHidden = true
        default:
            label.font = Metrics.textXs
            label.alignment = .center
            label.maximumNumberOfLines = TileMetrics.nameLines
            label.cell?.lineBreakMode = .byWordWrapping
            facts.isHidden = true
        }
        badge.isHidden = !(isVideo && style == .tiles && AppSettings.videoBadge)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        removeAllToolTips()
        if detailTip != nil { addToolTip(bounds, owner: self, userData: nil) }
        switch style {
        case .cards:
            // px_2 gap_3: the picture 60 (in a box of 64), the name and the facts beside it
            let side: CGFloat = 60
            picture.frame = NSRect(x: 8 + 2, y: (bounds.height - side) / 2, width: side, height: side)
            let x = 8 + side + 4 + 12, w = bounds.width - x - 8
            let lh = ceil(Metrics.textSmMedium.ascender - Metrics.textSmMedium.descender) + 2
            let fh = min(facts.sizeThatFits(NSSize(width: w, height: 100)).height, 3 * 16)
            let top = (bounds.height - lh - 2 - fh) / 2
            label.frame = NSRect(x: x, y: top, width: w, height: lh)
            facts.frame = NSRect(x: x, y: top + lh + 2, width: w, height: fh)
            placeDotsAfterLabel()
            return
        case .list:
            // px_2 gap_2: a 20 icon and the name
            picture.frame = NSRect(x: 8, y: (bounds.height - 20) / 2, width: 20, height: 20)
            let lh = ceil(Metrics.textSm.ascender - Metrics.textSm.descender) + 2
            label.frame = NSRect(x: 8 + 20 + 8, y: (bounds.height - lh) / 2, width: bounds.width - 44, height: lh)
            placeDotsAfterLabel()
            return
        default: break
        }
        let box = TileMetrics.visual + 4
        let boxX = (bounds.width - box) / 2
        picture.frame = NSRect(x: boxX + 2, y: 4 + 2, width: TileMetrics.visual, height: TileMetrics.visual)
        let b = max(16, min(28, TileMetrics.visual / 4))
        badge.frame = NSRect(x: picture.frame.minX + 4, y: picture.frame.maxY - b - 4, width: b, height: b)
        let under: CGFloat = TileMetrics.compact ? 1 : 4
        // Krenaktron fork: the item count takes the last line of the tile (the row grew by one line)
        let infoH: CGFloat = AppSettings.folderItemCount ? TileMetrics.lineHeight : 0
        label.frame = NSRect(x: 4, y: 4 + box + under, width: bounds.width - 8, height: bounds.height - (4 + box + under) - 4 - infoH)
        // right under the name's last line, as in Finder (a one-line name leaves no gap)
        let nameH = min(label.sizeThatFits(NSSize(width: label.frame.width, height: .greatestFiniteMagnitude)).height, label.frame.height)
        itemInfo.frame = NSRect(x: 4, y: label.frame.minY + nameH + 1, width: bounds.width - 8, height: 12)
        // Krenaktron fork: the tag dots at the picture's lower right corner, as a badge
        if !tagColors.isEmpty {
            tagDots.diameter = 11
            let w = tagDots.fittingWidth
            tagDots.frame = NSRect(x: picture.frame.maxX - w - 2, y: picture.frame.maxY - 14, width: w, height: 14)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: Metrics.radius, yRadius: Metrics.radius)
        if isSelected {
            p.selection.setFill()
            path.fill()
            p.selectionBorder.setStroke()
            path.lineWidth = 1
            path.stroke()
        } else if hovered {
            (style == .list && AppSettings.alternatingRows ? p.stripeHover : p.hover).setFill()
            path.fill()
        } else if onStripedLine?() == true {
            p.stripe.setFill()
            path.fill()
        }
        if isDropTarget {
            p.selection.setFill()
            path.fill()
            p.accent.setStroke()
            path.lineWidth = 2
            path.stroke()
        }
    }
}

final class TileItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("tile")
    var path = ""
    /// The thumbnail asked for (`ThumbnailCache.key`): an answer for an older version of the
    /// file, arriving late, is not put over the newer one (issue 1976).
    var thumbKey = ""

    var tile: TileView { view as! TileView }

    /// Krenaktron fork: a tile goes with its item. The grid sometimes lets an item go and leaves its view behind: nothing owned it
    /// any more, so it stayed over every folder shown after (measured in the running app, 2026-12-22: 167 tiles without an item in
    /// a folder of one). A moment later, never while the grid is going through its views.
    isolated deinit {
        guard let left = viewIfLoaded, left.superview != nil else { return }
        DispatchQueue.main.async {
            guard left.superview != nil else { return }
            left.removeFromSuperview()
            OpLog.strayTile()
        }
    }

    override func loadView() {
        view = TileView(frame: NSRect(origin: .zero, size: ViewMode.tiles.cellSize))
        textField = tile.label
        imageView = tile.picture
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        tile.hoverPoint = nil
        tile.hovered = false
        tile.isDropTarget = false
        // Krenaktron fork: a tile hidden while it was dragged comes back with its next file
        view.isHidden = false
        view.alphaValue = 1
    }

    override var isSelected: Bool { didSet { tile.isSelected = isSelected } }
    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { tile.isDropTarget = highlightState == .asDropTarget }
    }
}

/// The grid itself, with the same keys as the list.
@MainActor
final class TileCollectionView: NSCollectionView, NSServicesMenuRequestor {
    weak var list: FileListController?

    override func magnify(with event: NSEvent) { list?.pinched(event) }
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, let list, let at = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return super.otherMouseUp(with: event) }
        list.middleClicked(row: list.gridRow(at))
    }

    // Settings › Select on hover, in the grid too: resting on a tile for half a second selects it
    private var hoverTimer: Timer?
    private var hoverPath: IndexPath?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard AppSettings.selectOnHover else { return }
        let at = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        guard at != hoverPath else { return }
        hoverPath = at
        hoverTimer?.invalidate()
        guard let at else { return }
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.hoverPath == at, NSEvent.pressedMouseButtons == 0, let list = self.list else { return }
                list.hoverSelect(list.gridRow(at))
            }
        }
    }
    override func scrollWheel(with event: NSEvent) {
        if list?.commandScrolled(event) != true { super.scrollWheel(with: event) }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { list?.onFocus?() }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        if list?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let downItem = indexPathForItem(at: point)
        if event.clickCount == 1, isSelectable, allowsMultipleSelection,
           downItem == nil,
           !event.modifierFlags.contains(.control) {
            let initial = selectionIndexPaths
            let toggle = event.modifierFlags.contains(.command)
            let extend = event.modifierFlags.contains(.shift)
            let dragged = SelectionMarquee.track(from: event, in: self) { rect in
                let hits = Set((collectionViewLayout?.layoutAttributesForElements(in: rect) ?? [])
                    .filter { $0.representedElementCategory == .item && $0.frame.intersects(rect) }
                    .compactMap(\.indexPath))
                let selection = toggle ? initial.symmetricDifference(hits) : extend ? initial.union(hits) : hits
                updateMarqueeSelection(selection)
            }
            if !dragged {
                window?.makeFirstResponder(self)
                if !toggle && !extend { updateMarqueeSelection([]) }
            }
            if initial != selectionIndexPaths {
                delegate?.collectionView?(self, didSelectItemsAt: selectionIndexPaths)
            }
            return
        }
        // Krenaktron fork: Windows mode, ⇧-click selects from the anchor to here (by default a
        // grid's ⇧-click adds the one item, as Finder's icons do)
        if let at = downItem, event.clickCount == 1, let list, list.windowsRangeClick(list.gridRow(at), mods: event.modifierFlags) {
            window?.makeFirstResponder(self)
            return
        }
        // Krenaktron fork: a click on the name of the item already selected, alone: a moment later,
        // its rename (a slow double click, as in Finder and Explorer), as the Details list does
        // (FileList.swift); the grids never had it. Not when the click opens the item.
        list?.cancelClickRename()
        list?.cancelBulkClick()
        // a slow click on a name in a selection of several: Bulk rename (FileListController)
        let bulkRows: IndexSet? = {
            guard event.clickCount == 1, let at = downItem, let list, selectionIndexPaths.count > 1, selectionIndexPaths.contains(at),
                  window?.isKeyWindow == true, window?.firstResponder === self,
                  event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
                  let label = (item(at: at) as? TileItem)?.tile.label,
                  label.bounds.contains(label.convert(event.locationInWindow, from: nil)) else { return nil }
            return list.bulkClickRows(clicked: list.gridRow(at), selected: IndexSet(selectionIndexPaths.map(list.gridRow)))
        }()
        if let bulkRows { list?.scheduleBulkClick(rows: bulkRows) }
        let renameClick: Int? = {
            guard AppSettings.slowClickRename, event.clickCount == 1, let at = downItem, let list,
                  selectionIndexPaths == [at], window?.isKeyWindow == true, window?.firstResponder === self,
                  event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
                  let label = (item(at: at) as? TileItem)?.tile.label,
                  label.bounds.contains(label.convert(event.locationInWindow, from: nil)) else { return nil }
            let row = list.gridRow(at)
            return list.opensOnSingleClick(row: row) ? nil : row
        }()
        super.mouseDown(with: event)
        // the grid returns from mouseDown before the button is up (measured): the rename is set
        // here; a drag cancels it (willBeginAt) and it only starts once the button is up
        if let row = renameClick, let at = downItem, selectionIndexPaths == [at] {
            list?.scheduleClickRename(row: row)
        }
        if let at = downItem, let list, !event.modifierFlags.contains(.shift) { list.clickAnchor = list.gridRow(at) }
        if event.clickCount == 2 {
            if indexPathForItem(at: convert(event.locationInWindow, from: nil)) != nil {
                list?.openSelected()
            } else {
                // Files › Double-click empty space to go up (issue 439)
                list?.emptySpaceDoubleClicked()
            }
        } else if event.clickCount == 1, let at = downItem,
                  !event.modifierFlags.contains(.control),
                  let up = NSApp.currentEvent, up.type == .leftMouseUp,
                  hypot(up.locationInWindow.x - event.locationInWindow.x, up.locationInWindow.y - event.locationInWindow.y) < 4,
                  indexPathForItem(at: convert(up.locationInWindow, from: nil)) == at,
                  selectionIndexPaths == [at],
                  let list {
            // Files › Open items with a single click, in grid layouts too (issue 1511)
            list.singleClickRow(list.gridRow(at), modifiers: event.modifierFlags)
        }
    }

    private func updateMarqueeSelection(_ selection: Set<IndexPath>) {
        guard selectionIndexPaths != selection else { return }
        selectionIndexPaths = selection
    }

    /// Right button on a tile: a drag with it asks Move / Copy / Alias on the drop (RightDrag).
    override func rightMouseDown(with event: NSEvent) {
        guard let at = indexPathForItem(at: convert(event.locationInWindow, from: nil)), let list, list.archiveIsNil else {
            return super.rightMouseDown(with: event)
        }
        if !selectionIndexPaths.contains(at) {
            selectionIndexPaths = [at]
            delegate?.collectionView?(self, didSelectItemsAt: [at])
        }
        if RightDrag.track(event, in: self, urls: { list.selectedURLs }) { return }
        super.rightMouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let at = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        if let at, !selectionIndexPaths.contains(at) {
            selectionIndexPaths = [at]
            delegate?.collectionView?(self, didSelectItemsAt: [at])
        }
        if at == nil {
            let old = selectionIndexPaths
            selectionIndexPaths = []
            delegate?.collectionView?(self, didDeselectItemsAt: old)
        }
        return list?.contextMenu()
    }

    // macOS's Services and Quick Actions (the Windows app's "Show more options") work on the
    // selected files: the menu shows the ones that take file URLs.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if sendType == .fileURL, returnType == nil, let list, !list.selectedURLs.isEmpty, list.archiveIsNil { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let urls = list?.selectedURLs, !urls.isEmpty else { return false }
        pboard.clearContents()
        return pboard.writeObjects(urls as [NSURL])
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { list?.beginQuickLook(panel) }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { list?.endQuickLook(panel) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let p = Palette.of(self)
        for item in visibleItems() {
            guard let t = item as? TileItem else { continue }
            t.tile.label.textColor = p.text
            t.tile.facts.textColor = p.textSecondary
            t.tile.needsDisplay = true
        }
    }
}

/// A group's header in the grid: the title in the accent, medium, then a line (the list's
/// group header, folder_view.rs).
@MainActor
final class GridGroupHeader: NSView, NSCollectionViewElement {
    static let id = NSUserInterfaceItemIdentifier("gridGroup")
    var title = "" { didSet { needsDisplay = true } }
    var count: Int? { didSet { needsDisplay = true } }
    var folded = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        GroupMetrics.draw(title, count: count, folded: folded, hot: false, in: NSRect(x: 6, y: 10, width: bounds.width - 12, height: 18), palette: Palette.of(self))
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}
