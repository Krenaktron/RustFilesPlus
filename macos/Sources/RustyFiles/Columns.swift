import AppKit

/// Columns (Finder-style Miller columns, folder_view.rs `render_columns`): the open folder is
/// the list's own column, 250 wide; up to two of its parents stand at its left, each marking
/// the folder on the way, and at its right the folder selected in it shows what is inside.
/// The side columns are read only: a folder clicked there is opened, a file is selected in
/// its folder, a double click opens it.
enum ColumnMetrics {
    static let width: CGFloat = 250
    static let rowH: CGFloat = 28
}

/// One side column: a folder's items, the one on the way marked.
@MainActor
final class MillerColumn: NSScrollView {
    /// A folder clicked: go there.
    var onOpenFolder: ((URL) -> Void)?
    /// A file clicked: its folder, with it selected.
    var onPick: ((URL) -> Void)?
    /// Krenaktron fork: a click where no item is: the column's own folder is the one to work in.
    var onEmpty: ((URL) -> Void)?
    /// Krenaktron fork: a right click there: that folder's menu.
    var onEmptyMenu: ((URL) -> NSMenu?)?
    /// A middle click on a folder: a new tab (issue 325).
    var onOpenInNewTab: ((URL) -> Void)?
    /// A right click on an item: its menu (folder_view.rs, issue 183).
    var onMenu: ((URL, Bool, Bool) -> NSMenu?)?

    func isPackage(_ item: FileItem) -> Bool {
        item.isDir && ItemDisplay.isPackageDirectory(named: item.name)
    }
    var icon: ((FileItem, String) -> NSImage)?

    private(set) var dir: URL?
    private(set) var folder: Folder?
    private var loadID = 0
    private let rows = MillerRows()

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        documentView = rows
        rows.column = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The name marked in it (the folder on the way to the open one).
    var marked: String? { didSet { if marked != oldValue { rows.needsDisplay = true; scrollToMarked() } } }

    /// Lists `dir` (off the main thread); nil empties the column.
    func show(_ dir: URL?, showHidden: Bool) {
        guard dir != self.dir else { return }
        self.dir = dir
        folder = nil
        loadID += 1
        let id = loadID
        resize()
        guard let dir else { return }
        tagColors = [:]
        list(dir, showHidden: showHidden, id: id)
    }

    /// Krenaktron fork: lists the same folder again (something was made or moved in it); what is shown stays until then.
    func refresh(showHidden: Bool) {
        guard let dir else { return }
        loadID += 1
        list(dir, showHidden: showHidden, id: loadID)
    }

    private func list(_ dir: URL, showHidden: Bool, id: Int) {
        Task.detached(priority: .userInitiated) {
            // Krenaktron fork: a folder in a phone or in an archive is listed by it; on this Mac's disk there is none, and the column
            // said "Empty" (owner's report, 2026-12-23)
            let f: Folder?
            if let place = ArchivePlace.locate(dir) {
                let archive = await MainActor.run { ArchiveStore.cached(place.archive) }
                try? archive?.prepare(inner: place.inner)
                f = archive?.folder(inner: place.inner, column: .name, ascending: true, foldersFirst: true, showHidden: showHidden)
            } else {
                f = try? Folder.open(path: dir.path, column: .name, ascending: true, foldersFirst: true, showHidden: showHidden)
            }
            await MainActor.run { [weak self] in
                guard let self, self.loadID == id else { return }
                self.folder = f
                self.resize()
                self.scrollToMarked()
                self.reloadTags()
            }
        }
    }

    /// Krenaktron fork: each tagged name's Finder tag colours, drawn after it (Extras.swift).
    private(set) var tagColors: [String: [Int]] = [:]

    /// Krenaktron fork: reads the column's tag colours again (off the main thread).
    func reloadTags() {
        guard let dir, AppSettings.showTagColors else {
            tagColors = [:]
            rows.needsDisplay = true
            return
        }
        let id = loadID
        let known = TagColors.knownColors()
        Task.detached(priority: .utility) {
            let colors = TagColors.folder(dir, known: known)
            await MainActor.run { [weak self] in
                guard let self, self.loadID == id else { return }
                self.tagColors = colors
                self.rows.needsDisplay = true
            }
        }
    }

    var count: Int { Int(folder?.count() ?? 0) }

    func item(_ i: Int) -> FileItem? { folder?.item(row: UInt32(i)) }

    /// Krenaktron fork: as wide as its longest name needs (a double click on its divider).
    func fitWidth() -> CGFloat {
        ColumnMetrics.fit((0..<min(count, 20_000)).compactMap { item($0) }.map { ($0.name, self.tagColors[$0.name]?.count ?? 0) }, chevron: true)
    }

