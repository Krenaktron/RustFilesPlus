import AppKit
import Quartz
import UniformTypeIdentifiers

/// Details (the table), or the grid in one of its styles (folder_view.rs `GridStyle`): Tiles,
/// Cards (wide, with type, size and date beside the picture) and List (a small icon and the
/// name, many to a row).
enum ViewMode: String, CaseIterable {
    case details, tiles, cards, list, columns

    var isGrid: Bool { self == .tiles || self == .cards || self == .list }

    var title: String {
        switch self {
        case .details: String(localized: "Details")
        case .tiles: String(localized: "Tiles")
        case .cards: String(localized: "Cards")
        case .list: String(localized: "List")
        case .columns: String(localized: "Columns")
        }
    }

    var icon: String {
        switch self {
        case .details: "list"
        case .tiles: "layout-grid"
        case .cards: "layout-list"
        case .list: "rows-3"
        case .columns: "columns-3"
        }
    }

    /// A grid cell's size (Windows: Tiles 124 × 150, Cards 300 × 84, List 240 × 32, rows
    /// including the 4 between them).
    var cellSize: NSSize {
        switch self {
        case .cards: NSSize(width: 300, height: 84 - TileMetrics.gap)
        case .list: NSSize(width: 240, height: 32 - TileMetrics.gap)
        default: NSSize(width: TileMetrics.width, height: TileMetrics.rowHeight - TileMetrics.gap)
        }
    }
}

