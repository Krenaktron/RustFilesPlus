import AppKit
import Quartz

// MARK: - command bar

/// The bar at the top of the content card (workspace.rs `command_bar`): New ▾ | cut, copy,
/// paste, rename, share, delete, properties … filter, sort ▾, view ▾ | preview pane.
@MainActor
final class CommandBarView: FlippedView {
    let new = IconButton(icon: "circle-plus", size: NSSize(width: 0, height: 32), tooltip: String(localized: "New"))
    let cut = IconButton(icon: "scissors", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Cut"))
    let copy = IconButton(icon: "copy", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Copy"))
    let paste = IconButton(icon: "clipboard-paste", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Paste"))
    let rename = IconButton(icon: "text-cursor-input", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Rename"))
    let share = IconButton(icon: "share-2", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Share"))
    let delete = IconButton(icon: "trash", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Delete"))
    let properties = IconButton(icon: "wrench", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Properties"))
    let filter = IconButton(icon: "list-filter", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Filter"))
    let sort = IconButton(icon: "arrow-up-down", size: NSSize(width: 0, height: 32), tooltip: String(localized: "Sort"))
    let view = IconButton(icon: "layout-grid", size: NSSize(width: 0, height: 32), tooltip: String(localized: "View"))
    let preview = IconButton(icon: "panel-right", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Preview pane"))
    // optional (Settings › Appearance › Command bar buttons)
    let newFolder = IconButton(icon: "folder-plus", size: NSSize(width: 36, height: 32), tooltip: String(localized: "New folder"))
    let terminal = IconButton(icon: "square-terminal", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Open in Terminal"))
    let hiddenItems = IconButton(icon: "eye", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Show or hide hidden items"))
    let refresh = IconButton(icon: "rotate-cw", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Refresh"))
    let undo = IconButton(icon: "undo-2", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Undo"))
    let redo = IconButton(icon: "redo-2", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Redo"))
    let selectAll = IconButton(icon: "square-check", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Select all"))
    let selectNone = IconButton(icon: "square", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Select none"))
    let invertSelection = IconButton(icon: "arrow-left-right", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Invert selection"))
    let extensions = IconButton(icon: "file-type", size: NSSize(width: 36, height: 32), tooltip: String(localized: "File extensions"))
    let dualPane = IconButton(icon: "columns-2", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Dual pane"))
    let shelf = IconButton(icon: "inbox", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Shelf"))
    /// Folds every group or opens them all; only while the folder is shown in groups.
    let groups = IconButton(icon: "chevrons-down-up", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Collapse all groups"))
    // Krenaktron fork: buttons of their own for what the owner does all the time
    let copyPath = IconButton(icon: "clipboard-copy", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Copy path"))
    let tags = IconButton(icon: "tag", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Tags"))
    let gather = IconButton(icon: "folder-input", size: NSSize(width: 36, height: 32), tooltip: String(localized: "New folder with selection"))
    let bulkRename = IconButton(icon: "pencil-line", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Bulk rename"))
    let compress = IconButton(icon: "archive", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Compress"))
    let scripts = IconButton(icon: "scroll-text", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Scripts"))
    let extract = IconButton(icon: "package-open", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Extract"))
    let ungroup = IconButton(icon: "ungroup", size: NSSize(width: 36, height: 32), tooltip: String(localized: "Ungroup folder: its items come out into this folder"))
    var showsGroups = false { didSet { if showsGroups != oldValue { needsLayout = true } } }
    /// Your own buttons (Settings › Your commands), after the others on the left.
    private(set) var custom: [IconButton] = []
    var onCustom: ((Int) -> Void)?

    func reloadCustom() {
        custom.forEach { $0.removeFromSuperview() }
        custom = QuickCommands.all.enumerated().map { i, c in
            let b = IconButton(icon: "zap", size: NSSize(width: 0, height: 32), tooltip: c.program)
            b.label = c.name
            b.action = { [weak self] _ in self?.onCustom?(i) }
            addSubview(b)
            return b
        }
        needsLayout = true
    }
    // Krenaktron fork: rows the owner arranges (CommandBarEdit.swift)
    private(set) var rowViews: [CommandRowView] = []
    /// Spacers by row and place (`r:i`), made as needed.
    private var spacers: [String: BarSpacerView] = [:]
    private var emptyCommands = BarSpacerView(.emptyCommands)
    private let heightHandle = BarHeightHandle()
    private var overlay: BarEditOverlay?
    static let minRow: CGFloat = 30
    static let maxRow: CGFloat = 96
    private(set) var editing = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        new.label = String(localized: "New")
        new.chevron = true
        sort.chevron = true
        view.chevron = true
        [new, newFolder, cut, copy, paste, rename, share, delete, properties, terminal, hiddenItems, refresh,
         undo, redo, selectAll, selectNone, invertSelection, extensions, dualPane, shelf, groups, filter, sort, view, preview,
         copyPath, tags, gather, bulkRename, compress, scripts, extract, ungroup]
            .forEach(addSubview)
        heightHandle.bar = self
        addSubview(heightHandle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// In the Trash the first button empties it (the Recycle Bin's "Empty Recycle Bin"), and
    /// Delete deletes for good.
    var trashMode = false {
        didSet {
            guard trashMode != oldValue else { return }
            new.label = trashMode ? String(localized: "Empty Trash") : String(localized: "New")
            new.icon = trashMode ? "eraser" : "circle-plus"
            new.chevron = !trashMode
            delete.toolTip = trashMode ? String(localized: "Delete immediately") : String(localized: "Delete")
            needsLayout = true
        }
    }

    /// The bar's height: its rows and the line under them.
    func preferredHeight(for width: CGFloat) -> CGFloat {
        let (rows, _, _) = entries()
        let reserve = editing ? BarEditOverlay.controls : 0
        // + and − sit in the corner of the last line: only the last row keeps room for them
        let lines = rows.indices.reduce(0) { $0 + CommandRowView.lineCount(rows[$1].map(\.width), width: width, reserve: $1 == rows.count - 1 ? reserve : 0) }
        return CGFloat(max(lines, 1)) * AppSettings.commandBarRowHeightInUse + 1
    }

    /// The lines the rows take now (a row that wraps counts each of its lines).
    var lineCount: Int {
        let (rows, _, _) = entries()
        let reserve = editing ? BarEditOverlay.controls : 0
        return rows.indices.reduce(0) { $0 + CommandRowView.lineCount(rows[$1].map(\.width), width: bounds.width, reserve: $1 == rows.count - 1 ? reserve : 0) }
    }

    func button(_ id: String) -> IconButton? {
        typealias T = AppSettings.ToolbarButton
        switch T(rawValue: id) {
        case .new: return new
        case .newFolder: return newFolder
        case .cut: return cut
        case .copy: return copy
        case .paste: return paste
        case .rename: return rename
        case .share: return share
        case .delete: return delete
        case .properties: return properties
        case .terminal: return terminal
        case .hidden: return hiddenItems
        case .refresh: return refresh
        case .undo: return undo
        case .redo: return redo
        case .selectAll: return selectAll
        case .selectNone: return selectNone
        case .invertSelection: return invertSelection
        case .extensions: return extensions
        case .dualPane: return dualPane
        case .shelf: return shelf
        case .filter: return filter
        case .sort: return sort
        case .view: return view
        case .preview: return preview
        case .copyPath: return copyPath
        case .tags: return tags
        case .gather: return gather
        case .bulkRename: return bulkRename
        case .compress: return compress
        case .scripts: return scripts
        case .extract: return extract
        case .ungroup: return ungroup
        case nil: return id == CommandBarModel.groups ? groups : nil
        }
    }

    /// What each row shows, with its width at the bar's height; also the buttons placed and the
    /// spacers in use.
    private func entries() -> ([[CommandRowView.Entry]], Set<ObjectIdentifier>, Set<String>) {
        var rows = AppSettings.commandBarRows
        // the Trash's Empty button even when New was taken off the bar
        if trashMode && !rows.joined().contains(AppSettings.ToolbarButton.new.rawValue) { rows[0].insert(AppSettings.ToolbarButton.new.rawValue, at: 0) }
        let s = AppSettings.commandBarRowHeightInUse / Metrics.commandBarHeight
        var placed = Set<ObjectIdentifier>()
        var usedSpacers = Set<String>()
        var out: [[CommandRowView.Entry]] = []
        for (ri, row) in rows.enumerated() {
            var list: [CommandRowView.Entry] = []
            for (i, id) in row.enumerated() {
                switch id {
                case CommandBarModel.space, CommandBarModel.flex:
                    let key = "\(ri):\(i):\(id)"
                    let v = spacers[key] ?? BarSpacerView(id == CommandBarModel.space ? .fixed : .flexible)
                    spacers[key] = v
                    usedSpacers.insert(key)
                    v.editing = editing
                    v.scale = s
                    let w: CGFloat = id == CommandBarModel.space ? (13 * s).rounded() : (editing ? 28 : 0)
                    list.append(.init(id: id, index: i, view: v, width: w))
                case CommandBarModel.custom:
                    if custom.isEmpty {
                        if editing { list.append(.init(id: id, index: i, view: emptyCommands, width: (36 * s).rounded())) }
                    }
                    for b in custom where !placed.contains(ObjectIdentifier(b)) {
                        b.iconSize = (16 * s).rounded()
                        placed.insert(ObjectIdentifier(b))
                        list.append(.init(id: id, index: i, view: b, width: b.intrinsicContentSize.width))
                    }
                default:
                    guard let b = button(id), !placed.contains(ObjectIdentifier(b)) else { continue }
                    // the groups button only where the folder is shown in groups (always while editing)
                    if b === groups && !showsGroups && !editing { continue }
                    placed.insert(ObjectIdentifier(b))
                    b.iconSize = (16 * s).rounded()
                    let w = b.label == nil && !b.chevron ? (36 * s).rounded() : b.intrinsicContentSize.width
                    list.append(.init(id: id, index: i, view: b, width: w))
                }
            }
            out.append(list)
        }
        return (out, placed, usedSpacers)
    }

    override func layout() {
        super.layout()
        let (rows, placed, usedSpacers) = entries()
        let rh = AppSettings.commandBarRowHeightInUse
        let bh = (32 * rh / Metrics.commandBarHeight).rounded()
        while rowViews.count < rows.count {
            let r = CommandRowView()
            addSubview(r, positioned: .below, relativeTo: heightHandle)
            rowViews.append(r)
        }
        while rowViews.count > rows.count { rowViews.removeLast().removeFromSuperview() }
        let reserve = editing ? BarEditOverlay.controls : 0
        var y: CGFloat = 0
        var breaks: [CGFloat] = []
        for (ri, list) in rows.enumerated() {
            let rv = rowViews[ri]
            let tail = ri == rows.count - 1 ? reserve : 0
            let n = CommandRowView.lineCount(list.map(\.width), width: bounds.width, reserve: tail)
            for k in 0..<n where y + CGFloat(k) * rh > 0 { breaks.append(y + CGFloat(k) * rh) }
            rv.frame = NSRect(x: 0, y: y, width: bounds.width, height: CGFloat(n) * rh)
            y += CGFloat(n) * rh
            rv.reserve = tail
            rv.arrange(list, buttonHeight: bh, lineHeight: rh)
        }
        if breaks != lineBreaks { lineBreaks = breaks; needsDisplay = true }
        // the line under the bar moves with its height (the card lays the bar out again)
        if abs((y + 1) - bounds.height) > 0.5 { superview?.needsLayout = true }
        // what the rows do not hold: out of sight
        for b in [new, newFolder, cut, copy, paste, rename, share, delete, properties, terminal, hiddenItems, refresh, undo, redo,
                  selectAll, selectNone, invertSelection, extensions, dualPane, shelf, groups, filter, sort, view, preview,
                  copyPath, tags, gather, bulkRename, compress, scripts, extract, ungroup] + custom where !placed.contains(ObjectIdentifier(b)) {
            b.isHidden = true
        }
        if !(editing && custom.isEmpty && AppSettings.commandBarRows.joined().contains(CommandBarModel.custom)) { emptyCommands.isHidden = true }
        for (k, v) in spacers where !usedSpacers.contains(k) {
            v.removeFromSuperview()
            spacers[k] = nil
        }
        heightHandle.frame = NSRect(x: 0, y: bounds.height - 6, width: bounds.width, height: 6)
        heightHandle.editing = editing
        if let overlay {
            overlay.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 6)
            overlay.needsDisplay = true
        }
    }

    /// Where one line of the bar ends and the next begins (rows, and the lines a row wraps to).
    private var lineBreaks: [CGFloat] = []

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        p.divider.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        // a quiet line between the bar's lines, short of its ends
        for y in lineBreaks { NSRect(x: 8, y: y, width: bounds.width - 16, height: 1).fill() }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    // MARK: editing

    /// The bar's own menu (a right click on it or on any of its buttons).
    override func menu(for event: NSEvent) -> NSMenu? {
        let b = MenuBuilder()
        if editing {
            b.add(String(localized: "Done"), "check") { [weak self] in self?.endEditing() }
        } else {
            b.add(String(localized: "Customize the command bar…"), "pencil") { [weak self] in self?.beginEditing() }
        }
        b.add(String(localized: "Default"), "rotate-ccw") {
            AppSettings.commandBarRows = CommandBarModel.factoryRows
            AppSettings.commandBarRowHeight = 0
        }
        b.separator()
        b.add(String(localized: "Hide the command bar"), "panel-top-close") { [weak self] in
            CommandBarModel.confirmHide(in: self?.window) { self?.endEditing() }
        }
        return b.done(barItem: false)
    }

    func beginEditing() {
        guard !editing else { return BarPalette.show(for: self) }
        editing = true
        let o = BarEditOverlay()
        o.bar = self
        addSubview(o, positioned: .above, relativeTo: nil)
        overlay = o
        needsLayout = true
        BarPalette.show(for: self)
    }

    func endEditing(closePalette: Bool = true) {
        guard editing else { return }
        editing = false
        overlay?.removeFromSuperview()
        overlay = nil
        if closePalette, BarPalette.shared?.bar === self { BarPalette.close() }
        needsLayout = true
    }

    /// The picture of a part of the bar without the edit marks (an item being dragged).
    func snapshot(of rect: NSRect) -> NSImage? {
        overlay?.isHidden = true
        defer { overlay?.isHidden = false }
        guard let rep = bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        cacheDisplay(in: rect, to: rep)
        let image = NSImage(size: rect.size)
        image.addRepresentation(rep)
        return image
    }
}

// MARK: - columns

/// The details columns, in the Windows app's default order and widths (folder_view.rs,
/// settings.rs): Name (flex) · Date modified 150 · Type 150 · Size 100, right-aligned.
enum ListColumn: String, CaseIterable {
    case name, modified, created, type, size, tags, git
    /// Where each item is: only in listings gathered from many folders (a search, a tag).
    case folder
    /// Online-only or on this device: only in a cloud folder (Google Drive, iCloud Drive and the
    /// other File Providers), as the Windows app's Status column in a sync folder (issue 1719).
    case status
    /// More columns (Windows' "More columns…", prop_chooser.rs): the file's own properties,
    /// read from Spotlight.
    case dimensions, duration, artist, album, title, camera
    /// Krenaktron fork: when it was last opened: only in Recents.
    case opened

    /// The columns that can be turned on or off (Settings › Layout › Details columns).
    static let optional: [ListColumn] = [.modified, .created, .type, .size, .tags, .git, .dimensions, .duration, .artist, .album, .title, .camera]

    /// The Spotlight properties.
    var isProperty: Bool { [.dimensions, .duration, .artist, .album, .title, .camera].contains(self) }

    var title: String {
        switch self {
        case .name: String(localized: "Name")
        case .modified: String(localized: "Date modified")
        case .type: String(localized: "Type")
        case .size: String(localized: "Size")
        case .created: String(localized: "Date created")
        case .tags: String(localized: "Tags")
        case .git: String(localized: "Git status")
        case .folder: String(localized: "Folder")
        case .status: String(localized: "Status")
        case .dimensions: String(localized: "Dimensions")
        case .duration: String(localized: "Length")
        case .artist: String(localized: "Artist")
        case .album: String(localized: "Album")
        case .title: String(localized: "Title")
        case .camera: String(localized: "Camera")
        case .opened: String(localized: "Last opened")
        }
    }

    var defaultWidth: CGFloat {
        switch self {
        case .name: 320
        case .modified, .created, .type, .opened: 150
        case .size: 100
        case .tags: 120
        case .git: 100
        case .folder: 240
        case .status: 190
        case .dimensions: 110
        case .duration: 80
        case .artist, .album, .title, .camera: 140
        }
    }

    /// Tags, Git status and the properties are shown, not sorted by.
    var sortable: Bool { self != .tags && self != .git && self != .folder && self != .status && !isProperty }

    var sort: SortColumn {
        switch self {
        case .name, .tags, .git, .folder, .status, .dimensions, .duration, .artist, .album, .title, .camera: .name
        case .modified: .modified
        case .opened: .given
        case .created: .created
        case .type: .kind
        case .size: .size
        }
    }

    /// A new sort key starts newest / biggest first, as on Windows (rf-core `SortSpec::toggled`).
    var startsAscending: Bool { self == .name || self == .type }
}

/// Where a column's content box lies inside its table column. The header and the rows share
/// it so that labels and cells line up: the list has 10 px before the first column (body
/// `pl 6` + row `px 4`) and `10 + gutter` after the last.
struct ListGeometry {
    var gutter: CGFloat = 24
    static let lead: CGFloat = 10
    var trail: CGFloat { 10 + gutter }

    func box(of column: Int, count: Int, in rect: NSRect) -> NSRect {
        var r = rect
        if column == 0 { r.origin.x += Self.lead; r.size.width -= Self.lead }
        if column == count - 1 { r.size.width -= trail }
        return r
    }
}

// MARK: - header

/// The column header (folder_view.rs `header`): 30 high, `text_xs`, the sort column in the
/// text colour with a chevron after its label, hover fill per column, and an 8 px resize
/// handle on each column's left edge with a 1 px divider in it.
@MainActor
final class ListHeaderView: HoverView {
    weak var table: NSTableView?
    var geometry = ListGeometry() { didSet { needsDisplay = true } }
    var sortKey: ListColumn = .name { didSet { needsDisplay = true } }
    var ascending = true { didSet { needsDisplay = true } }
    var onSort: ((ListColumn) -> Void)?
    /// A column was dragged to this width (its content width, without the list's own edge room).
    var onResize: ((ListColumn, CGFloat) -> Void)?
    /// A double click on a column's edge: it is automatic again.
    var onResetWidth: ((ListColumn) -> Void)?

    private var resizing: (column: Int, startX: CGFloat, startWidth: CGFloat)?

    private var columns: [(ListColumn, NSRect)] {
        guard let table else { return [] }
        let n = table.tableColumns.count
        return table.tableColumns.enumerated().compactMap { i, c in
            guard let col = ListColumn(rawValue: c.identifier.rawValue) else { return nil }
            let r = table.rect(ofColumn: i)
            return (col, geometry.box(of: i, count: n, in: NSRect(x: r.minX, y: 0, width: r.width, height: bounds.height)))
        }
    }

    /// The handle on column `i`'s left edge (none before the first column).
    private func handle(at p: NSPoint) -> Int? {
        columns.indices.dropFirst().first { abs(p.x - columns[$0].1.minX) <= 4 }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        for (i, (_, r)) in columns.enumerated() where i > 0 {
            addCursorRect(NSRect(x: r.minX - 4, y: 0, width: 8, height: bounds.height), cursor: .resizeLeftRight)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let cols = columns
        let hot = hoverPoint.flatMap { pt in handle(at: pt) == nil ? cols.firstIndex { $0.1.contains(pt) } : nil }
        for (i, (col, r)) in cols.enumerated() {
            let box = r.insetBy(dx: 0, dy: 2)
            if hot == i { Draw.roundedRect(box, radius: Metrics.radiusSmall, fill: p.hover) }
            let active = col == sortKey
            let color = active ? p.text : p.textSecondary
            let w = Draw.textWidth(col.title, font: Metrics.textXs)
            let arrowW: CGFloat = active ? 4 + 12 : 0
            let inner = r.insetBy(dx: 8, dy: 0)
            let labelX = col == .size ? inner.maxX - min(w + arrowW, inner.width) : inner.minX
            Draw.text(col.title, in: NSRect(x: labelX, y: 0, width: min(w, inner.width - arrowW), height: bounds.height), font: Metrics.textXs, color: color)
            if active {
                Draw.icon(ascending ? "chevron-up" : "chevron-down", in: NSRect(x: labelX + w + 4, y: 0, width: 12, height: bounds.height), size: 12, color: p.textSecondary)
            }
            if i > 0 {
                p.divider.setFill()
                NSRect(x: r.minX, y: 7, width: 1, height: bounds.height - 14).fill()
            }
        }
        p.divider.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    /// A right click on the header: the columns to show, ticked (Windows' header menu with
    /// "More columns…": the file properties are in it too).
    override func menu(for event: NSEvent) -> NSMenu? {
        let b = MenuBuilder()
        for c in ListColumn.optional where !c.isProperty {
            b.add(c.title, checked: AppSettings.showsColumn(c)) { AppSettings.setShowsColumn(c, !AppSettings.showsColumn(c)) }
        }
        b.sub(String(localized: "More columns"), "columns-3") { m in
            for c in ListColumn.optional where c.isProperty {
                m.add(c.title, checked: AppSettings.showsColumn(c)) { AppSettings.setShowsColumn(c, !AppSettings.showsColumn(c)) }
            }
        }
        return b.done()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let i = handle(at: pt), let table {
            if event.clickCount == 2 {
                onResetWidth?(columns[i].0)
                return
            }
            resizing = (i, event.locationInWindow.x, table.tableColumns[i].width)
            return
        }
        if let (col, _) = columns.first(where: { $0.1.contains(pt) }) { onSort?(col) }
    }

    /// Dragging a column's left edge to the left widens it; the name column gives the room.
    override func mouseDragged(with event: NSEvent) {
        guard let resizing, let table else { return }
        let col = columns[resizing.column].0
        let isLast = resizing.column == table.tableColumns.count - 1
        let w = max(resizing.startWidth - (event.locationInWindow.x - resizing.startX), table.tableColumns[resizing.column].minWidth)
        onResize?(col, w - (isLast ? geometry.trail : 0))
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func mouseUp(with event: NSEvent) { resizing = nil }
}

// MARK: - rows

/// A row (folder_view.rs `row`): 30 high, `px 4`, rounded 6; hover fill, and when selected the
/// selection fill with the 3 px accent pill; the cursor row of a multiple selection also gets
/// a 1 px `selection_border`. A row that is the only selection stands on the list's glass
/// lens instead and draws no fill of its own.
final class FileRowView: NSTableRowView, NSViewToolTipOwner {
    /// Settings › Files › Show details on hover: the text, asked for only when the tip shows.
    var detailTip: (() -> String?)? { didSet { needsLayout = true } }

    override func layout() {
        super.layout()
        removeAllToolTips()
        if detailTip != nil { addToolTip(bounds, owner: self, userData: nil) }
    }

    nonisolated func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        MainActor.assumeIsolated { detailTip?() ?? "" }
    }

    var geometry = ListGeometry()
    var onLens = false { didSet { if onLens != oldValue { needsDisplay = true } } }
    var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    var isCursor = false
    /// Appearance › Alternating row colors: one of the shaded rows.
    var striped = false { didSet { if striped != oldValue { needsDisplay = true } } }
    /// The first row of a group (Settings › Layout › Group by) carries the group's header
    /// above itself, in its top `GroupMetrics.header` points.
    var groupTitle: String? { didSet { needsDisplay = true } }
    var groupCount: Int?
    /// The group is folded: the row is its header alone.
    var groupFolded = false

    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSelection(in dirtyRect: NSRect) {}
    override var isEmphasized: Bool { get { false } set {} }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let inset = groupTitle == nil ? 0 : GroupMetrics.header
        if let groupTitle {
            let r = NSRect(x: 12, y: 10, width: bounds.width - 24 - geometry.gutter, height: 18)
            GroupMetrics.draw(groupTitle, count: groupCount, folded: groupFolded, hot: false, in: r, palette: p)
        }
        if groupFolded { return }
        let box = NSRect(x: 6, y: bounds.minY + inset, width: bounds.width - 6 - (6 + geometry.gutter), height: bounds.height - inset)
        if isSelected && onLens { return }
        if isSelected {
            // among alternating row colours the plain selection fill is about as faint as a
            // stripe: there it takes a tint of the accent, so the row stands out (issue 1526)
            let fill = AppSettings.alternatingRows ? p.accent.withAlphaComponent(p.dark ? 0.26 : 0.16) : p.selection
            Draw.roundedRect(box, radius: Metrics.radiusSmall, fill: fill)
            if isCursor {
                p.selectionBorder.setStroke()
                let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: Metrics.radiusSmall, yRadius: Metrics.radiusSmall)
                path.lineWidth = 1
                path.stroke()
            }
            // a group's header row starts a new block: its pill does not join the row above
            Draw.selectionPill(in: box, accent: p.accent, above: isPreviousRowSelected && groupTitle == nil, below: isNextRowSelected)
        } else if hovered {
            Draw.roundedRect(box, radius: Metrics.radiusSmall, fill: AppSettings.alternatingRows ? p.stripeHover : p.hover)
        } else if striped {
            Draw.roundedRect(box, radius: Metrics.radiusSmall, fill: p.stripe)
        }
    }
}

/// The name cell: 16 px icon, gap 8, the name (an editable field while renaming).
final class NameCellView: NSTableCellView {
    var lead: CGFloat = 18
    /// Files › Selection check boxes: drawn before the icon, checked when the row is selected.
    var showsBox = false { didSet { needsLayout = true; needsDisplay = true } }
    var checked = false { didSet { needsDisplay = true } }
    private(set) var boxRect = NSRect.zero
    /// Room above for a group header.
    var topInset: CGFloat = 0 { didSet { needsLayout = true } }
    /// Krenaktron fork: the name's Finder tag colours, drawn as dots right after it (Extras.swift).
    let tagDots = TagDotsView()
    var tagColors: [Int] = [] { didSet { tagDots.colors = tagColors; needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let icon = ListIconView()
        icon.imageScaling = .scaleProportionallyUpOrDown
        // Krenaktron fork: NameField cuts the name by Extras › Name Truncation
        let text = NameField(labelWithString: "")
        text.font = Metrics.textSm
        text.lineBreakMode = .byTruncatingTail
        text.cell?.wraps = false
        text.cell?.isScrollable = false
        addSubview(icon)
        addSubview(text)
        tagDots.diameter = 9
        tagDots.isHidden = true
        addSubview(tagDots)
        imageView = icon
        textField = text
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard showsBox else { return }
        let p = Palette.of(self)
        let r = boxRect.insetBy(dx: 2, dy: 2)
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        if checked {
            p.accent.setFill()
            path.fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: r.minX + 3.5, y: r.midY))
            tick.line(to: NSPoint(x: r.minX + 6.5, y: r.minY + 3.5))
            tick.line(to: NSPoint(x: r.maxX - 3, y: r.maxY - 4))
            tick.lineWidth = 1.8
            p.accentText.setStroke()
            tick.stroke()
        } else {
            p.textTertiary.setStroke()
            path.stroke()
        }
    }

    override func layout() {
        super.layout()
        // the cell is not flipped: the row is its lower part, the header room above it
        let rowH = bounds.height - topInset
        let base: CGFloat = isFlipped ? topInset : 0
        let boxW: CGFloat = showsBox ? 16 + 8 : 0
        boxRect = showsBox ? NSRect(x: lead - 2, y: base + (rowH - 16) / 2 - 2, width: 20, height: 20) : .zero
        imageView?.frame = NSRect(x: lead + boxW, y: base + (rowH - 16) / 2, width: 16, height: 16)
        let x = lead + boxW + 16 + 8
        let h: CGFloat = 20
        // Krenaktron fork: room for the tag dots, which follow the name's own end
        let dotsW = tagColors.isEmpty ? 0 : tagDots.fittingWidth + 6
        let fieldW = max(bounds.width - x - 8 - dotsW, 0)
        textField?.frame = NSRect(x: x - 2, y: base + (rowH - h) / 2, width: fieldW, height: h)
        if let f = textField, !tagColors.isEmpty {
            let textW = ceil((f.stringValue as NSString).size(withAttributes: [.font: f.font ?? Metrics.textSm]).width) + 4
            tagDots.frame = NSRect(x: f.frame.minX + min(textW, fieldW) + 4, y: base + (rowH - 12) / 2, width: tagDots.fittingWidth, height: 12)
        }
    }
}

/// The other cells, drawn directly: `px_2`, secondary text, one line. A folder's size cell
/// offers "Calculate size" (`text_xs`, tertiary, accent and underlined on hover).
final class TextCellView: HoverView {
    var text = "" { didSet { needsDisplay = true } }
    var alignRight = false
    var leadPad: CGFloat = 8
    var trailPad: CGFloat = 8
    var topInset: CGFloat = 0 { didSet { needsDisplay = true } }
    var isLink = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    /// A 14 px icon before the text (the Status column's cloud or check), in the accent
    /// colour or a quiet one.
    var icon: (name: String, accent: Bool)? { didSet { needsDisplay = true } }
    /// Krenaktron fork: Finder tag colours drawn before the text (the Tags column).
    var tagColors: [Int] = [] { didSet { if tagColors != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        var r = NSRect(x: leadPad, y: topInset, width: max(bounds.width - leadPad - trailPad, 0), height: bounds.height - topInset)
        if let icon {
            Draw.icon(icon.name, in: NSRect(x: r.minX, y: r.minY, width: 14, height: r.height), size: 14, color: icon.accent ? p.accent : p.textTertiary)
            r.origin.x += 20
            r.size.width = max(r.width - 20, 0)
        }
        if !tagColors.isEmpty {
            let w = TagColors.width(tagColors.count, diameter: 9)
            TagColors.draw(tagColors, x: r.minX + 1, midY: r.midY, diameter: 9, ring: p.contentBg)
            r.origin.x += w + 8
            r.size.width = max(r.width - w - 8, 0)
        }
        guard isLink else {
            Draw.text(text, in: r, font: Metrics.textSm, color: p.textSecondary, align: alignRight ? .right : .left)
            return
        }
        let p2 = NSMutableParagraphStyle()
        p2.alignment = alignRight ? .right : .left
        p2.lineBreakMode = .byTruncatingTail
        var attrs: [NSAttributedString.Key: Any] = [.font: Metrics.textXs, .foregroundColor: hovered ? p.accent : p.textTertiary, .paragraphStyle: p2]
        if hovered { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        let h = ceil(Metrics.textXs.ascender - Metrics.textXs.descender)
        (text as NSString).draw(with: NSRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h), options: [.usesLineFragmentOrigin], attributes: attrs)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // only a link takes clicks; otherwise the row does (selection, drag)
        isLink ? super.hitTest(point) : nil
    }

    // a link takes the whole click (down and up) so the row is not selected by it
    override func mouseDown(with event: NSEvent) {
        if !isLink { super.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if isLink, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func resetCursorRects() {
        if isLink { addCursorRect(bounds, cursor: .pointingHand) }
    }
}

// MARK: - table

/// The list itself. Space toggles Quick Look, Enter opens, F2 renames, Backspace goes back and
/// ⌘⌫ / Delete moves to the Trash, as in the Windows app (on a Mac keyboard).
@MainActor
final class FileTableView: NSTableView, NSServicesMenuRequestor {
    weak var list: FileListController?

    override func magnify(with event: NSEvent) { list?.pinched(event) }
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseUp(with: event) }
        list?.middleClicked(row: row(at: convert(event.locationInWindow, from: nil)))
    }
    override func scrollWheel(with event: NSEvent) {
        if list?.commandScrolled(event) != true { super.scrollWheel(with: event) }
    }
    private(set) var hoveredRow = -1

    override func keyDown(with event: NSEvent) {
        if list?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }

    /// The keyboard came to the list with Tab (issue 38): the selected item is brought into
    /// view; with nothing selected the first one is selected, so the move can be seen.
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { list?.onFocus?() }
        if ok, NSApp.currentEvent?.type == .keyDown, numberOfRows > 0 {
            if selectedRow < 0 { selectRowIndexes([0], byExtendingSelection: false) }
            scrollRowToVisible(selectedRow)
        }
        return ok
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        guard canTrackHover else { setHovered(-1); return }
        setHovered(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) { setHovered(-1) }

    private var hoverTimer: Timer?

    private var canTrackHover: Bool {
        guard let window, window.isKeyWindow, window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor else { return false }
        return NSApp.modalWindow == nil || NSApp.modalWindow === window
    }

    private func isValidHoverRow(_ row: Int) -> Bool { row >= 0 && row < numberOfRows }

    private func setHovered(_ row: Int) {
        let r = isValidHoverRow(row) ? row : -1
        guard r != hoveredRow else { return }
        if isValidHoverRow(hoveredRow) {
            (rowView(atRow: hoveredRow, makeIfNecessary: false) as? FileRowView)?.hovered = false
        }
        hoveredRow = r
        if r >= 0 {
            (rowView(atRow: r, makeIfNecessary: false) as? FileRowView)?.hovered = true
        }
        // Files › Select on hover: resting on a row for half a second selects it
        hoverTimer?.invalidate()
        guard AppSettings.selectOnHover, r >= 0 else { return }
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.canTrackHover, self.hoveredRow == r,
                      self.isValidHoverRow(r), NSEvent.pressedMouseButtons == 0 else { return }
                self.list?.hoverSelect(r)
            }
        }
    }

    /// Files › Selection check boxes: a click on a row's box adds it to the selection or takes
    /// it away, leaving the rest as it is.
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let r = row(at: p)
        list?.cancelClickRename()
        list?.cancelBulkClick()
        // Krenaktron fork: a slow click on a name in a selection of several: Bulk rename (FileListController)
        let bulkRows: IndexSet? = r >= 0 && event.clickCount == 1
            && event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty
            && window?.isKeyWindow == true && window?.firstResponder === self && nameTextContains(event, row: r)
            ? list?.bulkClickRows(clicked: r, selected: selectedRowIndexes) : nil
        defer {
            if let bulkRows, let up = NSApp.currentEvent, up.type == .leftMouseUp,
                hypot(up.locationInWindow.x - event.locationInWindow.x, up.locationInWindow.y - event.locationInWindow.y) < 4 {
                list?.scheduleBulkClick(rows: bulkRows)
            }
        }
        // a click on the name of the item already selected, alone: a moment later, its rename
        // (a slow double click, as in Finder and Explorer), unless a second click opens it first
        // (not when that click opens the item: Files › Open items with a single click)
        let renameClick = AppSettings.slowClickRename && r >= 0 && event.clickCount == 1 && list?.opensOnSingleClick(row: r) == false && selectedRowIndexes == IndexSet(integer: r)
            && event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty
            && window?.isKeyWindow == true && window?.firstResponder === self && nameTextContains(event, row: r)
        defer {
            if renameClick, selectedRowIndexes == IndexSet(integer: r), let up = NSApp.currentEvent, up.type == .leftMouseUp,
                hypot(up.locationInWindow.x - event.locationInWindow.x, up.locationInWindow.y - event.locationInWindow.y) < 4 {
                list?.scheduleClickRename(row: r)
            }
        }
        // a click on a group's header folds or opens the group
        if r >= 0, let rv = rowView(atRow: r, makeIfNecessary: false) as? FileRowView, let title = rv.groupTitle,
            p.y - rect(ofRow: r).minY < GroupMetrics.header
        {
            list?.toggleGroup(title)
            return
        }
        if AppSettings.selectionBoxes, r >= 0, let cell = view(atColumn: 0, row: r, makeIfNecessary: false) as? NameCellView,
            cell.boxRect.contains(cell.convert(event.locationInWindow, from: nil))
        {
            if selectedRowIndexes.contains(r) { deselectRow(r) } else { selectRowIndexes([r], byExtendingSelection: true) }
            return
        }
        // Keep the entire selection available for native file dragging. Only take
        // over when the next event is a plain release on the same selected row.
        if r >= 0, event.clickCount == 1, selectedRowIndexes.count > 1,
           selectedRowIndexes.contains(r),
           event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
           let window,
           let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                       until: .distantFuture, inMode: .eventTracking, dequeue: false),
           next.type == .leftMouseUp,
           row(at: convert(next.locationInWindow, from: nil)) == r {
            _ = window.nextEvent(matching: .leftMouseUp, until: .distantPast,
                                 inMode: .eventTracking, dequeue: true)
            window.makeFirstResponder(self)
            selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
            return
        }
        if r < 0, event.clickCount == 2, !event.modifierFlags.contains(.control) {
            list?.emptySpaceDoubleClicked()
            return
        }
        // Krenaktron fork: Windows mode, ⇧-click selects from the anchor to here
        if r >= 0, event.clickCount == 1, let list, list.windowsRangeClick(r, mods: event.modifierFlags) {
            window?.makeFirstResponder(self)
            return
        }
        if r < 0, event.clickCount == 1, allowsMultipleSelection,
           !event.modifierFlags.contains(.control) {
            let initial = selectedRowIndexes
            let toggle = event.modifierFlags.contains(.command)
            let extend = event.modifierFlags.contains(.shift)
            let dragged = SelectionMarquee.track(from: event, in: self) { rect in
                let rows = self.rows(in: rect)
                let hits = rows.location == NSNotFound ? IndexSet() : IndexSet(integersIn: rows.location..<(rows.location + rows.length))
                let selection = toggle ? initial.symmetricDifference(hits) : extend ? initial.union(hits) : hits
                if selection != selectedRowIndexes { selectRowIndexes(selection, byExtendingSelection: false) }
            }
            if !dragged {
                window?.makeFirstResponder(self)
                if !toggle && !extend { deselectAll(nil) }
            }
            return
        }
        super.mouseDown(with: event)
        // Krenaktron fork: Columns: a folder clicked is the one worked in, also when the app had marked it already
        if r >= 0 { list?.pickColumn() }
        // a ⌘-click moves the anchor too (Explorer)
        if r >= 0, !event.modifierFlags.contains(.shift) { list?.clickAnchor = r }
    }

    /// Whether the click landed on the item's name itself (not its icon or the empty part of the row).
    private func nameTextContains(_ event: NSEvent, row r: Int) -> Bool {
        guard let cell = view(atColumn: 0, row: r, makeIfNecessary: false) as? NameCellView, let f = cell.textField else { return false }
        let p = f.convert(event.locationInWindow, from: nil)
        let w = min(f.attributedStringValue.size().width + 6, f.bounds.width)
        return p.x >= 0 && p.x <= w && p.y >= 0 && p.y <= f.bounds.height
    }

    /// A table hands clicks to its cells' controls only; "Calculate size" is a link drawn by
    /// its cell, so the table is told to let it have the click.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let cell = responder as? TextCellView, cell.isLink { return true }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    /// Right button on an item: a drag with it asks Move / Copy / Alias on the drop (RightDrag).
    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let r = row(at: p)
        guard r >= 0, !isBesideName(p, row: r), let list, list.archiveIsNil else { return super.rightMouseDown(with: event) }
        if !selectedRowIndexes.contains(r) { selectRowIndexes([r], byExtendingSelection: false) }
        if RightDrag.track(event, in: self, urls: { list.selectedURLs }) { return }
        super.rightMouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        var r = row(at: p)
        if r >= 0 && isBesideName(p, row: r) { r = -1 }
        if r >= 0 && !selectedRowIndexes.contains(r) { selectRowIndexes([r], byExtendingSelection: false) }
        if r < 0 { deselectAll(nil) }
        return list?.contextMenu()
    }

    /// A point in the Name column well past the end of the item's name. The Name column takes
    /// the list's free width, so in a full folder the only empty space left to right-click
    /// for the folder's own menu (New, Disk usage…) is there, as on Windows (issue 239).
    private func isBesideName(_ p: NSPoint, row r: Int) -> Bool {
        let c = column(at: p)
        guard c >= 0, tableColumns[c].identifier.rawValue == ListColumn.name.rawValue,
              let cell = view(atColumn: c, row: r, makeIfNecessary: false) as? NameCellView,
              let text = cell.textField else { return false }
        let end = text.frame.minX + min(text.attributedStringValue.size().width, text.frame.width)
        return cell.convert(p, from: self).x > end + 24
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

    // Quick Look asks the responder chain; the list is the first responder.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { list?.beginQuickLook(panel) }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { list?.endQuickLook(panel) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let color = Palette.of(self).text
        enumerateAvailableRowViews { rowView, _ in
            (rowView.view(atColumn: 0) as? NameCellView)?.textField?.textColor = color
            rowView.needsDisplay = true
        }
    }
}

// MARK: - status bar

/// The line at the bottom of the card: "N items", then the selection.
@MainActor
final class StatusBarView: FlippedView {
    var count = "" { didSet { needsDisplay = true } }
    var selection = "" { didSet { needsDisplay = true } }
    /// At the right: a copy's progress (Advanced › Show progress › In the status bar), and how
    /// long the folder took to list (Advanced › Performance in the status bar).
    var progress = "" { didSet { needsDisplay = true } }
    var progressFraction: Double? { didSet { needsDisplay = true } }
    var performance = "" { didSet { needsDisplay = true } }
    /// A downloaded update: "Restart to update" at the right, as on Windows.
    var update: String? { didSet { if update != oldValue { needsDisplay = true } } }
    var onUpdate: (() -> Void)?
    private var updateRect: NSRect = .zero

    /// The folder's Git branch, ahead / behind (git_ui.rs): a button at the right.
    var git: GitRepo.Info? { didSet { if git != oldValue { needsDisplay = true } } }
    var onGit: ((GitRepo.Info, NSView, NSRect) -> Void)?
    private var gitRect: NSRect = .zero

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let git, gitRect.contains(pt) { onGit?(git, self, gitRect) }
        if update != nil, updateRect.contains(pt) { onUpdate?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        p.divider.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        // px_3, gap_3, text_xs
        var r = NSRect(x: 12, y: 1, width: bounds.width - 24, height: bounds.height - 1)
        gitRect = .zero
        updateRect = .zero
        if let update {
            let text = String(localized: "Restart to update to \(update)")
            let tw = min(Draw.textWidth(text, font: Metrics.textXs), 260)
            let w = 16 + 6 + tw + 12
            updateRect = NSRect(x: r.maxX - w, y: r.midY - 11, width: w, height: 22)
            Draw.roundedRect(updateRect, radius: Metrics.radiusSmall, fill: p.accent.withAlphaComponent(0.18))
            Draw.icon("download", in: NSRect(x: updateRect.minX + 6, y: updateRect.minY, width: 14, height: updateRect.height), size: 13, color: p.accent)
            Draw.text(text, in: NSRect(x: updateRect.minX + 6 + 16, y: updateRect.minY, width: tw, height: updateRect.height), font: Metrics.textXs, color: p.text)
            r.size.width = max(updateRect.minX - 8 - r.minX, 0)
        }
        if let git {
            var text = git.branch
            if git.ahead > 0 { text += "  ↑\(git.ahead)" }
            if git.behind > 0 { text += "  ↓\(git.behind)" }
            let tw = min(Draw.textWidth(text, font: Metrics.textXs), 220)
            let w = 16 + 6 + tw + 12
            gitRect = NSRect(x: r.maxX - w, y: r.midY - 11, width: w, height: 22)
            Draw.roundedRect(gitRect, radius: Metrics.radiusSmall, fill: p.hover)
            Draw.icon("git-branch", in: NSRect(x: gitRect.minX + 6, y: gitRect.minY, width: 14, height: gitRect.height), size: 13, color: p.textSecondary)
            Draw.text(text, in: NSRect(x: gitRect.minX + 6 + 16, y: gitRect.minY, width: tw, height: gitRect.height), font: Metrics.textXs, color: p.text)
            r.size.width = max(gitRect.minX - 12 - r.minX, 0)
        }
        let right = [progress, performance].filter { !$0.isEmpty }.joined(separator: "   ")
        if !right.isEmpty {
            let rw = min(Draw.textWidth(right, font: Metrics.textXs), r.width * 0.6)
            var x = r.maxX - rw
            if let f = progressFraction {
                // a thin bar before the text
                let bar = NSRect(x: x - 8 - 80, y: r.midY - 2, width: 80, height: 4)
                Draw.roundedRect(bar, radius: 2, fill: p.hover)
                Draw.roundedRect(NSRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(min(max(f, 0), 1)), height: 4), radius: 2, fill: p.accent)
                x = bar.minX
            }
            Draw.text(right, in: NSRect(x: r.maxX - rw, y: r.minY, width: rw, height: r.height), font: Metrics.textXs, color: p.textSecondary)
            r.size.width = max(x - 12 - r.minX, 0)
        }
        let w = Draw.textWidth(count, font: Metrics.textXs)
        Draw.text(count, in: NSRect(x: r.minX, y: r.minY, width: w, height: r.height), font: Metrics.textXs, color: p.textSecondary)
        if !selection.isEmpty {
            Draw.text(selection, in: NSRect(x: r.minX + w + 12, y: r.minY, width: r.width - w - 12, height: r.height), font: Metrics.textXs, color: p.text)
        }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

// MARK: - the card

/// The content card (workspace.rs): rounded 8, `content_bg`, a 1 px border; inside it the
/// command bar, the header, the list and the status line.
@MainActor
final class CardView: FlippedView {
    var onLayout: (() -> Void)?
    var blocksFileInteraction = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        blocksFileInteraction ? nil : super.hitTest(point)
    }

    override func accessibilityChildren() -> [Any]? {
        blocksFileInteraction ? [] : super.accessibilityChildren()
    }
    /// Dual pane: this card's pane has the keyboard.
    var isActivePane = false { didSet { if isActivePane != oldValue { needsDisplay = true } } }

    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Metrics.radius
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        applyCompact()
    }

    /// Compact window: only the corner facing the sidebar and the bars stays round.
    func applyCompact() {
        layer?.maskedCorners = Metrics.compact
            ? (isFlipped && layer?.isGeometryFlipped == true ? [.layerMinXMinYCorner] : [.layerMinXMaxYCorner])
            : [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        let p = Palette.of(self)
        // Appearance › Background colour: the list's own colour, at the theme's strength
        let own = Palette.parse(AppSettings.listBackground)
        layer?.backgroundColor = (own.map { $0.withAlphaComponent(max(p.contentBg.alphaComponent, 0.85)) } ?? p.contentBg).cgColor
        // the pane with the keyboard, in a dual pane, has an accent edge
        layer?.borderColor = isActivePane ? p.accent.withAlphaComponent(0.7).cgColor : p.border.cgColor
    }

    /// Appearance › Background picture: behind the files, filling the card, as visible as set.
    private let picture = CALayer()
    private var picturePath = ""

    func applyBackground() {
        needsDisplay = true
        updateLayer()
        let path = AppSettings.listImage
        if picture.superlayer == nil {
            picture.contentsGravity = .resizeAspectFill
            picture.masksToBounds = true
            picture.zPosition = -1
            layer?.insertSublayer(picture, at: 0)
        }
        if path != picturePath {
            picturePath = path
            picture.contents = path.isEmpty ? nil : NSImage(contentsOfFile: path)
        }
        picture.opacity = Float(AppSettings.listImageVisibility) / 100
        picture.isHidden = path.isEmpty
        picture.frame = bounds
    }

    override func layout() {
        super.layout()
        picture.frame = bounds
        onLayout?()
    }
}

enum GroupMetrics {
    /// The group header's height above a group's first row.
    static let header: CGFloat = 36

    /// A group's header (folder_view.rs): a chevron (down when open, right when folded), the
    /// title, how many items it has, and a divider to the end. A click folds it.
    @MainActor
    static func draw(_ title: String, count: Int?, folded: Bool, hot: Bool, in r: NSRect, palette p: Palette) {
        Draw.icon(folded ? "chevron-right" : "chevron-down", in: NSRect(x: r.minX, y: r.minY, width: 12, height: r.height), size: 12, color: hot ? p.text : p.textSecondary)
        var x = r.minX + 12 + 8
        let w = Draw.textWidth(title, font: Metrics.textSmMedium)
        Draw.text(title, in: NSRect(x: x, y: r.minY, width: max(r.maxX - x, 0), height: r.height), font: Metrics.textSmMedium, color: p.accent)
        x += w + 8
        if let count {
            let n = "\(count)"
            Draw.text(n, in: NSRect(x: x, y: r.minY, width: 60, height: r.height), font: Metrics.textXs, color: p.textTertiary)
            x += Draw.textWidth(n, font: Metrics.textXs) + 10
        }
        p.divider.setFill()
        NSRect(x: x, y: r.midY, width: max(r.maxX - x, 0), height: 1).fill()
    }
}