    private func resize() {
        rows.frame = NSRect(x: 0, y: 0, width: contentSize.width, height: max(CGFloat(count) * ColumnMetrics.rowH + 8, contentSize.height))
        rows.needsDisplay = true
    }

    override func layout() {
        super.layout()
        resize()
    }

    private func scrollToMarked() {
        guard let marked, let folder, let r = folder.rowOf(name: marked) else { return }
        let y = 4 + CGFloat(r) * ColumnMetrics.rowH
        let visible = contentView.bounds
        if y < visible.minY || y + ColumnMetrics.rowH > visible.maxY {
            contentView.scroll(to: NSPoint(x: 0, y: max(y - visible.height / 2, 0)))
            reflectScrolledClipView(contentView)
        }
    }

    func clicked(_ i: Int, double: Bool, modifiers: NSEvent.ModifierFlags = []) {
        guard let dir, let item = item(i) else { return }
        let url = dir.appendingPathComponent(item.name)
        if item.isDir && !isPackage(item) {
            onOpenFolder?(url)
        } else if double || (AppSettings.singleClick == .always && modifiers.intersection([.command, .shift, .control]).isEmpty) {
            // Files › Open items with a single click, for files in side columns (issue 1511)
            NSWorkspace.shared.open(url)
        } else {
            onPick?(url)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // the divider at its right (`border_r_1`)
        Palette.of(self).divider.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }
}

/// The divider at the right of the open folder's column (the list itself draws none; its
/// side columns draw their own). A view of its own, so it stays put while the list scrolls.
@MainActor
final class MillerDivider: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        Palette.of(self).divider.setFill()
        bounds.fill()
    }
}

/// Krenaktron fork: a line over the column that a new folder and a paste go to.
@MainActor
final class MillerTargetLine: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        Palette.of(self).accent.setFill()
        bounds.fill()
    }
}

@MainActor
final class MillerRows: HoverView {
    weak var column: MillerColumn?

    private func index(at p: NSPoint) -> Int? {
        guard let column, p.y >= 4 else { return nil }
        let i = Int((p.y - 4) / ColumnMetrics.rowH)
        return i < column.count ? i : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let column else { return }
        let p = Palette.of(self)
        guard column.dir != nil else { return }
        if column.count == 0 {
            Draw.text(String(localized: "Empty"), in: NSRect(x: 16, y: 12, width: bounds.width - 32, height: 18), font: Metrics.textXs, color: p.textTertiary)
            return
        }
        let hot = hoverPoint.flatMap(index(at:))
        let first = max(Int((dirtyRect.minY - 4) / ColumnMetrics.rowH), 0)
        let last = min(Int((dirtyRect.maxY - 4) / ColumnMetrics.rowH) + 1, column.count)
        guard first < last else { return }
        // Appearance › Alternating row colors, as in Details; the folder on the path is as dark as
        // a hovered row, so that it still stands out from the shaded rows
        let alternating = AppSettings.alternatingRows
        for i in first..<last {
            guard let item = column.item(i), let dir = column.dir else { continue }
            let r = NSRect(x: 4, y: 4 + CGFloat(i) * ColumnMetrics.rowH, width: bounds.width - 9, height: ColumnMetrics.rowH)
            let on = column.marked == item.name
            if on || hot == i {
                Draw.roundedRect(r, radius: Metrics.radiusSmall, fill: alternating ? p.stripeHover : p.hover)
            } else if alternating && i % 2 == 1 {
                Draw.roundedRect(r, radius: Metrics.radiusSmall, fill: p.stripe)
            }
            let path = dir.appendingPathComponent(item.name).path
            if let image = column.icon?(item, path) {
                image.draw(in: NSRect(x: r.minX + 8, y: r.midY - 8, width: 16, height: 16), from: .zero, operation: .sourceOver, fraction: item.hidden || Clipboard.isCut(path) ? 0.5 : 1, respectFlipped: true, hints: nil)
            }
            let chevron = item.isDir && !column.isPackage(item)
            let font = on ? Metrics.textSmMedium : Metrics.textSm
            // Krenaktron fork: the name cut by Extras › Name Truncation, its tag dots after it
            let dots = AppSettings.showTagColors ? column.tagColors[item.name] ?? [] : []
            let dotsW = dots.isEmpty ? 0 : TagColors.width(dots.count, diameter: 9) + 8
            let nameW = r.width - 32 - (chevron ? 24 : 8) - dotsW
            let mode = AppSettings.nameTruncation
            let shown = mode == .keepExtension ? NameFit.line(item.name, width: nameW, font: font, mode: mode) : item.name
            Draw.text(shown, in: NSRect(x: r.minX + 32, y: r.minY, width: nameW, height: r.height), font: font, color: on ? p.text : p.textSecondary,
                truncation: mode == .middle ? .byTruncatingMiddle : .byTruncatingTail)
            if !dots.isEmpty {
                let textW = min(Draw.textWidth(shown, font: font), nameW)
                TagColors.draw(dots, x: r.minX + 32 + textW + 6, midY: r.midY, diameter: 9, ring: p.contentBg)
            }
            if chevron { Draw.icon("chevron-right", in: NSRect(x: r.maxX - 20, y: r.minY, width: 12, height: r.height), size: 12, color: p.textTertiary) }
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let i = index(at: convert(event.locationInWindow, from: nil)) else {
            // Krenaktron fork: as in the Finder, a click on a column's empty part goes to that column (owner's report, 2026-12-28)
            if event.clickCount == 1, let column, let dir = column.dir { column.onEmpty?(dir) }
            return
        }
        column?.clicked(i, double: event.clickCount >= 2, modifiers: event.modifierFlags)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, let column, let i = index(at: convert(event.locationInWindow, from: nil)), let dir = column.dir, let item = column.item(i),
            item.isDir, !column.isPackage(item)
        else { return }
        column.onOpenInNewTab?(dir.appendingPathComponent(item.name))
    }

    /// A right click in another column opens that item's menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let column, let dir = column.dir else { return nil }
        guard let i = index(at: convert(event.locationInWindow, from: nil)), let item = column.item(i) else { return column.onEmptyMenu?(dir) }
        return column.onMenu?(dir.appendingPathComponent(item.name), item.isDir, column.isPackage(item))
    }
}