/// The content card and everything in it for one window. The rows live in Rust ([`Folder`]);
/// the table and the grid ask for the ones they draw, so a huge folder costs no more than what
/// is on screen.
@MainActor
final class FileListController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate,
    NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout,
    @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate
{
    let card = CardView()
    let commandBar = CommandBarView()
    let header = ListHeaderView()
    let table = FileTableView()
    let status = StatusBarView()
    private let scroll = SwipeScrollView()
    /// Krenaktron fork: the scroll view showing now (the grid's or the list's), for Auto scroll.
    var shownScrollView: NSScrollView? {
        guard !pageShown else { return nil }
        return viewMode.isGrid ? tileScroll : scroll
    }
    let tiles = TileCollectionView()
    private let tileLayout = NSCollectionViewFlowLayout()
    let tileScroll = SwipeScrollView()
    private(set) var viewMode: ViewMode = AppSettings.defaultView
    /// The Settings page, shown in the card in place of the folder.
    private var settingsView: SettingsView?
    /// The Home page, the same way.
    private var homeView: HomeView?
    private var diskView: DiskUsageView?
    /// HyperDownload's page.
    private var downloadsView: DownloadsPageView?
    /// A page of the app's own (Settings, Home, Disk usage, HyperDownload) fills the card.
    private var pageShown: Bool { [settingsView as NSView?, homeView, diskView, downloadsView].contains { $0.map { !$0.isHidden } ?? false } }
    private let message = NSTextField(wrappingLabelWithString: "")
    private let display = ItemDisplay()
    private var geometry = ListGeometry()
    /// The glass lens under the selected row when exactly one row is selected; it slides from
    /// row to row. A 30 px row gets a capsule (glass.rs `LensShape::Row`).
    private let listLens = LensView(cornerRadius: Metrics.rowHeight / 2)

    private var displayedFolder: Folder?
    var folder: Folder? { card.blocksFileInteraction ? nil : displayedFolder }
    private(set) var url: URL? { didSet { if url != oldValue { clickAnchor = nil } } }
    /// The archive and the folder in it, while one is shown.
    private(set) var archive: ArchiveView?
    var sortKey: ListColumn = AppSettings.sortKey
    /// Krenaktron fork: the order in use when Recents was opened.
    private var sortBeforeRecents: (ListColumn, Bool)?
    private var columnsRecents = false
    var ascending = !AppSettings.descending
    var foldersFirst = AppSettings.foldersFirst
    /// Settings › Layout › Group by (or the folder's own, when each folder keeps its layout).
    var groupBy = AppSettings.groupBy
    /// The groups folded (by title), how many items each group has, and the rows that stand
    /// for a folded group (its header alone).
    var collapsedGroups: Set<String> = []
    var groupCounts: [String: Int] = [:]
    var foldedRows: Set<Int> = []
    private var isFolded = false
    private var pinch: CGFloat = 0
    private var hoverAnchor: Int?
    /// Each row's group header, for the first row of every group (details only).
    private var groupTitles: [Int: String] = [:]
    /// Tags and Git states of the folder shown, by name (filled when their columns are on).
    private var tagsByName: [String: String] = [:]
    /// Krenaktron fork: each tagged name's Finder tag colours (Extras › Show Tag Colors); in a
    /// list gathered from many folders, by full path (`tagKey`).
    private var tagColorsByName: [String: [Int]] = [:]
    /// Krenaktron fork: how many items of a gathered list have their tags read.
    static let gatheredTagLimit = 20_000
    /// Krenaktron fork: the key of a row in `tagColorsByName` and `tagsByName`: its name in a
    /// folder, its full path in a list gathered from many folders.
    private func tagKey(_ name: String, row: Int) -> String {
        isGathered ? displayedFolder?.childPath(row: UInt32(row)) ?? name : name
    }
    private var gitByName: [String: String] = [:]
    /// The Spotlight properties of the items, for the property columns that are on.
    private var propsByName: [String: [ListColumn: String]] = [:]
    var showHidden = AppSettings.showHidden { didSet { if showHidden != oldValue { rearrange() } } }
    var filter = "" { didSet { if filter != oldValue { rearrange() } } }

    var onOpenFolder: ((URL) -> Void)?
    var onOpenDiskImage: ((URL) -> Void)?
    var onBack: (() -> Void)?
    /// A trackpad swipe: back (true) or forward (false), and whether there is somewhere to go.
    var onSwipe: ((Bool) -> Void)? {
        didSet { [scroll, tileScroll, homeView?.scroll].forEach { $0?.onSwipe = onSwipe } }
    }
    var canSwipe: ((Bool) -> Bool)? {
        didSet { [scroll, tileScroll, homeView?.scroll].forEach { $0?.canSwipe = canSwipe } }
    }
    var onChange: (() -> Void)?
    var onError: ((String) -> Void)?

    /// Sizes worked out with "Calculate size", remembered across starts as on Windows
    /// (Application Support/rustyfiles/folder_sizes.json). A folder changed since (its own
    /// modification date) is measured again when asked.
    private static var folderSizes: [String: UInt64] = loadFolderSizes()
    private static var folderStamps: [String: Double] = [:]
    private static var savePending = false

    private static var folderSizesFile: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("rustyfiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("folder_sizes.json")
    }

    private static func stamp(_ path: String) -> Double {
        ((try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date)?.timeIntervalSince1970 ?? 0
    }

    private static func loadFolderSizes() -> [String: UInt64] {
        guard let data = try? Data(contentsOf: folderSizesFile),
            let saved = try? JSONDecoder().decode([String: [Double]].self, from: data)
        else { return [:] }
        var sizes: [String: UInt64] = [:]
        for (k, v) in saved where v.count == 2 {
            sizes[k] = UInt64(v[0])
            folderStamps[k] = v[1]
        }
        return sizes
    }

    /// A remembered size, if the folder has not changed since it was measured.
    private static func rememberedSize(_ key: String, path: String) -> UInt64? {
        guard let size = folderSizes[key] else { return nil }
        if let s = folderStamps[key], s != stamp(path) {
            folderSizes[key] = nil
            folderStamps[key] = nil
            return nil
        }
        return size
    }

    private static func remember(_ key: String, path: String, size: UInt64) {
        folderSizes[key] = size
        folderStamps[key] = stamp(path)
        guard !savePending else { return }
        savePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated {
                savePending = false
                // the newest 5000 are plenty
                let all = folderSizes.compactMap { k, v in folderStamps[k].map { (k, [Double(v), $0]) } }
                let kept = Dictionary(uniqueKeysWithValues: all.suffix(5000))
                if let data = try? JSONEncoder().encode(kept) { try? data.write(to: folderSizesFile, options: .atomic) }
            }
        }
    }
    private static var sizing: Set<String> = []

    override init() {
        super.init()
        startOptionTaps()
        rebuildColumns()
        table.headerView = nil
        table.rowHeight = Metrics.rowHeight
        table.intercellSpacing = .zero
        table.style = .plain
        table.backgroundColor = .clear
        table.gridStyleMask = []
        table.focusRingType = .none
        table.allowsMultipleSelection = true
        // Krenaktron fork: the five views select by typing the same way (`typeSelect`)
        table.allowsTypeSelect = false
        table.allowsColumnReordering = false
        // widths are set here (automatic columns, the name takes the rest), never by the table
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.dataSource = self
        table.delegate = self
        table.list = self
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        table.action = #selector(singleClicked(_:))
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.registerForDraggedTypes([.fileURL] + ArchiveDrag.draggedTypes + ForeignDrop.types)

        scroll.documentView = table
        // under the rows (their own drawing is clear where the lens is)
        table.addSubview(listLens, positioned: .below, relativeTo: nil)
        listLens.isHidden = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4 + Self.tailRoom, right: 0)
        scroll.emptyMenu = { [weak self] in
            guard let self else { return nil }
            self.table.deselectAll(nil)
            return self.contextMenu()
        }

        tileLayout.itemSize = NSSize(width: TileMetrics.width, height: TileMetrics.rowHeight - TileMetrics.gap)
        tileLayout.minimumInteritemSpacing = TileMetrics.gap
        tileLayout.minimumLineSpacing = TileMetrics.gap
        tileLayout.sectionInset = NSEdgeInsets(top: TileMetrics.padY, left: TileMetrics.padX, bottom: TileMetrics.padY + Self.tailRoom, right: TileMetrics.padX)
        tiles.collectionViewLayout = tileLayout
        tiles.register(TileItem.self, forItemWithIdentifier: TileItem.id)
        tiles.register(GridGroupHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: GridGroupHeader.id)
        tiles.isSelectable = true
        tiles.allowsMultipleSelection = true
        tiles.allowsEmptySelection = true
        tiles.backgroundColors = [.clear]
        tiles.dataSource = self
        tiles.delegate = self
        tiles.list = self
        tiles.setDraggingSourceOperationMask([.copy, .move], forLocal: false)
        tiles.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        tiles.registerForDraggedTypes([.fileURL] + ArchiveDrag.draggedTypes + ForeignDrop.types)
        tileScroll.documentView = tiles
        tileScroll.drawsBackground = false
        tileScroll.hasVerticalScroller = true
        tileScroll.hasHorizontalScroller = true
        tileScroll.scrollerStyle = .overlay

        header.table = table
        header.onSort = { [weak self] col in if col.sortable { self?.sort(by: col) } }
        header.onResize = { [weak self] col, w in
            ColumnWidths.set(col, w)
            self?.applyColumnWidths()
        }
        header.onResetWidth = { [weak self] col in
            ColumnWidths.set(col, nil)
            self?.applyColumnWidths()
        }

        message.alignment = .center
        message.font = Metrics.textSm
        message.textColor = .secondaryLabelColor
        message.isHidden = true

        [commandBar, header, scroll, tileScroll, status, message, previewPane, previewHandle, shelfPane].forEach(card.addSubview)
        for col in millerLeft + [millerNext] {
            col.isHidden = true
            col.icon = { [weak self] item, path in self?.display.icon(item, path: path) ?? NSImage() }
            col.onOpenFolder = { [weak self] u in (self?.onColumnFolder ?? self?.onOpenFolder)?(u) }
            col.onPick = { [weak self] u in (self?.onColumnFile ?? self?.onReveal)?(u) }
            col.onEmpty = { [weak self] u in self?.onColumnMade?(u, [], false) }
            col.onEmptyMenu = { [weak self] u in self?.sideColumnEmptyMenu(u) }
            col.onMenu = { [weak self] u, isDir, isPackage in self?.sideColumnMenu(u, isDir: isDir, isPackage: isPackage) }
            col.onOpenInNewTab = { [weak self] u in self?.onOpenInNewTab?(u) }
            card.addSubview(col)
        }
        millerDivider.isHidden = true
        card.addSubview(millerDivider)
        millerTarget.isHidden = true
        card.addSubview(millerTarget)
        // Krenaktron fork: a handle over each divider of Columns, its whole height
        for (i, h) in millerHandles.enumerated() {
            h.slot = i
            h.isHidden = true
            h.onResize = { [weak self] in self?.card.needsLayout = true }
            h.fit = { [weak self] slot in
                guard let self else { return ColumnMetrics.width }
                if slot < self.millerLeft.count { return self.millerLeft[slot].fitWidth() }
                // the open folder's column: its own names (no chevron: the list marks folders itself)
                guard let f = self.folder else { return ColumnMetrics.width }
                let names = (0..<min(Int(f.count()), 20_000)).compactMap { f.item(row: UInt32($0)) }.map { ($0.name, 0) }
                return ColumnMetrics.fit(names, chevron: true)
            }
            card.addSubview(h)
        }
        shelfPane.isHidden = true
        shelfPane.onClose = { [weak self] in self?.shelfShown = false }
        status.onGit = { [weak self] info, view, rect in
            guard let self else { return }
            self.gitMenu(info).popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY - 4), in: view)
        }
        previewHandle.currentWidth = { [weak self] in self?.previewWidth ?? PreviewPane.defaultWidth }
        previewHandle.onDrag = { [weak self] w in
            self?.previewWidth = w
            UserDefaults.standard.set(Double(w), forKey: "previewWidth")
            self?.card.needsLayout = true
        }
        applyViewMode()
        card.onLayout = { [weak self] in self?.layoutCard() }
        NotificationCenter.default.addObserver(self, selector: #selector(statusCenterChanged), name: .rfStatusCenterChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cutChanged), name: .rfCutChanged, object: nil)
        // Krenaktron fork: the kind of scroll bar changed: the grid's columns are counted again
        NotificationCenter.default.addObserver(self, selector: #selector(scrollBarsChanged), name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(folderSized), name: .rfFolderSized, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updateChanged), name: .rfUpdateChanged, object: nil)
        status.onUpdate = { Updater.restart() }
        applyScrollBars()
        card.applyBackground()
        NotificationCenter.default.addObserver(self, selector: #selector(columnsChanged), name: NSTableView.columnDidResizeNotification, object: table)
        wireCommandBar()
        // the Undo and Redo buttons follow what there is to undo; File extensions its setting
        let um = FileUndo.shared.manager
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(commandsMayChange), name: name, object: um)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(commandsMayChange), name: .rfSettingsChanged, object: nil)
        // Krenaktron fork: tags given or taken here show at once (Extras.swift)
        NotificationCenter.default.addObserver(self, selector: #selector(tagsChanged), name: .rfTagsChanged, object: nil)
    }

    @objc private func commandsMayChange() { updateCommands() }

    @objc private func tagsChanged() {
        if let url { loadColumnData(url) }
        for column in millerLeft + [millerNext] { column.reloadTags() }
    }

    // MARK: layout

    // MARK: preview pane

    let previewPane = PreviewPane()
    /// Columns: the two parents at the left (farthest first) and the selected folder's column.
    let millerLeft = [MillerColumn(), MillerColumn()]
    let millerNext = MillerColumn()
    private let millerDivider = MillerDivider()
    let millerTarget = MillerTargetLine()
    private let millerHandles = [MillerResizeHandle(), MillerResizeHandle(), MillerResizeHandle()]

    /// The open folder's parents and the selected folder, in the side columns.
    func updateMillerColumns() {
        let phone = url.flatMap(Phones.place(of:))
        guard viewMode == .columns, let url, url.isFileURL, archive == nil || phone != nil else {
            (millerLeft + [millerNext]).forEach { $0.show(nil, showHidden: showHidden) }
            // (in an archive: no parents at the left, but the folder selected is shown)
            if viewMode == .columns, archive != nil { updateMillerNext() }
            return
        }
        var chain: [(URL, String)] = []
        var child = url
        for _ in 0..<2 {
            let parent = child.deletingLastPathComponent()
            // a phone's own place is the top: nothing is above it
            guard parent.path != child.path, child.path != phone?.archive.path else { break }
            chain.insert((parent, child.lastPathComponent), at: 0)
            child = parent
        }
        for (i, col) in millerLeft.enumerated() {
            let k = i - (millerLeft.count - chain.count)
            if k >= 0 {
                col.show(chain[k].0, showHidden: showHidden)
                col.marked = chain[k].1
            } else {
                col.show(nil, showHidden: showHidden)
            }
        }
        updateMillerNext()
        card.needsLayout = true
    }

    // MARK: Krenaktron fork: the column worked in

    /// Columns: the folder the user picked in the open folder's column (a click, the arrows, letters typed). One the app marked by itself
    /// (the first row of a folder just opened, the folder just left, something just made) is not a choice of where to work.
    private var pickedColumn: URL?
    /// The app is setting the selection.
    private var selecting = false

    /// Where a new folder, a new document and a paste go: the folder shown; in Columns, as in the Finder, the folder picked in it, whose
    /// contents stand at its right.
    var workURL: URL? {
        guard viewMode == .columns, archive == nil, let picked = pickedColumn, picked == millerNext.dir else { return url }
        return picked
    }

    /// The selection was made by hand.
    func pickColumn() {
        pickedColumn = viewMode == .columns ? millerNext.dir : nil
        placeMillerTarget()
    }

    private func placeMillerTarget() {
        let on = viewMode == .columns && !pageShown && archive == nil && !scroll.isHidden && url?.isFileURL == true
        millerTarget.isHidden = !on
        guard on else { return }
        let f = workURL == url ? scroll.frame : millerNext.frame
        millerTarget.frame = NSRect(x: f.minX, y: f.minY, width: max(f.width - 1, 0), height: 2)
    }

    /// Something was made in `dir` by a command given in `from`: shown there, unless another folder is being looked at by now.
    private func made(_ names: [String], in dir: URL, from: URL?, rename: Bool = false) {
        guard dir != from, dir != url else { return reloadSelecting(names, rename: rename) }
        guard url == from, workURL == dir else { return }
        onColumnMade?(dir, names, rename)
    }

    /// The side columns whose folders changed are listed again.
    func refreshSideColumns(_ changed: Set<String>) {
        guard viewMode == .columns else { return }
        for col in millerLeft + [millerNext] {
            if let d = col.dir, changed.contains(d.standardizedFileURL.path) { col.refresh(showHidden: showHidden) }
        }
    }

    /// A right click on the empty part of a side column: that folder's.
    private func sideColumnEmptyMenu(_ dir: URL) -> NSMenu? {
        guard archive == nil else { return nil }
        let b = MenuBuilder()
        b.add(String(localized: "New folder"), "folder-plus") { [weak self] in self?.newFolder(in: dir) }
        b.add(String(localized: "Paste (⌘V)"), "clipboard-paste", enabled: Self.canPaste) { [weak self] in
            self?.onColumnMade?(dir, [], false)
            self?.pasteItems(into: dir)
        }
        b.separator()
        b.add(String(localized: "Open in new tab"), "plus") { [weak self] in self?.onOpenInNewTab?(dir) }
        b.add(String(localized: "Copy path"), "clipboard-copy") { MenuActions.copyPaths([dir]) }
        b.add(String(localized: "Properties"), "wrench") { PropertiesWindow.show([dir]) }
        return b.done()
    }

    private func updateMillerNext() {
        defer { placeMillerTarget() }
        guard viewMode == .columns else { return }
        var next: URL?
        if selectedRows.count == 1, let row = selectedRows.first, let item = folder?.item(row: UInt32(row)), item.isDir, !display.isPackage(item),
            let folder, let u = Self.itemURL(folder, row)
        {
            next = u
        }
        if next != millerNext.dir {
            millerNext.show(next, showHidden: showHidden)
            card.needsLayout = true
        }
    }

    /// A file picked in a side column: its folder, with it selected.
    var onReveal: ((URL) -> Void)?
    /// a click in a side column (Columns view): the window opens the folder / shows the file and focuses the list
    var onColumnFolder: ((URL) -> Void)?
    var onColumnFile: ((URL) -> Void)?
    /// Krenaktron fork: goes to a column's folder, with these items of it selected (the first being renamed).
    var onColumnMade: ((URL, [String], Bool) -> Void)?

    /// The shelf pane (shelf_view.rs), at the right of the list, left of the preview pane.
    let shelfPane = ShelfPane()
    var shelfShown = false {
        didSet {
            guard shelfShown != oldValue else { return }
            if shelfShown { ShelfStore.prune() }
            card.needsLayout = true
            updateCommands()
        }
    }
    private let previewHandle = PreviewResizeHandle()
    private var previewWidth: CGFloat = {
        let w = UserDefaults.standard.double(forKey: "previewWidth")
        return w > 0 ? min(max(w, PreviewPane.minWidth), PreviewPane.maxWidth) : PreviewPane.defaultWidth
    }()
    /// Shown in every window once turned on (⇧⌘P, the command bar's last button), as on Windows.
    var previewShown = UserDefaults.standard.bool(forKey: "previewShown") {
        didSet {
            UserDefaults.standard.set(previewShown, forKey: "previewShown")
            card.needsLayout = true
            updatePreview()
            updateCommands()
        }
    }

    @objc func togglePreviewPane(_ sender: Any?) { previewShown.toggle() }

    func showProperties() {
        guard archive == nil else { return }
        let urls = selectedURLs
        if !urls.isEmpty { PropertiesWindow.show(urls) } else if let url { PropertiesWindow.show([url]) }
    }

    /// The pane shows the focused item: the last one clicked, else the first selected.
    func updatePreview() {
        guard previewShown, archive == nil || archive?.place.isPhone == true, folder != nil else { return previewPane.show(nil) }
        let row = viewMode == .details && selectedRows.contains(table.selectedRow) ? table.selectedRow : selectedRows.first
        // Krenaktron fork: in a phone (the file asked for before is given up)
        if let archive {
            archive.archive.stopPeek()
            guard let row, let folder, let item = folder.item(row: UInt32(row)), let path = folder.childPath(row: UInt32(row)), let inner = innerPath(row) else { return previewPane.show(nil) }
            return previewPane.show(phone: archive.archive, inner, item, at: URL(fileURLWithPath: path, isDirectory: item.isDir))
        }
        guard let row, let folder, let u = Self.itemURL(folder, row) else { return previewPane.show(nil) }
        previewPane.show(u)
    }

    private func layoutCard() {
        var b = card.bounds
        // the pane takes the right of the card, under the command bar, beside the list and its
        // status bar; it never leaves the list less than 320 wide
        // Appearance › Show the command bar / status bar
        let barH = AppSettings.showCommandBar ? commandBar.preferredHeight(for: b.width) : 0
        let statusH = AppSettings.showStatusBar ? Metrics.statusBarHeight : 0
        commandBar.isHidden = barH == 0 || pageShown
        status.isHidden = statusH == 0 || pageShown
        // the pane: at the right of the list (never leaving it under 320 wide), or under it
        let bottom = AppSettings.previewAtBottom
        let ph = min(max(b.height * 0.38, 160), b.height - barH - 160)
        let pw = previewShown ? (bottom ? b.width : min(previewWidth, max(card.bounds.width - 320, 0))) : 0
        let paneShown = previewShown && (bottom ? ph >= 120 : pw >= PreviewPane.minWidth) && !pageShown
        previewPane.isHidden = !paneShown
        previewHandle.isHidden = !paneShown || bottom
        previewPane.atBottom = bottom
        if paneShown && !bottom {
            previewPane.frame = NSRect(x: b.width - pw, y: barH, width: pw, height: b.height - barH)
            previewHandle.frame = NSRect(x: b.width - pw - 3, y: barH, width: 6, height: b.height - barH)
        }
        commandBar.frame = NSRect(x: 0, y: 0, width: b.width, height: commandBar.preferredHeight(for: b.width))
        if barH == 0 || pageShown { commandBar.endEditing() }
        if paneShown && !bottom { b.size.width -= pw }
        if paneShown && bottom {
            previewPane.frame = NSRect(x: 0, y: b.height - ph, width: b.width, height: ph)
            b.size.height -= ph
        }
        // the shelf: 260 wide between the list and the preview pane (workspace.rs)
        let shelfW: CGFloat = shelfShown && !pageShown && b.width > 260 + 320 ? 260 : 0
        shelfPane.isHidden = shelfW == 0
        if shelfW > 0 {
            shelfPane.frame = NSRect(x: b.width - shelfW, y: barH, width: shelfW, height: b.height - barH)
            b.size.width -= shelfW
        }
        header.frame = NSRect(x: 0, y: barH, width: b.width, height: Metrics.headerHeight)
        let top = barH + Metrics.headerHeight
        status.frame = NSRect(x: 0, y: b.height - statusH, width: b.width, height: Metrics.statusBarHeight)
        scroll.frame = NSRect(x: 0, y: top, width: b.width, height: b.height - statusH - top)
        millerDivider.isHidden = true
        millerHandles.forEach { $0.isHidden = true }
        if viewMode == .columns && !pageShown {
            // the parents that fit at the left, the open folder's column, then the next one
            // (Krenaktron fork: each place as wide as its divider was dragged)
            let widths = AppSettings.millerWidths
            let w = widths[2], h = b.height - statusH - barH
            let next = millerNext.dir != nil
            let room = b.width - w - (next ? ColumnMetrics.width : 0)
            var fit = 0, used: CGFloat = 0
            for i in stride(from: millerLeft.count - 1, through: 0, by: -1) where millerLeft[i].dir != nil {
                guard used + widths[i] <= room else { break }
                used += widths[i]
                fit += 1
            }
            var x: CGFloat = 0
            for (i, col) in millerLeft.enumerated() {
                let shown = col.dir != nil && i >= millerLeft.count - fit
                col.isHidden = !shown
                if shown {
                    col.frame = NSRect(x: x, y: barH, width: widths[i], height: h)
                    x += widths[i]
                    millerHandles[i].frame = NSRect(x: x - 3, y: barH, width: 11, height: h)
                    millerHandles[i].isHidden = false
                }
            }
            scroll.frame = NSRect(x: x, y: barH, width: w, height: h)
            x += w
            millerDivider.frame = NSRect(x: x - 1, y: barH, width: 1, height: h)
            millerDivider.isHidden = false
            millerHandles[2].frame = NSRect(x: x - 3, y: barH, width: 11, height: h)
            millerHandles[2].isHidden = false
            millerNext.isHidden = !next
            // Krenaktron fork: never wider than what is left, or it runs under the preview pane
            millerNext.frame = NSRect(x: x, y: barH, width: max(0, b.width - x), height: h)
        }
        placeMillerTarget()
        tileScroll.frame = NSRect(x: 0, y: barH, width: b.width, height: b.height - statusH - barH)
        if listByColumns {
            // List: filled column by column, each column as wide as its longest name
            if tileLayout.scrollDirection != .horizontal || tileLayout.sectionInset.right != TileMetrics.padX + Self.tailRoom {
                tileLayout.scrollDirection = .horizontal
                tileLayout.sectionInset.right = TileMetrics.padX + Self.tailRoom
                tileLayout.sectionInset.bottom = TileMetrics.padY
                listWidths = nil
                tileLayout.invalidateLayout()
            }
            if listRowsPerColumn != listWidths?.rows {
                listWidths = nil
                tileLayout.invalidateLayout()
            }
        } else {
            if tileLayout.scrollDirection != .vertical {
                tileLayout.scrollDirection = .vertical
                tileLayout.sectionInset.bottom = TileMetrics.padY + Self.tailRoom
                tileLayout.invalidateLayout()
            }
            // as many columns as fit, left-aligned with 4 between them (not spread out)
            // Krenaktron fork: in the width the tiles really have. macOS turns the floating scroll bar into a fixed one when a mouse
            // is used, and the count still took the bar's room: one column too many, so the grid fell back to one less, spread out
            let cellW = viewMode.cellSize.width
            let bar = tileScroll.scrollerStyle == .legacy && tileScroll.hasVerticalScroller ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
            // (whole points: the grid's width is cut to the screen's, and a quarter of a point too many cost a column as well)
            let gridW = (b.width - bar).rounded(.down)
            let cols = max(Int((gridW - 2 * TileMetrics.padX + TileMetrics.gap) / (cellW + TileMetrics.gap)), 1)
            let used = CGFloat(cols) * (cellW + TileMetrics.gap) - TileMetrics.gap
            let right = max(gridW - TileMetrics.padX - used, TileMetrics.padX)
            if tileLayout.sectionInset.right != right {
                tileLayout.sectionInset.right = right
                tileLayout.invalidateLayout()
            }
        }
        message.frame = NSRect(x: 40, y: top + 40, width: b.width - 80, height: 80)
        layoutPrivacyButton()
        settingsView?.frame = card.bounds
        homeView?.frame = card.bounds
        diskView?.frame = card.bounds
        downloadsView?.frame = card.bounds

        defer { placeListLens(animated: false) }
        let gutter = Metrics.gutter(listWidth: b.width)
        if gutter != geometry.gutter {
            geometry.gutter = gutter
            header.geometry = geometry
            table.enumerateAvailableRowViews { row, _ in
                (row as? FileRowView)?.geometry = self.geometry
                row.needsDisplay = true
            }
            table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<table.numberOfRows), columnIndexes: [table.tableColumns.count - 1])
        }
        applyColumnWidths()
    }

    // MARK: column widths (folder_view/auto_cols.rs)

    /// What the automatic widths were measured for; measured again when it changes.
    private var measuredFor: (folder: ObjectIdentifier?, date: AppSettings.DateStyle, decimal: Bool)?
    private var measured: [ListColumn: CGFloat] = [:]

    /// `fit`: a column is as wide as its widest text plus some air, never less than its heading
    /// with the sort arrow needs, between 56 and 300, padding included.
    private static func fit(_ content: CGFloat, heading: CGFloat, air: CGFloat) -> CGFloat {
        min(max(ceil(max(content + air, heading + 16) + 16), 56), 300)
    }

    /// Measures the automatic columns for this listing: dates and sizes from the widest forms
    /// their formatters give, types from the kinds of items here (as on Windows).
    private func measure() {
        let key = (folder: folder.map(ObjectIdentifier.init), date: AppSettings.dateStyle, decimal: AppSettings.decimalSizes)
        if let m = measuredFor, m.folder == key.folder, m.date == key.date, m.decimal == key.decimal { return }
        measuredFor = key
        func w(_ s: String, _ f: NSFont? = nil) -> CGFloat { Draw.textWidth(s, font: f ?? Metrics.textSm) }
        func head(_ c: ListColumn) -> CGFloat { w(c.title, Metrics.textXs) }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let day: Int64 = 86_400_000
        let dates = [400 * day, 59 * 60_000, 23 * 3_600_000, 6 * day].map { ItemDisplay.date(now - $0, style: AppSettings.dateStyle) }
        let dateW = dates.map { w($0) }.max() ?? 0
        let sizes: [UInt64] = [1023, 1023 << 10, 104_752_742, 10_726_932_152, 1023 << 30]
        var sizeW = sizes.map { w(formatSize(bytes: $0)) }.max() ?? 0
        var types = Set<String>()
        var hasDir = false
        if let folder {
            for r in 0..<min(folder.count(), 20_000) {
                guard let item = folder.item(row: r) else { continue }
                if item.isDir && !display.isPackage(item) { hasDir = true } else { types.insert(display.kind(item)) }
                if types.count > 48 { break }
            }
        }
        if hasDir {
            types.insert(String(localized: "File folder"))
            if archive == nil { sizeW = max(sizeW, w(String(localized: "Calculate size"), Metrics.textXs)) }
        }
        let typeW = types.map { w($0) }.max() ?? 0
        measured = [
            .modified: Self.fit(dateW, heading: head(.modified), air: 14),
            .type: Self.fit(typeW, heading: head(.type), air: 14),
            .size: Self.fit(sizeW, heading: head(.size), air: 0),
        ]
    }

    /// Every column at its width (dragged, else measured) and the name with all that is left.
    func applyColumnWidths() {
        measure()
        // Krenaktron fork: in Columns the list is exactly as wide as its column, however narrow it
        // was dragged (with the Details floors of 200 and 130 it ran wider and cut names at its edge)
        let inColumns = viewMode == .columns
        let avail = inColumns ? max(scroll.contentSize.width, 40) : max(scroll.contentSize.width, 200)
        var others: CGFloat = 0
        for c in table.tableColumns {
            guard let col = ListColumn(rawValue: c.identifier.rawValue), col != .name, !c.isHidden else { continue }
            var width = ColumnWidths.get(col) ?? measured[col] ?? col.defaultWidth
            if c == table.tableColumns.last { width += geometry.trail }
            if abs(c.width - width) > 0.5 { c.width = width }
            others += width
        }
        if let name = table.tableColumns.first {
            let floor = inColumns ? 40 : 120 + ListGeometry.lead
            if name.minWidth != floor { name.minWidth = floor }
            let width = max(avail - others, floor)
            if abs(name.width - width) > 0.5 { name.width = width }
        }
        // Krenaktron fork: only the columns shown count (Columns hides all but the name; counted,
        // the hidden ones made the list wider than its column and names ran under its edge uncut)
        let shownWidth = table.tableColumns.filter { !$0.isHidden }.reduce(0) { $0 + $1.width }
        if abs(table.frame.width - max(avail, shownWidth)) > 0.5 { table.setFrameSize(NSSize(width: max(avail, shownWidth), height: table.frame.height)) }
        header.needsDisplay = true
    }

    @objc private func columnsChanged() {
        header.needsDisplay = true
        header.window?.invalidateCursorRects(for: header)
    }

    // MARK: view mode

    /// Krenaktron fork: tells the window which layout the tab shown here now has.
    var onViewModeChanged: ((ViewMode) -> Void)?

    /// Krenaktron fork: results (a search, the instant search, a tag) in the layout of their tab.
    func useTabLayout(_ mode: ViewMode?) {
        guard !AppSettings.syncLayout, let mode, mode != viewMode else { return }
        viewMode = mode
        applyViewModeQuietly()
    }

    func setViewMode(_ mode: ViewMode) {
        guard mode != viewMode else { return }
        onViewModeChanged?(mode)
        let keep = selectedRows
        let wasFocused = isFocused
        viewMode = mode
        // one layout everywhere: it becomes the default; else this folder remembers it
        if AppSettings.syncLayout { UserDefaults.standard.set(mode.rawValue, forKey: "viewMode") }
        rememberLayout()
        applyViewMode()
        reloadItems()
        selectRows(keep, scrollToFirst: true)
        if wasFocused { focus() }
        selectionChanged()
    }

    func applyViewModeQuietly() { applyViewMode() }

    /// Krenaktron fork: the layout for GhostTest.swift, nothing kept in the settings.
    func testLayout(_ mode: ViewMode) {
        viewMode = mode
        applyViewMode()
    }

    private func applyViewMode() {
        let isTiles = viewMode.isGrid
        let columns = viewMode == .columns
        // A full-card page stays on top: its view mode is applied when it closes
        guard !pageShown else { return }
        header.isHidden = isTiles || columns
        scroll.isHidden = isTiles
        tileScroll.isHidden = !isTiles
        // Columns: the list is the open folder's column, its name only, beside the others
        for c in table.tableColumns where c.identifier.rawValue != ListColumn.name.rawValue { c.isHidden = columns }
        (millerLeft + [millerNext]).forEach { $0.isHidden = !columns }
        if columns { updateMillerColumns() }
        card.needsLayout = true
        // the grid's cells take the style's size
        let size = viewMode.cellSize
        if tileLayout.itemSize != size {
            tileLayout.itemSize = size
            tileLayout.invalidateLayout()
            card.needsLayout = true
        }
    }

    /// The selected rows of whichever view is showing.
    var selectedRows: IndexSet {
        guard !card.blocksFileInteraction else { return [] }
        switch viewMode {
        case .details, .columns: return table.selectedRowIndexes
        case .tiles, .cards, .list: return IndexSet(tiles.selectionIndexPaths.map(gridRow))
        }
    }

    private func selectRows(_ rows: IndexSet, scrollToFirst: Bool) {
        selecting = true
        defer { selecting = false }
        switch viewMode {
        case .details, .columns:
            let rows = rows.subtracting(IndexSet(foldedRows))
            table.selectRowIndexes(rows, byExtendingSelection: false)
            if scrollToFirst, let first = rows.first { table.scrollRowToVisible(first) }
        case .tiles, .cards, .list:
            let rows = rows.subtracting(IndexSet(foldedRows))
            let paths = Set(rows.map(gridPath))
            tiles.selectionIndexPaths = paths
            if scrollToFirst, let first = rows.first {
                // Krenaktron fork: List fills column by column and scrolls sideways: the edge to bring in is a vertical one
                tiles.scrollToItems(at: [gridPath(first)], scrollPosition: tileLayout.scrollDirection == .horizontal ? .nearestVerticalEdge : .nearestHorizontalEdge)
            }
        }
    }

    /// For ColumnsTest.swift.
    func selectNamesForTest(_ names: [String]) {
        selectRows(IndexSet(names.compactMap { folder?.rowOf(name: $0).map(Int.init) }), scrollToFirst: false)
        selectionChanged()
        pickColumn()
    }

    // MARK: the command bar's selection buttons (Windows issue 403)

    func selectAllItems() {
        selectRows(IndexSet(integersIn: 0..<Int(folder?.count() ?? 0)), scrollToFirst: false)
        selectionChanged()
    }

    func selectNoItems() {
        selectRows([], scrollToFirst: false)
        selectionChanged()
    }

    func invertSelection() {
        let all = IndexSet(integersIn: 0..<Int(folder?.count() ?? 0))
        selectRows(all.subtracting(selectedRows), scrollToFirst: false)
        selectionChanged()
    }

    private func reloadItems() {
        // Krenaktron fork: a name being edited is never cut by a reload: it waits for the edit to end
        if editingName {
            reloadAfterRename = true
            return
        }
        selecting = true
        defer { selecting = false }
        Self.volumeUsedCache.removeAll()
        computeGroups()
        listWidths = nil
        switch viewMode {
        case .details, .columns: table.reloadData()
        case .tiles, .cards, .list:
            OpLog.gridDid = "listed again (\(displayedFolder?.count() ?? 0) items, scrolled \(Int(scrollY)))"
            tiles.reloadData()
        }
    }

    /// A newly opened folder starts at its first item.
    private func scrollToTop() {
        switch viewMode {
        case .details, .columns:
            scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
            scroll.reflectScrolledClipView(scroll.contentView)
        case .tiles, .cards, .list:
            tiles.layoutSubtreeIfNeeded()
            tileScroll.contentView.scroll(to: .zero)
            tileScroll.reflectScrolledClipView(tileScroll.contentView)
        }
    }

    private var isFocused: Bool {
        let r = table.window?.firstResponder
        return r === table || r === tiles
    }

    // MARK: Settings

    /// The Settings page fills the card; the command bar, the list and the status line go.
    /// A page (Settings, Home, Disk usage) fills the card: the preview pane, its handle and the
    /// shelf go at once, not at the next layout (issue 439: the preview pane's text and edge
    /// showed through Settings).
    private func hideSidePanes() {
        [previewPane, previewHandle, shelfPane].forEach { $0.isHidden = true }
        card.needsLayout = true
    }

    /// Everything the file browser shows, hidden while a full-card page (Settings, Home, Disk usage) is up.
    private func hideBrowserViews() {
        ([commandBar, header, scroll, tileScroll, status, message, privacyButton] as [NSView]
            + millerLeft + [millerNext, millerDivider] + millerHandles).forEach { $0.isHidden = true }
    }

    func showSettings(page: SettingsPage? = nil) {
        setLoadingHold(false)
        selectFirstIn = nil
        renaming = nil
        reloadAfterRename = false
        displayedFolder = nil
        url = nil
        homeView?.isHidden = true
        diskView?.isHidden = true
        downloadsView?.isHidden = true
        let v = settingsView ?? SettingsView()
        if settingsView == nil {
            settingsView = v
            card.addSubview(v)
        }
        v.frame = card.bounds
        v.isHidden = false
        if let page { v.show(page) }
        hideBrowserViews()
        hideSidePanes()
        selectionChanged()
    }

    /// The Home page fills the card, as Settings does.
    func showHome() {
        setLoadingHold(false)
        selectFirstIn = nil
        displayedFolder = nil
        url = nil
        archive = nil
        settingsView?.isHidden = true
        diskView?.isHidden = true
        downloadsView?.isHidden = true
        let v = homeView ?? HomeView()
        if homeView == nil {
            homeView = v
            v.onOpenFolder = { [weak self] url in self?.onOpenFolder?(url) }
            v.scroll.onSwipe = onSwipe
            v.scroll.canSwipe = canSwipe
            card.addSubview(v)
        }
        v.frame = card.bounds
        v.isHidden = false
        hideBrowserViews()
        hideSidePanes()
        selectionChanged()
    }

    func reloadHome() { homeView?.reload() }

    /// HyperDownload's page fills the card, as Settings does.
    func showDownloads() {
        setLoadingHold(false)
        selectFirstIn = nil
        displayedFolder = nil
        url = nil
        archive = nil
        settingsView?.isHidden = true
        homeView?.isHidden = true
        diskView?.isHidden = true
        let v = downloadsView ?? DownloadsPageView()
        if downloadsView == nil {
            downloadsView = v
            card.addSubview(v)
        }
        v.frame = card.bounds
        v.isHidden = false
        v.start()
        hideBrowserViews()
        hideSidePanes()
        selectionChanged()
    }

    /// The disk usage page for `root` fills the card; returns the walk (the tab keeps it).
    func showDiskUsage(_ root: URL, scan: DiskScan?, onRescan: @escaping (DiskScan) -> Void) -> DiskScan {
        setLoadingHold(false)
        selectFirstIn = nil
        displayedFolder = nil
        url = nil
        archive = nil
        settingsView?.isHidden = true
        homeView?.isHidden = true
        downloadsView?.isHidden = true
        let v = diskView ?? DiskUsageView()
        if diskView == nil {
            diskView = v
            v.onShowInFolder = { [weak self] u in self?.onShowInFolder?(u) }
            v.onOpenInNewTab = { [weak self] u in self?.onOpenInNewTab?(u) }
            card.addSubview(v)
        }
        v.onRescan = onRescan
        v.frame = card.bounds
        v.isHidden = false
        hideBrowserViews()
        hideSidePanes()
        selectionChanged()
        return v.show(root, scan: scan)
    }

    /// Opens an item's folder with it selected.
    var onShowInFolder: ((URL) -> Void)?
    /// The disk usage page for a folder.
    var onDiskUsage: ((URL) -> Void)?

    private func hideSettings() {
        let pages = [settingsView as NSView?, homeView as NSView?, diskView as NSView?, downloadsView as NSView?].compactMap { $0 }.filter { !$0.isHidden }
        guard !pages.isEmpty else { return }
        pages.forEach { $0.isHidden = true }
        commandBar.isHidden = false
        status.isHidden = false
        applyViewMode()
        card.needsLayout = true
    }

    /// A setting changed (`key` as in AppSettings).
    func apply(settingKey key: String) {
        switch key {
        case "sortKey", "descending":
            sort(by: AppSettings.sortKey, ascending: !AppSettings.descending)
        case "foldersFirst":
            foldersFirst = AppSettings.foldersFirst
            rearrange()
        case "showHidden":
            showHidden = AppSettings.showHidden
        case "packageExtensions":
            if folder != nil { reloadItems() }
            for column in millerLeft + [millerNext] { column.documentView?.needsDisplay = true }
        case "hoverDetails", "alternatingRows", "autoFolderSizes", "folderSizesAtDriveTop", "folderSizesOnNetwork":
            if folder != nil { reloadItems() }
            placeListLens(animated: false)
        case "tileNameLines", "videoBadge", "folderItemCount":
            tileSizeChanged()
        case "toolbarCommands":
            commandBar.reloadCustom()
        case "showSystemFiles":
            setShowSystemFiles(show: AppSettings.showSystemFiles)
            rearrange()
        case "viewMode":
            if settingsView?.isHidden ?? true {
                setViewMode(AppSettings.defaultView)
            } else {
                viewMode = AppSettings.defaultView
            }
        case "showTagColors":
            // Krenaktron fork: Extras › Show Tag Colors
            tagsChanged()
        case "columns":
            rebuildColumns()
            if let url { loadColumnData(url) }
            applyColumnWidths()
            reloadItems()
        case "groupBy":
            groupBy = AppSettings.groupBy
            rearrange()
            rememberLayout()
        case "showScrollBars":
            applyScrollBars()
        case "previewDetails":
            previewPane.needsLayout = true
        case "previewAutoplay":
            previewPane.autoplayChanged()
        case "showCommandBar", "showStatusBar", "previewPosition", "toolbarHidden", "toolbarAdded", "commandBarRows", "commandBarRowHeight", "commandBarOverflow":
            commandBar.needsLayout = true
            card.needsLayout = true
        case "listBackground", "listImage", "listImageVisibility":
            card.applyBackground()
        case "compactItems":
            table.rowHeight = Metrics.rowHeight
            tileSizeChanged()
            reloadItems()
        case "fontFamily", "textPercent":
            table.rowHeight = Metrics.rowHeight
            reloadItems()
            card.needsLayout = true
        case "dateStyle", "decimalSizes":
            applyColumnWidths()
            if folder != nil { reloadItems() }
        default:
            // formats, thumbnails and colours: what is on screen is drawn again
            if folder != nil { reloadItems() }
        }
    }

    // MARK: showing a folder

    func show(_ folder: Folder, at url: URL, selecting names: [String], scrollTo y: CGFloat? = nil, archive: ArchiveView? = nil) {
        // Krenaktron fork: the same folder shown again (a refresh, a change seen on the disk) while a name is being edited
        // waits for the edit to end, then the folder is read again (fresh, not this older copy)
        if self.url == url, editingName {
            reloadAfterRename = true
            return
        }
        setLoadingHold(false)
        let same = self.url == url
        // another folder: a rename left open here is over (its cell is reset when reused)
        if !same {
            renaming = nil
            reloadAfterRename = false
            pickedColumn = nil
        }
        displayedFolder = folder
        self.url = url
        self.archive = archive
        // Krenaktron fork: Recents opens with the last opened first; the order used before comes back after it
        let recents = SmartFolder.isRecents(url)
        if recents, !same {
            sortBeforeRecents = (sortKey, ascending)
            sortKey = .opened
            ascending = false
        } else if !recents, sortKey == .opened {
            (sortKey, ascending) = sortBeforeRecents ?? (AppSettings.sortKey, !AppSettings.descending)
        }
        if isGathered != columnsGathered || isCloudFolder != columnsCloud || recents != columnsRecents { rebuildColumns() }
        arrange(folder)
        hideSettings()
        loadColumnData(url)
        message.isHidden = true
        if card.subviews.contains(privacyButton) { privacyButton.isHidden = true }
        header.sortKey = sortKey
        header.ascending = ascending
        if !same { ThumbnailCache.shared.forget(under: url.path) }
        applyColumnWidths()
        reloadItems()
        // the table takes its new height now, not at the next layout: a list that got shorter
        // later would keep the old distance from its bottom, rows far below an empty view
        // (an archive opened from far down a long folder showed nothing)
        if viewMode == .details || viewMode == .columns { table.tile() }
        adaptLayout(for: url)
        updateMillerColumns()
        if !same { refreshGit() }
        var rows = IndexSet(names.compactMap { folder.rowOf(name: $0).map(Int.init) })
        if let target = selectFirstIn, target.standardizedFileURL.path == url.standardizedFileURL.path || !same {
            selectFirstIn = nil
            if rows.isEmpty, target.standardizedFileURL.path == url.standardizedFileURL.path, viewMode == .columns, let first = (0..<Int(folder.count())).first(where: { !foldedRows.contains($0) }) {
                rows = [first]
            }
        }
        selectRows(rows, scrollToFirst: y == nil)
        if let y {
            // the place it was at, kept within the list as it is now: a list that got shorter, or a
            // place taken mid-bounce, must not leave empty space above the first row
            let clip = (viewMode == .details ? scroll : tileScroll).contentView
            clip.superview?.layoutSubtreeIfNeeded()
            let place = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin
            clip.scroll(to: place)
            (viewMode == .details ? scroll : tileScroll).reflectScrolledClipView(clip)
        } else if rows.isEmpty && !same {
            scrollToTop()
        }
        selectionChanged()
    }

    /// Under the message when the folder couldn't be read for want of permission.
    private lazy var privacyButton: NSButton = {
        let b = ClosureButton(title: String(localized: "Open Privacy Settings")) { TrashBin.openPrivacySettings() }
        b.bezelStyle = .push
        b.isHidden = true
        // The transparent file scroll views still hit-test, so the button must sit above them.
        card.addSubview(b, positioned: .above, relativeTo: nil)
        return b
    }()

    private func layoutPrivacyButton() {
        guard !privacyButton.isHidden else { return }
        privacyButton.sizeToFit()
        privacyButton.frame.origin = NSPoint(x: message.frame.midX - privacyButton.frame.width / 2, y: message.frame.maxY + 8)
    }

    /// Keep drawing the old rows, but stop exposing their model to commands immediately.
    func holdWhileLoading() {
        guard !card.blocksFileInteraction else { return }
        setLoadingHold(true)
        url = nil
        archive = nil
        endRename(commit: false)
        cancelClickRename()
        updateCommands()
        refreshQuickLook()
        updatePreview()
    }

    private func setLoadingHold(_ held: Bool) {
        card.blocksFileInteraction = held
        card.alphaValue = held ? 0.7 : 1
    }

    func showLoading() {
        setLoadingHold(false)
        // Preserve selectFirstIn for the requested folder once its contents arrive.
        renaming = nil
        reloadAfterRename = false
        displayedFolder = nil
        archive = nil
        self.url = nil
        hideSettings()
        reloadItems()
        (millerLeft + [millerNext]).forEach { $0.show(nil, showHidden: showHidden) }
        if card.subviews.contains(privacyButton) { privacyButton.isHidden = true }
        status.performance = ""
        message.stringValue = String(localized: "Loading…")
        message.isHidden = false
        card.needsLayout = true
        selectionChanged()
    }

    func show(error text: String, at url: URL, needsAccess: Bool) {
        setLoadingHold(false)
        selectFirstIn = nil
        defer {
            privacyButton.isHidden = !needsAccess
            layoutPrivacyButton()
        }
        displayedFolder = nil
        archive = nil
        self.url = url
        hideSettings()
        reloadItems()
        (millerLeft + [millerNext]).forEach { $0.show(nil, showHidden: showHidden) }
        message.stringValue = text
        message.isHidden = false
        selectionChanged()
    }

    var scrollY: CGFloat { (viewMode == .details ? scroll : tileScroll).contentView.bounds.origin.y }

    func focus() { table.window?.makeFirstResponder(viewMode.isGrid ? tiles : table) }

    private func rearrange() {
        guard let folder else { return }
        // by item, not name: two search results can share a name (#1975)
        let keep = folder.itemsAt(rows: selectedRows.map { UInt32($0) })
        arrange(folder)
        reloadItems()
        let rows = IndexSet(folder.rowsOfItems(items: keep).map(Int.init))
        selectRows(rows, scrollToFirst: true)
        selectionChanged()
    }

    func sort(by col: ListColumn, ascending asc: Bool? = nil) {
        if let asc {
            sortKey = col
            ascending = asc
        } else if col == sortKey {
            ascending.toggle()
        } else {
            sortKey = col
            ascending = col.startsAscending
        }
        header.sortKey = sortKey
        header.ascending = ascending
        rearrange()
        rememberLayout()
    }

    /// Group by, from the Sort button or the folder's menu (ctx_menu.rs `group_items`): this
    /// folder's own when each folder keeps its layout, every folder's otherwise.
    func group(by g: AppSettings.GroupBy) {
        if AppSettings.syncLayout {
            AppSettings.groupBy = g
        } else {
            groupBy = g
        }
        rearrange()
        rememberLayout()
    }

    var selectedNames: [String] {
        guard let folder else { return [] }
        return selectedRows.compactMap { folder.item(row: UInt32($0))?.name }
    }

    /// Krenaktron fork: the item of a row, a folder or not as the list says it: without that Foundation looks at the disk, which on a
    /// network share held the window for each item (2026-12-20).
    static func itemURL(_ folder: Folder, _ row: Int) -> URL? {
        guard let path = folder.childPath(row: UInt32(row)), let item = folder.item(row: UInt32(row)) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: item.isDir && !item.link)
    }

    var selectedURLs: [URL] {
        guard let folder else { return [] }
        return selectedRows.compactMap { Self.itemURL(folder, $0) }
    }

    /// Puts the lens under the one selected row, or hides it.
    private func placeListLens(animated: Bool) {
        let rows = viewMode == .details ? table.selectedRowIndexes : []
        // with alternating row colours the clear lens is lost among the stripes: the row draws its
        // own selection (fill and pill) instead, as it does off glass (issue 1526)
        let lensRow = rows.count == 1 && AppSettings.isGlass && !AppSettings.alternatingRows ? rows.first! : -1
        table.enumerateAvailableRowViews { view, row in (view as? FileRowView)?.onLens = row == lensRow }
        guard lensRow >= 0, lensRow < table.numberOfRows else {
            listLens.isHidden = true
            return
        }
        var r = table.rect(ofRow: lensRow)
        if groupTitles[lensRow] != nil {
            r.origin.y += GroupMetrics.header
            r.size.height -= GroupMetrics.header
        }
        let box = NSRect(x: 6, y: r.minY, width: table.bounds.width - 6 - (6 + geometry.gutter), height: r.height)
        listLens.move(to: box, animated: animated && !table.inLiveResize)
    }

    private func selectionChanged() {
        cancelClickRename()
        // the arrows (or a plain click) move the anchor of the next ⇧-click
        if selectedRows.count == 1, !NSEvent.modifierFlags.contains(.shift) { clickAnchor = selectedRows.first }
        // Details and the active column share the same table and name cells.
        if AppSettings.selectionBoxes, !viewMode.isGrid {
            let sel = table.selectedRowIndexes
            table.enumerateAvailableRowViews { _, row in
                (self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? NameCellView)?.checked = sel.contains(row)
            }
        }
        placeListLens(animated: true)
        updateMillerNext()
        updateStatus()
        watchPickedFolders()
        updateCommands()
        refreshQuickLook()
        updatePreview()
        onChange?()
    }

    private func updateStatus() {
        guard let folder else {
            status.count = ""
            status.selection = ""
            return
        }
        let n = isFolded ? groupCounts.values.reduce(0, +) : Int(folder.count())
        status.count = n == 1 ? String(localized: "1 item") : String(localized: "\(n) items")
        let rows = selectedRows
        guard !rows.isEmpty else {
            status.selection = ""
            return
        }
        var text = rows.count == 1 ? String(localized: "1 item selected") : String(localized: "\(rows.count) items selected")
        let files = rows.compactMap { folder.item(row: UInt32($0)) }.filter { !$0.isDir }
        if !files.isEmpty { text += "  " + formatSize(bytes: files.reduce(0) { $0 + $1.size }) }
        status.selection = text
    }

    func updateCommands() {
        let any = !selectedRows.isEmpty && folder != nil
        // an archive is read only here: what is in it can be opened, copied and extracted
        let writable = folder != nil && (archive == nil || archiveEditable)
        let here = writable && !isGathered
        commandBar.cut.isEnabled = any && writable
        commandBar.copy.isEnabled = any
        commandBar.rename.isEnabled = selectedRows.count == 1 && writable
        commandBar.share.isEnabled = any && writable
        commandBar.delete.isEnabled = any && writable
        commandBar.paste.isEnabled = archive != nil ? archiveEditable && Clipboard.hasFiles : here && Self.canPaste
        let inTrash = TrashBin.contains(url) && archive == nil
        commandBar.trashMode = inTrash
        commandBar.new.isEnabled = inTrash ? (folder?.count() ?? 0) > 0 : here
        commandBar.share.isEnabled = any && writable && !inTrash
        commandBar.properties.isEnabled = writable
        commandBar.copyPath.isEnabled = any
        commandBar.tags.isEnabled = any && archive == nil
        commandBar.gather.isEnabled = any && writable && archive == nil && !inTrash
        commandBar.bulkRename.isEnabled = selectedRows.count > 1 && writable && archive == nil
        commandBar.compress.isEnabled = any && writable && archive == nil && !inTrash
        commandBar.scripts.isEnabled = !pageShown && archive == nil && !inTrash
        let sel = selectedURLs
        commandBar.extract.isEnabled = any && archive == nil && !inTrash && !sel.isEmpty && sel.allSatisfy { isArchive(path: $0.path) }
        // Krenaktron fork: dimmed unless a folder picked has something to take out (no message box)
        updateUngroup(sel, possible: any && writable && archive == nil && !inTrash)
        commandBar.compress.toolTip = ArchiveKinds.format(AppSettings.quickCompress).map { String(localized: "Compress to \($0.title)") } ?? String(localized: "Compress")
        commandBar.preview.isEnabled = !pageShown
        commandBar.preview.isOn = previewShown
        let um = FileUndo.shared.manager
        commandBar.undo.isEnabled = um.canUndo
        commandBar.undo.toolTip = um.canUndo ? um.undoMenuItemTitle : String(localized: "Undo")
        commandBar.redo.isEnabled = um.canRedo
        commandBar.redo.toolTip = um.canRedo ? um.redoMenuItemTitle : String(localized: "Redo")
        let rows = Int(folder?.count() ?? 0)
        commandBar.selectAll.isEnabled = !pageShown && rows > 0 && selectedRows.count < rows
        commandBar.selectNone.isEnabled = !pageShown && !selectedRows.isEmpty
        commandBar.invertSelection.isEnabled = !pageShown && rows > 0
        commandBar.extensions.isOn = AppSettings.showExtensions
        commandBar.dualPane.isOn = isDualPane?() ?? false
        commandBar.shelf.isOn = shelfShown
        commandBar.view.icon = viewMode == .details ? "list" : "layout-grid"
        commandBar.showsGroups = groupsApply && !pageShown && !groupCounts.isEmpty
        let folded = allGroupsFolded
        commandBar.groups.icon = folded ? "chevrons-up-down" : "chevrons-down-up"
        commandBar.groups.toolTip = folded ? String(localized: "Expand all groups") : String(localized: "Collapse all groups")
    }

    // MARK: command bar

    private func wireCommandBar() {
        let b = commandBar
        b.reloadCustom()
        b.onCustom = { [weak self] i in self?.runQuickCommand(i) }
        b.newFolder.action = { [weak self] _ in self?.newFolder() }
        b.terminal.action = { [weak self] _ in if let u = self?.url { MenuActions.openInTerminal(u) } }
        b.hiddenItems.action = { _ in AppSettings.showHidden.toggle() }
        b.refresh.action = { [weak self] _ in self?.onRefresh?() }
        b.undo.action = { _ in FileUndo.shared.manager.undo() }
        b.redo.action = { _ in FileUndo.shared.manager.redo() }
        b.selectAll.action = { [weak self] _ in self?.selectAllItems() }
        b.selectNone.action = { [weak self] _ in self?.selectNoItems() }
        b.invertSelection.action = { [weak self] _ in self?.invertSelection() }
        b.extensions.action = { _ in AppSettings.showExtensions.toggle() }
        b.dualPane.action = { [weak self] _ in self?.onToggleDualPane?() }
        b.shelf.action = { [weak self] _ in self?.shelfShown.toggle() }
        b.groups.action = { [weak self] _ in self?.toggleAllGroups() }
        b.new.action = { [weak self] btn in
            if self?.commandBar.trashMode == true { return self?.emptyTrash() ?? () }
            let m = NSMenu()
            m.addItem(withTitle: String(localized: "Folder"), action: #selector(BrowserWindowController.newFolder(_:)), keyEquivalent: "")
            m.items.first?.image = Icons.menu("folder")
            btn.pop(m)
            _ = self
        }
        b.cut.action = { [weak self] _ in self?.cutItems() }
        b.copy.action = { [weak self] _ in self?.copyItems() }
        b.paste.action = { [weak self] _ in self?.pasteItems() }
        b.rename.action = { [weak self] _ in self?.beginRename() }
        // Krenaktron fork: the full path(s) with the name; tags several at once; a new folder with the selection; bulk rename
        b.copyPath.action = { [weak self] _ in
            guard let self, !self.selectedURLs.isEmpty else { return }
            MenuActions.copyPaths(self.selectedURLs)
        }
        b.tags.action = { [weak self] btn in
            guard let self, !self.selectedURLs.isEmpty else { return }
            TagsFlyout.show(from: btn, urls: self.selectedURLs)
        }
        b.gather.action = { [weak self] _ in self?.gatherIntoFolder() }
        b.bulkRename.action = { [weak self] _ in self?.bulkRename() }
        // a click makes the quick format at once (Settings › Files); Option-click or a right click lists them all
        b.compress.action = { [weak self] btn in
            guard let self else { return }
            let urls = self.selectedURLs
            guard !urls.isEmpty else { return }
            if !(NSApp.currentEvent?.modifierFlags.contains(.option) ?? false), let quick = ArchiveKinds.format(AppSettings.quickCompress) {
                self.compressNow(urls, quick.format)
            } else {
                self.compressMenu(urls, from: btn)
            }
        }
        b.scripts.action = { [weak self] btn in
            guard let self else { return }
            let m = MenuBuilder()
            self.scriptsMenu(m)
            btn.pop(m.menu)
        }
        b.extract.action = { [weak self] btn in
            guard let self else { return }
            let urls = self.selectedURLs
            guard !urls.isEmpty, urls.allSatisfy({ isArchive(path: $0.path) }) else { return }
            let m = MenuBuilder()
            self.extractMenu(urls, m)
            btn.pop(m.menu)
        }
        b.ungroup.action = { [weak self] _ in self?.ungroupFolders() }
        b.compress.rightAction = { [weak self] btn in
            guard let self, !self.selectedURLs.isEmpty else { return }
            self.compressMenu(self.selectedURLs, from: btn)
        }
        b.preview.action = { [weak self] _ in self?.togglePreviewPane(nil) }
        b.properties.action = { [weak self] _ in self?.showProperties() }
        b.delete.action = { [weak self] _ in self?.trashSelected() }
        b.share.action = { [weak self] btn in
            guard let self else { return }
            NSSharingServicePicker(items: self.selectedURLs).show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
        }
        b.sort.action = { [weak self] btn in
            guard let self else { return }
            let m = NSMenu()
            for col in ListColumn.allCases.filter({ $0.sortable && ($0 != .opened || SmartFolder.isRecents(self.url)) }) {
                let i = NSMenuItem(title: col.title, action: #selector(self.sortMenu(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = col.rawValue
                i.state = col == self.sortKey ? .on : .off
                m.addItem(i)
            }
            m.addItem(.separator())
            for (title, asc) in [(String(localized: "Ascending"), true), (String(localized: "Descending"), false)] {
                let i = NSMenuItem(title: title, action: #selector(self.sortDirection(_:)), keyEquivalent: "")
                i.target = self
                i.tag = asc ? 1 : 0
                i.state = self.ascending == asc ? .on : .off
                m.addItem(i)
            }
            m.addItem(.separator())
            let g = NSMenuItem(title: String(localized: "Group by"), action: nil, keyEquivalent: "")
            g.image = Icons.menu("list-tree")
            g.submenu = self.groupMenu().menu
            m.addItem(g)
            btn.pop(m)
        }
        b.view.action = { [weak self] btn in
            guard let self else { return }
            LayoutFlyout.show(from: btn, list: self)
        }
    }

    /// None, Type, Date modified, Size, Name; the current one is checked.
    func groupMenu() -> MenuBuilder {
        let m = MenuBuilder()
        for g in AppSettings.GroupBy.allCases {
            m.add(g == .none ? String(localized: "No grouping") : g.title, checked: g == groupBy) { [weak self] in self?.group(by: g) }
            if g == .none { m.separator() }
        }
        return m
    }

    @objc private func sortMenu(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let col = ListColumn(rawValue: raw) { sort(by: col, ascending: col == sortKey ? ascending : col.startsAscending) }
    }

    @objc private func sortDirection(_ sender: NSMenuItem) { sort(by: sortKey, ascending: sender.tag == 1) }

    // MARK: file operations

    func cutItems() {
        Clipboard.put(selectedURLs, cut: true)
        updateCommands()
    }

    func copyItems() {
        if let archive {
            return extractSelected(from: archive) { urls in Clipboard.put(urls, cut: false) }
        }
        Clipboard.put(selectedURLs, cut: false)
        updateCommands()
    }

    /// Krenaktron fork: a row's path inside what is shown in place of an archive; what a search found is each in a folder of its own.
    func innerPath(_ row: Int) -> String? {
        guard let archive, let folder, let item = folder.item(row: UInt32(row)) else { return nil }
        guard isGathered, let path = folder.childPath(row: UInt32(row)) else { return archive.place.child(item.name) }
        return String(path.dropFirst(archive.place.archive.path.count + 1))
    }

    /// The paths inside the archive of the selected rows.
    private func selectedInner(_ archive: ArchiveView) -> [String] {
        guard let folder else { return [] }
        return selectedRows.compactMap { innerPath($0) }
    }

    /// Writes the selected members of the archive into a scratch folder, then hands their
    /// new files to `done` (to open, preview or copy them).
    /// `preview`: a copy the user did not ask for (Quick Look), which stops at a size limit.
    private func extractSelected(from archive: ArchiveView, preview: Bool = false, done: @escaping ([URL]) -> Void) {
        let inner = selectedInner(archive)
        guard !inner.isEmpty else { return }
        let a = archive.archive
        runArchive(copying: true) {
            let dest = ArchiveStore.scratchFolder()
            _ = try preview ? a.extractForPreview(innerPaths: inner, dest: dest.path) : a.extract(innerPaths: inner, dest: dest.path)
            return inner.map { dest.appendingPathComponent($0) }
        } done: { done($0) }
    }

    /// Extracts the selected members (or, with none selected, the whole archive) into `dest`
    /// and opens that folder.
    func extractArchive(_ archive: ArchiveView, to dest: URL, onlySelected: Bool) {
        let inner = onlySelected ? selectedInner(archive) : []
        let a = archive.archive
        if archive.place.isPhone {
            // into the folder chosen itself, not with the phone's own folders around it; a name taken there is asked about
            return runArchive(copying: true) {
                let scratch = ArchiveStore.scratchFolder()
                _ = try a.extract(innerPaths: inner, dest: scratch.path)
                return scratch
            } done: { [weak self] scratch in
                Transfer(.copy, inner.map { scratch.appendingPathComponent($0) }, into: dest).start(window: self?.card.window) { _ in
                    try? FileManager.default.removeItem(at: scratch)
                    self?.onOpenFolder?(dest)
                }
            }
        }
        run { _ = try a.extract(innerPaths: inner, dest: dest.path) } done: { [weak self] in self?.onOpenFolder?(dest) }
    }

    /// "Extract here" for an archive file in a folder: as on Windows, into a new folder named
    /// after it unless everything in it is under one folder already.
    private func extractHere(_ file: URL) {
        let path = file.path, into = file.deletingLastPathComponent().path
        run {
            let target = smartExtractTarget(archive: path, into: into)
            let a = try Archive.open(path: path, password: nil)
            _ = try a.extractAll(dest: target[0])
            return target[1]
        } done: { [weak self] shown in self?.reloadSelecting([URL(fileURLWithPath: shown).lastPathComponent]) }
    }

    /// Asks where to extract, then extracts there.
    func chooseAndExtract(_ work: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Extract")
        guard let window = card.window else { return }
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { work(url) }
        }
    }

    /// Pastes here, or into `target` (a folder that was right-clicked).
    func pasteItems(into target: URL? = nil) {
        guard var dest = target ?? workURL else { return }
        if archive != nil {
            // into the archive: a copy of the files on the clipboard (a cut stays where it is)
            let pb = NSPasteboard.general
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] { addToArchive(urls) }
            return
        }
        guard let (urls, move) = Clipboard.take() else { return pasteAsFile(into: dest) }
        // Krenaktron fork: a folder copied and pasted while still selected is copied beside itself, not into itself
        if target == nil, let url, dest != url, urls.contains(where: { $0.standardizedFileURL == dest.standardizedFileURL }) { dest = url }
        transfer(urls, into: dest, kind: move ? .move : .copy, selectHere: target == nil || target == self.url)
    }

    /// Text or a picture on the clipboard (no files): a new file with it, "Pasted text.txt"
    /// or "Pasted picture.png", as on Windows; it is selected for renaming.
    func pasteAsFile(into dest: URL) {
        let pb = NSPasteboard.general
        var data: Data?
        var name = "", ext = ""
        if let image = NSImage(pasteboard: pb), pb.availableType(from: [.png, .tiff]) != nil,
            let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        {
            data = png
            name = String(localized: "Pasted picture")
            ext = "png"
        } else if let text = pb.string(forType: .string), HyperDownload.isLink(text), HyperDownload.isInstalled {
            // a link and no files: HyperDownload offers to download it here
            return HyperDownload.offerPastedLink(text.trimmingCharacters(in: .whitespacesAndNewlines), into: dest)
        } else if let text = pb.string(forType: .string), !text.isEmpty {
            data = Data(text.utf8)
            name = String(localized: "Pasted text")
            ext = "txt"
        }
        guard let data else { return }
        let from = url
        run { [name, ext] in
            let target = FileOps.unique(name, ext: ext, in: dest)
            try data.write(to: target, options: .withoutOverwriting)
            return target
        } done: { [weak self] made in
            FileUndo.shared.record(.trash([made]), title: String(localized: "Paste"))
            self?.made([made.lastPathComponent], in: dest, from: from, rename: true)
        }
    }

    /// Something to paste: files, or text or a picture to make a file of.
    static var canPaste: Bool {
        let pb = NSPasteboard.general
        return Clipboard.hasFiles || pb.availableType(from: [.string, .png, .tiff]) != nil
    }

    /// File › Duplicate (⌘D): a copy of each selected item beside it, "name - Copy".
    func duplicateSelected() {
        guard let url, archive == nil, !selectedURLs.isEmpty else { return }
        transfer(selectedURLs, into: url, kind: .copy, selectHere: true)
    }

    /// Copies or moves `urls` into `dest` with progress, conflicts asked, undo recorded.
    func transfer(_ urls: [URL], into dest: URL, kind: Transfer.Kind, selectHere: Bool) {
        let from = url
        Transfer(kind, urls, into: dest).start(window: card.window) { [weak self] made in
            if selectHere { self?.made(made.map(\.lastPathComponent), in: dest, from: from) }
        }
    }

    func newFolder(in given: URL? = nil) {
        guard let url = given ?? workURL else { return }
        if let archive, archive.place.isPhone {
            guard archiveEditable else { return }
            let (a, inner) = (archive.archive, archive.place.inner)
            let name = String(localized: "New folder")
            return runArchive { try a.makeFolder(innerDir: inner, name: name) } done: { [weak self] made in self?.reloadSelecting([made], rename: true) }
        }
        let from = self.url
        run { try FileOps.newFolder(in: url) } done: { [weak self] made in
            FileUndo.shared.record(.discard([made]), title: String(localized: "New Folder"))
            if given != nil, given != from { self?.onColumnMade?(url, [made.lastPathComponent], true) } else { self?.made([made.lastPathComponent], in: url, from: from, rename: true) }
        }
    }

    func trashSelected() {
        if archive != nil { return deleteFromArchive() }
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        // in the Trash, "delete" is for good, asked first
        if TrashBin.contains(url) { return deleteImmediately(urls) }
        if AppSettings.confirmDelete == .always, !Self.confirmTrash(urls) { return }
        // the row after the last one goes away keeps the cursor near where it was
        let next = (selectedRows.last ?? 0) + 1
        let after = folder.flatMap { f in next < Int(f.count()) ? f.item(row: UInt32(next))?.name : nil }
        run { try FileOps.trashKeepingNoTrash(urls) } done: { [weak self] r in
            if !r.moved.isEmpty { FileUndo.shared.record(.moves(r.moved), title: String(localized: "Move to Trash")) }
            self?.reloadSelecting(after.map { [$0] } ?? [])
            // on a volume without a Trash (an SMB share): offered for deleting for good, as Finder does
            if !r.noTrash.isEmpty { self?.offerDeleteForGood(r.noTrash) }
        }
    }

    /// Runs `work` off the main thread; errors are shown, the result goes to `done`.
    func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T, done: @escaping (T) -> Void) {
        Task.detached(priority: .userInitiated) {
            let result = Result { try work() }
            await MainActor.run { [weak self] in
                switch result {
                case .success(let v): done(v)
                case .failure(let e): self?.onError?(e.localizedDescription)
                }
            }
        }
    }

    /// Asks the window to list the folder again, then selects `names` (and renames the first).
    var onReload: (([String], Bool) -> Void)?

    private func reloadSelecting(_ names: [String], rename: Bool = false) { onReload?(names, rename) }

    /// The Layout flyout's tile size changed: the grid's cells follow.
    /// Bigger or smaller icons (⌘+ / ⌘−, a pinch, ⌘ with the wheel; folder_view.rs `zoom`):
    /// another layout grows into Tiles at their smallest, Tiles step through their sizes,
    /// and the smallest Tiles shrink back into Details.
    func zoom(_ delta: Int) {
        guard !pageShown else { return }
        let size = TileMetrics.size
        if viewMode != .tiles {
            guard delta > 0 else { return }
            UserDefaults.standard.set(0, forKey: "tileSize")
            setViewMode(.tiles)
            return
        }
        if delta < 0 && size == 0 { return setViewMode(.details) }
        let n = min(max(size + delta, 0), TileMetrics.sizes.count - 1)
        guard n != size else { return }
        UserDefaults.standard.set(n, forKey: "tileSize")
        tileSizeChanged()
    }

    // MARK: Krenaktron fork: Windows selection (Settings › Files and folders › Selecting with the mouse)

    /// Where a ⇧-click's range starts: the last item clicked without ⇧, or reached with the
    /// arrows (Explorer's anchor).
    var clickAnchor: Int?

    /// Windows mode: ⇧-click selects from the anchor to `row` in place of the selection, ⌘⇧
    /// adds that range to it. False when the click is left to AppKit (Mac mode, or no ⇧).
    func windowsRangeClick(_ row: Int, mods: NSEvent.ModifierFlags) -> Bool {
        guard AppSettings.selectionMode == .windows, mods.contains(.shift), !mods.contains(.control), row >= 0 else { return false }
        let n = Int(folder?.count() ?? 0)
        guard row < n else { return false }
        let anchor = clickAnchor.flatMap { $0 < n ? $0 : nil } ?? selectedRows.first ?? row
        var rows = IndexSet(integersIn: min(anchor, row)...max(anchor, row))
        if mods.contains(.command) { rows.formUnion(selectedRows) }
        clickAnchor = anchor
        selectRows(rows, scrollToFirst: false)
        selectionChanged()
        return true
    }

    /// Settings › Select on hover: the row the pointer rested on is selected; with ⌘ held it
    /// joins the selection, with ⇧ the selection runs from the last one to it (Explorer's
    /// "point to select", Windows issue 101).
    func hoverSelect(_ row: Int) {
        guard !card.blocksFileInteraction, !foldedRows.contains(row), !selectedRows.contains(row) else { return }
        let mods = NSEvent.modifierFlags
        var rows = IndexSet(integer: row)
        if mods.contains(.shift), let anchor = hoverAnchor ?? selectedRows.first {
            rows = IndexSet(integersIn: min(anchor, row)...max(anchor, row))
        } else if mods.contains(.command) {
            rows = IndexSet(selectedRows).union(rows)
        }
        if !mods.contains(.shift) { hoverAnchor = row }
        selectRows(rows, scrollToFirst: false)
        selectionChanged()
    }

    /// A pinch on the trackpad zooms one step each time it has opened or closed far enough.
    func pinched(_ event: NSEvent) {
        if event.phase == .began { pinch = 0 }
        pinch += event.magnification
        if abs(pinch) >= 0.3 {
            zoom(pinch > 0 ? 1 : -1)
            pinch = 0
        }
    }

    /// ⌘ with the wheel zooms instead of scrolling; false: an ordinary scroll.
    func commandScrolled(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else { return false }
        // (with ⇧ held a mouse wheel turns into a sideways scroll)
        let dy = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        // Krenaktron fork: a wheel notch counts as one (it took three before); a trackpad's own
        // distance, without the glide after the fingers lift (that stepped again by itself)
        guard event.momentumPhase.isEmpty, dy != 0 else { return true }
        if event.phase == .began || (pinch != 0 && (pinch > 0) != (dy > 0)) { pinch = 0 }
        let s = AppSettings.wheelSensitivity - 1
        let precise = event.hasPreciseScrollingDeltas
        pinch += precise ? dy : (dy > 0 ? 1 : -1)
        if abs(pinch) >= (precise ? AppSettings.wheelThresholds[s] : CGFloat(AppSettings.wheelNotches[s])) {
            let step = pinch > 0 ? 1 : -1
            pinch = 0
            if AppSettings.wheelLayouts && !event.modifierFlags.contains(.shift) {
                stepLayout(-step)
            } else if AppSettings.wheelLayouts {
                if viewMode == .tiles { zoom(step) }
            } else {
                zoom(step)
            }
        }
        return true
    }

    /// The next (or previous) layout, in the order Windows steps through them.
    func stepLayout(_ delta: Int) {
        guard !pageShown else { return }
        let order: [ViewMode] = [.details, .list, .cards, .tiles, .columns]
        let i = order.firstIndex(of: viewMode) ?? 0
        let n = min(max(i + delta, 0), order.count - 1)
        if n != i { setViewMode(order[n]) }
    }

    func tileSizeChanged() {
        // the pictures are asked for again at the new size
        ThumbnailCache.shared.clear()
        applyViewMode()
        if viewMode == .tiles {
            OpLog.gridDid = "tile size"
            tiles.reloadData()
        }
    }

    /// Adds the selected items to the shelf, and shows it.
    func addToShelf() {
        guard archive == nil, ShelfStore.add(selectedURLs) > 0 || !selectedURLs.isEmpty else { return }
        shelfShown = true
    }

    /// Krenaktron fork: the selection moved into a new folder (named at once), next to the first
    /// item: in the folder shown, or in a search the first result's own folder.
    func gatherIntoFolder() {
        let urls = selectedURLs.filter(\.isFileURL)
        guard let first = urls.first else { return }
        let dir = isGathered ? first.deletingLastPathComponent() : (url ?? first.deletingLastPathComponent())
        run { try FileOps.newFolder(with: urls, in: dir) } done: { [weak self] made in
            let back = urls.map { (from: made.appendingPathComponent($0.lastPathComponent), to: $0) }
            FileUndo.shared.record(.group([.moves(back), .discard([made])]), title: String(localized: "New Folder with Selection"))
            if self?.isGathered == true {
                self?.onReveal?(made)
            } else {
                self?.reloadSelecting([made.lastPathComponent], rename: true)
            }
        }
    }

    /// Krenaktron fork: Ungroup folder. What each selected folder holds comes out into the folder
    /// it is in, as it is: its subfolders move whole, nothing is flattened. A name already there gets
    /// " 2" (nothing is replaced). The folder itself stays, empty, where it was (the owner: sending
    /// it to the Trash "killed the container"). All or nothing: if one item cannot move, everything
    /// is put back. ⌘Z puts everything back in it.
    /// Left alone: an empty folder (nothing to ungroup: it used to go to the Trash, so it seemed to
    /// vanish), and a link to a folder (its items live in the folder it points to, elsewhere: they
    /// were taken out of that one). The button and the menu item are dimmed for them (`ungroupable`).
    func ungroupFolders() {
        var folders: [URL] = []
        for u in selectedURLs where u.isFileURL {
            let v = try? u.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey, .isDirectoryKey, .isPackageKey])
            // a link (or alias) is left alone: its items live in the folder it points to
            if v?.isSymbolicLink != true, v?.isAliasFile != true, v?.isDirectory == true, v?.isPackage != true,
                !NSWorkspace.shared.isFilePackage(atPath: u.path) {
                folders.append(u)
            }
        }
        // a folder inside another one picked (search results) comes out whole with it
        folders = folders.filter { f in !folders.contains { $0 != f && f.path.hasPrefix($0.path + "/") } }
        guard !folders.isEmpty else { return }
        run { () throws -> (FileOp?, [String], [URL]) in
            let fm = FileManager.default
            var ops: [FileOp] = []
            var names: [String] = []
            var empty: [URL] = []
            var taken: [String: Set<String>] = [:]
            for f in folders {
                let dest = f.deletingLastPathComponent()
                let kids = try fm.contentsOfDirectory(atPath: f.path).filter { !Self.folderMeta.contains($0) }.sorted()
                if kids.isEmpty {
                    empty.append(f)
                    continue
                }
                // the folder stays (empty) where it is: only what it held comes out. A name already
                // there, the folder's own included, gets " 2": nothing is replaced.
                var used = taken[dest.path] ?? Set((try? fm.contentsOfDirectory(atPath: dest.path)) ?? [])
                var pairs: [(from: URL, to: URL)] = []
                for child in kids {
                    let name = Self.freeName(child, isDir: Self.isDir(f.appendingPathComponent(child)), taken: used)
                    used.insert(name)
                    pairs.append((from: f.appendingPathComponent(child), to: dest.appendingPathComponent(name)))
                    names.append(name)
                }
                taken[dest.path] = used
                ops.append(.moves(pairs))
            }
            OpLog.write("UNGROUP picked=\(folders.map(\.path)) empty=\(empty.map(\.path)) plan=\(ops.map(OpLog.describe))")
            guard !ops.isEmpty else { return (nil, [], empty) }
            return (try FileOp.group(ops).perform(), names, empty)
        } done: { [weak self] (result: (FileOp?, [String], [URL])) in
            // nothing done (empty folders, links): the button is dimmed for them, no message box
            guard let undo = result.0 else { return }
            FileUndo.shared.record(undo, title: String(localized: "Ungroup folder"))
            if self?.isGathered == true { self?.onRefresh?() } else { self?.reloadSelecting(result.1) }
        }
    }

    /// What Finder keeps in a folder for itself: it stays in the folder (and goes to the Trash with it).
    nonisolated private static let folderMeta = FileOp.folderMeta

    /// Krenaktron fork: whether Ungroup folder has something to do: every item picked is a real
    /// folder (not a link, not a package) and at least one holds something besides Finder's files.
    /// Reads only up to the first such item of each folder, so a huge folder costs nothing.
    nonisolated static func ungroupable(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, urls.count <= 5000 else { return false }
        var any = false
        for u in urls {
            let v = try? u.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey, .isDirectoryKey, .isPackageKey])
            guard v?.isSymbolicLink != true, v?.isAliasFile != true, v?.isDirectory == true, v?.isPackage != true else { return false }
            if !any, hasContent(u) { any = true }
        }
        return any
    }

    /// The last question about the Ungroup button: an older answer is dropped.
    private var ungroupAsk = 0

    /// The button follows the folders picked from a background thread: on a network share this very question held the window for
    /// 4 s at a click on a large folder (2026-12-20). Until the answer the button stays as it is.
    private func updateUngroup(_ picked: [URL], possible: Bool) {
        ungroupAsk += 1
        guard possible, let folder, selectedRows.allSatisfy({ folder.item(row: UInt32($0)).map { $0.isDir && !$0.link } ?? false }) else {
            commandBar.ungroup.isEnabled = false
            return
        }
        let ask = ungroupAsk
        Task.detached(priority: .userInitiated) {
            // a selection being dragged over or held down with the arrows asks once, at its end
            try? await Task.sleep(for: .milliseconds(60))
            guard await MainActor.run(body: { [weak self] in self?.ungroupAsk == ask }) else { return }
            let can = Self.ungroupable(picked)
            await MainActor.run { [weak self] in
                guard let self, self.ungroupAsk == ask else { return }
                self.commandBar.ungroup.isEnabled = can
            }
        }
    }

    /// For the menu, which cannot wait: on a share a folder is taken to hold something (an empty one is left as it is).
    private static func ungroupableNow(_ urls: [URL]) -> Bool {
        guard let first = urls.first else { return false }
        if Mounts.network(holding: first.path) != nil { return true }
        return ungroupable(urls)
    }

    nonisolated private static func hasContent(_ u: URL) -> Bool {
        if Mounts.network(holding: u.path) != nil { return folderItemCount(path: u.path) > 0 }
        guard let dir = opendir(u.path) else { return false }
        defer { closedir(dir) }
        while let e = readdir(dir) {
            let name = withUnsafeBytes(of: e.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(e.pointee.d_namlen)).map { $0 }, as: UTF8.self)
            }
            if name == "." || name == ".." || folderMeta.contains(name) { continue }
            return true
        }
        return false
    }

    /// Krenaktron fork: the folders picked are watched, so Ungroup folder lights up or dims when
    /// something goes into them or leaves them (from this app or another).
    private func watchPickedFolders() {
        // a share is not watched: opening the folder would hold the window, and changes made elsewhere are not told anyway
        let dirs = selectedRows.prefix(20).filter { folder?.item(row: UInt32($0))?.isDir == true }
        let picked = Set(dirs.compactMap { folder?.childPath(row: UInt32($0)) }.filter { Mounts.network(holding: $0) == nil }.map { URL(fileURLWithPath: $0, isDirectory: true) })
        for u in pickedWatchers.keys where !picked.contains(u) { pickedWatchers[u] = nil }
        for u in picked where pickedWatchers[u] == nil {
            pickedWatchers[u] = DirectoryWatcher(url: u) { [weak self] in self?.updateCommands() }
        }
    }

    nonisolated private static func isDir(_ u: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue
    }

    /// `name`, or "name 2.ext", "name 3.ext"… when it is taken.
    nonisolated private static func freeName(_ name: String, isDir: Bool, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let ns = name as NSString
        let ext = isDir ? "" : ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !taken.contains(candidate) { return candidate }
            n += 1
        }
    }

    /// Krenaktron fork: the Compress button. The archive goes next to the first item, named as
    /// the context menu's "Compress to …" names it.
    func compressNow(_ urls: [URL], _ format: ArchiveFormat) {
        let dest = FileOps.archiveName(for: urls, ext: archiveExtension(format: format))
        run { try compress(sources: urls.map(\.path), dest: dest.path, format: format) } done: { [weak self] in
            FileUndo.shared.record(.trash([dest]), title: String(localized: "Compress"))
            if self?.isGathered == true { self?.onReveal?(dest) } else { self?.reloadSelecting([dest.lastPathComponent]) }
        }
    }

    /// Krenaktron fork: the scripts folder's tree; a script runs in the folder shown (in a search,
    /// the first result's folder) with the selection.
    func scriptsMenu(_ b: MenuBuilder) {
        Scripts.fill(b, folder: url, selection: selectedURLs, run: { [weak self] s in self?.runScript(s) }, open: { [weak self] u in self?.onOpenFolder?(u) })
    }

    func runScript(_ script: URL) {
        let sel = selectedURLs.filter(\.isFileURL)
        let here = isGathered ? sel.first?.deletingLastPathComponent() : url
        run { try Scripts.run(script, folder: here, selection: sel) } done: { [weak self] o in
            Scripts.report(script, o, in: self?.table.window)
            self?.onRefresh?()
        }
    }

    func compressMenu(_ urls: [URL], from btn: IconButton) {
        let b = MenuBuilder()
        for kind in ArchiveKinds.offered {
            b.add(String(localized: "Compress to \(kind.title)"), "file-archive") { [weak self] in self?.compressNow(urls, kind.format) }
        }
        b.separator()
        b.add(String(localized: "Create archive…"), "archive") { [weak self] in self?.createArchive(urls) }
        btn.pop(b.menu)
    }

    /// Bulk rename for the selected items (those in the folder of the first one).
    func bulkRename() {
        let urls = selectedURLs
        guard urls.count > 1 else { return }
        BulkRenameSheet.show(urls, over: table.window) { [weak self] names in
            if !names.isEmpty { self?.reloadSelecting(names) }
        }
    }

    /// "Create archive…": the dialog, then the archive in the background.
    func createArchive(_ urls: [URL]) {
        guard let c = CreateArchiveDialog.ask(for: urls) else { return }
        run {
            try compressArchive(
                sources: urls.map(\.path), dest: c.dest.path, format: c.format, level: c.level, password: c.password, volumeSize: c.volumeSize, dictSize: c.dictSize)
        } done: { [weak self] made in
            let u = URL(fileURLWithPath: made)
            FileUndo.shared.record(.trash([u]), title: String(localized: "Compress"))
            self?.reloadSelecting([u.lastPathComponent])
        }
    }

    // MARK: rename

    private var renaming: (row: Int, original: String)?
    /// Krenaktron fork: a reload asked for while a name was being edited (see `reloadItems`, `show`), done when the edit ends.
    private var reloadAfterRename = false
    /// A name is being typed now: its field has the keyboard. Only then is a reload held (a rename that ended some other way
    /// never holds the list back).
    private var editingName: Bool {
        guard let r = renaming, let field = nameField(r.row, make: false) else { return false }
        return field.currentEditor() != nil
    }
    /// Krenaktron fork: the name of the item whose rename starts once this one is done (Tab or a tap
    /// of Option goes to the next item, with ⇧ to the previous one, as Tab does in Explorer).
    private var renameNext: String?
    private var optionTapMonitor: Any?
    private var optionDownAt: TimeInterval?
    /// A name is being edited in the list.
    var isRenaming: Bool { renaming != nil }

    /// The name field of row `row` in the view that is showing.
    private func nameField(_ row: Int, make: Bool) -> NSTextField? {
        switch viewMode {
        case .details, .columns:
            return (table.view(atColumn: 0, row: row, makeIfNecessary: make) as? NameCellView)?.textField
        case .tiles, .cards, .list:
            let path = gridPath(row)
            if make { tiles.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge) }
            return (tiles.item(at: path) as? TileItem)?.tile.label
        }
    }

    /// The rename a click on the selected item's name starts once the double-click time is over
    /// (a second click opens the item instead); anything else done meanwhile cancels it.
    private var clickRename: DispatchWorkItem?
    func scheduleClickRename(row: Int) {
        cancelClickRename()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.renaming == nil, self.selectedRows == [row], (self.table.window ?? self.tiles.window)?.isKeyWindow == true,
                      NSEvent.pressedMouseButtons == 0 else { return }
                self.beginRename()
            }
        }
        clickRename = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval + 0.05, execute: work)
    }
    /// Whether a plain click on `row` opens it (Files › Open items with a single click).
    func opensOnSingleClick(row: Int) -> Bool {
        guard AppSettings.singleClick != .never, let item = folder?.item(row: UInt32(row)) else { return false }
        return AppSettings.singleClick == .always || (item.isDir && !display.isPackage(item))
    }

    func cancelClickRename() {
        clickRename?.cancel()
        clickRename = nil
    }

    /// Krenaktron fork: a slow click on the name of one item of a selection of several opens Bulk
    /// rename for them all (the owner's request), the way one item gets its rename. The click itself
    /// narrows the selection to that item (AppKit), so the selection is put back first. Kept apart
    /// from `clickRename`, which every selection change cancels; a new click, a key or a drag cancels it.
    private var bulkClick: DispatchWorkItem?
    func scheduleBulkClick(rows: IndexSet) {
        cancelBulkClick()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.bulkClick != nil, self.renaming == nil,
                      (self.table.window ?? self.tiles.window)?.isKeyWindow == true, NSEvent.pressedMouseButtons == 0 else { return }
                self.bulkClick = nil
                self.selectRows(rows, scrollToFirst: false)
                self.bulkRename()
            }
        }
        bulkClick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval + 0.05, execute: work)
    }
    func cancelBulkClick() {
        bulkClick?.cancel()
        bulkClick = nil
    }
    /// Whether a click on `row` could start Bulk rename: several items selected, `row` among them,
    /// none of them opened by a single click.
    func bulkClickRows(clicked row: Int, selected: IndexSet) -> IndexSet? {
        guard AppSettings.slowClickRename, selected.count > 1, selected.contains(row), !opensOnSingleClick(row: row) else { return nil }
        return selected
    }

    func beginRename() {
        // several items: the bulk rename (bulk_rename.rs), as F2 does on Windows
        if selectedRows.count > 1, archive == nil { return bulkRename() }
        if archive != nil, !archiveEditable { return }
        guard let folder, selectedRows.count == 1, let row = selectedRows.first,
            let item = folder.item(row: UInt32(row))
        else { return }
        if viewMode == .details { table.scrollRowToVisible(row) }
        guard let field = nameField(row, make: true) else { return }
        renaming = (row, item.name)
        field.stringValue = item.name
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = true
        field.drawsBackground = true
        field.backgroundColor = Palette.of(table).cardBg
        field.delegate = self
        table.window?.makeFirstResponder(field)
        // the name without its extension is selected, as on Windows
        let stem = item.isDir ? item.name.count : ((item.name as NSString).deletingPathExtension as NSString).length
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: stem == 0 ? (item.name as NSString).length : stem)
    }

    /// A name back to a label: not editable, no frame. A rename that ended without endRename
    /// (the list reloaded or another folder opened meanwhile) left its field editable, and
    /// table and grid reuse their cells, so another item later showed a text cursor and took
    /// a double-click as the start of an edit instead of opening (issue 439).
    private static func plainLabel(_ field: NSTextField) {
        guard field.isEditable || field.isSelectable || field.isBordered || field.drawsBackground || field.delegate != nil else { return }
        field.abortEditing()
        field.isEditable = false
        field.isSelectable = false
        field.isBordered = false
        field.drawsBackground = false
        field.delegate = nil
    }

    private func endRename(commit: Bool) {
        guard let (row, original) = renaming else { return }
        renaming = nil
        // what changed meanwhile is shown now, read again from the disk (after this edit has done its own work)
        if reloadAfterRename {
            reloadAfterRename = false
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.renaming == nil { self.onRefresh?() } else { self.reloadAfterRename = true }
            }
        }
        guard let field = nameField(row, make: false) else { return }
        let newName = field.stringValue.trimmingCharacters(in: .whitespaces)
        Self.plainLabel(field)
        focus()
        guard commit, !newName.isEmpty, newName != original, let url else {
            field.stringValue = display.name(original: original)
            if commit, let next = renameNext { renameNext = nil; reloadSelecting([next], rename: true) }
            return
        }
        // still being copied here: the copy would go on under the old name
        if archive == nil, Transfer.stillArriving(url.appendingPathComponent(original)) {
            field.stringValue = display.name(original: original)
            let a = NSAlert()
            a.messageText = original
            a.informativeText = String(localized: "This item is still being copied. Rename it when the copy is done.")
            renameNext = nil
            a.runModal()
            return
        }
        if archive != nil {
            let from = memberPath(original)
            editArchive { try $0.rename(from: from, toName: newName) }
            return
        }
        let from = folder.flatMap { Self.itemURL($0, row) } ?? url.appendingPathComponent(original)
        let oldExt = (original as NSString).pathExtension, newExt = (newName as NSString).pathExtension
        let isFile = !(folder?.item(row: UInt32(row))?.isDir ?? false)
        if isFile, AppSettings.warnExtensionChange, oldExt.lowercased() != newExt.lowercased() {
            let alert = NSAlert()
            alert.messageText = newExt.isEmpty
                ? String(localized: "Remove the extension “.\(oldExt)”?")
                : String(localized: "Change the extension to “.\(newExt)”?")
            alert.informativeText = String(localized: "If you change it, the file may open in another app, or not at all.")
            alert.addButton(withTitle: newExt.isEmpty ? String(localized: "Remove") : String(localized: "Use .\(newExt)"))
            alert.addButton(withTitle: oldExt.isEmpty ? String(localized: "Cancel") : String(localized: "Keep .\(oldExt)"))
            if alert.runModal() != .alertFirstButtonReturn {
                if (oldExt.isEmpty || oldExt.lowercased() == newExt.lowercased()) { renameNext = nil }
                if !oldExt.isEmpty, oldExt.lowercased() != newExt.lowercased() {
                    // keep the old extension: the new name with it
                    let stem = newExt.isEmpty ? newName : (newName as NSString).deletingPathExtension
                    let kept = stem + "." + oldExt
                    if kept != original {
                        run { try FileOps.rename(from, to: kept) } done: { [weak self] made in
                            FileUndo.shared.record(.moves([(from: made, to: from)]), title: String(localized: "Rename"))
                            self?.renamed(made.lastPathComponent)
                        }
                    }
                }
                field.stringValue = display.name(original: original)
                return
            }
        }
        run { try FileOps.rename(from, to: newName) } done: { [weak self] made in
            FileUndo.shared.record(.moves([(from: made, to: from)]), title: String(localized: "Rename"))
            self?.renamed(made.lastPathComponent)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            renameNext = nil
            endRename(commit: true)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            renameNext = nil
            endRename(commit: false)
            return true
        case #selector(NSResponder.insertTab(_:)):
            renameStep(1)
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            renameStep(-1)
            return true
        default:
            return false
        }
    }

    /// Krenaktron fork: the rename is done (the new name on disk); the next one starts if Tab or Option
    /// asked for it, else the renamed item is selected.
    private func renamed(_ name: String) {
        if let next = renameNext {
            renameNext = nil
            reloadSelecting([next], rename: true)
        } else {
            reloadSelecting([name])
        }
    }

    /// The item `by` rows away from `row` in the order shown (folded groups skipped), if any.
    private func neighbour(of row: Int, by step: Int) -> Int? {
        guard let folder else { return nil }
        let n = Int(folder.count())
        var r = row + step
        while r >= 0 && r < n {
            if !foldedRows.contains(r) { return r }
            r += step
        }
        return nil
    }

    /// Rename: keep the name typed and go on with the next (1) or previous (-1) item, as Tab does in
    /// Explorer. At the first or last item the rename just ends.
    func renameStep(_ step: Int) {
        guard let (row, _) = renaming else { return }
        renameNext = neighbour(of: row, by: step).flatMap { folder?.item(row: UInt32($0))?.name }
        endRename(commit: true)
    }

    /// Krenaktron fork: a tap of Option alone (pressed and let go, no other key or click between)
    /// goes to the next item, ⇧⌥ to the previous one: in a rename, the rename goes on there; in
    /// the list, the selection moves there. Only for the list that has the keyboard.
    private func startOptionTaps() {
        optionTapMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated { self?.optionTap(event) }
            return event
        }
    }

    private func optionTap(_ event: NSEvent) {
        guard event.type == .flagsChanged else { optionDownAt = nil; return }
        let mods = event.modifierFlags.intersection([.option, .shift, .command, .control])
        if mods.contains(.option) {
            // ⌥ down (⇧ may be held too); ⌘ or ⌃ makes it something else
            optionDownAt = mods.isDisjoint(with: [.command, .control]) ? event.timestamp : nil
            return
        }
        guard let down = optionDownAt, event.keyCode == 58 || event.keyCode == 61 else {
            if !mods.isSubset(of: [.shift]) { optionDownAt = nil }
            return
        }
        optionDownAt = nil
        guard event.timestamp - down < 0.5, AppSettings.optionTapStep, let window = table.window ?? tiles.window,
              window.isKeyWindow, event.window === window else { return }
        let step = mods.contains(.shift) ? -1 : 1
        if let (row, _) = renaming, let field = nameField(row, make: false), window.firstResponder === field.currentEditor() {
            renameStep(step)
            return
        }
        guard window.firstResponder === table || window.firstResponder === tiles,
              let current = selectedRows.max(), let next = neighbour(of: step > 0 ? current : (selectedRows.min() ?? current), by: step) else { return }
        selectRows(IndexSet(integer: next), scrollToFirst: true)
    }

    func controlTextDidEndEditing(_ note: Notification) { endRename(commit: true) }

    // MARK: opening

    @objc private func doubleClicked(_ sender: Any?) {
        guard table.clickedRow >= 0 else { return emptySpaceDoubleClicked() }
        openSelected()
    }

    /// Files › Double-click empty space to go up, on by default as on Windows (issue 439).
    func emptySpaceDoubleClicked() {
        if AppSettings.doubleClickEmptyGoesUp, archive != nil || url != nil { onGoUp?() }
    }

    /// Files › Open items with a single click: a plain click (no ⌘ or ⇧) opens.
    @objc private func singleClicked(_ sender: Any?) {
        singleClickRow(table.clickedRow)
    }

    /// Opens `row` when Files › Open items with a single click applies (issue 1511).
    func singleClickRow(_ row: Int, modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        guard row >= 0, AppSettings.singleClick != .never, modifiers.intersection([.command, .shift]).isEmpty,
            let item = folder?.item(row: UInt32(row))
        else { return }
        if AppSettings.singleClick == .always || (item.isDir && !display.isPackage(item)) { openSelected() }
    }

    var onGoUp: (() -> Void)?
    /// Settings › Typing in a folder: letters typed in the list go to the filter box.
    var onTypeToFilter: ((String) -> Void)?
    /// → into a folder: that folder, once shown, has its first row selected, as in the Finder.
    var selectFirstIn: URL?
    /// ← in the Columns view: up one level, selecting the folder left.
    var onColumnsBack: (() -> Void)?
    /// The list (or its grid) took the keyboard: in a dual pane, its pane becomes the active one.
    var onFocus: (() -> Void)?
    /// Whether the columns were made for a gathered listing (with the Folder column).
    var columnsGathered = false
    var columnsCloud = false

    /// A folder of iCloud Drive or of a File Provider (Google Drive, Dropbox, OneDrive…): its
    /// items can be online-only, so the list shows the Status column (issue 1719).
    var isCloudFolder: Bool {
        guard let url, url.isFileURL, archive == nil else { return false }
        let lib = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
        let p = url.path
        return p.hasPrefix(lib + "/CloudStorage/") || p.hasPrefix(lib + "/Mobile Documents/")
    }

    /// Whether an item's contents are still in the cloud (macOS marks it "dataless").
    static func isOnlineOnly(_ path: String) -> Bool {
        // (a cloud's folders are on this Mac, never on a share)
        guard Mounts.network(holding: path) == nil else { return false }
        var st = stat()
        return lstat(path, &st) == 0 && st.st_flags & 0x4000_0000 != 0
    }
    /// The grid's groups: the first row of each, and its title.
    var gridStarts: [Int] = [0]
    var gridTitles: [String] = []

    var selectedPackageURL: URL? {
        guard archive == nil, selectedRows.count == 1, let row = selectedRows.first,
              let folder, let item = folder.item(row: UInt32(row)), display.isPackage(item),
              let path = folder.childPath(row: UInt32(row)) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func openSelected() {
        guard let folder else { return }
        let rows = selectedRows
        var files: [URL] = []
        for row in rows {
            guard let item = folder.item(row: UInt32(row)), let path = folder.childPath(row: UInt32(row)) else { continue }
            let u = URL(fileURLWithPath: path, isDirectory: item.isDir && !item.link)
            // a Finder smart folder opens as its results, like a folder
            if archive == nil, rows.count == 1, SmartFolder.isSmartFolder(u) {
                onOpenFolder?(SmartFolder.url(u))
                continue
            }
            if item.isDir && !display.isPackage(item) {
                if rows.count == 1 { (AppSettings.foldersInNewTab && archive == nil ? onOpenInNewTab : onOpenFolder)?(u) }
            } else if archive == nil && rows.count == 1 && AppSettings.archivesAsFolders && isArchive(path: path) {
                // archives open like folders, as on Windows: here, or in a tab or window of their own
                switch AppSettings.archivesOpenIn {
                case "tab": onOpenInNewTab?(u)
                case "window": onOpenInNewWindow?(u)
                default: onOpenFolder?(u)
                }
            } else if archive == nil && rows.count == 1 && DiskImages.isDiskImage(u) {
                onOpenDiskImage?(u)
            } else {
                files.append(u)
            }
        }
        guard !files.isEmpty else { return }
        if let archive {
            // what is in an archive is written out first, then opened
            let fileNames = Set(files.map(\.lastPathComponent))
            let inner = rows.compactMap { r in folder.item(row: UInt32(r)).flatMap { fileNames.contains($0.name) && !$0.isDir ? innerPath(r) : nil } }
            let a = archive.archive
            runArchive(copying: true) {
                let dest = ArchiveStore.scratchFolder()
                _ = try a.extract(innerPaths: inner, dest: dest.path)
                return inner.map { dest.appendingPathComponent($0) }
            } done: { urls in urls.forEach { NSWorkspace.shared.open($0) } }
            return
        }
        for u in files {
            // Settings › File types: the user's own app for this kind of file
            if let app = OpenRules.opener(for: u) {
                NSWorkspace.shared.open([u], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(u)
            }
        }
    }

    // MARK: context menus (ctx_menu.rs)

    var archiveIsNil: Bool { archive == nil }

    // MARK: editing inside an archive (rf_archive::edit: ZIP, 7z, the tar family)

    /// Files can be added, deleted and renamed in the archive shown.
    /// (A phone's top holds its storages, which are not to be touched.)
    var archiveEditable: Bool { archive.map { $0.archive.isEditable() && !($0.place.isPhone && $0.place.inner.isEmpty) } ?? false }

    /// A member's path inside the archive, for a name in the folder shown.
    private func memberPath(_ name: String) -> String {
        guard let inner = archive?.place.inner, !inner.isEmpty else { return name }
        return inner + "/" + name
    }

    /// Rewrites the archive off the main thread, then lists it again.
    private func editArchive(copying: Bool = false, _ work: @escaping @Sendable (Archive) throws -> Void) {
        guard let a = archive?.archive else { return }
        runArchive(copying: copying, sending: true) { try work(a) } done: { [weak self] _ in self?.onRefresh?() }
    }

    /// Krenaktron fork: `run`, for what is shown in place of an archive: a phone's errors are said in words, and a copy from or to it
    /// has a card with how far it is.
    private func runArchive<T: Sendable>(copying: Bool = false, sending: Bool = false, _ work: @escaping @Sendable () throws -> T, done: @escaping (T) -> Void) {
        guard let archive, archive.place.isPhone else { return run(work, done: done) }
        let name = archive.place.archive.lastPathComponent
        let title = sending ? String(localized: "Copying to “\(name)”") : String(localized: "Copying from “\(name)”")
        if copying {
            Phones.copying(archive.archive, title, name, work, failed: { [weak self] t in
                self?.onError?(t)
                if sending { self?.onRefresh?() }
            }, done: done)
        } else {
            Task.detached(priority: .userInitiated) {
                let result = Result { try work() }
                await MainActor.run { [weak self] in
                    switch result {
                    case .success(let v): done(v)
                    case .failure(let e): self?.onError?(Phones.text(e, name))
                    }
                }
            }
        }
    }

    /// Files from the disk into the folder shown in the archive (paste, a drop, "Add files…").
    func addToArchive(_ urls: [URL]) {
        guard archiveEditable, !urls.isEmpty, let inner = archive?.place.inner else { return }
        let paths = urls.map(\.path)
        editArchive(copying: true) { _ = try $0.add(sources: paths, innerDir: inner) }
    }

    /// The selected members taken out of the archive, asked first (it cannot be undone).
    func deleteFromArchive() {
        guard archiveEditable, let folder else { return }
        let names = selectedRows.compactMap { folder.item(row: UInt32($0))?.name }
        guard !names.isEmpty else { return }
        let alert = NSAlert()
        if archive?.place.isPhone == true {
            alert.messageText = names.count == 1 ? String(localized: "Delete “\(names[0])” from the phone?") : String(localized: "Delete \(names.count) items from the phone?")
        } else {
            alert.messageText = names.count == 1
                ? String(localized: "Delete “\(names[0])” from the archive?")
                : String(localized: "Delete \(names.count) items from the archive?")
        }
        alert.informativeText = String(localized: "This can't be undone.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Delete"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let members = names.map(memberPath)
        editArchive { _ = try $0.delete(innerPaths: members) }
    }
    /// A gathered listing (a tag's files): its items are real, but there is no folder to put
    /// new things in.
    var isGathered: Bool { url.map { !$0.isFileURL } ?? false }
    var onOpenInNewTab: ((URL) -> Void)?
    /// Opens a tab without switching to it ("Open in new tab in background").
    var onOpenInBackgroundTab: ((URL) -> Void)?

    /// A middle click on an item: a folder (or an archive or smart folder shown as one) opens in
    /// a new tab, as Cmd-click's "Open in new tab" does (issue 325).
    func middleClicked(row: Int) {
        guard let folder, row >= 0, let item = folder.item(row: UInt32(row)), let p = folder.childPath(row: UInt32(row)) else { return }
        let u = URL(fileURLWithPath: p)
        if SmartFolder.isSmartFolder(u) { onOpenInNewTab?(SmartFolder.url(u)); return }
        if (item.isDir && !display.isPackage(item)) || (archive == nil && AppSettings.archivesAsFolders && isArchive(path: p)) {
            onOpenInNewTab?(u)
        }
    }
    var onOpenInNewWindow: ((URL) -> Void)?
    var onRefresh: (() -> Void)?
    /// The command bar's dual pane button: the window splits or joins, and says whether it is split.
    var onToggleDualPane: (() -> Void)?
    var isDualPane: (() -> Bool)?

    /// The menu of an item in a side column of the Columns view: open it, here or in a new tab,
    /// show it in its folder, copy it or its path, put it in the Trash, its properties.
    func sideColumnMenu(_ u: URL, isDir: Bool, isPackage: Bool) -> NSMenu {
        let b = MenuBuilder()
        b.add(String(localized: "Open"), "folder-open") { [weak self] in
            if isDir && !isPackage { self?.onOpenFolder?(u) } else { NSWorkspace.shared.open(u) }
        }
        if isPackage {
            b.add(String(localized: "Show Package Contents"), "folder-open") { [weak self] in self?.onOpenFolder?(u) }
        } else if isDir {
            b.add(String(localized: "Open in new tab"), "plus") { [weak self] in self?.onOpenInNewTab?(u) }
        }
        b.add(String(localized: "Show in folder"), "folder-search") { [weak self] in self?.onReveal?(u) }
        b.separator()
        b.add(String(localized: "Copy"), "copy") { Clipboard.put([u], cut: false) }
        b.add(String(localized: "Copy path"), "clipboard-copy") { MenuActions.copyPaths([u]) }
        b.separator()
        b.add(String(localized: "Move to Trash"), "trash") {
            DispatchQueue.global(qos: .userInitiated).async {
                let pairs = (try? FileOps.trash([u])) ?? []
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { FileUndo.shared.record(.moves(pairs), title: String(localized: "Move to Trash")) }
                }
            }
        }
        b.add(String(localized: "Properties"), "wrench") { PropertiesWindow.show([u]) }
        return b.done()
    }

    func contextMenu() -> NSMenu {
        if card.blocksFileInteraction { return NSMenu() }
        if let archive { return archiveMenu(archive) }
        return selectedRows.isEmpty ? backgroundMenu() : itemsMenu()
    }

    /// Right-click on items (`items_menu`): the quick row, then open, the items' own commands,
    /// compress / extract / tags / Ferry, Terminal; macOS adds its Services at the end.
    // MARK: the Trash

    /// Files › Ask before deleting › Always: asked before the Trash too.
    static func confirmTrash(_ urls: [URL]) -> Bool {
        let alert = NSAlert()
        alert.messageText = urls.count == 1
            ? String(localized: "Move “\(urls[0].lastPathComponent)” to the Trash?")
            : String(localized: "Move these \(urls.count) items to the Trash?")
        alert.informativeText = String(localized: "You can put them back with ⌘Z.")
        alert.addButton(withTitle: String(localized: "Move to Trash"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Items that could not go to the Trash because their volume has none (issue 1312).
    private func offerDeleteForGood(_ urls: [URL]) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = urls.count == 1
            ? String(localized: "“\(urls[0].lastPathComponent)” can’t be moved to the Trash because its volume doesn’t have one.")
            : String(localized: "\(urls.count) items can’t be moved to the Trash because their volume doesn’t have one.")
        a.informativeText = String(localized: "Do you want to delete them immediately? This can’t be undone.")
        a.addButton(withTitle: String(localized: "Delete Immediately"))
        a.addButton(withTitle: String(localized: "Cancel"))
        let go = { [weak self] in
            self?.run { try TrashBin.delete(urls) } done: { [weak self] in self?.reloadSelecting([]) }
        }
        if let w = card.window {
            a.beginSheetModal(for: w) { if $0 == .alertFirstButtonReturn { go() } }
        } else if a.runModal() == .alertFirstButtonReturn {
            go()
        }
    }

    func deleteImmediately(_ urls: [URL]) {
        guard AppSettings.confirmDelete == .never || TrashBin.confirmDelete(urls, everything: false, in: card.window) else { return }
        run { try TrashBin.delete(urls) } done: { [weak self] in self?.reloadSelecting([]) }
    }

    func emptyTrash() {
        let all = TrashBin.everything()
        guard !all.isEmpty, TrashBin.confirmDelete(all, everything: true, in: card.window) else { return }
        run { try TrashBin.delete(all) } done: { [weak self] in
            if TrashBin.contains(self?.url) { self?.reloadSelecting([]) }
            FileOps.notifyChanged(TrashBin.places)
        }
    }

    func putBack(_ urls: [URL]) {
        let pairs = urls.compactMap { u in TrashBin.origin(of: u).map { (trashed: u, origin: $0) } }
        guard !pairs.isEmpty else { return }
        run { try TrashBin.putBack(pairs) } done: { done in
            FileUndo.shared.record(.moves(done), title: String(localized: "Put Back"))
        }
    }

    /// Right-click in the Trash: put back, delete for good, Quick Look, properties.
    private func trashItemsMenu(_ urls: [URL]) -> NSMenu {
        let b = MenuBuilder()
        let known = urls.filter { TrashBin.origin(of: $0) != nil }
        b.quick([
            ("copy", String(localized: "Copy (⌘C)"), true, { [weak self] in self?.copyItems() }),
            ("eraser", String(localized: "Delete immediately (⌘⌫)"), true, { [weak self] in self?.deleteImmediately(urls) }),
            ("wrench", String(localized: "Properties (⌘I)"), true, { PropertiesWindow.show(urls) }),
        ])
        let back = b.add(String(localized: "Put Back"), "undo-2", enabled: !known.isEmpty) { [weak self] in self?.putBack(known) }
        if known.count == 1, let o = TrashBin.origin(of: known[0]) {
            back.title = String(localized: "Put Back to “\(o.deletingLastPathComponent().lastPathComponent)”")
        }
        if known.isEmpty { back.toolTip = String(localized: "Moved to the Trash outside RustFilesPlus: Finder can put it back.") }
        b.add(String(localized: "Delete Immediately…"), "eraser") { [weak self] in self?.deleteImmediately(urls) }
        b.separator()
        b.add(String(localized: "Quick Look"), "eye", key: " ", mods: []) { [weak self] in self?.toggleQuickLook() }
        b.add(String(localized: "Open"), "square-arrow-out-up-right") { [weak self] in self?.openSelected() }
        b.separator()
        b.add(String(localized: "Empty Trash…"), "trash") { [weak self] in self?.emptyTrash() }
        return b.done()
    }

    /// General › Right-click menu: the commands turned off leave the item menu.
    private static func pruned(_ menu: NSMenu) -> NSMenu {
        typealias C = AppSettings.MenuCommand
        let titles: [C: [String]] = [
            .open: [String(localized: "Open")], .refresh: [String(localized: "Refresh")], .select: [String(localized: "Select")],
            .properties: [String(localized: "Properties")],
            .backgroundTab: [String(localized: "Open in new tab in background")],
            .newTab: [String(localized: "Open in new tab")], .newWindow: [String(localized: "Open in new window")],
            .copyPath: [String(localized: "Copy item path")], .alias: [String(localized: "Make alias")],
            .pin: [String(localized: "Pin to sidebar"), String(localized: "Unpin from sidebar")],
            .archive: [String(localized: "Compress"), String(localized: "Extract")], .tags: [String(localized: "Tags")],
            .ferry: [String(localized: "Send with Ferry")], .terminal: [String(localized: "Open in Terminal")],
        ]
        let hidden = Set(C.allCases.filter { !AppSettings.shows($0) }.flatMap { titles[$0] ?? [] })
        for item in menu.items.reversed() where hidden.contains(item.title) { menu.removeItem(item) }
        // no separator twice in a row, or last
        var last: NSMenuItem?
        for item in menu.items {
            if item.isSeparatorItem, last?.isSeparatorItem ?? true { menu.removeItem(item) } else { last = item }
        }
        while menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        return menu
    }

    private func itemsMenu() -> NSMenu {
        if TrashBin.contains(url) { return trashItemsMenu(selectedURLs) }
        let b = MenuBuilder()
        guard let folder else { return b.done() }
        let urls = selectedURLs
        let items = selectedRows.compactMap { folder.item(row: UInt32($0)) }
        let singleDir = items.count == 1 && items[0].isDir && !display.isPackage(items[0])
        let hasFiles = !singleDir
        let exts = urls.map { $0.pathExtension.lowercased() }
        let allArchives = !urls.isEmpty && urls.allSatisfy { isArchive(path: $0.path) }

        b.quick([
            ("scissors", String(localized: "Cut (⌘X)"), true, { [weak self] in self?.cutItems() }),
            ("copy", String(localized: "Copy (⌘C)"), true, { [weak self] in self?.copyItems() }),
            ("clipboard-paste", String(localized: "Paste (⌘V)"), Clipboard.hasFiles, { [weak self] in self?.pasteItems(into: singleDir ? urls.first : nil) }),
            ("text-cursor-input", String(localized: "Rename (F2)"), items.count >= 1 && archive == nil, { [weak self] in self?.beginRename() }),
            ("share-2", String(localized: "Share"), true, { [weak self] in self?.shareSelected() }),
            ("trash", String(localized: "Move to Trash (⌘⌫)"), true, { [weak self] in self?.trashSelected() }),
            ("wrench", String(localized: "Properties (⌘I)"), true, { PropertiesWindow.show(urls) }),
        ])

        b.add(String(localized: "Open"), "square-arrow-out-up-right", key: "\r", mods: []) { [weak self] in self?.openSelected() }
        if let u = selectedPackageURL {
            b.add(String(localized: "Show Package Contents"), "folder-open") { [weak self] in self?.onOpenFolder?(u) }
        }
        let singleArchive = archive == nil && items.count == 1 && !items[0].isDir && AppSettings.archivesAsFolders && urls.first.map { isArchive(path: $0.path) } == true
        if singleDir || singleArchive, let u = urls.first {
            b.add(String(localized: "Open in new tab"), "square-plus") { [weak self] in self?.onOpenInNewTab?(u) }
            b.add(String(localized: "Open in new tab in background"), "square-plus") { [weak self] in self?.onOpenInBackgroundTab?(u) }
            b.add(String(localized: "Open in new window"), "app-window") { [weak self] in self?.onOpenInNewWindow?(u) }
        }
        if hasFiles { b.sub(String(localized: "Open with"), "layout-grid") { MenuActions.openWithMenu(urls, $0) } }
        b.add(String(localized: "Quick Look"), "eye", key: " ", mods: []) { [weak self] in self?.toggleQuickLook() }
        b.separator()

        if items.count > 1 && archive == nil {
            b.add(String(localized: "Bulk rename…"), "pencil-line", key: String(Character(UnicodeScalar(NSF2FunctionKey)!)), mods: []) { [weak self] in self?.bulkRename() }
        }
        b.add(String(localized: "Copy item path"), "clipboard-copy", key: "c", mods: [.command, .option]) { MenuActions.copyPaths(urls) }
        // the commands seldom needed come with ⌥ or ⇧ held, as Windows' extended ones with Shift
        if archive == nil, !NSEvent.modifierFlags.intersection([.option, .shift]).isEmpty {
            b.add(String(localized: "Programs using it"), "lock") { [weak self] in Lockers.show(urls, window: self?.card.window) }
            b.add(String(localized: "Delete Immediately…"), "eraser") { [weak self] in self?.deleteImmediately(urls) }
        }
        if archive == nil { b.add(String(localized: "Add to shelf"), "archive-restore", key: "s", mods: [.command, .shift]) { [weak self] in self?.addToShelf() } }
        b.add(String(localized: "Make alias"), "link") { [weak self] in
            self?.run { try urls.map { try FileOps.makeAlias($0) } } done: { made in
                FileUndo.shared.record(.trash(made), title: String(localized: "Make Alias"))
                self?.reloadSelecting(made.map(\.lastPathComponent))
            }
        }
        if let dir = url, dir.isFileURL {
            b.add(String(localized: "New folder with selection"), "folder-input") { [weak self] in
                self?.run { try FileOps.newFolder(with: urls, in: dir) } done: { made in
                    let back = urls.map { (from: made.appendingPathComponent($0.lastPathComponent), to: $0) }
                    FileUndo.shared.record(.group([.moves(back), .discard([made])]), title: String(localized: "New Folder with Selection"))
                    self?.reloadSelecting([made.lastPathComponent], rename: true)
                }
            }
        }
        if singleDir, let u = urls.first {
            let pinned = MenuActions.isPinned(u)
            b.add(pinned ? String(localized: "Unpin from sidebar") : String(localized: "Pin to sidebar"), pinned ? "pin-off" : "pin") {
                MenuActions.setPinned(u, !pinned)
            }
        }
        if exts.allSatisfy(MenuActions.rotatable.contains) {
            b.add(String(localized: "Rotate right"), "rotate-cw") { [weak self] in
                self?.run { try FileOps.rotate(urls, clockwise: true) } done: { ThumbnailCache.shared.forget(under: urls[0].deletingLastPathComponent().path) }
            }
            b.add(String(localized: "Rotate left"), "rotate-ccw") { [weak self] in
                self?.run { try FileOps.rotate(urls, clockwise: false) } done: { ThumbnailCache.shared.forget(under: urls[0].deletingLastPathComponent().path) }
            }
        }
        if urls.count == 1, MenuActions.pictures.contains(exts[0]) {
            b.add(String(localized: "Set as desktop picture"), "monitor") { [weak self] in
                do { try MenuActions.setDesktopPicture(urls[0]) } catch { self?.onError?(error.localizedDescription) }
            }
        }
        if exts.allSatisfy(MenuActions.fonts.contains) {
            b.add(String(localized: "Install font"), "type") { MenuActions.installFonts(urls) }
        }
        b.separator()

        // a click on Compress makes the chosen format at once (Settings › Files); the submenu has the rest
        let compressOne: (ArchiveFormat, String) -> Void = { [weak self] format, ext in
            let dest = FileOps.archiveName(for: urls, ext: ext)
            self?.run { try compress(sources: urls.map(\.path), dest: dest.path, format: format) } done: {
                FileUndo.shared.record(.trash([dest]), title: String(localized: "Compress"))
                self?.reloadSelecting([dest.lastPathComponent])
            }
        }
        if let quick = ArchiveKinds.format(AppSettings.quickCompress) {
            b.add(String(localized: "Compress to \(quick.title)"), "archive") { compressOne(quick.format, archiveExtension(format: quick.format)) }
        }
        b.sub(AppSettings.quickCompress == "menu" ? String(localized: "Compress") : String(localized: "Other formats"), "file-archive") { m in
            m.add(String(localized: "Create archive…"), "archive") { [weak self] in self?.createArchive(urls) }
            m.separator()
            for kind in ArchiveKinds.offered {
                m.add(String(localized: "Compress to \(kind.title)"), "file-archive") { compressOne(kind.format, archiveExtension(format: kind.format)) }
            }
        }
        if allArchives { b.sub(String(localized: "Extract"), "folder-output") { self.extractMenu(urls, $0) } }
        if urls.count == 1, urls[0].pathExtension.lowercased() == "torrent", HyperDownload.isInstalled, let here = url {
            b.add(String(localized: "Download with HyperDownload"), "download") { HyperDownload.download(.torrentFile(urls[0]), into: here) }
        }
        // Krenaktron fork: Ungroup folder, for folders only
        if !items.isEmpty, archive == nil, items.allSatisfy({ $0.isDir && !display.isPackage($0) }) {
            b.add(String(localized: "Ungroup folder"), "ungroup", enabled: Self.ungroupableNow(urls)) { [weak self] in self?.ungroupFolders() }
        }
        b.sub(String(localized: "Tags"), "tag") { MenuActions.tagsMenu(urls, $0) }
        if archive == nil { b.sub(String(localized: "Scripts"), "scroll-text") { [weak self] m in self?.scriptsMenu(m) } }
        selectMenu(b)
        for (i, c) in QuickCommands.all.enumerated() where c.inMenu && archive == nil {
            b.add(c.name, "zap") { [weak self] in self?.runQuickCommand(i) }
        }
        b.menu.addItem(FerryMenu.make(for: urls))
        if singleDir, let u = urls.first {
            b.separator()
            b.add(String(localized: "Open in Terminal"), "square-terminal") { MenuActions.openInTerminal(u) }
            b.add(String(localized: "Disk usage"), "chart-pie") { [weak self] in self?.onDiskUsage?(u) }
            NetServers.menu(b, for: u) // Krenaktron fork: a network share in the instant search
            if Editors.offered(for: u) { b.add(String(localized: "Open in \(Editors.name)"), "code") { Editors.open([u]) } }
            // Advanced › Show “Flatten folder”
            if AppSettings.flattenOption {
                b.add(String(localized: "Flatten folder"), "layers") { [weak self] in
                    self?.run { try FileOps.flatten(u) } done: { undo in
                        FileUndo.shared.record(undo, title: String(localized: "Flatten Folder"))
                        self?.onRefresh?()
                    }
                }
            }
        }
        return Self.pruned(b.done())
    }

    /// Extract ▸ for archive files: here, smartly, to a folder of its own, to a place chosen.
    func extractMenu(_ urls: [URL], _ m: MenuBuilder) {
        let run = { [weak self] (work: @escaping @Sendable () throws -> [String]) in
            self?.run(work) { names in
                self?.reloadSelecting(names)
                // Files › Open the folder after extracting
                guard AppSettings.openAfterExtract, let dir = urls.first?.deletingLastPathComponent() else { return }
                for n in names {
                    let u = dir.appendingPathComponent(n)
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue { self?.onOpenInNewTab?(u) }
                }
            }
        }
        m.add(String(localized: "Extract here"), "folder-down") {
            run {
                try urls.map { u in
                    _ = try Archive.open(path: u.path, password: nil).extractAll(dest: u.deletingLastPathComponent().path)
                    return u.lastPathComponent
                }
            }
        }
        m.add(String(localized: "Extract smartly"), "zap") {
            run {
                try urls.map { u in
                    let target = smartExtractTarget(archive: u.path, into: u.deletingLastPathComponent().path)
                    _ = try Archive.open(path: u.path, password: nil).extractAll(dest: target[0])
                    return URL(fileURLWithPath: target[1]).lastPathComponent
                }
            }
        }
        let own = urls.count == 1
            ? String(localized: "Extract to folder: \(urls[0].deletingPathExtension().lastPathComponent)/")
            : String(localized: "Extract each to its own folder")
        m.add(own, "folder-input") {
            run {
                try urls.map { u in
                    let dest = FileOps.unique(u.deletingPathExtension().lastPathComponent, ext: "", in: u.deletingLastPathComponent())
                    _ = try Archive.open(path: u.path, password: nil).extractAll(dest: dest.path)
                    return dest.lastPathComponent
                }
            }
        }
        m.add(String(localized: "Extract to…"), "folder-search") { [weak self] in
            self?.chooseAndExtract { dest in
                self?.run {
                    for u in urls { _ = try Archive.open(path: u.path, password: nil).extractAll(dest: dest.path) }
                } done: { self?.onOpenFolder?(dest) }
            }
        }
    }

    /// Runs your command `i` on the folder shown and the selection.
    func runQuickCommand(_ i: Int) {
        let all = QuickCommands.all
        guard all.indices.contains(i) else { return }
        QuickCommands.run(all[i], folder: url?.isFileURL == true ? url : nil, selection: archive == nil ? selectedURLs : []) { [weak self] e in self?.onError?(e) }
    }

    /// "Select": all, none, invert, as the command bar's buttons do (Windows' `select` menu part).
    private func selectMenu(_ b: MenuBuilder) {
        b.sub(String(localized: "Select"), "list-checks") { m in
            m.add(String(localized: "Select all"), "check-check") { [weak self] in self?.selectAllItems() }
            m.add(String(localized: "Select none"), "x") { [weak self] in self?.selectNoItems() }
            m.add(String(localized: "Invert selection"), "arrow-left-right") { [weak self] in self?.invertSelection() }
        }
    }

    /// Right-click on empty space (`background_menu`): paste, layout, sort, refresh, new, the
    /// folder's own commands, Terminal.
    private func backgroundMenu() -> NSMenu {
        let b = MenuBuilder()
        if TrashBin.contains(url) {
            b.add(String(localized: "Empty Trash…"), "trash", enabled: folder.map { $0.count() > 0 } ?? false) { [weak self] in self?.emptyTrash() }
            b.add(String(localized: "Refresh"), "rotate-cw", key: "r") { [weak self] in self?.onRefresh?() }
            return b.done()
        }
        b.quick([
            ("clipboard-paste", String(localized: "Paste (⌘V)"), Clipboard.hasFiles && folder != nil && !isGathered, { [weak self] in self?.pasteItems() }),
            ("wrench", String(localized: "Properties (⌘I)"), url != nil, { [weak self] in if let u = self?.url { PropertiesWindow.show([u]) } }),
        ])
        b.sub(String(localized: "Layout"), "layout-grid") { m in
            m.add(String(localized: "Details"), "list", key: "1", checked: viewMode == .details) { [weak self] in self?.setViewMode(.details) }
            for (i, mode) in ViewMode.allCases.enumerated() where mode != .details {
                m.add(mode.title, mode.icon, key: "\(i + 1)", checked: viewMode == mode) { [weak self] in self?.setViewMode(mode) }
            }
        }
        b.sub(String(localized: "Sort"), "arrow-up-down") { m in
            for col in ListColumn.allCases.filter({ $0.sortable && ($0 != .opened || SmartFolder.isRecents(self.url)) }) {
                m.add(col.title, checked: col == sortKey) { [weak self] in
                    self?.sort(by: col, ascending: col == self?.sortKey ? self?.ascending : col.startsAscending)
                }
            }
            m.separator()
            m.add(String(localized: "Ascending"), checked: ascending) { [weak self] in
                guard let self else { return }
                self.sort(by: self.sortKey, ascending: true)
            }
            m.add(String(localized: "Descending"), checked: !ascending) { [weak self] in
                guard let self else { return }
                self.sort(by: self.sortKey, ascending: false)
            }
            m.separator()
            m.add(String(localized: "Sort folders first"), checked: foldersFirst) { AppSettings.foldersFirst.toggle() }
        }
        let groups = groupMenu()
        let g = b.sub(String(localized: "Group by"), "list-tree") { _ in }
        g.submenu = groups.menu
        b.add(String(localized: "Refresh"), "rotate-cw", key: "r") { [weak self] in self?.onRefresh?() }
        if archive == nil, !isGathered { b.sub(String(localized: "Scripts"), "scroll-text") { [weak self] m in self?.scriptsMenu(m) } }
        if folder.map({ $0.count() > 0 }) ?? false { selectMenu(b) }
        b.separator()
        let um = FileUndo.shared.manager
        if um.canUndo { b.add(um.undoMenuItemTitle, "undo-2", key: "z") { um.undo() } }
        if um.canRedo { b.add(um.redoMenuItemTitle, "redo-2", key: "z", mods: [.command, .shift]) { um.redo() } }
        if !isGathered {
            b.sub(String(localized: "New"), "circle-plus") { m in
                m.add(String(localized: "Folder"), "folder", key: "n", mods: [.command, .shift]) { [weak self] in self?.newFolder() }
                m.add(String(localized: "Text document"), "file-text") { [weak self] in
                    guard let dir = self?.url else { return }
                    self?.run { try FileOps.newTextDocument(in: dir) } done: { made in
                        FileUndo.shared.record(.trash([made]), title: String(localized: "New Text Document"))
                        self?.reloadSelecting([made.lastPathComponent], rename: true)
                    }
                }
            }
        }
        if let dir = url, dir.isFileURL {
            let pinned = MenuActions.isPinned(dir)
            b.add(pinned ? String(localized: "Unpin from sidebar") : String(localized: "Pin to sidebar"), pinned ? "pin-off" : "pin") {
                MenuActions.setPinned(dir, !pinned)
            }
            b.add(String(localized: "Copy path"), "clipboard-copy") { MenuActions.copyPaths([dir]) }
            b.add(String(localized: "Disk usage"), "chart-pie") { [weak self] in self?.onDiskUsage?(dir) }
            NetServers.menu(b, for: dir) // Krenaktron fork: a network share in the instant search
            // HyperDownload, once installed (Settings › Add-ons)
            if archive == nil, HyperDownload.isInstalled {
                b.add(String(localized: "Download from a link…"), "download") { [weak self] in HyperDownload.askLink(into: dir, window: self?.card.window) }
            }
        }
        if let dir = url, dir.isFileURL {
            b.separator()
            b.add(String(localized: "Open in Terminal"), "square-terminal") { MenuActions.openInTerminal(dir) }
            // Developer tools › “Open in editor”
            if Editors.offered(for: dir) { b.add(String(localized: "Open in \(Editors.name)"), "code") { Editors.open([dir]) } }
            if archive == nil, !isGathered { gitBackgroundMenu(b, dir: dir) }
        }
        return Self.pruned(b.done())
    }

    /// Inside an archive: open, copy and extract (it is read only here).
    private func archiveMenu(_ archive: ArchiveView) -> NSMenu {
        let b = MenuBuilder()
        let any = !selectedRows.isEmpty
        if any {
            b.quick([("copy", String(localized: "Copy (⌘C)"), true, { [weak self] in self?.copyItems() })])
            b.add(String(localized: "Open"), "square-arrow-out-up-right", key: "\r", mods: []) { [weak self] in self?.openSelected() }
            b.add(String(localized: "Quick Look"), "eye", key: " ", mods: []) { [weak self] in self?.toggleQuickLook() }
            b.separator()
            b.add(archive.place.isPhone ? String(localized: "Copy to…") : String(localized: "Extract to…"), "folder-search") { [weak self] in
                self?.chooseAndExtract { self?.extractArchive(archive, to: $0, onlySelected: true) }
            }
            if archiveEditable {
                b.separator()
                b.add(String(localized: "Rename"), "text-cursor-input", key: "\u{F705}", mods: []) { [weak self] in self?.beginRename() }
                b.add(archive.place.isPhone ? String(localized: "Delete") : String(localized: "Delete from archive"), "trash") { [weak self] in self?.deleteFromArchive() }
            }
        } else {
            if !archive.place.isPhone {
                b.add(String(localized: "Extract all to…"), "folder-search") { [weak self] in
                    self?.chooseAndExtract { self?.extractArchive(archive, to: $0, onlySelected: false) }
                }
            }
            if archiveEditable {
                if archive.place.isPhone { b.add(String(localized: "New folder"), "folder-plus", key: "n", mods: [.command, .shift]) { [weak self] in self?.newFolder() } }
                b.add(String(localized: "Add files…"), "file-plus") { [weak self] in
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { self?.addToArchive(panel.urls) }
                }
                b.add(String(localized: "Paste (⌘V)"), "clipboard-paste", enabled: Clipboard.hasFiles) { [weak self] in self?.pasteItems() }
            }
            b.add(String(localized: "Refresh"), "rotate-cw", key: "r") { [weak self] in self?.onRefresh?() }
        }
        return b.done()
    }

    func shareSelected() {
        let picker = NSSharingServicePicker(items: selectedURLs)
        let view = viewMode == .details ? table as NSView : tiles
        let row = selectedRows.first ?? 0
        let rect = viewMode == .details ? table.rect(ofRow: row) : (tiles.item(at: gridPath(row))?.view.frame ?? .zero)
        picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
    }

    // MARK: table data

    func numberOfRows(in tableView: NSTableView) -> Int { Int(displayedFolder?.count() ?? 0) }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let v = FileRowView()
        v.geometry = geometry
        v.groupTitle = groupTitles[row]
        v.groupCount = groupTitles[row].flatMap { groupCounts[$0] }
        v.groupFolded = foldedRows.contains(row)
        v.striped = AppSettings.alternatingRows && row % 2 == 1
        v.detailTip = AppSettings.hoverDetails && !foldedRows.contains(row) ? { [weak self] in self?.hoverDetails(row: row) } : nil
        // the glass lens is a Details-view look; in Columns it hid the selected row of a column just opened
        v.onLens = viewMode == .details && AppSettings.isGlass && !AppSettings.alternatingRows && tableView.selectedRowIndexes.count == 1 && tableView.selectedRowIndexes.first == row
        return v
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let folder = displayedFolder, let tableColumn, let col = ListColumn(rawValue: tableColumn.identifier.rawValue),
            let item = folder.item(row: UInt32(row))
        else { return nil }
        if foldedRows.contains(row) { return nil }
        let isLast = tableColumn == tableView.tableColumns.last
        if col == .name {
            let cell = (tableView.makeView(withIdentifier: .init("name"), owner: nil) as? NameCellView) ?? {
                let c = NameCellView()
                c.identifier = .init("name")
                return c
            }()
            cell.lead = ListGeometry.lead + 8
            cell.topInset = groupTitles[row] == nil ? 0 : GroupMetrics.header
            cell.showsBox = AppSettings.selectionBoxes
            cell.checked = tableView.selectedRowIndexes.contains(row)
            cell.textField?.stringValue = display.name(item)
            cell.textField?.textColor = Palette.of(tableView).text
            // Krenaktron fork: tag dots after the name; laid out again, as they follow its width
            cell.tagColors = AppSettings.showTagColors ? tagColorsByName[tagKey(item.name, row: row)] ?? [] : []
            cell.needsLayout = true
            if renaming?.row != row, let f = cell.textField { Self.plainLabel(f) }
            cell.imageView?.image = display.icon(item, path: folder.childPath(row: UInt32(row)) ?? "")
            cell.alphaValue = faded(item, row: row) ? 0.5 : 1
            return cell
        }
        let id = NSUserInterfaceItemIdentifier(col.rawValue)
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? TextCellView) ?? {
            let c = TextCellView()
            c.identifier = id
            return c
        }()
        cell.trailPad = 8 + (isLast ? geometry.trail : 0)
        cell.topInset = groupTitles[row] == nil ? 0 : GroupMetrics.header
        cell.alignRight = col == .size
        cell.isLink = false
        cell.onClick = nil
        cell.icon = nil
        cell.tagColors = []
        cell.alphaValue = faded(item, row: row) ? 0.5 : 1
        switch col {
        case .status:
            // as on Windows: a cloud for online-only, a quiet check for what is on this Mac
            if let path = folder.childPath(row: UInt32(row)), Self.isOnlineOnly(path) {
                cell.icon = ("cloud", true)
                cell.text = String(localized: "Online-only")
            } else {
                cell.icon = ("circle-check", false)
                cell.text = String(localized: "Available on this device")
            }
        case .modified: cell.text = display.date(item.modifiedMs)
        case .opened: cell.text = folder.childPath(row: UInt32(row)).flatMap { SmartFolder.openedAt[$0] }.map { display.date($0) } ?? ""
        case .created: cell.text = item.createdMs > 0 ? display.date(item.createdMs) : ""
        case .tags:
            cell.text = tagsByName[tagKey(item.name, row: row)] ?? ""
            // Krenaktron fork: the tags' colours before their names
            cell.tagColors = AppSettings.showTagColors ? tagColorsByName[tagKey(item.name, row: row)] ?? [] : []
        case .git: cell.text = gitByName[item.name] ?? ""
        case .dimensions, .duration, .artist, .album, .title, .camera: cell.text = propsByName[item.name]?[col] ?? ""
        case .folder:
            let dir = folder.childPath(row: UInt32(row)).map { ($0 as NSString).deletingLastPathComponent } ?? ""
            cell.text = (dir as NSString).abbreviatingWithTildeInPath
        case .type: cell.text = display.kind(item)
        case .size:
            if item.isDir && archive != nil {
                cell.text = ""
            } else if item.isDir, let path = folder.childPath(row: UInt32(row)) {
                // App bundles are directories too: they must get a folder size rather than
                // an empty cell just because isPackage() treats them as files elsewhere.
                if let used = Self.volumeUsed(path) {
                    // a drive itself (in /Volumes, say): its used space at once, not a walk of the whole disk (issue 963)
                    cell.text = used == 0 ? "" : formatSize(bytes: used)
                } else if let size = Self.rememberedSize(Self.sizeKey(path), path: path) {
                    cell.text = formatSize(bytes: size)
                } else if Self.sizing.contains(Self.sizeKey(path)) {
                    cell.text = String(localized: "Calculating…")
                } else if AppSettings.autoFolderSizes, AppSettings.folderSizesAtDriveTop || !showsVolumeRoot, AppSettings.folderSizesOnNetwork || !onNetwork {
                    // Files › Calculate folder sizes: asked for as soon as the row shows
                    cell.text = String(localized: "Calculating…")
                    DispatchQueue.main.async { [weak self] in self?.calculateSize(path) }
                } else {
                    cell.text = String(localized: "Calculate size")
                    cell.isLink = true
                    cell.onClick = { [weak self] in self?.calculateSize(path) }
                }
            } else {
                cell.text = item.isDir ? "" : display.size(item)
            }
        case .name: break
        }
        return cell
    }

    /// Sizes on disk and in bytes are kept apart.
    /// A drive's used space when `path` is the top of a drive (a mount point, or a link to one
    /// such as /Volumes/Macintosh HD), else nil; asked once per path.
    private static var volumeUsedCache: [String: UInt64?] = [:]
    static func volumeUsed(_ path: String) -> UInt64? {
        // Krenaktron fork: on a share only its top is a drive, and its figures are known without asking the computer (Mounts)
        if path.hasPrefix("/Volumes/"), let m = Mounts.network(holding: path) {
            return m.path == path && m.total >= m.free ? m.total - m.free : nil
        }
        if let c = volumeUsedCache[path] { return c }
        let u = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        var used: UInt64?
        if let v = try? u.resourceValues(forKeys: [.isVolumeKey, .volumeIsBrowsableKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
            v.isVolume == true {
            // a drive macOS hides (Recovery) gets no number: its figures are the whole APFS container's
            if v.volumeIsBrowsable == false {
                used = 0
            } else if let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacity, total >= free {
                used = UInt64(total - free)
            }
        }
        volumeUsedCache[path] = used
        return used
    }

    private static func sizeKey(_ path: String) -> String { (AppSettings.folderSizeOnDisk ? "disk:" : "") + path }

    /// The walks run here; the core lets two at a time touch each drive, so a long list doesn't
    /// swamp a disk, and a walk stuck on one drive (a share that stopped answering) no longer
    /// keeps the others at "Calculating…" (issue 963): this queue only has to leave room for them.
    private static let sizeQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 8
        q.qualityOfService = .utility
        return q
    }()

    private func calculateSize(_ path: String) {
        let key = Self.sizeKey(path)
        guard !Self.sizing.contains(key), Self.rememberedSize(key, path: path) == nil else { return }
        Self.sizing.insert(key)
        reloadSize(of: path)
        let onDisk = AppSettings.folderSizeOnDisk
        Self.sizeQueue.addOperation {
            let size = onDisk ? Self.sizeOnDisk(path) : folderSize(path: path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Self.sizing.remove(key)
                    Self.remember(key, path: path, size: size)
                    // every list showing the folder (another tab, the other pane, a search)
                    NotificationCenter.default.post(name: .rfFolderSized, object: path)
                }
            }
        }
    }

    /// What a folder takes on the disk (allocated blocks, clones and sparse files as they are).
    /// What a folder takes on the disk (allocated blocks), on its own disk only (rf-mac).
    nonisolated private static func sizeOnDisk(_ path: String) -> UInt64 {
        folderSizeWith(path: path, onDisk: true)
    }

    /// The folder shown is on a network share (its sizes are counted only when asked, unless
    /// Settings › Files › On network drives too); worked out once per folder.
    private var networkCache: (URL, Bool)?
    var onNetwork: Bool {
        guard let url, url.isFileURL else { return false }
        if let c = networkCache, c.0 == url { return c.1 }
        let net = Mounts.network(holding: url.path) != nil || (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
        networkCache = (url, net)
        return net
    }

    /// The folder shown is a disk's top (/, a USB stick's root): there the folders' sizes add
    /// up to the whole disk, so they are not worked out by themselves, only on "Calculate size"
    /// (issue 324: the root of Macintosh HD kept every core busy).
    var showsVolumeRoot: Bool {
        guard let url, url.isFileURL else { return false }
        if url.path == "/" { return true }
        if let m = Mounts.network(holding: url.path) { return m.path == url.path }
        return (try? url.resourceValues(forKeys: [.isVolumeKey]).isVolume) ?? false
    }

    /// Redraws the size cell of `path` wherever it is shown here. Search results and
    /// subfolder views list items of other folders, so the row is found by its path, not
    /// by its name in this folder (issue 963: such a row stayed at "Calculating…").
    private func reloadSize(of path: String) {
        guard let folder, viewMode == .details else { return }
        let col = table.column(withIdentifier: .init(ListColumn.size.rawValue))
        guard col >= 0 else { return }
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        var rows = IndexSet()
        for row in visible.location..<(visible.location + visible.length) where folder.childPath(row: UInt32(row)) == path {
            rows.insert(row)
        }
        if !rows.isEmpty { table.reloadData(forRowIndexes: rows, columnIndexes: [col]) }
    }

    @objc private func folderSized(_ note: Notification) {
        guard let path = note.object as? String else { return }
        // sorted by size: the folder takes its place once counted (a burst of them, once)
        if sortKey == .size || groupBy.column == .size, folder != nil, archive == nil {
            resortSoon?.cancel()
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.rearrange() } }
            resortSoon = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        } else {
            reloadSize(of: path)
        }
    }
    private var resortSoon: DispatchWorkItem?
    /// Krenaktron fork: the tiles being dragged, dimmed until the drag ends.
    private var draggedTiles: Set<IndexPath> = []
    /// Krenaktron fork: the drag pictures and where the drag started (screen), for the short slide
    /// back after a drop that moved nothing (`slideBack`).
    private var dragPictures: [NSImage] = []
    private var dragStart: NSPoint = .zero
    /// Krenaktron fork: the folders picked, watched for Ungroup folder (`watchPickedFolders`).
    private var pickedWatchers: [URL: DirectoryWatcher] = [:]

    func tableViewSelectionDidChange(_ notification: Notification) {
        selectionChanged()
        if !selecting { pickColumn() }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        dragWriter(row: row)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        dragBegan(rows: Array(rowIndexes))
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        ArchiveDrag.current = nil
    }

    /// A row as it is dragged: its file, or, inside an archive, a promise of the member.
    fileprivate func dragWriter(row: Int) -> NSPasteboardWriting? {
        if let archive {
            guard let item = folder?.item(row: UInt32(row)) else { return nil }
            return ArchiveDrag.provider(archive.archive, inner: innerPath(row) ?? archive.place.child(item.name), isDir: item.isDir)
        }
        return folder.flatMap { Self.itemURL($0, row) as NSURL? }
    }

    /// Inside an archive, the members dragged, for a drop elsewhere in the app.
    fileprivate func dragBegan(rows: [Int]) {
        guard let archive, let folder else { return ArchiveDrag.current = nil }
        let inner = rows.compactMap { innerPath($0) }
        ArchiveDrag.current = inner.isEmpty ? nil : ArchiveDrag.Members(archive: archive.archive, inner: inner, name: archive.place.archive.lastPathComponent)
    }

    // MARK: Quick Look

    private var previewURLs: [URL] = []

    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func refreshQuickLook() {
        if let archive {
            previewURLs = []
            guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible, panel.dataSource === self
            else { return }
            let wanted = selectedInner(archive)
            extractSelected(from: archive, preview: true) { [weak self] urls in
                guard let self, self.archive.map({ self.selectedInner($0) }) == wanted else { return }
                self.previewURLs = urls
                panel.reloadData()
            }
            return
        }
        previewURLs = selectedURLs
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible,
            panel.dataSource === self
        else { return }
        panel.reloadData()
    }

    func beginQuickLook(_ panel: QLPreviewPanel) {
        previewURLs = archive == nil ? selectedURLs : []
        panel.dataSource = self
        panel.delegate = self
        if archive != nil { DispatchQueue.main.async { self.refreshQuickLook() } }
    }

    func endQuickLook(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewURLs[index] as NSURL
    }

    /// Arrow keys pressed while the panel is in front still move through the list.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        (viewMode == .details ? table as NSView : tiles).keyDown(with: event)
        return true
    }

    // MARK: keys (shared by the table and the grid)

    /// Space toggles Quick Look, Enter opens, F2 renames, Backspace goes back and ⌘⌫ / Delete
    /// moves to the Trash, as in the Windows app (on a Mac keyboard). False: not ours.
    func handleKey(_ event: NSEvent) -> Bool {
        if card.blocksFileInteraction {
            if event.charactersIgnoringModifiers == "\u{7f}", event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty { onBack?() }
            return true
        }
        cancelClickRename()
        cancelBulkClick()
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers ?? ""
        switch (chars, mods) {
        // Krenaktron fork: a space in the middle of a name being typed belongs to it, when some name goes on so
        case (" ", []) where typeSelect(" "): return true
        case (" ", []): toggleQuickLook()
        case ("\r", []), ("\u{3}", []): openSelected()
        case (String(Character(UnicodeScalar(NSF2FunctionKey)!)), _): beginRename()
        case ("\u{7f}", []): onBack?()
        // Columns: → goes into the selected folder, ← back out to the parent
        case (String(Character(UnicodeScalar(NSRightArrowFunctionKey)!)), _) where viewMode == .columns && millerNext.dir != nil:
            selectFirstIn = millerNext.dir
            onOpenFolder?(millerNext.dir!)
        case (String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)), _) where viewMode == .columns:
            // out of a folder, its column opens again at the right: the folder is marked whatever the setting
            (onColumnsBack ?? onGoUp)?()
        case ("\u{7f}", [.command]), (String(Character(UnicodeScalar(NSDeleteFunctionKey)!)), _): trashSelected()
        case _ where AppSettings.typeToFilter && mods.subtracting([.shift, .capsLock]).isEmpty && !pageShown:
            // Settings › Typing in a folder › Filters this folder: a letter starts the filter box
            guard let text = event.characters, let c = text.unicodeScalars.first, text.unicodeScalars.count == 1,
                c.value >= 0x21, !(0xF700...0xF8FF).contains(c.value) else { return false }
            onTypeToFilter?(text)
        // Krenaktron fork: … › Selects the item whose name starts with those letters, in the five views
        case _ where mods.subtracting([.shift, .capsLock, .numericPad]).isEmpty && !pageShown && Self.isText(event.characters):
            _ = typeSelect(event.characters ?? "")
            return true
        default:
            typed = ""
            return false
        }
        typed = ""
        return true
    }

    // MARK: Krenaktron fork: typing selects the item whose name starts with the letters (crates/rf-mac/src/typeselect.rs)

    /// How long the letters typed wait for the next one, as measured in the Finder (between 1.0 and 1.2 s).
    static let typingPause: TimeInterval = 1.1
    /// The letters typed so far, when the last one was typed, and the item they selected.
    private var typed = ""
    private var typedAt = Date.distantPast
    private var typedItem: UInt32?

    private static func isText(_ s: String?) -> Bool {
        guard let s, let c = s.unicodeScalars.first else { return false }
        return c.value > 0x20 && c.value != 0x7F && !(0xF700...0xF8FF).contains(c.value)
    }

    /// A letter typed in the list: what was typed selects its item. The grids never had this and the table only selected
    /// what matched; one way for the five views. A space counts only in the middle of a name (false: not taken).
    private func typeSelect(_ letter: String) -> Bool {
        guard let folder else { return false }
        let going = !typed.isEmpty && Date().timeIntervalSince(typedAt) < Self.typingPause
        let skip = foldedRows.map(UInt32.init)
        if letter == " " {
            guard going, folder.typeSelect(typed: typed + letter, after: nil, nearest: false, skip: skip) != nil else { return false }
        }
        // the same letters again after the pause, their item still the one selected: the next one that starts so
        let selected = selectedRows.count == 1 ? selectedRows.first.map(UInt32.init) : nil
        let again = !going && typed == letter && typedItem != nil && selected.map { folder.itemsAt(rows: [$0]).first } == typedItem
        typed = going ? typed + letter : letter
        typedAt = Date()
        guard let row = folder.typeSelect(typed: typed, after: again ? selected : nil, nearest: true, skip: skip) else { return true }
        typedItem = folder.itemsAt(rows: [row]).first
        guard selectedRows != IndexSet(integer: Int(row)) else { return true }
        selectRows(IndexSet(integer: Int(row)), scrollToFirst: true)
        if viewMode.isGrid { selectionChanged() } else { pickColumn() }
        return true
    }

    // MARK: grid data

    func numberOfSections(in collectionView: NSCollectionView) -> Int { max(gridStarts.count, 1) }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        let n = Int(displayedFolder?.count() ?? 0)
        guard gridStarts.indices.contains(section) else { return section == 0 ? n : 0 }
        // a folded group shows its header alone
        if gridTitles.indices.contains(section), collapsedGroups.contains(gridTitles[section]) { return 0 }
        let end = section + 1 < gridStarts.count ? gridStarts[section + 1] : n
        return max(end - gridStarts[section], 0)
    }

    /// A group's header in the grid (736ae68): its title in the accent, a line after it.
    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath) -> NSView {
        let v = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: GridGroupHeader.id, for: indexPath) as! GridGroupHeader
        let title = gridTitles.indices.contains(indexPath.section) ? gridTitles[indexPath.section] : ""
        v.title = title
        v.count = groupCounts[title]
        v.folded = collapsedGroups.contains(title)
        v.onClick = { [weak self] in self?.toggleGroup(title) }
        return v
    }

    /// The grid's row (the folder's) for an index path, and back: with groups, each group is a
    /// section starting at its first row.
    func gridRow(_ p: IndexPath) -> Int { (gridStarts.indices.contains(p.section) ? gridStarts[p.section] : 0) + p.item }

    func gridPath(_ row: Int) -> IndexPath {
        var lo = 0, hi = gridStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if gridStarts[mid] <= row { lo = mid } else { hi = mid - 1 }
        }
        let start = gridStarts.indices.contains(lo) ? gridStarts[lo] : 0
        return IndexPath(item: row - start, section: max(lo, 0))
    }

    // MARK: List, column by column (folder_view.rs `list_column_widths`)

    /// Empty room kept after the last item (below it, or right of List's last column), so a
    /// full folder still has somewhere to right-click for its own menu (Open in Terminal, New,
    /// Paste…).
    static let tailRoom: CGFloat = 56

    /// List without groups fills column by column and scrolls sideways, as on Windows.
    var listByColumns: Bool { viewMode == .list && gridTitles.isEmpty }

    /// How many rows a List column holds in the height there is.
    var listRowsPerColumn: Int {
        let h = tileScroll.contentSize.height - 2 * TileMetrics.padY
        let rowH = ViewMode.list.cellSize.height
        return max(Int((h + TileMetrics.gap) / (rowH + TileMetrics.gap)), 1)
    }

    /// Each column's width, kept until the folder, the names or the height change.
    var listWidths: (rows: Int, count: Int, widths: [CGFloat])?

    private func listColumnWidth(_ column: Int) -> CGFloat {
        let n = Int(folder?.count() ?? 0), rows = listRowsPerColumn
        if listWidths == nil || listWidths?.rows != rows || listWidths?.count != n {
            var widths: [CGFloat] = []
            let font = Metrics.textSm
            if let folder = displayedFolder, n <= 4000 {
                var start = 0
                while start < n {
                    var most: CGFloat = 0
                    for r in start..<min(start + rows, n) {
                        if let item = folder.item(row: UInt32(r)) { most = max(most, Draw.textWidth(display.name(item), font: font)) }
                    }
                    // the icon, the gaps and the padding (LIST_CELL_CHROME), within 140…460
                    widths.append(min(max(ceil(most) + 8 + 20 + 8 + 8 + 12, 140), 460))
                    start += rows
                }
            }
            listWidths = (rows, n, widths)
        }
        let w = listWidths?.widths ?? []
        return w.indices.contains(column) ? w[column] : ViewMode.list.cellSize.width
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
        let size = viewMode.cellSize
        guard listByColumns else { return size }
        return NSSize(width: listColumnWidth(indexPath.item / listRowsPerColumn), height: size.height)
    }

    /// Appearance › Alternating row colors, in List: whether a tile stands on a shaded line, every
    /// other line of its group counted from the group's first (by the tile's place, so it holds
    /// both when the List fills column by column and row by row).
    func onStripedLine(_ item: NSCollectionViewItem) -> Bool {
        guard viewMode == .list, AppSettings.alternatingRows, let at = tiles.indexPath(for: item),
            let first = tiles.layoutAttributesForItem(at: IndexPath(item: 0, section: at.section))?.frame
        else { return false }
        let pitch = ViewMode.list.cellSize.height + TileMetrics.gap
        return Int((abs(item.view.frame.minY - first.minY) / pitch).rounded()) % 2 == 1
    }

    /// The details box for a row (Settings › Files › Show details on hover).
    func hoverDetails(row: Int) -> String? {
        guard let folder, archive == nil, let item = folder.item(row: UInt32(row)), let p = folder.childPath(row: UInt32(row)) else { return nil }
        // Krenaktron fork: on a network share, what the list knows (the rest would open the file with the window waiting)
        if Mounts.network(holding: p) != nil {
            var lines = [display.name(item), display.kind(item)]
            if !item.isDir { lines.append(display.size(item)) }
            lines.append(display.date(item.modifiedMs))
            return lines.filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return PreviewPane.hoverDetails(URL(fileURLWithPath: p), folder: item.isDir)
    }

    @objc func updateChanged() { status.update = Updater.ready }

    /// Hidden items and items cut but not yet pasted are drawn faded.
    func faded(_ item: FileItem, row: Int) -> Bool {
        item.hidden || (!Clipboard.cutPaths.isEmpty && folder?.childPath(row: UInt32(row)).map(Clipboard.isCut) == true)
    }

    /// Krenaktron fork: after the scroll views have taken the new kind of bar.
    @objc func scrollBarsChanged() {
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.card.needsLayout = true } }
    }

    /// A cut was made, pasted or replaced: the rows shown fade or come back.
    @objc func cutChanged() {
        // Krenaktron fork: the selection stays (owner, 2026-12-23): making the tiles anew took it away
        if viewMode.isGrid {
            for case let item as TileItem in tiles.visibleItems() {
                guard let at = tiles.indexPath(for: item), let entry = displayedFolder?.item(row: UInt32(gridRow(at))) else { continue }
                item.tile.alphaValue = entry.hidden || Clipboard.isCut(item.path) ? 0.6 : 1
            }
        } else if table.numberOfRows > 0 {
            let rows = table.rows(in: table.visibleRect), selected = table.selectedRowIndexes
            selecting = true
            defer { selecting = false }
            table.reloadData(forRowIndexes: notEdited(IndexSet(integersIn: rows.location..<rows.location + rows.length)), columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            if table.selectedRowIndexes != selected { table.selectRowIndexes(selected, byExtendingSelection: false) }
        }
        millerLeft.forEach { $0.needsDisplay = true; $0.documentView?.needsDisplay = true }
        millerNext.documentView?.needsDisplay = true
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: TileItem.id, for: indexPath) as! TileItem
        let row = gridRow(indexPath)
        guard let folder = displayedFolder, let entry = folder.item(row: UInt32(row)), let path = folder.childPath(row: UInt32(row)) else {
            return item
        }
        item.path = path
        let tile = item.tile
        tile.style = viewMode
        if renaming?.row != row { Self.plainLabel(tile.label) }
        tile.label.stringValue = display.name(entry)
        // Krenaktron fork: tag dots (Extras.swift)
        tile.tagColors = AppSettings.showTagColors ? tagColorsByName[tagKey(entry.name, row: row)] ?? [] : []
        if viewMode == .cards {
            var facts = [display.kind(entry)]
            if !entry.isDir { facts.append(display.size(entry)) }
            // Krenaktron fork: a folder's item count, when it is known (asked for below)
            if entry.isDir, AppSettings.folderItemCount, let n = ItemCounts.cached(path, modifiedMs: entry.modifiedMs) {
                facts.append(ItemCounts.text(n))
            }
            facts.append(display.date(entry.modifiedMs))
            tile.facts.stringValue = facts.joined(separator: "\n")
            tile.facts.textColor = Palette.of(collectionView).textSecondary
        }
        tile.label.textColor = Palette.of(collectionView).text
        // Krenaktron fork: Settings › Files › Show the number of items in folders
        tile.itemInfoPath = path
        tile.itemInfo.textColor = Palette.of(collectionView).textSecondary
        let showCount = AppSettings.folderItemCount && entry.isDir
        tile.itemInfo.isHidden = !(showCount && viewMode == .tiles)
        tile.itemInfo.stringValue = ""
        if showCount {
            if let n = ItemCounts.cached(path, modifiedMs: entry.modifiedMs) {
                tile.itemInfo.stringValue = ItemCounts.text(n)
            } else {
                ItemCounts.count(path, modifiedMs: entry.modifiedMs) { [weak tile, weak collectionView] n in
                    guard let tile, tile.itemInfoPath == path else { return }
                    tile.itemInfo.stringValue = ItemCounts.text(n)
                    if self.viewMode == .cards, let cv = collectionView, let at = cv.indexPath(for: item) {
                        let selected = cv.selectionIndexPaths
                        cv.reloadItems(at: [at])
                        cv.selectionIndexPaths = selected
                    }
                }
            }
        }
        tile.isVideo = !entry.isDir && (UTType(filenameExtension: (entry.name as NSString).pathExtension)?.conforms(to: .movie) ?? false)
        tile.alphaValue = entry.hidden || Clipboard.isCut(path) ? 0.6 : 1
        tile.isSelected = item.isSelected
        tile.detailTip = AppSettings.hoverDetails ? { [weak self] in self?.hoverDetails(row: row) } : nil
        tile.onStripedLine = { [weak self, weak item] in item.map { self?.onStripedLine($0) ?? false } ?? false }
        let thumbKey = ThumbnailCache.key(path, size: entry.size, modifiedMs: entry.modifiedMs)
        item.thumbKey = thumbKey
        if AppSettings.showThumbnails, let thumb = ThumbnailCache.shared.cached(thumbKey) {
            tile.picture.image = thumb
            tile.isThumbnail = true
        } else {
            tile.picture.image = display.icon(entry, path: path)
            tile.isThumbnail = false
            let phone = archive.flatMap { $0.place.isPhone ? (archive: $0.archive, inner: innerPath(row) ?? $0.place.child(entry.name)) : nil }
            if !entry.isDir && AppSettings.showThumbnails && (archive == nil || phone != nil) {
                let scale = collectionView.window?.backingScaleFactor ?? 2
                ThumbnailCache.shared.request(path, key: thumbKey, scale: scale, for: item, phone: phone) { [weak item] image in
                    guard let item, item.thumbKey == thumbKey else { return }
                    item.tile.picture.image = image
                    item.tile.isThumbnail = true
                }
            }
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        dragWriter(row: gridRow(indexPath))
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        dragBegan(rows: indexPaths.map { gridRow($0) }.sorted())
        // Krenaktron fork: as in Finder, the tiles being dragged stay where they are, dimmed. The grid
        // hides them when the drag starts (right after this call), so they are shown again just after.
        draggedTiles = indexPaths
        cancelClickRename()
        cancelBulkClick()
        // Krenaktron fork: one item got the "pile" formation (measured: formation 2 with n = 1), which
        // draws the icon at its own size: with the interface at 90 % the picture grew as the drag
        // started. A single item keeps no formation. (A snapshot of the tile as picture came out blank.)
        if indexPaths.count == 1 { session.draggingFormation = .none }
        // A drop nowhere (or refused, like the grid's own background) slid the picture back to the tile
        // slowly (measured: animatesToStartingPositionsOnCancelOrFail was on); the tile is already in
        // its place, dimmed, so the picture just goes (the owner: the slow fade hurt the pace).
        session.animatesToStartingPositionsOnCancelOrFail = false
        // The picture is drawn by hand from the tile's icon and name, at the tile's place and size:
        // an image given as contents is fitted to the dragging frame, so it keeps the size the tile
        // has on screen. (The grid's own picture is drawn at 100 % and grew with the interface at
        // 90 %; a snapshot of the tile with cacheDisplay came out blank.) Frames are matched by
        // distance: they differ in the last decimals.
        var pictures: [(frame: NSRect, image: NSImage)] = []
        for i in indexPaths {
            guard let tile = collectionView.item(at: i)?.view as? TileView else { continue }
            let icon = tile.picture.image, iconFrame = tile.picture.frame
            let name = tile.label.attributedStringValue, nameFrame = tile.label.frame
            let flipped = tile.isFlipped
            let image = NSImage(size: tile.bounds.size, flipped: flipped) { _ in
                icon?.draw(in: iconFrame)
                name.draw(with: nameFrame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                return true
            }
            pictures.append((tile.frame, image))
        }
        dragPictures = pictures.map(\.image)
        dragStart = screenPoint
        session.enumerateDraggingItems(options: [], for: collectionView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            let f = item.draggingFrame
            if let p = pictures.first(where: { abs($0.frame.minX - f.minX) < 0.5 && abs($0.frame.minY - f.minY) < 0.5 }) {
                item.setDraggingFrame(p.frame, contents: p.image)
            }
        }
        let show = { [weak collectionView] in
            for i in indexPaths {
                guard let v = collectionView?.item(at: i)?.view else { continue }
                v.isHidden = false
                v.alphaValue = 0.4
            }
        }
        DispatchQueue.main.async(execute: show)
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        ArchiveDrag.current = nil
        // Krenaktron fork: no tile stays outlined as a drop target, and every tile is visible (the
        // dragged ones were never hidden: see willBeginAt; a moved one goes when the list is read again).
        endTileDrag(moved: operation.contains(.move) || operation.contains(.delete), by: NSPoint(x: screenPoint.x - dragStart.x, y: screenPoint.y - dragStart.y))
    }

    /// The end of a drag of tiles (also called by GhostTest.swift).
    func endTileDrag(_ picked: Set<IndexPath>? = nil, moved: Bool, by offset: NSPoint) {
        let collectionView = tiles
        if let picked { draggedTiles = picked }
        for item in collectionView.visibleItems() where item.highlightState == .asDropTarget { item.highlightState = .none }
        // Only the dragged tiles are touched, and they get their own look back by being configured
        // again (a hidden or cut file stays at 60 %: setting every tile to 1 erased that). After a
        // move the list is read again and they go; if they are still there a second later (a move
        // refused), they come back then.
        showTilesAfterDrag(draggedTiles)
        let dragged = draggedTiles
        draggedTiles = []
        let restore = { [weak collectionView] in
            guard let cv = collectionView else { return }
            let still = dragged.filter { $0.section < cv.numberOfSections && $0.item < cv.numberOfItems(inSection: $0.section) }
            guard !still.isEmpty else { return }
            // reloading an item drops its selection (measured: 1 selected before, 0 after): the
            // items dragged and dropped nowhere stay selected, as in Finder
            let selected = cv.selectionIndexPaths
            OpLog.gridDid = "\(still.count) tiles drawn again after a drag"
            cv.reloadItems(at: still)
            cv.selectionIndexPaths = selected
        }
        if moved {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: restore)
        } else {
            // Krenaktron fork: a drop that moved nothing: the picture slides back to its tile in
            // 0.2 s, easing out, and the dimmed tiles come back in a short fade (the owner: the
            // system's slide back was too slow, none at all too abrupt). A hidden or cut file fades
            // back to its own 60 %.
            slideBack(collectionView, tiles: dragged.sorted(), by: offset)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                for i in dragged {
                    guard let v = collectionView.item(at: i)?.view else { continue }
                    let row = gridRow(i)
                    let path = displayedFolder?.childPath(row: UInt32(row)) ?? ""
                    let faded = (displayedFolder?.item(row: UInt32(row))?.hidden ?? false) || Clipboard.isCut(path)
                    v.animator().alphaValue = faded ? 0.6 : 1
                }
            }, completionHandler: { MainActor.assumeIsolated { restore() } })
        }
    }
}

extension FileListController {
    /// Krenaktron fork: the tiles that were dragged are visible again.
    func showTilesAfterDrag(_ dragged: Set<IndexPath>) {
        // (only those: the grid also keeps tiles it hid itself, to use again)
        for at in dragged { tiles.item(at: at)?.view.isHidden = false }
    }

    /// Krenaktron fork: each drag picture, in a small borderless window where the drop left it, slides
    /// back onto its tile and fades out as it lands.
    fileprivate func slideBack(_ cv: NSCollectionView, tiles: [IndexPath], by offset: NSPoint) {
        guard let window = cv.window else { return }
        for (n, i) in tiles.enumerated() where n < dragPictures.count {
            guard let v = cv.item(at: i)?.view else { continue }
            let end = window.convertToScreen(v.convert(v.bounds, to: nil))
            let start = end.offsetBy(dx: offset.x, dy: offset.y)
            let ghost = NSWindow(contentRect: start, styleMask: .borderless, backing: .buffered, defer: false)
            ghost.isReleasedWhenClosed = false
            ghost.backgroundColor = .clear
            ghost.isOpaque = false
            ghost.hasShadow = false
            ghost.ignoresMouseEvents = true
            ghost.level = .floating
            let image = NSImageView(frame: NSRect(origin: .zero, size: start.size))
            image.image = dragPictures[n]
            image.imageScaling = .scaleAxesIndependently
            image.autoresizingMask = [.width, .height]
            ghost.contentView = image
            ghost.alphaValue = 0.8
            ghost.orderFront(nil)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                ghost.animator().setFrame(end, display: true)
                ghost.animator().alphaValue = 0
            }, completionHandler: { MainActor.assumeIsolated { ghost.orderOut(nil) } })
        }
        dragPictures = []
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}