// MARK: - Krenaktron fork: column widths, dragged anywhere along a divider

extension AppSettings {
    /// The widths of Columns' three left places (two parents, the open folder), as dragged.
    static var millerWidths: [CGFloat] {
        get {
            let a = (UserDefaults.standard.array(forKey: "millerWidths") as? [Double] ?? []).map { CGFloat($0) }
            return (0..<3).map { a.indices.contains($0) ? a[$0] : ColumnMetrics.width }
        }
        set { UserDefaults.standard.set(newValue.map { Double($0) }, forKey: "millerWidths") }
    }
}

extension ColumnMetrics {
    static let minWidth: CGFloat = 120
    static let maxWidth: CGFloat = 900

    /// The width that shows the longest of `names` whole: icon, name (as the selected row's
    /// bolder font draws it), its tag dots and the chevron, inside the column's margins.
    @MainActor
    static func fit(_ names: [(String, Int)], chevron: Bool) -> CGFloat {
        let font = Metrics.textSmMedium
        let widest = names.map { name, dots in
            Draw.textWidth(name, font: font) + (dots > 0 && AppSettings.showTagColors ? TagColors.width(dots, diameter: 9) + 8 : 0)
        }.max() ?? 0
        return min(max((4 + 32 + widest + (chevron ? 24 : 8) + 9 + 8).rounded(.up), minWidth), maxWidth)
    }
}

/// A divider between two depths of Columns: dragged anywhere along its height (not only at its
/// foot as in Finder), it widens or narrows the column at its left. Option-drag: every column at
/// once. A double click fits the column to its longest name (with Option: every column).
@MainActor
final class MillerResizeHandle: FlippedView {
    /// Which place it sizes: 0 and 1 the parents, 2 the open folder.
    var slot = 0
    var onResize: (() -> Void)?
    /// The width that fits a place's longest name.
    var fit: ((Int) -> CGFloat)?
    private var start: (x: CGFloat, widths: [CGFloat])?
    private var hovering = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(t)
        tracking = t
        // the handle moved (a column resized): lit only if the pointer is still over it
        if start == nil, let w = window {
            let over = bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil))
            if over != hovering { hovering = over }
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { if start == nil { hovering = false } }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            // fitted to the longest name of the column (with Option: every column to its own)
            var w = AppSettings.millerWidths
            let slots = event.modifierFlags.contains(.option) ? Array(0..<w.count) : [slot]
            for s in slots { w[s] = fit?(s) ?? ColumnMetrics.width }
            AppSettings.millerWidths = w
            onResize?()
            return
        }
        start = (event.locationInWindow.x, AppSettings.millerWidths)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let dx = event.locationInWindow.x - start.x
        let clamp = { (v: CGFloat) in min(max(v, ColumnMetrics.minWidth), ColumnMetrics.maxWidth).rounded() }
        var w = start.widths
        if event.modifierFlags.contains(.option) {
            let target = clamp(start.widths[slot] + dx)
            w = w.map { _ in target }
        } else {
            w[slot] = clamp(start.widths[slot] + dx)
        }
        AppSettings.millerWidths = w
        onResize?()
    }

    override func mouseUp(with event: NSEvent) {
        start = nil
        hovering = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering || start != nil else { return }
        // a visible grip line over the divider while it is under the pointer or dragged
        Palette.of(self).accent.setFill()
        NSRect(x: 2, y: 0, width: 2, height: bounds.height).fill()
    }
}