/// Widths the user dragged columns to (the others are automatic). A double click on a
/// column's edge forgets its width.
@MainActor
enum ColumnWidths {
    private static let key = "columnWidths"

    static func get(_ col: ListColumn) -> CGFloat? {
        (UserDefaults.standard.dictionary(forKey: key)?[col.rawValue] as? Double).map { CGFloat($0) }
    }

    static func set(_ col: ListColumn, _ width: CGFloat?) {
        var d = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        d[col.rawValue] = width.map { Double($0) }
        UserDefaults.standard.set(d, forKey: key)
    }
}

// MARK: - drops

extension FileListController {
    /// The files on a drag's pasteboard.
    static func droppedURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    /// Copy or move, as Finder decides it: ⌥ copies, ⌘ moves, else a move within a volume and a
    /// copy across volumes.
    static func dropKind(_ info: NSDraggingInfo, _ urls: [URL], into dest: URL) -> Transfer.Kind {
        let mods = NSEvent.modifierFlags
        if mods.contains(.option) { return .copy }
        if mods.contains(.command) { return .move }
        switch AppSettings.plainDrag {
        case "move": return .move
        case "copy": return .copy
        default: return Transfer.defaultKind(urls, into: dest)
        }
    }

    /// A drop that asks what to do: one made with the right button, or any plain one when
    /// Settings › Dragging and dropping says "Ask with a menu".
    static func dropAsks() -> Bool {
        if RightDrag.active { return true }
        return AppSettings.plainDrag == "ask" && NSEvent.modifierFlags.intersection([.option, .command]).isEmpty
    }

    /// The right-button drop's menu at the pointer: Move here, Copy here, Make alias here.
    func askDrop(_ urls: [URL], into dest: URL, in view: NSView) {
        let b = MenuBuilder()
        let auto = Transfer.defaultKind(urls, into: dest)
        b.add(String(localized: "Move here"), "move") { [weak self] in
            self?.transfer(urls, into: dest, kind: .move, selectHere: dest == self?.url)
        }
        b.add(String(localized: "Copy here"), "copy") { [weak self] in
            self?.transfer(urls, into: dest, kind: .copy, selectHere: dest == self?.url)
        }
        b.add(String(localized: "Make alias here"), "link") { [weak self] in
            self?.run { try urls.map { try FileOps.makeAlias($0, in: dest) } } done: { made in
                FileUndo.shared.record(.trash(made), title: String(localized: "Make Alias"))
                if dest == self?.url { self?.reloadSelecting(made.map(\.lastPathComponent)) }
            }
        }
        b.separator()
        b.add(String(localized: "Cancel")) {}
        let menu = b.done()
        // the item the drop would do by itself comes first in bold, as Windows shows it
        if let first = menu.items.first(where: { $0.title == (auto == .copy ? String(localized: "Copy here") : String(localized: "Move here")) }) {
            first.attributedTitle = NSAttributedString(string: first.title, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)])
        }
        let at = view.convert(view.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        DispatchQueue.main.async { menu.popUp(positioning: nil, at: at, in: view) }
    }

    /// The folder a drop lands in: the folder row under the pointer, else the folder shown.
    fileprivate func dropTarget(row: Int?) -> URL? {
        guard archive == nil, let folder, let url else { return nil }
        if isGathered && row == nil { return nil }
        if let row, row >= 0, let item = folder.item(row: UInt32(row)), item.isDir, !display.isPackage(item),
            let p = folder.childPath(row: UInt32(row))
        {
            return URL(fileURLWithPath: p)
        }
        return url
    }

    fileprivate func validate(_ info: NSDraggingInfo, into dest: URL?) -> NSDragOperation {
        // files dropped on an archive that can be edited go into the folder shown in it
        if archive != nil {
            let fromHere = info.draggingSource as AnyObject? === table || info.draggingSource as AnyObject? === tiles
            return archiveEditable && !fromHere && !Self.droppedURLs(info).isEmpty ? .copy : []
        }
        guard let dest else { return [] }
        // out of an archive: written out, then copied here
        if ArchiveDrag.carries(info) { return .copy }
        let urls = Self.droppedURLs(info)
        // from another app with no file of its own (a browser's picture, a mail's attachment)
        if urls.isEmpty, ForeignDrop.carries(info) { return .copy }
        // nothing into itself, nothing back where it already is
        let d = dest.standardizedFileURL.path
        guard !urls.isEmpty, !urls.contains(where: { let s = $0.standardizedFileURL.path; return d == s || d.hasPrefix(s + "/") }) else { return [] }
        if urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == dest.standardizedFileURL }) && Self.dropKind(info, urls, into: dest) == .move {
            return []
        }
        return Self.dropKind(info, urls, into: dest) == .copy ? .copy : .move
    }

    fileprivate func accept(_ info: NSDraggingInfo, into dest: URL?) -> Bool {
        if archive != nil {
            let urls = Self.droppedURLs(info).filter { !$0.path.hasPrefix(archive?.place.archive.path ?? "\u{0}") }
            guard archiveEditable, !urls.isEmpty, info.draggingSource as AnyObject? !== table, info.draggingSource as AnyObject? !== tiles else { return false }
            addToArchive(urls)
            return true
        }
        guard let dest, validate(info, into: dest) != [] else { return false }
        if ArchiveDrag.carries(info) {
            ArchiveDrag.drop(into: dest, window: card.window)
            return true
        }
        let urls = Self.droppedURLs(info)
        if urls.isEmpty, ForeignDrop.carries(info) {
            ForeignDrop.receive(info, into: dest) { [weak self] made, error in
                if let error { self?.onError?(error.localizedDescription) }
                guard !made.isEmpty else { return }
                FileUndo.shared.record(.trash(made), title: String(localized: "Drop"))
                if dest == self?.url { self?.reloadSelecting(made.map(\.lastPathComponent)) }
            }
            return true
        }
        if Self.dropAsks() {
            askDrop(urls, into: dest, in: viewMode == .details ? table : tiles)
            return true
        }
        transfer(urls, into: dest, kind: Self.dropKind(info, urls, into: dest), selectHere: dest == url)
        return true
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        let onFolder = op == .on && pointerOn(row: row, in: tableView, info) && dropTarget(row: row) != url
        if !onFolder { tableView.setDropRow(-1, dropOperation: .on) }
        return validate(info, into: dropTarget(row: onFolder ? row : nil))
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation op: NSTableView.DropOperation) -> Bool {
        accept(info, into: dropTarget(row: row >= 0 && op == .on && pointerOn(row: row, in: tableView, info) ? row : nil))
    }

    /// Krenaktron fork: whether the pointer is really over `row`. When a drop is refused where the
    /// pointer is (on empty space, between rows), the table asks again with the nearest row as
    /// "on", and the folder of the last row took a folder let go below the list: it seemed to vanish.
    private func pointerOn(row: Int, in table: NSTableView, _ info: NSDraggingInfo) -> Bool {
        table.row(at: table.convert(info.draggingLocation, from: nil)) == row
    }

    /// The same for the grids: the tile under the pointer is the one proposed.
    private func pointerOn(_ path: IndexPath, in grid: NSCollectionView, _ info: NSDraggingInfo) -> Bool {
        grid.indexPathForItem(at: grid.convert(info.draggingLocation, from: nil)) == path
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop info: NSDraggingInfo, proposedIndexPath path: AutoreleasingUnsafeMutablePointer<NSIndexPath>, dropOperation op: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let row = gridRow(path.pointee as IndexPath)
        let onFolder = op.pointee == .on && pointerOn(path.pointee as IndexPath, in: collectionView, info) && dropTarget(row: row) != url
        // Krenaktron fork: a drag from this grid over its own background moves nothing (it is already
        // here), so it is refused: proposing "before" made the grid open a gap and push the tiles
        // aside while dragging (the owner: "a jump"; the empty slot stayed on screen).
        if !onFolder, (info.draggingSource as AnyObject?) === collectionView { return [] }
        if !onFolder { op.pointee = .before }
        return validate(info, into: dropTarget(row: onFolder ? row : nil))
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath: IndexPath, dropOperation op: NSCollectionView.DropOperation) -> Bool {
        accept(info, into: dropTarget(row: op == .on && pointerOn(indexPath, in: collectionView, info) ? gridRow(indexPath) : nil))
    }
}

// MARK: - scroll bars

extension FileListController {
    /// Appearance › Show scroll bars.
    func applyScrollBars() {
        for s in [scroll, tileScroll] {
            s.hasVerticalScroller = AppSettings.showScrollBars
        }
    }
}

// MARK: - layout per folder, grouping, extra columns

extension FileListController {
    /// The table's columns: Name, then those turned on (Settings › Layout › Details columns).
    func rebuildColumns() {
        for c in table.tableColumns { table.removeTableColumn(c) }
        columnsGathered = isGathered
        columnsRecents = SmartFolder.isRecents(url)
        columnsCloud = isCloudFolder
        let cols = [ListColumn.name] + (columnsRecents ? [.opened] : []) + (isGathered ? [.folder] : []) + AppSettings.columns + (columnsCloud ? [.status] : [])
        for (i, col) in cols.enumerated() {
            let c = NSTableColumn(identifier: .init(col.rawValue))
            c.width = col.defaultWidth + (col == .name ? ListGeometry.lead : 0) + (i == cols.count - 1 ? geometry.trail : 0)
            c.minWidth = col == .name ? 120 + ListGeometry.lead : 56
            c.resizingMask = col == .name ? .autoresizingMask : .userResizingMask
            c.isHidden = col != .name && viewMode == .columns
            table.addTableColumn(c)
        }
        header.needsDisplay = true
    }

    /// Sorts the folder; a grouping sorts by what it groups by (folders stay first only where
    /// that keeps the groups whole), and inside each group by the column the user picked.
    func arrange(_ folder: Folder) {
        let column = groupBy.column?.sort ?? sortKey.sort
        let first = [.date, .name].contains(groupBy) ? false : foldersFirst
        let asc = groupBy == .date ? false : (groupBy == .none ? ascending : (groupBy.column == sortKey ? ascending : groupBy.column?.startsAscending ?? true))
        // a grouped list sorts each group's items by the column picked, when it is another one
        let within = groupBy.column.flatMap { $0 == sortKey ? nil : sortKey.sort }
        // by size, the folders go by the sizes worked out for them, those not counted yet last (issue 1348)
        if column == .size, archive == nil {
            var sizes: [String: UInt64] = [:]
            for row in 0..<folder.count() {
                guard let item = folder.item(row: row), item.isDir, let path = folder.childPath(row: row) else { continue }
                if let size = Self.volumeUsed(path) ?? Self.rememberedSize(Self.sizeKey(path), path: path) { sizes[item.name] = size }
            }
            folder.setDirSizes(sizes: sizes)
        }
        folder.arrange(column: column, ascending: asc, foldersFirst: first, showHidden: showHidden, filter: filter,
            thenColumn: within, thenAscending: ascending)
        foldGroups(folder)
        // the header marks the column picked (the one sorting inside the groups, when grouped)
        header.sortKey = within == nil ? (groupBy.column ?? sortKey) : sortKey
        header.ascending = within == nil ? asc : ascending
    }

    func computeGroups() {
        // a view without groups shows every row again
        if isFolded, !groupsApply, let folder { arrange(folder) }
        groupTitles = [:]
        foldedRows = []
        gridStarts = [0]
        gridTitles = []
        let grid = viewMode.isGrid
        defer {
            // the grid's sections carry headers only when there are groups
            let size = NSSize(width: 0, height: gridTitles.isEmpty ? 0 : GroupMetrics.header)
            if tileLayout.headerReferenceSize != size { tileLayout.headerReferenceSize = size }
            // Krenaktron fork: List scrolls sideways without groups and down with them: the card sets it when it lays out
            if viewMode == .list, (tileLayout.scrollDirection == .horizontal) != listByColumns { card.needsLayout = true }
        }
        guard groupBy != .none, viewMode == .details || grid, let folder else { return }
        var last: String?
        for r in 0..<folder.count() {
            guard let item = folder.item(row: r) else { continue }
            let t = Grouping.title(item, by: groupBy, display: display)
            if t != last {
                groupTitles[Int(r)] = t
                if collapsedGroups.contains(t) { foldedRows.insert(Int(r)) }
            }
            last = t
        }
        if grid {
            let starts = groupTitles.keys.sorted()
            if !starts.isEmpty {
                gridStarts = starts
                gridTitles = starts.map { groupTitles[$0] ?? "" }
            }
            groupTitles = [:]
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if foldedRows.contains(row) { return GroupMetrics.header }
        return Metrics.rowHeight + (groupTitles[row] == nil ? 0 : GroupMetrics.header)
    }

    /// A folded group's row is its header: it cannot be selected.
    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        foldedRows.isEmpty ? proposed : proposed.subtracting(IndexSet(foldedRows))
    }

    // MARK: folding groups

    /// Whether the folder is shown in groups (the "all groups" button and key apply).
    var groupsApply: Bool { groupBy != .none && (viewMode == .details || viewMode.isGrid) }

    var allGroupsFolded: Bool { !groupCounts.isEmpty && groupCounts.keys.allSatisfy(collapsedGroups.contains) }

    /// Folds a group, or opens it again.
    func toggleGroup(_ title: String) {
        if collapsedGroups.contains(title) { collapsedGroups.remove(title) } else { collapsedGroups.insert(title) }
        rearrange()
        updateCommands()
    }

    /// Folds every group, or opens them all when all are folded (⌃⇧G, as Ctrl+Shift+G on Windows).
    func toggleAllGroups() {
        guard groupsApply, !groupCounts.isEmpty else { return }
        if allGroupsFolded { collapsedGroups.subtract(groupCounts.keys) } else { collapsedGroups.formUnion(groupCounts.keys) }
        rearrange()
        updateCommands()
    }

    /// Counts the groups and takes the items of folded ones out of the rows shown, all but each
    /// group's first (which carries the header). Runs right after `Folder.arrange`.
    private func foldGroups(_ folder: Folder) {
        groupCounts = [:]
        isFolded = false
        guard groupsApply else { return }
        var drop: [UInt32] = []
        var last: String?
        for r in 0..<folder.count() {
            guard let item = folder.item(row: r) else { continue }
            let t = Grouping.title(item, by: groupBy, display: display)
            groupCounts[t, default: 0] += 1
            if t == last, collapsedGroups.contains(t) { drop.append(r) }
            last = t
        }
        if !drop.isEmpty {
            folder.fold(rows: drop)
            isFolded = true
        }
    }

    /// Tags and Git states for the folder, read off the main thread when their columns are on.
    func loadColumnData(_ dir: URL) {
        tagsByName = [:]
        gitByName = [:]
        propsByName = [:]
        tagColorsByName = [:]
        guard archive == nil else { return }
        let wantTags = AppSettings.showsColumn(.tags), wantGit = AppSettings.showsColumn(.git)
        let props = ListColumn.optional.filter { $0.isProperty && AppSettings.showsColumn($0) }
        // Krenaktron fork: tag colours are read for every view, not only for the Tags column
        let wantColors = AppSettings.showTagColors
        let known = TagColors.knownColors()
        guard wantTags || wantGit || !props.isEmpty || wantColors else { return }
        // Krenaktron fork: a list gathered from many folders (a tag's page, a search, an instant
        // search, a smart folder) has no folder to read: its items' tags are read one by one, by
        // full path (at most `gatheredTagLimit` of them), and kept by path (2026-12-14: the tag
        // pages showed no dots)
        let gathered: [String]? = isGathered ? displayedFolder.map { f in
            (0..<min(Int(f.count()), Self.gatheredTagLimit)).compactMap { f.childPath(row: UInt32($0)) }
        } : nil
        DispatchQueue.global(qos: .utility).async {
            var tags: [String: String] = [:]
            var colors: [String: [Int]] = [:]
            if let gathered {
                let many = itemTags(paths: gathered)
                for t in many.found {
                    if wantTags { tags[t.item] = TagColors.names(of: t.data).joined(separator: ", ") }
                    if wantColors { colors[t.item] = TagColors.colors(of: t.data, known: known) }
                }
                for path in many.left {
                    if wantTags, let t = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.tagNamesKey]).tagNames, !t.isEmpty {
                        tags[path] = t.joined(separator: ", ")
                    }
                    if wantColors {
                        let c = TagColors.read(path, known: known)
                        if !c.isEmpty { colors[path] = c }
                    }
                }
            } else if wantColors {
                colors = TagColors.folder(dir, known: known)
            }
            if wantTags && gathered == nil, let tagged = folderTags(path: dir.path) {
                for t in tagged { tags[t.item] = TagColors.names(of: t.data).joined(separator: ", ") }
            } else if wantTags && gathered == nil {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
                for n in names {
                    if let t = try? dir.appendingPathComponent(n).resourceValues(forKeys: [.tagNamesKey]).tagNames, !t.isEmpty {
                        tags[n] = t.joined(separator: ", ")
                    }
                }
            }
            let git = wantGit && gathered == nil ? (GitStatus.read(dir) ?? [:]) : [:]
            let found = props.isEmpty || gathered != nil ? [:] : SpotlightProps.read(dir, props)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, self.url?.standardizedFileURL == dir.standardizedFileURL else { return }
                    self.tagsByName = tags
                    self.gitByName = git
                    self.propsByName = found
                    self.tagColorsByName = colors
                    // Krenaktron fork: Columns shows the open folder in the same table as Details.
                    // The cells are drawn again in place: a full reloadData here dropped the
                    // selection just made by → / ← or by opening the folder, with no highlight
                    // left and the next arrow starting over from the first item (2026-12-13)
                    if !self.viewMode.isGrid { self.redrawCellsKeepingSelection() } else { self.refreshTileTags() }
                }
            }
        }
    }

    /// Without the row whose name is being typed: asked for again, its field let go of the keyboard in the middle of the name (a new
    /// folder's, as soon as the folder's tag colours were read; owner's report, 2026-12-28). It is listed again when the name is done.
    private func notEdited(_ rows: IndexSet) -> IndexSet {
        guard editingName, let r = renaming else { return rows }
        return rows.subtracting([r.row])
    }

    /// Krenaktron fork: every cell of the table asks for its contents again (tags, Git, properties,
    /// tag colours), the rows and the selection staying as they are.
    private func redrawCellsKeepingSelection() {
        let selected = table.selectedRowIndexes
        let rows = table.numberOfRows, cols = table.numberOfColumns
        guard rows > 0, cols > 0 else { return }
        selecting = true
        defer { selecting = false }
        table.reloadData(forRowIndexes: notEdited(IndexSet(integersIn: 0..<rows)), columnIndexes: IndexSet(integersIn: 0..<cols))
        if table.selectedRowIndexes != selected { table.selectRowIndexes(selected, byExtendingSelection: false) }
    }

    /// Krenaktron fork: the tag dots of the tiles on screen, once their colours are read.
    private func refreshTileTags() {
        for case let item as TileItem in tiles.visibleItems() {
            guard let p = tiles.indexPath(for: item), let entry = displayedFolder?.item(row: UInt32(gridRow(p))) else { continue }
            item.tile.tagColors = AppSettings.showTagColors ? tagColorsByName[tagKey(entry.name, row: gridRow(p))] ?? [] : []
        }
    }

    /// Before a folder opens: its own layout (each folder keeps its own), else the defaults.
    func prepareLayout(for url: URL, tabView: ViewMode? = nil) {
        guard !AppSettings.syncLayout else { return }
        let l = FolderLayouts.get(url)
        // Krenaktron fork: a folder without a layout of its own opens in the tab's (Finder keeps the window's view)
        let mode = l?.view ?? tabView ?? AppSettings.defaultView
        if mode != viewMode {
            viewMode = mode
            applyViewModeQuietly()
        }
        sortKey = l?.sort ?? AppSettings.sortKey
        ascending = l?.ascending ?? !AppSettings.descending
        groupBy = l?.group ?? AppSettings.groupBy
    }

    /// Layout › Adaptive: a folder of mostly pictures and videos shows as tiles (unless it
    /// remembers a layout of its own).
    func adaptLayout(for url: URL) {
        guard AppSettings.adaptiveLayout, archive == nil, let folder,
            AppSettings.syncLayout || FolderLayouts.get(url) == nil
        else { return }
        let n = min(folder.count(), 300)
        guard n >= 4 else { return }
        let media: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp", "raw", "cr2", "nef", "arw", "dng",
                                  "mp4", "mov", "m4v", "avi", "mkv", "webm"]
        var count = 0
        for r in 0..<n where media.contains(folder.item(row: r)?.ext ?? "") { count += 1 }
        let want: ViewMode = Double(count) / Double(n) >= 0.6 ? .tiles : .details
        // a folder the user put in another grid style keeps it
        if want == .tiles && viewMode.isGrid { return }
        if want != viewMode {
            viewMode = want
            applyViewModeQuietly()
            reloadItems()
        }
    }

    /// Each folder keeps its own: the current layout is written for it.
    func rememberLayout() {
        // (results are not a folder: their layout is their tab's)
        guard !AppSettings.syncLayout, let url, url.isFileURL, archive == nil else { return }
        FolderLayouts.set(url, .init(view: viewMode, sort: sortKey, ascending: ascending, group: groupBy))
    }
}

// MARK: - progress in the status bar

extension FileListController {
    @objc func statusCenterChanged() {
        let running = StatusCenter.shared.cards.filter { $0.state == .running }
        ProgressCard.shared.update(running)
        guard AppSettings.progressPlace == "status", let card = running.first else {
            status.progress = ""
            status.progressFraction = nil
            return
        }
        var text = card.title
        if card.total > 0 { text += String(format: " — %d%%", Int(Double(card.done) / Double(card.total) * 100)) }
        if card.speed > 0 { text += " · " + formatSize(bytes: UInt64(card.speed)) + "/s" }
        if running.count > 1 { text += " (+\(running.count - 1))" }
        status.progress = text
        status.progressFraction = card.total > 0 ? Double(card.done) / Double(card.total) : nil
    }


}

/// Advanced › Show progress › On a floating card: a small card at the bottom right of the
/// front window while something is being copied.
@MainActor
final class ProgressCard {
    static let shared = ProgressCard()
    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()

    func update(_ running: [StatusCenter.Card]) {
        guard AppSettings.progressPlace == "card", let card = running.first, let window = NSApp.keyWindow ?? NSApp.mainWindow else {
            panel?.orderOut(nil)
            return
        }
        let p = panel ?? make()
        var text = card.title
        if card.speed > 0 { text += "\n" + formatSize(bytes: UInt64(card.speed)) + "/s" }
        if running.count > 1 { text += "  (+\(running.count - 1))" }
        label.stringValue = text
        bar.isIndeterminate = card.total == 0
        bar.doubleValue = card.total > 0 ? Double(card.done) / Double(card.total) * 100 : 0
        let f = window.frame
        p.setFrameOrigin(NSPoint(x: f.maxX - p.frame.width - 20, y: f.minY + 20))
        if !p.isVisible { p.orderFront(nil) }
        if p.parent == nil { window.addChildWindow(p, ordered: .above) }
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 74), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.backgroundColor = .clear
        p.hasShadow = true
        let glass = NSGlassEffectView(frame: p.contentView!.bounds)
        glass.cornerRadius = 14
        glass.autoresizingMask = [.width, .height]
        let content = NSView(frame: glass.bounds)
        label.frame = NSRect(x: 14, y: 26, width: 272, height: 38)
        label.font = Metrics.textXs
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingMiddle
        bar.frame = NSRect(x: 14, y: 12, width: 272, height: 8)
        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 100
        content.addSubview(label)
        content.addSubview(bar)
        glass.contentView = content
        p.contentView = glass
        panel = p
        return p
    }
}

/// The property columns' values (Windows' "More columns…"), read from Spotlight's metadata.
enum SpotlightProps {
    /// For each item in `dir` that has any of `columns`: its texts. Blocks: off the main thread.
    nonisolated static func read(_ dir: URL, _ columns: [ListColumn]) -> [String: [ListColumn: String]] {
        // a Windows computer has no Spotlight: each file was opened through the share for nothing
        if servedFolder(path: dir.path) { return [:] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var out: [String: [ListColumn: String]] = [:]
        // a folder of many thousands: only the first 5000 are read, so it never holds up
        for n in names.prefix(5000) {
            let path = dir.appendingPathComponent(n).path
            guard let md = MDItemCreate(nil, path as CFString) else { continue }
            func value(_ key: CFString) -> Any? { MDItemCopyAttribute(md, key) }
            var row: [ListColumn: String] = [:]
            for c in columns {
                switch c {
                case .dimensions:
                    if let w = value(kMDItemPixelWidth) as? Int, let h = value(kMDItemPixelHeight) as? Int { row[c] = "\(w) × \(h)" }
                case .duration:
                    if let s = value(kMDItemDurationSeconds) as? Double, s > 0 {
                        let t = Int(s.rounded())
                        row[c] = t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
                    }
                case .artist:
                    if let a = value(kMDItemAuthors) as? [String], !a.isEmpty { row[c] = a.joined(separator: ", ") }
                case .album:
                    if let a = value(kMDItemAlbum) as? String { row[c] = a }
                case .title:
                    if let t = value(kMDItemTitle) as? String { row[c] = t }
                case .camera:
                    if let m = value(kMDItemAcquisitionModel) as? String { row[c] = m }
                default: break
                }
            }
            if !row.isEmpty { out[n] = row }
        }
        return out
    }
}
