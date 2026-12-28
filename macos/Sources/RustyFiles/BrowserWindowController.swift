import AppKit

/// One tab: its folder, its own back/forward history, and what to restore when it comes back.
@MainActor
final class BrowserTab {
    var url: URL {
        didSet {
            guard url != oldValue else { return }
            stopDiskScan()
            // A listing and its error belong to the previous URL, not the new title.
            folder = nil
            archive = nil
            error = nil
        }
    }

    func stopDiskScan() {
        disk?.cancel()
        disk = nil
    }

    func stopDiskScansInBothPanes() {
        stopDiskScan()
        right?.stopDiskScan()
    }
    var back: [URL] = []
    var forward: [URL] = []
    var folder: Folder?
    var error: (text: String, needsAccess: Bool)?
    /// Set while the tab shows a folder inside an archive.
    var archive: ArchiveView?
    var selection: [String] = []
    var scrollY: CGFloat?
    var loadID = 0
    /// The listing on its way was asked for by the folder's watch (a change in it).
    var fromWatch = false
    /// Krenaktron fork: an operation of this app happened while the tab was not shown: it is listed again when shown.
    var stale = false
    /// Krenaktron fork: the layout this tab shows (Details, Columns, Tiles…): each tab keeps its own, a folder without one
    /// of its own opens in it, and results use it. Unused with Layout › Same layout and sort in every folder.
    var view: ViewMode?
    var loadingDelay: Task<Void, Never>?

    func cancelLoadingDelay() {
        loadingDelay?.cancel()
        loadingDelay = nil
    }
    /// A search's walk and what it has found so far.
    var search: SearchJob?
    /// The disk usage walk of a disk usage tab.
    var disk: DiskScan?
    /// Dual pane (workspace.rs `Tab.right`): the right pane's own place and history.
    var right: BrowserTab?
    var searchHits: [String] = []
    var searchDone = false

    init(url: URL) { self.url = url.standardizedFileURL }

    /// The Settings page is a place a tab goes to, like a folder (Location::Settings on Windows).
    static let settingsURL = URL(string: "rustyfiles:settings")!
    /// The Home page (Location::Home on Windows): quick access, drives, recent items.
    static let homeURL = URL(string: "rustyfiles:home")!
    /// HyperDownload's page (Location::Downloads on Windows): what is downloading and what was.
    static let downloadsURL = URL(string: "rustyfiles:downloads")!
    var isSettings: Bool { url == Self.settingsURL }
    var isHome: Bool { url == Self.homeURL }
    var isDownloads: Bool { url == Self.downloadsURL }
    /// A page of the app's own rather than a folder.
    var isPage: Bool { isSettings || isHome || isDownloads || diskRoot != nil }
    /// A tag's results (rustyfiles:tag/<name>): the files that have it, from anywhere.
    var tagName: String? { TagStore.name(of: url) }
    /// A Finder smart folder shown here (rustyfiles:smart/<file>).
    var smartFolder: URL? { SmartFolder.file(of: url) }

    /// A search (rustyfiles:search?root=…&q=…, Location::Search on Windows): names matching
    /// `query` in `root` and every folder under it.
    /// Krenaktron fork: `scope`: only `root` itself, or the whole Mac (`root` is then the folder it was asked from).
    static func searchURL(root: URL, query: String, scope: SearchScope = .tree) -> URL {
        var c = URLComponents()
        c.scheme = "rustyfiles"
        c.path = "search"
        c.queryItems = [URLQueryItem(name: "root", value: root.path), URLQueryItem(name: "q", value: query)]
        if scope != .tree { c.queryItems?.append(URLQueryItem(name: "in", value: scope == .all ? "mac" : "folder")) }
        return c.url!
    }

    /// Krenaktron fork: the instant search of NTFS disks (rustyfiles:instant?q=…), from their MFT; `root`: only that folder and
    /// those under it (…&root=…), or without them (…&in=folder).
    static func instantURL(query: String, root: URL? = nil, scope: SearchScope = .tree) -> URL {
        var c = URLComponents()
        c.scheme = "rustyfiles"
        c.path = "instant"
        c.queryItems = [URLQueryItem(name: "q", value: query)]
        if let root, scope != .all {
            c.queryItems?.append(URLQueryItem(name: "root", value: root.path))
            if scope == .folder { c.queryItems?.append(URLQueryItem(name: "in", value: "folder")) }
        }
        return c.url!
    }

    /// The folder an instant search looks in (nil: every disk).
    var instantRoot: URL? {
        guard url.scheme == "rustyfiles", let c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.path == "instant" else { return nil }
        return c.queryItems?.first(where: { $0.name == "root" })?.value.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// The instant search looks in the folders below that one too.
    var instantSubfolders: Bool {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "in" && $0.value == "folder" } != true
    }

    /// Krenaktron fork: "this folder" for a search: the folder shown, the one the results shown were searched in, or the last
    /// one shown before a page that is no folder.
    var folderToSearch: URL {
        if url.isFileURL { return url }
        return searchSpec?.root ?? instantRoot ?? (instantQuery != nil || tagName != nil ? back.last(where: \.isFileURL) : nil)
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// Krenaktron fork: the results of a search, of either kind.
    var showsResults: Bool { Self.isSearch(url) }
    static func isSearch(_ url: URL) -> Bool {
        url.scheme == "rustyfiles" && ["search", "instant"].contains(URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? "")
    }

    var instantQuery: String? {
        guard url.scheme == "rustyfiles", let c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.path == "instant" else { return nil }
        return c.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
    }

    /// Disk usage of a folder (rustyfiles:diskusage?root=…, Location::DiskUsage).
    static func diskUsageURL(_ root: URL) -> URL {
        var c = URLComponents()
        c.scheme = "rustyfiles"
        c.path = "diskusage"
        c.queryItems = [URLQueryItem(name: "root", value: root.path)]
        return c.url!
    }

    var diskRoot: URL? {
        guard url.scheme == "rustyfiles", let c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.path == "diskusage",
            let root = c.queryItems?.first(where: { $0.name == "root" })?.value
        else { return nil }
        return URL(fileURLWithPath: root)
    }

    var searchSpec: (root: URL, query: String, scope: SearchScope)? {
        guard url.scheme == "rustyfiles", let c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.path == "search",
            let root = c.queryItems?.first(where: { $0.name == "root" })?.value, let q = c.queryItems?.first(where: { $0.name == "q" })?.value
        else { return nil }
        let place = c.queryItems?.first(where: { $0.name == "in" })?.value
        return (URL(fileURLWithPath: root, isDirectory: true), q, place == "mac" ? .all : place == "folder" ? .folder : .tree)
    }

    var info: TabInfo {
        if isSettings { return TabInfo(title: String(localized: "Settings"), icon: "settings") }
        if isHome { return TabInfo(title: String(localized: "Home"), icon: "house") }
        if isDownloads { return TabInfo(title: "HyperDownload", icon: "download") }
        if let tag = tagName { return TabInfo(title: tag, icon: "tag") }
        if SmartFolder.isRecents(url) { return TabInfo(title: String(localized: "Recents"), icon: "clock") }
        if let s = smartFolder { return TabInfo(title: s.deletingPathExtension().lastPathComponent, icon: "folder-search") }
        if let s = searchSpec { return TabInfo(title: "“\(s.query)”", icon: "search") }
        if let q = instantQuery { return TabInfo(title: "“\(q)”", icon: "zap") }
        if let r = diskRoot { return TabInfo(title: String(localized: "Disk usage — \(FileManager.default.displayName(atPath: r.path))"), icon: "chart-pie") }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL
        if url == home { return TabInfo(title: fm.displayName(atPath: url.path), icon: "house") }
        if let disk = TrashBin.disk(of: url) { return TabInfo(title: String(localized: "Trash of “\(disk)”"), icon: "trash") }
        if url.lastPathComponent == ".Trash" { return TabInfo(title: String(localized: "Trash"), icon: "trash") }
        // Krenaktron fork: on a network share the path says it; asked of the computer, it held the window for seconds (2026-12-20)
        if let m = Mounts.network(holding: url.path) {
            return TabInfo(title: Mounts.title(url.path), icon: m.path == url.path ? "hard-drive" : "folder")
        }
        if let p = Phones.place(of: url) { return TabInfo(title: url.lastPathComponent, icon: p.inner.isEmpty ? "smartphone" : "folder") }
        let isVolume = (try? url.resourceValues(forKeys: [.isVolumeKey]).isVolume) ?? false
        if isVolume || url.path == "/" {
            let name = (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? url.lastPathComponent
            return TabInfo(title: name, icon: "hard-drive")
        }
        return TabInfo(title: fm.displayName(atPath: url.path), icon: "folder")
    }
}

/// Everything in the window, on the glass: the palette's `window_bg` wash, then the bars,
/// the sidebar and the card.
@MainActor
final class RootView: FlippedView {
    var onLayout: (() -> Void)?

    /// Settings › Appearance › Interface scale: everything in the window drawn this much
    /// bigger (or smaller), as a higher display resolution would otherwise shrink it. The
    /// views lay out in the smaller (or larger) bounds and AppKit scales the drawing, so text
    /// and icons stay sharp.
    var scale: CGFloat = 1 {
        didSet {
            guard scale != oldValue else { return }
            setFrameSize(frame.size)
            needsLayout = true
            needsDisplay = true
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let b = NSSize(width: newSize.width / scale, height: newSize.height / scale)
        if bounds.size != b { setBoundsSize(b) }
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.of(self).windowBg.setFill()
        dirtyRect.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        func redraw(_ v: NSView) {
            v.needsDisplay = true
            v.subviews.forEach(redraw)
        }
        redraw(self)
    }
}

/// A browser window laid out as rustyfiles on Windows: title bar with tabs, navigation row,
/// sidebar, and the content card.
@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    private let root = RootView()
    private var frameView: FlippedView?
    private var backdrop: NSView?
    private let titleBar = TitleBarView()
    private let navBar = NavBarView()
    private let sidebar = SidebarView()
    private let handle = SidebarResizeHandle()
    private let paneDivider = PaneDivider()
    private let bookmarksBar = BookmarksBar()
    /// A star or coffee question at the bottom, now and then (Support).
    private let supportStrip = SupportStrip()
    private let leftPath = PanePathStrip(), rightPath = PanePathStrip()
    private var lastPaneArea: NSRect = .zero
    /// The left pane's share of a dual pane's width, kept across starts (0.5: half each).
    private var paneShare: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "paneShare")
        return v > 0.1 && v < 0.9 ? v : 0.5
    }()
    /// The left (or only) pane, and the right one of a dual pane.
    let leftList = FileListController()
    let rightList = FileListController()
    private var tabs: [BrowserTab] = []
    private var active = 0
    /// Dual pane: the right pane has the keyboard (and the address bar, Back, Up…).
    private var rightActive = false
    private var dual: Bool { tabs.indices.contains(active) && tabs[active].right != nil }
    var isDualPane: Bool { dual }
    /// The pane that has the keyboard: what the address bar, the menus and the keys act on.
    var list: FileListController { dual && rightActive ? rightList : leftList }
    private var tab: BrowserTab { dual && rightActive ? tabs[active].right! : tabs[active] }

    /// The list showing `t`, when it is shown (a pane of the active tab).
    private func listFor(_ t: BrowserTab) -> FileListController? {
        guard tabs.indices.contains(active) else { return nil }
        if t === tabs[active] { return leftList }
        if let r = tabs[active].right, t === r { return rightList }
        return nil
    }

    /// The panes of the active tab with their lists.
    private var panes: [(BrowserTab, FileListController)] {
        guard tabs.indices.contains(active) else { return [] }
        return [(tabs[active], leftList)] + (tabs[active].right.map { [($0, rightList)] } ?? [])
    }
    /// The folders shown in this window's panes, each watched once, by its address: a watch
    /// outlives a change of focus between the panes, so a change it saw a moment before is not
    /// dropped with it (issue 1357).
    private var watchers: [URL: DirectoryWatcher] = [:]

    private var sidebarWidth: CGFloat = {
        let w = UserDefaults.standard.double(forKey: "sidebarWidth")
        return w > 0 ? w : Metrics.sidebarWidth
    }()
    private var sidebarShown = !UserDefaults.standard.bool(forKey: "sidebarHidden")

    var onClose: ((BrowserWindowController) -> Void)?

    var current: URL { tab.url }

    init(url: URL, selecting name: String? = nil) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed
        // An empty compact toolbar makes the title bar 40 px tall with the window buttons
        // centred in it, where the Windows app has its title bar. (Moving AppKit's title bar
        // views by hand instead stops the window from redrawing.)
        window.toolbar = NSToolbar(identifier: "rustyfiles.titlebar")
        window.toolbarStyle = .unifiedCompact
        window.minSize = NSSize(width: 720, height: 420)
        super.init(window: window)

        let frame = FlippedView()
        frameView = frame
        root.frame = frame.bounds
        root.autoresizingMask = [.width, .height]
        frame.addSubview(root)
        window.contentView = frame
        applyMaterial()
        applyScale()
        [sidebar, handle, leftList.card, rightList.card, leftPath, rightPath, paneDivider, navBar, bookmarksBar, supportStrip, titleBar].forEach(root.addSubview)
        bookmarksBar.onOpen = { [weak self] url, newTab in
            if newTab { self?.openTab(url) } else { self?.navigate(to: url) }
        }
        bookmarksBar.current = { [weak self] in self.map { $0.tab.isPage ? nil : $0.tab.url } ?? nil }
        leftPath.onClick = { [weak self] in self?.focusPane(right: false) }
        rightPath.onClick = { [weak self] in self?.focusPane(right: true) }
        paneDivider.onDrag = { [weak self] x in
            guard let self else { return }
            let a = self.lastPaneArea
            let (start, length) = AppSettings.dualStacked ? (a.minY, a.height) : (a.minX, a.width)
            if let x, length > 0 {
                self.paneShare = min(max((x - start - 3) / (length - 6), 0.15), 0.85)
            } else {
                self.paneShare = 0.5
            }
            UserDefaults.standard.set(Double(self.paneShare), forKey: "paneShare")
            self.root.needsLayout = true
        }
        rightList.card.isHidden = true
        root.onLayout = { [weak self] in self?.layoutRoot() }

        window.center()
        // the size and place of the last window closed (issue 966): a window still closing may
        // hold the autosave name, and then the new one would keep the default size
        if !window.setFrameAutosaveName("rustyfiles.window") { window.setFrameUsingName("rustyfiles.window") }
        window.delegate = self
        wire()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged(_:)), name: .rfSettingsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(foldersChanged(_:)), name: .rfFoldersChanged, object: nil)
        // Krenaktron fork: Settings › Appearance › Customize the command bar (or Extras)
        NotificationCenter.default.addObserver(self, selector: #selector(customizeCommandBar(_:)), name: .rfCustomizeCommandBar, object: nil)

        tabs = [BrowserTab(url: url)]
        tab.selection = name.map { [$0] } ?? []
        load(tab)
        refreshTabs()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        list.focus()
    }

    // MARK: layout

    private func layoutRoot() {
        let b = root.bounds
        titleBar.frame = NSRect(x: 0, y: 0, width: b.width, height: Metrics.titleBarHeight)
        navBar.frame = NSRect(x: 0, y: Metrics.titleBarHeight, width: b.width, height: Metrics.navRowHeight)
        // Settings › Appearance › Bookmarks bar: under the address bar, across the window
        let bar = AppSettings.bookmarksBar ? BookmarksBar.height : 0
        bookmarksBar.isHidden = bar == 0
        bookmarksBar.frame = NSRect(x: 0, y: Metrics.titleBarHeight + Metrics.navRowHeight, width: b.width, height: bar)
        let top = Metrics.titleBarHeight + Metrics.navRowHeight + bar
        let sw = sidebarShown ? sidebarWidth : 0
        sidebar.isHidden = !sidebarShown
        handle.isHidden = !sidebarShown
        sidebar.frame = NSRect(x: 0, y: top, width: sw, height: b.height - top)
        handle.frame = NSRect(x: sw - 3, y: top, width: 6, height: b.height - top)
        // no sidebar: the card keeps the 8 px margin on the left too
        let left = sidebarShown ? sw : 8
        // the star / coffee strip, when one is due, across the bottom under the cards
        supportStrip.kind = Support.strip
        let strip: CGFloat = supportStrip.kind == nil ? 0 : SupportStrip.height
        supportStrip.isHidden = strip == 0
        supportStrip.frame = NSRect(x: sw, y: b.height - strip, width: b.width - sw, height: strip)
        let area = NSRect(x: left, y: top, width: b.width - left - Metrics.cardRightMargin, height: b.height - top - Metrics.bottomSpacer - strip)
        rightList.card.isHidden = !dual
        paneDivider.isHidden = !dual
        let paths = dual && AppSettings.dualPanePaths
        leftPath.isHidden = !paths
        rightPath.isHidden = !paths
        paneDivider.stacked = AppSettings.dualStacked
        if dual && AppSettings.dualStacked {
            // one above the other (Settings › General › Dual pane orientation), each with its path strip above it
            let strip: CGFloat = paths ? 22 : 0
            let h = floor(min(max((area.height - 6) * paneShare, 160), area.height - 6 - 160))
            leftPath.frame = NSRect(x: area.minX, y: area.minY, width: area.width, height: strip)
            leftList.card.frame = NSRect(x: area.minX, y: area.minY + strip, width: area.width, height: h - strip)
            rightPath.frame = NSRect(x: area.minX, y: area.minY + h + 6, width: area.width, height: strip)
            rightList.card.frame = NSRect(x: area.minX, y: area.minY + h + 6 + strip, width: area.width, height: area.height - h - 6 - strip)
            if paths, let r = tabs[active].right {
                leftPath.text = Self.paneTitle(tabs[active])
                rightPath.text = Self.paneTitle(r)
                leftPath.active = !rightActive
                rightPath.active = rightActive
            }
            paneDivider.frame = NSRect(x: area.minX, y: area.minY + h, width: area.width, height: 6)
            lastPaneArea = area
        } else if dual {
            // two cards side by side, 6 apart (workspace.rs dual pane); the gap moves the split
            let w = floor(min(max((area.width - 6) * paneShare, 240), area.width - 6 - 240))
            let strip: CGFloat = paths ? 22 : 0
            let cards = NSRect(x: area.minX, y: area.minY + strip, width: area.width, height: area.height - strip)
            leftList.card.frame = NSRect(x: cards.minX, y: cards.minY, width: w, height: cards.height)
            rightList.card.frame = NSRect(x: cards.minX + w + 6, y: cards.minY, width: cards.width - w - 6, height: cards.height)
            leftPath.frame = NSRect(x: area.minX, y: area.minY, width: w, height: strip)
            rightPath.frame = NSRect(x: area.minX + w + 6, y: area.minY, width: area.width - w - 6, height: strip)
            if paths, let r = tabs[active].right {
                leftPath.text = Self.paneTitle(tabs[active])
                rightPath.text = Self.paneTitle(r)
                leftPath.active = !rightActive
                rightPath.active = rightActive
            }
            paneDivider.frame = NSRect(x: area.minX + w, y: area.minY, width: 6, height: area.height)
            lastPaneArea = area
        } else {
            leftList.card.frame = area
        }
        leftList.card.isActivePane = dual && !rightActive
        rightList.card.isActivePane = dual && rightActive
    }

    /// The interface scale; a bigger one takes the taller title bar, so the window buttons
    /// stay level with the grown tabs.
    private func applyScale() {
        let s = AppSettings.interfaceScale
        window?.toolbarStyle = s >= 1.2 ? .unified : .unifiedCompact
        root.scale = s
        titleBar.needsLayout = true
    }

    func windowDidBecomeKey(_ notification: Notification) { list.updateCommands() }

    /// Edit › Undo and Redo, ⌘Z and ⇧⌘Z, work on file operations (text being edited keeps its own).
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { FileUndo.shared.manager }

    func windowWillClose(_ notification: Notification) {
        // keep its frame for the next window, and give the name up for it
        window?.saveFrame(usingName: "rustyfiles.window")
        window?.setFrameAutosaveName("")
        tabs.forEach { $0.stopDiskScansInBothPanes() }
        onClose?(self)
    }

    /// A setting changed: the list takes what concerns it; colours redraw everywhere (and
    /// lenses find their places again, or go, when the material changed).
    @objc private func settingsChanged(_ note: Notification) {
        let key = AppSettings.changedKey(note)
        if key == "material" || key == "theme" { applyMaterial() }
        if key == "interfacePercent" { applyScale() }
        if key == "tabPath" || key == "tabCloseButtons" || key == "tabsFitNames" || key == "tabTerminal" { refreshTabs() }
        if key == "dualPanePaths" || key == "dualStacked" || key == "bookmarksBar" || key == "support" { root.needsLayout = true }
        if key == "compactWindow" {
            [leftList, rightList].forEach { $0.card.applyCompact(); $0.card.needsLayout = true }
            root.needsLayout = true
            titleBar.needsLayout = true
            titleBar.strip.needsDisplay = true
            navBar.needsLayout = true
        }
        leftList.apply(settingKey: key)
        rightList.apply(settingKey: key)
        func redraw(_ v: NSView) {
            v.needsDisplay = true
            v.needsLayout = true
            v.subviews.forEach(redraw)
        }
        redraw(root)
    }

    /// What the window is made of (Settings › Appearance › Window material).
    ///
    /// - Liquid Glass: one sheet of glass for the whole window, as HyperGlass is one sheet on
    ///   Windows; frosted so text reads over anything behind it, reaching the window's edge,
    ///   where it bends the light. No window shadow: with it macOS draws a black 1 px outline
    ///   round the window, a dark line round the glass.
    /// - Translucent: macOS's translucent window material, the desktop's tone showing.
    /// - Solid: an opaque window, as Finder; the palette paints it.
    private func applyMaterial() {
        guard let window, let frameView else { return }
        backdrop?.removeFromSuperview()
        backdrop = nil
        // Black (OLED) is opaque whatever the material
        let material: AppSettings.Material = AppSettings.theme == .black ? .solid : AppSettings.material
        let view: NSView?
        switch material {
        case .glass:
            let g = NSGlassEffectView()
            g.style = .regular
            g.cornerRadius = Metrics.windowRadius
            view = g
        case .finder:
            let v = NSVisualEffectView()
            v.material = .sidebar
            v.blendingMode = .behindWindow
            v.state = .followsWindowActiveState
            view = v
        case .solid:
            view = nil
        }
        let glass = material == .glass
        window.isOpaque = material == .solid
        window.backgroundColor = material == .solid ? .windowBackgroundColor : .clear
        window.hasShadow = !glass
        if let view {
            view.frame = frameView.bounds
            view.autoresizingMask = [.width, .height]
            frameView.addSubview(view, positioned: .below, relativeTo: nil)
            backdrop = view
        }
        window.invalidateShadow()
    }

    // MARK: wiring

    private func wire() {
        navBar.sidebarToggle.action = { [weak self] _ in self?.toggleSidebar(nil) }
        titleBar.plus.action = { [weak self] _ in self?.newTab(nil) }
        titleBar.strip.onSelect = { [weak self] i in self?.activate(i) }
        titleBar.strip.onClose = { [weak self] i in self?.closeTab(at: i) }
        titleBar.strip.onTerminal = { [weak self] i in
            guard let self, self.tabs.indices.contains(i), self.tabs[i].url.isFileURL else { return }
            MenuActions.openInTerminal(self.tabs[i].url)
        }

        navBar.back.action = { [weak self] _ in self?.goBack(nil) }
        navBar.forward.action = { [weak self] _ in self?.goForward(nil) }
        navBar.up.action = { [weak self] _ in self?.goUp(nil) }
        navBar.refresh.action = { [weak self] _ in self?.refresh(nil) }
        navBar.statusCenter.action = { [weak self] _ in self?.toggleStatusCenter() }
        // Krenaktron fork: Auto scroll, on the active pane's list whichever it is when each step runs
        navBar.autoScroll.action = { [weak self] b in
            AutoScrollFlyout.show(from: b) { [weak self] in self?.list.shownScrollView }
        }
        NotificationCenter.default.addObserver(forName: AutoScroller.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.navBar.autoScroll.isOn = AutoScroller.shared.isRunning
                self.navBar.autoScroll.tint = { p in AutoScroller.shared.isRunning ? p.accent : p.text }
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(statusChanged), name: .rfStatusCenterChanged, object: nil)
        let omni = navBar.omnibar
        omni.breadcrumb.onNavigate = { [weak self] url in
            // Krenaktron fork: a search result's own segment (a file) opens its folder with it selected
            var isDir: ObjCBool = false
            if url.isFileURL, url.hasDirectoryPath, Mounts.network(holding: url.path) != nil { self?.navigate(to: url); return }
            if url.isFileURL, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                self?.navigate(to: url.deletingLastPathComponent(), selecting: url.lastPathComponent)
            } else {
                self?.navigate(to: url)
            }
        }
        omni.breadcrumb.onHome = { [weak self] in self?.goHome(nil) }
        omni.breadcrumb.onOpenInNewTab = { [weak self] url in self?.openTab(url) }
        omni.breadcrumb.folderMenu = { [weak self] url in
            guard let self else { return nil }
            return self.sidebar.folderMenu(url) { [weak self] in self?.navigate(to: url) }.done()
        }
        omni.onSubmitPath = { [weak self] text in self?.submitPath(text) }
        omni.onSearch = { [weak self] text in self?.runSearch(text) }
        // Krenaktron fork: the instant search (NtfsDisks.swift)
        omni.onInstant = { [weak self] text in self?.runInstant(text) }
        omni.onInstantNow = { [weak self] text in
            self?.instantTimer?.cancel()
            self?.showInstant(text)
        }
        omni.instantHint = { [weak self] in self?.instantHint ?? "" }
        omni.onLeave = { [weak self] in self?.leaveSearch() }
        omni.onScope = { [weak self] instant in self?.searchScopeChanged(instant: instant) }
        NotificationCenter.default.addObserver(self, selector: #selector(ntfsIndexChanged), name: .rfNtfsIndexChanged, object: nil)
        // Krenaktron fork: a network computer's counts: the box's hint only, nothing reloads
        NotificationCenter.default.addObserver(self, selector: #selector(netServersChanged), name: .rfNetServersChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(instantSettingsChanged(_:)), name: .rfSettingsChanged, object: nil)
        omni.onFilter = { [weak self] text in
            self?.list.filter = text
            self?.list.commandBar.filter.isOn = !text.isEmpty
        }

        sidebar.onSelect = { [weak self] item in
            guard let self else { return }
            guard let url = item.url else { return }
            // a folder opened from the sidebar takes the keyboard: the arrows work in the list at
            // once (the sidebar is mouse-only and would stay first responder); Columns marks its first row
            let opensFolder = url.isFileURL && item.kind != .trash
            if item.kind == .drive, url.standardizedFileURL == self.tab.url, self.tab.error != nil {
                // A drive may have become readable since the first attempt.
                self.tab.error = nil
                if self.list.viewMode == .columns { self.list.selectFirstIn = self.tab.url }
                self.load(self.tab)
            } else {
                self.navigateTakingKeyboard(to: url, markFirst: opensFolder)
            }
        }
        sidebar.onEmptyTrash = { [weak self] in self?.list.emptyTrash() }
        sidebar.onEject = { [weak self] url in self?.eject(url) }
        // Krenaktron fork: a pinned file's folder, with it selected
        sidebar.onReveal = { [weak self] url in self?.navigate(to: url.deletingLastPathComponent(), selecting: url.lastPathComponent) }
        handle.currentWidth = { [weak self] in self?.sidebarWidth ?? Metrics.sidebarWidth }
        handle.onDrag = { [weak self] w in
            guard let self else { return }
            self.sidebarWidth = w
            UserDefaults.standard.set(Double(w), forKey: "sidebarWidth")
            self.root.needsLayout = true
        }

        wireList(leftList, right: false)
        wireList(rightList, right: true)
        sidebar.onOpenInNewTab = { [weak self] url in self?.openTab(url) }
        sidebar.onOpenInNewWindow = { url in AppDelegate.shared.openWindow(at: url) }
        sidebar.onDiskUsage = { [weak self] url in self?.navigate(to: BrowserTab.diskUsageURL(url)) }
        titleBar.strip.menuFor = { [weak self] i in self?.tabMenu(i) }
        titleBar.strip.onMove = { [weak self] from, to in self?.moveTab(from, to) }
        titleBar.strip.onTearOff = { [weak self] i, at in self?.tearOff(i, at: at) }
        titleBar.strip.dropFolder = { [weak self] i in
            guard let t = self?.tabs[safe: i], !t.isPage, t.url.isFileURL, t.archive == nil else { return nil }
            return t.url
        }
        titleBar.strip.onDropFiles = { [weak self] i, info in
            guard let self, let t = self.tabs[safe: i] else { return false }
            if ArchiveDrag.carries(info) {
                ArchiveDrag.drop(into: t.url, window: self.window)
                return true
            }
            let urls = FileListController.droppedURLs(info)
            self.list.transfer(urls, into: t.url, kind: FileListController.dropKind(info, urls, into: t.url), selectHere: false)
            return true
        }
    }

    /// One pane's list: what it asks for is done in its pane, which first takes the keyboard.
    private func wireList(_ l: FileListController, right: Bool) {
        // A closure holding only a weak window, not a nested func: a nested func that names
        // self keeps the window alive in every closure that calls it, so a closed window and
        // all its views stayed in memory (issue 1791).
        let pane: (@escaping (BrowserWindowController) -> Void) -> () -> Void = { [weak self] f in
            { [weak self] in
                guard let self else { return }
                self.focusPane(right: right)
                f(self)
            }
        }
        l.onFocus = { [weak self] in self?.focusPane(right: right) }
        l.onOpenFolder = { url in pane { $0.navigate(to: url) }() }
        l.onColumnFolder = { url in pane { $0.navigateTakingKeyboard(to: url, markFirst: true, markOrigin: true) }() }
        l.onColumnFile = { url in pane { $0.navigateTakingKeyboard(to: url.deletingLastPathComponent(), selecting: url.lastPathComponent, markFirst: false) }() }
        l.onColumnMade = { dir, names, rename in pane { $0.openColumn(dir, selecting: names, rename: rename) }() }
        l.onOpenInNewTab = { [weak self] url in self?.openTab(url) }
        l.onOpenInBackgroundTab = { [weak self] url in self?.openTab(url, activate: false) }
        l.onReveal = { url in pane { $0.navigate(to: url.deletingLastPathComponent(), selecting: url.lastPathComponent) }() }
        l.onShowInFolder = { [weak self] url in self?.openTab(url.deletingLastPathComponent(), activate: true, selecting: url.lastPathComponent) }
        l.onOpenInNewWindow = { url in AppDelegate.shared.openWindow(at: url) }
        l.onRefresh = pane { $0.refresh(nil) }
        l.onToggleDualPane = { [weak self] in self?.toggleDualPane(nil) }
        l.isDualPane = { [weak self] in self?.isDualPane ?? false }
        l.onGoUp = pane { $0.goUp(nil) }
        l.onTypeToFilter = { [weak self] text in
            guard let self else { return }
            self.focusPane(right: right)
            self.navBar.omnibar.begin(filterWith: text)
        }
        l.onColumnsBack = pane { $0.goUp(nil, alwaysSelecting: true) }
        l.shelfPane.onTransfer = { [weak self, weak l] kind, urls in
            guard let self, let dest = l?.url, dest.isFileURL, !urls.isEmpty else { return }
            Transfer(kind, urls, into: dest).start(window: self.window) { _ in
                // moved items have left their places: the shelf is done with them
                if kind == .move { ShelfStore.clear() }
            }
        }
        l.shelfPane.onReveal = { url in pane { $0.navigate(to: url.deletingLastPathComponent(), selecting: url.lastPathComponent) }() }
        l.onDiskUsage = { url in pane { $0.navigate(to: BrowserTab.diskUsageURL(url)) }() }
        l.onOpenDiskImage = { url in pane { $0.openDiskImage(url) }() }
        l.onBack = pane { $0.goBack(nil) }
        l.onSwipe = { back in pane { back ? $0.goBack(nil) : $0.goForward(nil) }() }
        l.canSwipe = { [weak self] back in
            guard let self, let t = right ? self.tabs[self.active].right : self.tabs[self.active] else { return false }
            return back ? !t.back.isEmpty : !t.forward.isEmpty
        }
        l.onChange = { [weak self, weak l] in
            guard let self, let l, self.list === l else { return }
            self.updateChrome()
        }
        l.onError = { [weak self] text in self?.showError(text) }
        l.onReload = { names, rename in pane { $0.reload(selecting: names, rename: rename) }() }
        // Krenaktron fork: the layout chosen belongs to the tab shown in this pane
        l.onViewModeChanged = { [weak self, weak l] mode in
            guard let self, let l else { return }
            for (t, pl) in self.panes where pl === l { t.view = mode }
        }
        l.commandBar.filter.action = { _ in pane { $0.focusSearch(nil) }() }
    }

    // MARK: dual pane

    /// What a pane's path strip says: the folder's path (~ for the home folder), else the page's title.
    private static func paneTitle(_ t: BrowserTab) -> String {
        t.url.isFileURL && !t.isPage ? (t.url.path as NSString).abbreviatingWithTildeInPath : t.info.title
    }

    /// The pane `right` takes the keyboard: the address bar, Back, Up and the menus follow it.
    private func focusPane(right: Bool) {
        guard dual, right != rightActive else { return }
        navBar.omnibar.end()
        rightActive = right
        watch()
        updateChrome()
        root.needsLayout = true
        leftList.card.needsDisplay = true
        rightList.card.needsDisplay = true
    }

    /// View › Dual Pane: a second folder beside the first in this tab (the same folder to
    /// start with), or back to one.
    @objc func toggleDualPane(_ sender: Any?) {
        let t = tabs[active]
        if t.right != nil {
            saveTabState()
            t.right?.search?.cancel()
            t.right?.stopDiskScan()
            t.right = nil
            rightActive = false
            leftList.card.isActivePane = false
            root.needsLayout = true
            showTab()
        } else {
            saveTabState()
            let r = BrowserTab(url: tab.isPage ? FileManager.default.homeDirectoryForCurrentUser : tab.url)
            t.right = r
            rightActive = true
            root.needsLayout = true
            load(r)
            updateChrome()
        }
        leftList.updateCommands()
        rightList.updateCommands()
    }

    // MARK: tabs

    private func refreshTabs() {
        defer { AppDelegate.shared.saveSession() }
        // tabs of folders with the same name each get the folder above that tells them apart
        let hints = TabStripView.hints(tabs.map { $0.isPage || !$0.url.isFileURL ? nil : $0.url })
        titleBar.strip.tabs = tabs.enumerated().map { i, t in
            var info = t.info
            if !t.isPage, t.url.isFileURL {
                info.path = (t.url.path as NSString).abbreviatingWithTildeInPath
                info.hint = hints[i]
            }
            return info
        }
        titleBar.strip.active = active
        titleBar.needsLayout = true
        window?.title = tab.info.title
    }

    private func saveTabState() {
        for (t, l) in panes where l.url == t.url {
            t.selection = l.selectedNames
            t.scrollY = l.scrollY
        }
    }

    private func activate(_ i: Int) {
        guard i != active, tabs.indices.contains(i) else { return }
        saveTabState()
        active = i
        navBar.omnibar.end()
        showTab()
        refreshTabs()
    }

    /// Shows the active tab: its pane, or both of a dual pane.
    private func showTab() {
        if !dual { rightActive = false }
        root.needsLayout = true
        for (t, l) in panes {
            show(t, in: l)
            // Krenaktron fork: something changed while it was hidden: listed again, in place
            if t.stale {
                t.stale = false
                load(t, keepScroll: true)
            }
        }
        watch()
        updateChrome()
        list.focus()
    }

    /// Shows `t` in its list `l`.
    private func show(_ t: BrowserTab, in l: FileListController) {
        if t.isSettings {
            l.showSettings()
        } else if t.isHome {
            l.showHome()
        } else if t.isDownloads {
            l.showDownloads()
        } else if let root = t.diskRoot {
            t.disk = l.showDiskUsage(root, scan: t.disk) { [weak t] scan in t?.disk = scan }
        } else if let folder = t.folder {
            // Krenaktron fork: results take the tab's own layout; a folder its own, else the tab's
            if Self.isResults(t) {
                l.useTabLayout(t.view)
            } else if t.archive == nil {
                l.prepareLayout(for: t.url, tabView: t.view)
            }
            // the tab remembers the layout it shows now (the folder's, the default, or one chosen in it): a search started
            // here opens in it, so searches in different tabs keep different layouts side by side
            if !AppSettings.syncLayout { t.view = l.viewMode }
            l.show(folder, at: t.url, selecting: t.selection, scrollTo: t.scrollY, archive: t.archive)
        } else if let error = t.error {
            l.show(error: error.text, at: t.url, needsAccess: error.needsAccess)
        } else if t.loadID == 0 {
            // a tab never listed yet (the other tabs of a restored session, issue 1094): list it
            // now, instead of leaving the last tab's folder on screen
            load(t)
        } else if t.loadingDelay != nil {
            l.holdWhileLoading()
        } else {
            l.showLoading()
        }
    }

    /// `t` changed: shown again where it is shown (and the chrome, when it has the keyboard).
    private func refreshPane(_ t: BrowserTab) {
        guard let l = listFor(t) else { return }
        show(t, in: l)
        if t === tab {
            watch()
            updateChrome()
            // Krenaktron fork: results arriving while the search box is typed in leave the keyboard there
            if !(t.instantQuery != nil && navBar.omnibar.mode == .instant) { l.focus() }
        } else {
            // the other pane went elsewhere: its watch follows it
            watch()
        }
    }

    @objc func newTab(_ sender: Any?) {
        saveTabState()
        // General › A new tab opens: Home, or the folder of the tab it opens from
        let here = tab.isPage ? BrowserTab.homeURL : tab.url
        let t = BrowserTab(url: AppSettings.newTabOpens == "current" ? here : BrowserTab.homeURL)
        tabs.insert(t, at: active + 1)
        active += 1
        navBar.omnibar.end()
        leaveDualLayout()
        load(t)
        refreshTabs()
        if AppSettings.newTabAddress { DispatchQueue.main.async { [weak self] in self?.navBar.omnibar.begin(.path) } }
    }

    override func newWindowForTab(_ sender: Any?) { newTab(sender) }

    @objc func closeTab(_ sender: Any?) { closeTab(at: active) }

    /// Tabs closed in this window, newest last ("Reopen closed tab", ⇧⌘T).
    private var closedTabs: [URL] = []

    /// A new tab right after the active one, showing `url`.
    func openTab(_ url: URL, activate: Bool? = nil, selecting name: String? = nil) {
        saveTabState()
        let t = BrowserTab(url: url)
        if let name { t.selection = [name] }
        tabs.insert(t, at: active + 1)
        // General › Always switch to a newly opened tab; off: it waits behind the current one
        guard activate ?? AppSettings.switchToNewTab else {
            refreshTabs()
            return
        }
        active += 1
        navBar.omnibar.end()
        leaveDualLayout()
        load(t)
        refreshTabs()
    }

    /// A new tab came in front of a split one: the window is laid out for it at once (issue 969:
    /// Settings opened from a split tab kept the other pane on screen until something else laid
    /// the window out, some seconds later).
    private func leaveDualLayout() {
        if !dual { rightActive = false }
        leftList.card.isActivePane = false
        rightList.card.isActivePane = false
        root.needsLayout = true
    }

    /// This window for `RustyFiles --state` (StateAPI): its tabs, each one's folder and selection.
    func scriptState() -> [String: Any] {
        func pane(_ t: BrowserTab) -> (path: Any, kind: String, selection: [String]) {
            let kind = t.isHome ? "home" : t.isSettings ? "settings" : t.isDownloads ? "downloads" : t.diskRoot != nil ? "disk_usage" : t.searchSpec != nil ? "search"
                : t.tagName != nil ? "tag" : t.smartFolder != nil ? "smart_folder" : "folder"
            let path: Any = t.searchSpec.map { $0.root.path } ?? (kind == "folder" && t.url.isFileURL ? t.url.path as Any : NSNull())
            var sel: [String] = []
            if kind == "folder" || kind == "search" {
                if let l = listFor(t), l.url == t.url {
                    sel = l.selectedURLs.prefix(StateAPI.selectionMost).map(\.path)
                } else if t.url.isFileURL {
                    sel = t.selection.prefix(StateAPI.selectionMost).map { t.url.appendingPathComponent($0).path }
                }
            }
            return (path, kind, sel)
        }
        let list = tabs.enumerated().map { i, t -> [String: Any] in
            let shown = i == active && t.right != nil && rightActive ? t.right! : t
            let p = pane(shown)
            var d: [String: Any] = ["path": p.path, "kind": p.kind, "selection": p.selection]
            if let r = t.right {
                let o = pane(shown === r ? t : r)
                d["other_path"] = o.path
                d["other_selection"] = o.selection
            }
            return d
        }
        return ["active": window?.isMainWindow ?? false, "active_tab": active, "tabs": list]
    }

    /// The tabs' addresses, in order (paths, or rustyfiles:home / :settings).
    var tabAddresses: [String] { tabs.map { Sessions.string($0.url) } }
    var activeTab: Int { active }

    /// Opens these addresses as the window's tabs (a saved session).
    func restore(_ addresses: [String], active a: Int) {
        let urls = addresses.compactMap(Sessions.url)
        guard !urls.isEmpty else { return }
        tabs.forEach { $0.stopDiskScansInBothPanes() }
        tabs = urls.map { BrowserTab(url: $0) }
        active = min(max(a, 0), tabs.count - 1)
        load(tab)
        refreshTabs()
    }

    // MARK: command palette (command_palette.rs)

    @objc func toggleShelf(_ sender: Any?) { list.shelfShown.toggle() }
    @objc func toggleBookmarksBar(_ sender: Any?) { AppSettings.bookmarksBar.toggle() }
    /// Bookmarks › Bookmark This Folder: the folder shown goes on the bar (which shows itself).
    @objc func bookmarkThisFolder(_ sender: Any?) {
        guard !tab.isPage, tab.url.isFileURL else { return }
        Bookmarks.add([tab.url])
        if !AppSettings.bookmarksBar { AppSettings.bookmarksBar = true }
    }
    @objc func addToShelf(_ sender: Any?) { list.addToShelf() }

    /// Go › Disk Usage: where the space under the open folder goes (or the home folder's).
    @objc func showDiskUsage(_ sender: Any?) {
        let root = tab.url.isFileURL ? tab.url : (tab.searchSpec?.root ?? tab.diskRoot ?? FileManager.default.homeDirectoryForCurrentUser)
        navigate(to: BrowserTab.diskUsageURL(root))
    }

    @objc func showCommandPalette(_ sender: Any?) { CommandPalette.show(.all, over: self) }
    @objc func showFolderHistory(_ sender: Any?) { CommandPalette.show(.folders, over: self) }
    @objc func searchTabs(_ sender: Any?) { CommandPalette.show(.tabs, over: self) }

    /// The open tabs of every window, then the ones closed here (most recent first), for the
    /// palette's tab search (issue 79).
    func paletteTabs() -> [PaletteEntry] {
        var out: [PaletteEntry] = []
        for c in AppDelegate.shared.controllers {
            for (i, t) in c.tabs.enumerated() {
                let info = t.info
                let detail = t.url.isFileURL ? t.url.path : ""
                out.append(PaletteEntry(title: info.title, detail: detail, icon: info.icon, hint: c === self && i == c.active ? String(localized: "Current") : "") { [weak c] in
                    guard let c else { return }
                    c.window?.makeKeyAndOrderFront(nil)
                    c.activate(i)
                })
            }
        }
        for url in closedTabs.reversed() {
            let info = BrowserTab(url: url).info
            out.append(PaletteEntry(title: info.title, detail: url.isFileURL ? url.path : "", icon: "rotate-ccw", hint: String(localized: "Closed")) { [weak self] in
                guard let self else { return }
                if let i = self.closedTabs.lastIndex(of: url) { self.closedTabs.remove(at: i) }
                self.openTab(url, activate: true)
            })
        }
        return out
    }

    @objc func reopenClosedTab(_ sender: Any?) {
        guard let url = closedTabs.popLast() else { return }
        openTab(url)
    }

    private func closeTabs(_ indices: [Int]) {
        guard !indices.isEmpty else { return }
        let keep = tabs.indices.filter { !indices.contains($0) }
        guard !keep.isEmpty else { return window?.performClose(nil) ?? () }
        saveTabState()
        let current = tabs[active]
        closedTabs += indices.map { tabs[$0].url }
        indices.forEach { tabs[$0].stopDiskScansInBothPanes() }
        tabs = keep.map { tabs[$0] }
        active = tabs.firstIndex { $0 === current } ?? min(keep.firstIndex { $0 > indices.min()! } ?? 0, tabs.count - 1)
        showTab()
        refreshTabs()
    }

    /// The tab menu (workspace.rs `tab_menu`).
    private func tabMenu(_ i: Int) -> NSMenu {
        let b = MenuBuilder()
        let n = tabs.count
        b.add(String(localized: "New tab"), "plus", key: "t") { [weak self] in self?.newTab(nil) }
        b.add(String(localized: "Duplicate tab"), "copy") { [weak self] in
            guard let self else { return }
            self.activate(i)
            self.openTab(self.tabs[i].url)
        }
        b.add(String(localized: "Move to new window"), "app-window", enabled: n > 1) { [weak self] in
            guard let self, self.tabs.indices.contains(i) else { return }
            let url = self.tabs[i].url
            self.closeTabs([i])
            AppDelegate.shared.openWindow(at: url)
        }
        b.separator()
        b.add(String(localized: "Save session…"), "save") { [weak self] in self?.saveNamedSession() }
        let saved = NamedSessions.all
        if !saved.isEmpty {
            b.sub(String(localized: "Open session"), "folder-open") { m in
                for s in saved { m.add(s.name) { [weak self] in self?.openNamedSession(s) } }
            }
            b.sub(String(localized: "Delete session"), "trash") { m in
                for s in saved { m.add(s.name) { [weak self] in
                    NamedSessions.delete(s.name)
                    if self?.sessionName == s.name { self?.sessionName = nil }
                } }
            }
        }
        b.separator()
        b.add(String(localized: "Close other tabs"), enabled: n > 1) { [weak self] in self?.closeTabs((0..<n).filter { $0 != i }) }
        b.add(String(localized: "Close tabs to the left"), enabled: i > 0) { [weak self] in self?.closeTabs(Array(0..<i)) }
        b.add(String(localized: "Close tabs to the right"), enabled: i < n - 1) { [weak self] in self?.closeTabs(Array((i + 1)..<n)) }
        b.add(String(localized: "Close all tabs")) { [weak self] in self?.window?.performClose(nil) }
        b.add(String(localized: "Close tab"), "x", key: "w") { [weak self] in self?.closeTab(at: i) }
        b.separator()
        b.add(String(localized: "Reopen closed tab"), "rotate-ccw", key: "t", mods: [.command, .shift], enabled: !closedTabs.isEmpty) { [weak self] in
            self?.reopenClosedTab(nil)
        }
        return b.done()
    }

    // MARK: named sessions

    /// The saved session this window was opened from or saved as; its name stands beside the tabs.
    var sessionName: String? {
        didSet {
            titleBar.sessionName = sessionName
            titleBar.needsLayout = true
        }
    }

    /// Tab menu › Save session…: this window's tabs under a name.
    private func saveNamedSession() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Save session")
        alert.informativeText = String(localized: "This window's tabs are saved under this name; Open session in the tab menu opens them in a new window.")
        let field = NSTextField(string: sessionName ?? String(localized: "Session \(NamedSessions.all.count + 1)"))
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        saveTabState()
        NamedSessions.save(.init(name: name, tabs: tabAddresses, active: active))
        sessionName = name
    }

    /// Tab menu › Open session: in a new window, or in this one (Settings).
    private func openNamedSession(_ s: NamedSessions.Saved) {
        if AppSettings.sessionsInThisWindow {
            closedTabs += tabs.map(\.url)
            restore(s.tabs, active: s.active)
            sessionName = s.name
        } else {
            let home = BrowserTab.homeURL
            let wc = AppDelegate.shared.openWindow(at: home)
            wc.restore(s.tabs, active: s.active)
            wc.sessionName = s.name
        }
    }

    /// A tab dragged to another place in the strip.
    private func moveTab(_ from: Int, _ to: Int) {
        guard tabs.indices.contains(from), tabs.indices.contains(to), from != to else { return }
        let activeTab = tabs[active]
        tabs.insert(tabs.remove(at: from), at: to)
        active = tabs.firstIndex { $0 === activeTab } ?? active
        refreshTabs()
    }

    /// A tab dragged out of the strip: a window of its own, its top left where it was let go.
    private func tearOff(_ i: Int, at point: NSPoint) {
        guard tabs.count > 1, tabs.indices.contains(i) else { return }
        if i == active { saveTabState() }
        let t = tabs[i]
        closeTabs([i])
        let wc = AppDelegate.shared.openWindow(at: t.url, selecting: t.selection.first)
        wc.window?.setFrameTopLeftPoint(NSPoint(x: point.x - 60, y: point.y + 20))
    }

    private func closeTab(at i: Int) {
        guard tabs.indices.contains(i) else { return }
        if tabs.count == 1 {
            // Settings › Closing the last tab: the window stays and the tab goes Home
            if AppSettings.lastTabClose == "home" {
                if !tabs[0].isHome || tabs[0].right != nil {
                    closedTabs.append(tabs[0].url)
                    if tabs[0].right != nil { toggleDualPane(nil) }
                    navigate(to: BrowserTab.homeURL)
                }
                return
            }
            window?.performClose(nil)
            return
        }
        if i == active { saveTabState() }
        closedTabs.append(tabs[i].url)
        tabs[i].stopDiskScansInBothPanes()
        tabs.remove(at: i)
        if i < active || active >= tabs.count { active = max(active - 1, 0) }
        showTab()
        refreshTabs()
    }

    @objc func selectNextTab(_ sender: Any?) { activate((active + 1) % tabs.count) }
    @objc func selectPreviousTab(_ sender: Any?) { activate((active - 1 + tabs.count) % tabs.count) }
    /// ⌃1…⌃8: that tab, if there is one; ⌃9: the last tab.
    @objc func selectTabByNumber(_ sender: Any?) {
        guard let n = (sender as? NSMenuItem)?.tag, n >= 1 else { return }
        let i = n == 9 ? tabs.count - 1 : n - 1
        if tabs.indices.contains(i), i != active { activate(i) }
    }

    // MARK: navigation

    /// A folder opened with the mouse from the sidebar or a side column takes the keyboard: the arrows
    /// work in the list at once. Columns marks its first row (`markFirst`), or with `markOrigin` the
    /// folder this one was left from when the click went up the path; a list already there only takes focus.
    func navigateTakingKeyboard(to url: URL, selecting name: String? = nil, markFirst: Bool, markOrigin: Bool = false) {
        let target = url.isFileURL ? url.standardizedFileURL : url
        var name = name
        if target != tab.url, list.viewMode == .columns {
            let here = tab.url.path, up = target.path == "/" ? "/" : target.path + "/"
            if markOrigin, tab.url.isFileURL, here.hasPrefix(up), here != target.path {
                name = here.dropFirst(up.count).split(separator: "/").first.map(String.init)
            } else if markFirst, name == nil {
                list.selectFirstIn = target
            }
        }
        navigate(to: url, selecting: name)
        if !tab.isPage { list.focus() }
    }

    /// Krenaktron fork: Columns: goes to a column's folder with these items of it selected, the keyboard in it; `rename`: the first one's
    /// name is edited, as after a new folder.
    func openColumn(_ dir: URL, selecting names: [String], rename: Bool) {
        if dir.standardizedFileURL == tab.url {
            if !names.isEmpty { reload(selecting: names, rename: rename) }
        } else {
            navigate(to: dir, selecting: names.first)
            tab.selection = names
            pendingRename = rename && !names.isEmpty
        }
        if !tab.isPage { list.focus() }
    }

    func navigate(to url: URL, selecting name: String? = nil) {
        let url = url.isFileURL ? url.standardizedFileURL : url
        guard url != tab.url else { return }
        // Settings always gets a single pane: asked for from a split tab, it opens in a tab of
        // its own, as on Windows (a pane showing Settings could not be left again, issue 969)
        if url == BrowserTab.settingsURL || url == BrowserTab.downloadsURL, dual {
            if let i = tabs.firstIndex(where: { $0.url == url && $0.right == nil }) { return activate(i) }
            return openTab(url, activate: true)
        }
        saveTabState()
        tab.back.append(tab.url)
        tab.forward.removeAll()
        tab.url = url
        tab.selection = name.map { [$0] } ?? []
        tab.scrollY = nil
        navBar.omnibar.end()
        load(tab)
        refreshTabs()
    }

    /// Lists the tab's folder off the main thread: a slow or hung disk never stalls the window.
    private func load(_ t: BrowserTab, keepScroll: Bool = false) {
        t.loadID += 1
        t.cancelLoadingDelay()
        let id = t.loadID
        let url = t.url
        if t.isPage {
            refreshPane(t)
            return
        }
        if t.searchSpec == nil { t.search?.cancel(); t.search = nil }
        if t.folder == nil, t.error == nil {
            // the folder left is no longer watched for this pane; the new one is once it is listed
            watch()
            listFor(t)?.holdWhileLoading()
            // Local folders usually arrive before the old contents need replacing.
            t.loadingDelay = Task { [weak self, weak t] in
                do { try await Task.sleep(for: .milliseconds(175)) } catch { return }
                guard !Task.isCancelled, let t, t.loadID == id else { return }
                t.loadingDelay = nil
                self?.listFor(t)?.showLoading()
            }
        }
        if let spec = t.searchSpec {
            if t === tab { updateChrome() }
            return startSearch(t, spec, id: id)
        }
        if let q = t.instantQuery {
            if t === tab { updateChrome() }
            return startInstant(t, q, id: id)
        }
        let pl = listFor(t) ?? list
        let (column, ascending, first, hidden) = (pl.sortKey.sort, pl.ascending, pl.foldersFirst, pl.showHidden)
        if t === tab { updateChrome() }
        Task.detached(priority: .userInitiated) {
            // a place inside an archive is listed from the archive (once; then from memory)
            if let place = ArchivePlace.locate(url) {
                let (cached, pw) = await MainActor.run { (ArchiveStore.cached(place.archive), ArchiveStore.password(for: place.archive)) }
                let opened: Result<Archive, Error> = place.isPhone ? Result { try Phones.open(place, cached: cached) } : cached.map { .success($0) } ?? Result { try Archive.open(path: place.archive.path, password: pw) }
                await MainActor.run { [weak self] in
                    guard let self, t.loadID == id else { return }
                    t.cancelLoadingDelay()
                    self.finishArchiveLoad(t, place: place, opened: opened, triedPassword: pw != nil)
                }
                return
            }
            let began = Date()
            let result: Result<Folder, Error>
            if SmartFolder.isRecents(url) {
                let found = SmartFolder.recentFiles()
                await MainActor.run { SmartFolder.openedAt = Dictionary(found.map { ($0.path, $0.opened) }, uniquingKeysWith: { a, _ in a }) }
                result = .success(Folder.gathered(label: url.absoluteString, paths: found.map(\.path), column: .given, ascending: false, foldersFirst: false, showHidden: hidden))
            } else if let smart = SmartFolder.file(of: url) {
                let paths = SmartFolder.results(smart)
                result = .success(Folder.gathered(label: url.absoluteString, paths: paths, column: column, ascending: ascending, foldersFirst: first, showHidden: hidden))
            } else if let tag = TagStore.name(of: url) {
                let paths = TagStore.files(tagged: tag)
                result = .success(Folder.gathered(label: url.absoluteString, paths: paths, column: column, ascending: ascending, foldersFirst: first, showHidden: hidden))
            } else {
                result = Result { try Folder.open(path: url.path, column: column, ascending: ascending, foldersFirst: first, showHidden: hidden) }
            }
            await MainActor.run { [weak self] in
                guard let self, t.loadID == id else { return }
                t.cancelLoadingDelay()
                t.archive = nil
                switch result {
                case .success(let f):
                    t.folder = f
                    t.error = nil
                    if url.isFileURL { FolderHistory.record(url) }
                case .failure(let e):
                    t.folder = nil
                    t.error = Self.describe(e, at: url)
                }
                guard let l = self.listFor(t) else { return }
                if keepScroll { t.scrollY = l.scrollY }
                self.refreshPane(t)
                // a file still being written (copied in by Finder, downloaded) changes its size, not the
                // folder, so the watch says nothing more: while one was written in the last seconds the
                // folder is listed again a moment later, until it stops changing (issue 1706)
                if t.fromWatch {
                    t.fromWatch = false
                    if case .success(let f) = result, Self.hasFileBeingWritten(f) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak t] in
                            guard let self, let t, t.loadID == id, t.url == url else { return }
                            self.folderChanged(url)
                        }
                    }
                }
                // Advanced › Performance in the status bar
                let ms = Date().timeIntervalSince(began) * 1000
                l.status.performance = AppSettings.performanceInfo
                    ? String(localized: "Listed in \(String(format: "%.0f", ms)) ms") : ""
                // (done either way, so a listing that failed leaves no rename waiting to block the watch)
                if self.pendingRename, t === self.tab {
                    self.pendingRename = false
                    if l === self.list, t.folder != nil { l.beginRename() }
                }
            }
        }
    }

    private var pendingRename = false

    // MARK: search (Location::Search)

    /// Searches from the filter box: Enter looks through the folder and every folder under it.
    func runSearch(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        navigate(to: BrowserTab.searchURL(root: tab.folderToSearch, query: q, scope: AppSettings.searchScope))
    }

    /// Krenaktron fork: the search box looks somewhere else now: the results it shows are searched again there.
    private func searchScopeChanged(instant: Bool) {
        if instant {
            guard let q = tab.instantQuery, !q.isEmpty else { return }
            instantTimer?.cancel()
            showInstant(q)
        } else if let s = tab.searchSpec, s.scope != AppSettings.searchScope {
            tab.url = BrowserTab.searchURL(root: s.root, query: s.query, scope: AppSettings.searchScope)
            tab.selection = []
            tab.scrollY = nil
            load(tab)
            refreshTabs()
        }
    }

    /// Krenaktron fork: × in the search box: back to the place the search was made from, as it was, past every search made there.
    /// Forward still goes to the results.
    private func leaveSearch() {
        instantTimer?.cancel()
        guard tab.showsResults else { return }
        if let i = tab.back.lastIndex(where: { !BrowserTab.isSearch($0) }) {
            tab.forward += [tab.url] + tab.back[(i + 1)...].reversed()
            tab.url = tab.back[i]
            tab.back.removeSubrange(i...)
        } else {
            // a tab opened on the results
            let folder = tab.folderToSearch
            tab.forward.append(tab.url)
            tab.back.removeAll()
            tab.url = folder
        }
        tab.selection = []
        tab.scrollY = nil
        load(tab)
        refreshTabs()
        list.focus()
    }

    /// Whether ⚡ has something to search in `folder`: a disk read here or a share of a network computer, holding it or in it.
    private static func instantCovers(_ folder: URL) -> Bool {
        let f = folder.path == "/" ? "" : folder.path
        func meets(_ mount: String) -> Bool { f == mount || f.hasPrefix(mount + "/") || mount.hasPrefix(f + "/") }
        if NtfsDisks.shared.ready.contains(where: { meets($0.mount()) }) { return true }
        let net = NetServers.shared
        return AppSettings.netServers.contains { a in
            net.connectedDisks(a).flatMap(\.shares).contains { net.isOn(a, $0) && (net.mountPath(a, $0).map(meets) ?? false) }
        }
    }

    private static func notCovered(_ name: String) -> String {
        String(localized: "“\(name)” is not on a disk ⚡ reads: the magnifier searches it").plainBolt
    }

    /// What the box says ⚡ searches: every disk, or the folder shown (or that it cannot).
    private var instantHint: String {
        guard AppSettings.instantScope != .all else { return NtfsDisks.shared.hint }
        let folder = tab.folderToSearch
        let name = Mounts.title(folder.path)
        return Self.instantCovers(folder) ? String(localized: "Instant search in “\(name)”")
            : Self.notCovered(name)
    }

    // MARK: instant search (Krenaktron fork)

    private var instantTimer: DispatchWorkItem?

    /// Each change of the instant box: the results follow the text (briefly waited for, so a
    /// fast typist is not searched for at every letter). The first one opens the results in the
    /// tab, the next ones replace them without adding to the history.
    func runInstant(_ text: String) {
        instantTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.showInstant(text) }
        instantTimer = work
        // Settings › Instant search › Wait after typing
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(AppSettings.instantDelay, 0)), execute: work)
    }

    private func showInstant(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespaces)
        let url = BrowserTab.instantURL(query: q, root: tab.folderToSearch, scope: AppSettings.instantScope)
        guard url != tab.url else { return }
        if tab.instantQuery == nil {
            guard !q.isEmpty else { return }
            // as navigate(to:) does, but the box stays open for the next letters
            saveTabState()
            tab.back.append(tab.url)
            tab.forward.removeAll()
            tab.selection = []
            tab.scrollY = nil
        }
        tab.url = url
        load(tab)
        refreshTabs()
    }

    /// Lists what the indexes hold for `q`: every NTFS disk at once, sizes and dates from them.
    private func startInstant(_ t: BrowserTab, _ q: String, id: Int) {
        t.search?.cancel()
        t.search = nil
        let pl = listFor(t) ?? list
        // system and hidden files, and what is left out, as Settings › Instant search says
        let (column, ascending, first, hidden) = (pl.sortKey.sort, pl.ascending, pl.foldersFirst, AppSettings.instantShowSystem)
        let excluded = AppSettings.instantExcluded
        let indexes = NtfsDisks.shared.ready
        let servers = NetServers.shared.ready
        let label = t.url.absoluteString
        let (root, subfolders) = (t.instantRoot, t.instantSubfolders)
        Task.detached(priority: .userInitiated) {
            let t0 = Date()
            let f = ntfsSearch(indexes: indexes, servers: servers, query: q, under: root?.path, subfolders: subfolders, label: label, column: column, ascending: ascending, foldersFirst: first, showHidden: hidden, excluded: excluded)
            let ms = Date().timeIntervalSince(t0) * 1000
            await MainActor.run { [weak self] in
                guard let self, t.loadID == id else { return }
                t.cancelLoadingDelay()
                t.folder = f
                t.error = nil
                t.searchDone = true
                self.refreshPane(t)
                if let l = self.listFor(t) {
                    l.status.performance = q.isEmpty ? NtfsDisks.shared.hint
                        : root.map({ !Self.instantCovers($0) }) == true
                        ? Self.notCovered(Mounts.title(root!.path))
                        : String(localized: "Instant search · \(Int(f.total()).formatted()) found in \(String(format: "%.0f", ms)) ms")
                }
            }
        }
    }

    /// Settings › Instant search changed what is searched: the results shown follow.
    @objc private func instantSettingsChanged(_ note: Notification) {
        let key = AppSettings.changedKey(note)
        guard ["instantShowSystem", "instantExcluded", "instantDisabledDisks", "import"].contains(key) else { return }
        for t in tabs.flatMap({ [$0] + ($0.right.map { [$0] } ?? []) }) where t.instantQuery != nil { load(t) }
    }

    @objc private func netServersChanged() {
        navBar.omnibar.refreshInstantHint()
    }

    /// A disk was read or removed: the box says so, and results shown are searched again.
    @objc private func ntfsIndexChanged() {
        navBar.omnibar.refreshInstantHint()
        for t in tabs.flatMap({ [$0] + ($0.right.map { [$0] } ?? []) }) where t.instantQuery != nil {
            load(t)
        }
    }

    /// Starts the walk and shows what it finds as it finds it (four times a second).
    private func startSearch(_ t: BrowserTab, _ spec: (root: URL, query: String, scope: SearchScope), id: Int) {
        t.search?.cancel()
        t.searchHits = []
        t.searchDone = false
        let pl = listFor(t) ?? list
        // "tag:red AND work", "tag:red OR blue NOT done" (Windows' tag query): Spotlight's tags
        if let expr = TagQuery.expression(spec.query) {
            let (column, ascending, first, hidden) = (pl.sortKey.sort, pl.ascending, pl.foldersFirst, pl.showHidden)
            let names = TagStore.all.map(\.name)
            let label = t.url.absoluteString
            Task.detached(priority: .userInitiated) {
                let paths = TagQuery.run(expr, under: spec.scope == .all ? "/" : spec.root.path, known: names)
                let f = Folder.gathered(label: label, paths: paths, column: column, ascending: ascending, foldersFirst: first, showHidden: hidden)
                await MainActor.run { [weak self] in
                    guard let self, t.loadID == id else { return }
                    t.cancelLoadingDelay()
                    t.folder = f
                    t.error = nil
                    t.searchDone = true
                    self.refreshPane(t)
                }
            }
            return
        }
        // Krenaktron fork: everywhere: the startup disk, the disks connected and then the network's shares; what ⚡ has read, here
        // or on a computer with RustFilesPlus Server, answers from there
        let phone = spec.scope == .all ? nil : Phones.place(of: spec.root)
        if let phone, ArchiveStore.cached(phone.archive) == nil {
            t.error = (Phones.text(ArchiveError.PhoneGone, phone.archive.lastPathComponent), false)
            return refreshPane(t)
        }
        let inPhone = phone.flatMap { p in ArchiveStore.cached(p.archive).map { ($0, p) } }
        t.archive = inPhone.map { ArchiveView(place: ArchivePlace(archive: $0.1.archive, inner: ""), archive: $0.0) }
        let net = NetServers.shared.wholeReady
        let mounted = Mounts.all().filter { $0.browsable && $0.path.hasPrefix("/Volumes/") }
        let job = spec.scope == .all
            ? SearchJob.everywhere(
                roots: ["/"] + mounted.filter(\.isLocal).map(\.path) + mounted.filter { $0.isNetwork && !net.mounts.contains($0.path) }.map(\.path),
                indexes: NtfsDisks.shared.ready, servers: net.servers, query: spec.query, includeHidden: pl.showHidden)
            : inPhone.map { SearchJob.inPhone(phone: $0.0, inner: $0.1.inner, query: spec.query, includeHidden: pl.showHidden, subfolders: spec.scope != .folder) }
                ?? SearchJob.start(root: spec.root.path, query: spec.query, includeHidden: pl.showHidden, subfolders: spec.scope != .folder)
        t.search = job
        if t.folder == nil || t.searchHits.isEmpty {
            t.cancelLoadingDelay()
            t.folder = Folder.gathered(label: t.url.absoluteString, paths: [], column: pl.sortKey.sort, ascending: pl.ascending, foldersFirst: pl.foldersFirst, showHidden: pl.showHidden)
            t.error = nil
            refreshPane(t)
        }
        pollSearch(t, id: id, shown: 0)
    }

    private func pollSearch(_ t: BrowserTab, id: Int, shown: Int) {
        guard t.loadID == id, let job = t.search else { return }
        let fresh = job.take()
        let done = job.isDone()
        t.searchHits += fresh
        let count = t.searchHits.count
        if let l = listFor(t) {
            l.status.performance = done
                ? String(localized: "Search finished · \(count.formatted()) found")
                : String(localized: "Searching… \(count.formatted()) found in \(Int(job.foldersSeen()).formatted()) folders")
        }
        if count != shown || done {
            let paths = t.searchHits, label = t.url.absoluteString
            let pl = listFor(t) ?? list
            let (column, ascending, first, hidden) = (pl.sortKey.sort, pl.ascending, pl.foldersFirst, pl.showHidden)
            let phone = t.archive?.archive
            Task.detached(priority: .userInitiated) {
                let t0 = Date()
                let f = phone?.found(label: label, paths: paths, column: column, ascending: ascending, foldersFirst: first, showHidden: hidden)
                    ?? Folder.gathered(label: label, paths: paths, column: column, ascending: ascending, foldersFirst: first, showHidden: hidden)
                let took = Date().timeIntervalSince(t0)
                await MainActor.run { [weak self] in
                    guard let self, t.loadID == id else { return }
                    // Krenaktron fork: the next look once this one is shown: with many results they ran one over the other
                    if !done {
                        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.25, took * 2)) { [weak self] in self?.pollSearch(t, id: id, shown: count) }
                    }
                    if let l = self.listFor(t), l.url == t.url {
                        t.selection = l.selectedNames
                        t.scrollY = l.scrollY
                    }
                    t.folder = f
                    t.searchDone = done
                    self.listFor(t)?.show(f, at: t.url, selecting: t.selection, scrollTo: t.scrollY, archive: t.archive)
                }
            }
            return
        }
        guard !done else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.pollSearch(t, id: id, shown: count) }
    }

    /// The archive is listed (or not): show the folder in it, or ask for its password.
    private func finishArchiveLoad(_ t: BrowserTab, place: ArchivePlace, opened: Result<Archive, Error>, triedPassword: Bool) {
        switch opened {
        case .success(let archive):
            ArchiveStore.store(archive, for: place.archive)
            if archive.hasFolder(inner: place.inner),
                let f = archive.folder(inner: place.inner, column: (listFor(t) ?? list).sortKey.sort, ascending: (listFor(t) ?? list).ascending, foldersFirst: (listFor(t) ?? list).foldersFirst, showHidden: (listFor(t) ?? list).showHidden)
            {
                t.folder = f
                t.error = nil
                t.archive = ArchiveView(place: place, archive: archive)
            } else {
                t.folder = nil
                t.archive = nil
                t.error = (String(localized: "“\(place.inner)” is not in “\(place.archive.lastPathComponent)”."), false)
            }
        case .failure(ArchiveError.PasswordNeeded):
            guard listFor(t) != nil else { return }
            if let pw = ArchiveStore.askPassword(for: place.archive, in: window, wrong: triedPassword) {
                ArchiveStore.setPassword(pw, for: place.archive)
                return load(t)
            }
            t.folder = nil
            t.archive = nil
            t.error = (String(localized: "“\(place.archive.lastPathComponent)” needs a password."), false)
        case .failure(let e) where place.isPhone:
            ArchiveStore.forget(place.archive)
            t.folder = nil
            t.archive = nil
            t.error = (Phones.text(e, place.archive.lastPathComponent), false)
        case .failure(let e):
            t.folder = nil
            t.archive = nil
            t.error = (String(localized: "“\(place.archive.lastPathComponent)” can’t be opened: \(e.localizedDescription)"), false)
        }
        refreshPane(t)
    }

    /// Move views of an unmounted volume to Home, including inactive tabs and the other pane.
    func volumeDidUnmount(_ volume: URL) {
        guard volume.isFileURL else { return }
        let mount = volume.standardizedFileURL.path
        guard mount != "/" else { return }
        func isOnVolume(_ url: URL) -> Bool {
            guard url.isFileURL else { return false }
            let path = url.standardizedFileURL.path
            return path == mount || path.hasPrefix(mount + "/")
        }
        func isAffected(_ t: BrowserTab) -> Bool {
            isOnVolume(t.diskRoot ?? t.searchSpec?.root ?? t.instantRoot ?? ArchivePlace.locate(t.url)?.archive ?? t.url)
        }
        var changed = false
        for t in tabs.flatMap({ [$0] + ($0.right.map { [$0] } ?? []) }) where isAffected(t) {
            t.search?.cancel()
            t.search = nil
            t.url = BrowserTab.homeURL
            t.folder = nil
            t.archive = nil
            t.error = nil
            t.selection = []
            t.scrollY = nil
            t.forward.removeAll()
            t.back.removeAll(where: isOnVolume)
            if t === tab { navBar.omnibar.end() }
            load(t)
            changed = true
        }
        if changed { refreshTabs() }
    }

    /// Failed ejects don't change the current location; successful unmounts notify all windows.
    func eject(_ volume: URL) {
        guard SidebarView.beginEject(volume) else { return }
        // The directory watcher holds an open descriptor that can prevent ejecting.
        watchers.removeAll()
        Task.detached(priority: .userInitiated) {
            let result = Result { if !Mounts.disconnect(volume) { try NSWorkspace.shared.unmountAndEjectDevice(at: volume) } }
            // which programs hold it, instead of macOS's bare error number
            var users: [String] = []
            if case .failure = result { users = Mounts.users(of: volume.path) }
            let inUse = users.isEmpty ? nil : users.joined(separator: ", ")
            await MainActor.run { [weak self] in
                SidebarView.endEject(volume)
                switch result {
                case .success:
                    for controller in AppDelegate.shared.controllers { controller.volumeDidUnmount(volume) }
                    self?.watch()
                case .failure(let error):
                    self?.watch()
                    self?.showError(inUse.map { String(localized: "“\(volume.lastPathComponent)” is in use and was not ejected. Used by: \($0)") } ?? error.localizedDescription)
                }
            }
        }
    }

    /// Mounts a disk image and shows the disk (it also appears under Drives).
    func openDiskImage(_ url: URL) {
        Task.detached(priority: .userInitiated) {
            let result = Result { try DiskImages.attach(url) }
            await MainActor.run { [weak self] in
                switch result {
                case .success(let mount): self?.navigate(to: mount)
                case .failure(let e): self?.showError(e.localizedDescription)
                }
            }
        }
    }

    /// Lists the folder again in place: selection and scroll kept, or `names` selected.
    private func reload(selecting names: [String]? = nil, rename: Bool = false) {
        // a plain reload (the folder watch) while a name is being edited, or while the listing
        // that will start one is on its way (a new folder), would close the field or drop the
        // rename: the rename's end lists the folder again anyway
        if names?.isEmpty ?? true, !rename, list.isRenaming || pendingRename { return }
        // Krenaktron fork: results were already fixed in place by the operation (foldersChanged): selecting what it made
        // needs no new search
        if let names, !names.isEmpty, !rename, Self.isResults(tab), tab.folder != nil {
            tab.selection = names
            show(tab, in: list)
            return
        }
        if let names, !names.isEmpty {
            tab.selection = names
            tab.scrollY = nil
        } else {
            tab.selection = list.selectedNames
        }
        pendingRename = rename
        load(tab, keepScroll: names?.isEmpty ?? true)
    }

    /// Watches the folders the panes show (both of a dual pane): the ones already watched keep
    /// their watch, so a change seen just before the focus moved (a file dragged from one pane
    /// into the other) still reaches its pane; folders no longer shown are let go.
    private func watch() {
        // (only folders that were listed: one still loading, a slow card say, is not opened for watching yet)
        let shown = Set(panes.map(\.0).filter { !$0.isPage && $0.url.isFileURL && $0.folder != nil }.map(\.url))
        for u in watchers.keys where !shown.contains(u) { watchers[u] = nil }
        for u in shown where watchers[u] == nil {
            watchers[u] = DirectoryWatcher(url: u) { [weak self] in
                self?.folderChanged(u)
                self?.sidebar.treeChanged([u.standardizedFileURL.path])
            }
        }
    }

    /// Whether a file in `f` was changed in the last 3 seconds (being copied in, say). Looks at
    /// the first 20,000 rows at most.
    private static func hasFileBeingWritten(_ f: Folder) -> Bool {
        let since = Int64(Date().timeIntervalSince1970 * 1000) - 3000
        for row in 0..<min(f.count(), 20_000) {
            if let i = f.item(row: row), !i.isDir, i.modifiedMs >= since { return true }
        }
        return false
    }

    /// An in-app move, trash or undo changed these folders: every pane showing one lists it
    /// again, as for a change its watch saw. A watch can miss such a change (on an SMB share,
    /// for example).
    @objc private func foldersChanged(_ note: Notification) {
        guard let changed = note.object as? Set<String>, !changed.isEmpty else { return }
        // Krenaktron fork (owner's decisions, 2026-12-18): after any operation of this app every tab is up to date, each in
        // the cheapest way. A folder tab the operation touched is listed again (the panes shown at once, through the folder
        // watch's path, which waits for a name being edited; hidden tabs when shown again); the others are left alone.
        // Results (a search, the instant search, a tag) are never searched again for it: the items the operation moved,
        // renamed or deleted are fixed in place.
        let touched = { (u: URL) in
            changed.contains(u.standardizedFileURL.path) || changed.contains(u.resolvingSymlinksInPath().standardizedFileURL.path)
        }
        var shown: [URL] = []
        for (t, _) in panes where t.url.isFileURL && !t.isPage && !shown.contains(t.url) && touched(t.url) { shown.append(t.url) }
        for u in shown { folderChanged(u) }
        for (_, l) in panes { l.refreshSideColumns(changed) }
        let all = tabs.flatMap { [$0] + ($0.right.map { [$0] } ?? []) }
        for t in all where t.url.isFileURL && !t.isPage && t.loadID != 0 && touched(t.url) && !panes.contains(where: { $0.0 === t }) {
            t.stale = true
        }
        let from = note.userInfo?["from"] as? [String] ?? [], to = note.userInfo?["to"] as? [String] ?? []
        for t in all where Self.isResults(t) {
            guard let f = t.folder else { continue }
            let pl = listFor(t) ?? list
            let hidden = t.instantQuery != nil ? AppSettings.instantShowSystem : pl.showHidden
            t.folder = f.patched(from: from, to: to, changed: Array(changed), column: pl.sortKey.sort, ascending: pl.ascending,
                                 foldersFirst: pl.foldersFirst, showHidden: hidden)
            if let (_, l) = panes.first(where: { $0.0 === t }) {
                if l.url == t.url { t.selection = l.selectedNames }
                show(t, in: l)
            }
        }
    }

    /// A tab showing results gathered from many folders: a search, the instant search, a tag.
    private static func isResults(_ t: BrowserTab) -> Bool {
        t.instantQuery != nil || t.searchSpec != nil || t.tagName != nil || SmartFolder.isRecents(t.url)
    }

    /// A watched folder changed: every pane showing it lists it again in place.
    private func folderChanged(_ u: URL) {
        for (t, l) in panes where t.url == u && !t.isPage {
            t.fromWatch = true
            if t === tab {
                reload()
            } else {
                if l.url == t.url { t.selection = l.selectedNames }
                load(t, keepScroll: true)
            }
        }
    }

    private static func describe(_ error: Error, at url: URL) -> (text: String, needsAccess: Bool) {
        let name = Mounts.title(url.path)
        switch error as? FsError {
        case .NotFound:
            return (String(localized: "“\(name)” can’t be found."), false)
        case .PermissionDenied:
            return (String(localized: "RustFilesPlus can’t open “\(name)” because it doesn’t have permission. You can give it access in System Settings › Privacy & Security › Full Disk Access."), true)
        default:
            return (String(localized: "“\(name)” can’t be opened: \(error.localizedDescription)"), false)
        }
    }

    private func updateChrome() {
        if dual && AppSettings.dualPanePaths { root.needsLayout = true }
        navBar.back.isEnabled = !tab.back.isEmpty
        navBar.forward.isEnabled = !tab.forward.isEmpty
        navBar.up.isEnabled = !tab.isHome && (tab.isSettings || tab.isDownloads || tab.tagName != nil || tab.smartFolder != nil || tab.searchSpec != nil || tab.diskRoot != nil || tab.url.path != "/")
        if tab.isSettings {
            navBar.omnibar.breadcrumb.segments = [BreadcrumbView.Segment(title: String(localized: "Settings"), url: BrowserTab.settingsURL)]
        } else if tab.isHome {
            navBar.omnibar.breadcrumb.segments = [BreadcrumbView.Segment(title: String(localized: "Home"), url: BrowserTab.homeURL)]
        } else if tab.isDownloads {
            navBar.omnibar.breadcrumb.segments = [BreadcrumbView.Segment(title: "HyperDownload", url: BrowserTab.downloadsURL)]
        } else if let tag = tab.tagName {
            navBar.omnibar.breadcrumb.segments = [BreadcrumbView.Segment(title: String(localized: "Tags"), url: BrowserTab.homeURL), BreadcrumbView.Segment(title: tag, url: tab.url)]
        } else if SmartFolder.isRecents(tab.url) {
            navBar.omnibar.breadcrumb.segments = [BreadcrumbView.Segment(title: String(localized: "Recents"), url: tab.url)]
        } else if let s = tab.smartFolder {
            navBar.omnibar.breadcrumb.segments = BreadcrumbView.segments(for: s.deletingLastPathComponent()) + [BreadcrumbView.Segment(title: s.deletingPathExtension().lastPathComponent, url: tab.url)]
        } else if let r = tab.diskRoot {
            navBar.omnibar.breadcrumb.segments = BreadcrumbView.segments(for: r) + [BreadcrumbView.Segment(title: String(localized: "Disk usage"), url: tab.url)]
        } else if let q = tab.instantQuery {
            // (in a folder: the folder searched, then the search)
            navBar.omnibar.breadcrumb.segments = (tab.instantRoot.map { BreadcrumbView.segments(for: $0) } ?? [])
                + [BreadcrumbView.Segment(title: String(localized: "Instant search: “\(q)”"), url: tab.url)]
        } else if let s = tab.searchSpec {
            // the folder searched, then the search
            navBar.omnibar.breadcrumb.segments = (s.scope == .all ? [BreadcrumbView.Segment(title: SearchScope.all.title(instant: false), url: tab.url)] : BreadcrumbView.segments(for: s.root)) + [BreadcrumbView.Segment(title: String(localized: "Search: “\(s.query)”"), url: tab.url)]
        } else {
            navBar.omnibar.breadcrumb.segments = BreadcrumbView.segments(for: tab.url)
        }
        // Krenaktron fork: in results gathered from many folders (instant search, search, tags, smart
        // folders) the selected item's own path follows the search's name, each part clickable
        if tab.instantQuery != nil || tab.searchSpec != nil || tab.tagName != nil || tab.smartFolder != nil,
            list.selectedURLs.count == 1, let picked = list.selectedURLs.first, picked.isFileURL
        {
            navBar.omnibar.breadcrumb.segments = Array(navBar.omnibar.breadcrumb.segments.suffix(1)) + BreadcrumbView.segments(for: picked)
        }
        navBar.omnibar.currentPath = tab.isPage || !tab.url.isFileURL ? "" : tab.url.path
        // the path to copy or edit: the selected result's when there is one
        if tab.instantQuery != nil || tab.searchSpec != nil, list.selectedURLs.count == 1, let picked = list.selectedURLs.first {
            navBar.omnibar.currentPath = picked.path
        }
        navBar.omnibar.shownQuery = tab.instantQuery ?? tab.searchSpec?.query
        // Krenaktron fork: ⚡ in this folder: the box says which
        if AppSettings.instantScope != .all { navBar.omnibar.refreshInstantHint() }
        sidebar.selectedURL = tab.url
    }

    private func submitPath(_ text: String) {
        // "home" is the Home page, as on Windows
        if text.trimmingCharacters(in: .whitespaces).lowercased() == "home" { return goHome(nil) }
        // "@name": a folder alias (Files › Folder aliases), "@name/sub" goes inside it
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("@") {
            let parts = trimmed.dropFirst().split(separator: "/", maxSplits: 1).map(String.init)
            if let first = parts.first, let target = AppSettings.folderAliases[first] ?? AppSettings.folderAliases.first(where: { $0.key.lowercased() == first.lowercased() })?.value {
                return submitPath(parts.count > 1 ? target + "/" + parts[1] : target)
            }
        }
        let path = (text.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : tab.url.appendingPathComponent(path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            // Files › Run programs from the address bar
            if AppSettings.addressCommands, !tab.isPage, AddressCommand.run(text, in: tab.url) { return }
            showError(String(localized: "“\(text)” can’t be found."))
            return
        }
        if isDir.boolValue {
            navigate(to: url)
        } else {
            navigate(to: url.deletingLastPathComponent(), selecting: url.lastPathComponent)
        }
    }

    func showError(_ text: String) {
        Log.write(text)
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = text
        alert.alertStyle = .warning
        alert.beginSheetModal(for: window)
    }

    // MARK: actions (menus, buttons, keys)

    /// Leaves the Settings page (the bar is not shown over a page) and edits the bar of the
    /// pane in use.
    @objc private func customizeCommandBar(_ note: Notification) {
        guard let w = note.object as? NSWindow, w === window else { return }
        if tab.isSettings {
            if tab.back.isEmpty { navigate(to: FileManager.default.homeDirectoryForCurrentUser) } else { goBack(nil) }
        }
        DispatchQueue.main.async { [weak self] in self?.list.commandBar.beginEditing() }
    }

    @objc func goBack(_ sender: Any?) {
        guard let url = tab.back.popLast() else { return }
        saveTabState()
        tab.forward.append(tab.url)
        tab.url = url
        tab.selection = []
        tab.scrollY = nil
        load(tab)
        refreshTabs()
    }

    @objc func goForward(_ sender: Any?) {
        guard let url = tab.forward.popLast() else { return }
        saveTabState()
        tab.back.append(tab.url)
        tab.url = url
        tab.selection = []
        tab.scrollY = nil
        load(tab)
        refreshTabs()
    }

    @objc func goUp(_ sender: Any?) { goUp(sender, alwaysSelecting: false) }

    func goUp(_ sender: Any?, alwaysSelecting: Bool) {
        // Settings goes up to Home, as on Windows
        if tab.isSettings || tab.isDownloads { return goHome(sender) }
        if tab.isHome { return }
        if tab.tagName != nil || SmartFolder.isRecents(tab.url) { return goHome(sender) }
        if let s = tab.smartFolder { return navigate(to: s.deletingLastPathComponent(), selecting: s.lastPathComponent) }
        // a search goes up to the folder it searched
        if let s = tab.searchSpec { return navigate(to: s.root) }
        if let r = tab.instantRoot { return navigate(to: r) }
        if tab.instantQuery != nil { return goBack(sender) }
        if let r = tab.diskRoot { return navigate(to: r) }
        if let p = Phones.place(of: tab.url), p.inner.isEmpty { return goHome(sender) }
        let parent = tab.url.deletingLastPathComponent()
        guard parent.path != tab.url.path else { return }
        navigate(to: parent, selecting: alwaysSelecting || AppSettings.upSelectsPrevious ? tab.url.lastPathComponent : nil)
    }

    @objc func goHome(_ sender: Any?) { navigate(to: BrowserTab.homeURL) }
    @objc func goHomeFolder(_ sender: Any?) { navigate(to: FileManager.default.homeDirectoryForCurrentUser) }
    @objc func goDocuments(_ sender: Any?) { go(.documentDirectory) }
    @objc func goDesktop(_ sender: Any?) { go(.desktopDirectory) }
    /// Go › Connect to Server…: a network share mounted and opened here.
    @objc func connectToServer(_ sender: Any?) {
        ConnectServer.ask(in: window) { [weak self] url in self?.navigate(to: url) }
    }
    @objc func goDownloads(_ sender: Any?) { go(.downloadsDirectory) }
    // Krenaktron fork: the Finder's other places, with its keys
    @objc func goRecents(_ sender: Any?) { navigate(to: SmartFolder.recents) }
    @objc func goAirDrop(_ sender: Any?) { AirDrop.open() }
    @objc func goTrash(_ sender: Any?) { navigate(to: TrashBin.url) }
    @objc func goUtilities(_ sender: Any?) { navigate(to: URL(fileURLWithPath: "/System/Applications/Utilities")) }
    @objc func goICloud(_ sender: Any?) { if let u = SidebarView.iCloudDrive { navigate(to: u) } }
    @objc func emptyTrash(_ sender: Any?) { list.emptyTrash() }
    @objc func goApplications(_ sender: Any?) { navigate(to: URL(fileURLWithPath: "/Applications")) }

    private func go(_ dir: FileManager.SearchPathDirectory) {
        if let url = FileManager.default.urls(for: dir, in: .userDomainMask).first { navigate(to: url) }
    }

    @objc func refresh(_ sender: Any?) {
        if tab.isHome { return list.reloadHome() }
        reload()
    }
    @objc func openSelection(_ sender: Any?) { list.openSelected() }
    @objc func showPackageContents(_ sender: Any?) {
        if let url = list.selectedPackageURL { navigate(to: url) }
    }
    @objc func toggleHidden(_ sender: Any?) { AppSettings.showHidden.toggle() }
    @objc func toggleAllGroups(_ sender: Any?) { list.toggleAllGroups() }
    @objc func zoomIn(_ sender: Any?) { list.zoom(1) }
    /// Settings › Appearance › Interface scale, a step at a time (⌥⌘+, ⌥⌘−, ⌥⌘0).
    @objc func interfaceBigger(_ sender: Any?) { stepScale(1) }
    @objc func interfaceSmaller(_ sender: Any?) { stepScale(-1) }
    @objc func interfaceActual(_ sender: Any?) { AppSettings.interfacePercent = 100 }
    private func stepScale(_ d: Int) {
        let all = AppSettings.interfaceScales
        let i = all.firstIndex(of: AppSettings.interfacePercent) ?? all.firstIndex(of: 100)!
        AppSettings.interfacePercent = all[min(max(i + d, 0), all.count - 1)]
    }
    @objc func zoomOut(_ sender: Any?) { list.zoom(-1) }
    @objc func openSettings(_ sender: Any?) { navigate(to: BrowserTab.settingsURL) }
    func showSettingsPage(_ page: SettingsPage) { list.showSettings(page: page) }

    /// Development aid (RF_DEMO_PREVIEW): the pane open on `row`, the setting left as it was.
    func demoPreview(row: Int) {
        let was = UserDefaults.standard.bool(forKey: "previewShown")
        list.previewShown = true
        UserDefaults.standard.set(was, forKey: "previewShown")
        list.table.selectRowIndexes([row], byExtendingSelection: false)
    }

    /// Development aid (RF_DEMO_MENU): opens the list's menu as a right-click would.
    func demoMenu(item: Bool) {
        if item { list.table.selectRowIndexes([0], byExtendingSelection: false) } else { list.table.deselectAll(nil) }
        let menu = list.contextMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 300, y: item ? 20 : 200), in: list.table)
    }

    func openSettings(page: SettingsPage) {
        openSettings(nil)
        showSettingsPage(page)
    }

    // MARK: Status Center

    private lazy var statusPopover: NSPopover = {
        let p = NSPopover()
        p.behavior = .transient
        let v = StatusCenterView()
        let vc = NSViewController()
        vc.view = v
        v.onResize = { [weak p] size in p?.contentSize = size }
        p.contentViewController = vc
        p.contentSize = v.frame.size
        return p
    }()

    func toggleStatusCenter() {
        if statusPopover.isShown { return statusPopover.performClose(nil) }
        StatusCenter.shared.unseenFailure = false
        statusChanged()
        statusPopover.show(relativeTo: navBar.statusCenter.bounds, of: navBar.statusCenter, preferredEdge: .maxY)
    }

    /// The ☑ button: accent while something runs, ⚠ after a failure nobody has seen.
    @objc private func statusChanged() {
        let sc = StatusCenter.shared
        navBar.statusCenter.icon = sc.unseenFailure ? "circle-alert" : "list-checks"
        navBar.statusCenter.tint = { p in sc.unseenFailure ? p.danger : (sc.isBusy ? p.accent : p.text) }
        // a ring fills round the button while something runs
        navBar.statusCenter.ring = sc.isBusy ? (sc.overallProgress ?? 0) : nil
        navBar.statusCenter.iconSize = sc.isBusy ? 14 : 16
        navBar.statusCenter.needsDisplay = true
    }
    @objc func focusSearch(_ sender: Any?) { navBar.omnibar.mode == .filter ? navBar.omnibar.end() : navBar.omnibar.begin(.filter) }
    @objc func focusAddress(_ sender: Any?) { navBar.omnibar.begin(.path) }
    @objc func newFolder(_ sender: Any?) { list.newFolder() }
    @objc func cut(_ sender: Any?) { list.cutItems() }
    @objc func copy(_ sender: Any?) { list.copyItems() }
    @objc func paste(_ sender: Any?) { list.pasteItems() }
    @objc func duplicate(_ sender: Any?) { list.duplicateSelected() }

    /// The folder shown in the pane without the keyboard (dual pane), if it is a folder.
    var otherPaneURL: URL? {
        guard dual else { return nil }
        let other = rightActive ? leftList : rightList
        return other.url?.isFileURL == true && other.archiveIsNil ? other.url : nil
    }

    /// ⇧F5 / ⇧F6: the selection copied or moved into the other pane's folder.
    @objc func copyToOtherPane(_ sender: Any?) { toOtherPane(.copy) }
    @objc func moveToOtherPane(_ sender: Any?) { toOtherPane(.move) }
    private func toOtherPane(_ kind: Transfer.Kind) {
        guard let dest = otherPaneURL else { return }
        list.transfer(list.selectedURLs, into: dest, kind: kind, selectHere: false)
    }

    /// F6: the keyboard goes to the other pane.
    @objc func switchPane(_ sender: Any?) {
        guard dual else { return }
        (rightActive ? leftList : rightList).focus()
    }
    @objc func rename(_ sender: Any?) { list.beginRename() }
    /// Krenaktron fork: Edit › Deselect All.
    @objc func selectNone(_ sender: Any?) { list.selectNoItems() }
    @objc func moveToTrash(_ sender: Any?) { list.trashSelected() }
    @objc func toggleQuickLook(_ sender: Any?) { list.toggleQuickLook() }
    @objc func showDetails(_ sender: Any?) { list.setViewMode(.details) }
    @objc func showTiles(_ sender: Any?) { list.setViewMode(.tiles) }
    @objc func showCards(_ sender: Any?) { list.setViewMode(.cards) }
    @objc func showListStyle(_ sender: Any?) { list.setViewMode(.list) }
    @objc func showColumns(_ sender: Any?) { list.setViewMode(.columns) }

    /// Properties of the selection, or of the folder shown when nothing is selected (⌘I).
    @objc func showProperties(_ sender: Any?) { list.showProperties() }

    @objc func togglePreviewPane(_ sender: Any?) {
        list.togglePreviewPane(nil)
        // every window follows
        for c in AppDelegate.shared.controllers where c !== self { c.list.previewShown = list.previewShown }
    }

    @objc func toggleSidebar(_ sender: Any?) {
        sidebarShown.toggle()
        UserDefaults.standard.set(!sidebarShown, forKey: "sidebarHidden")
        root.needsLayout = true
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let selected = !list.selectedNames.isEmpty
        switch item.action {
        case #selector(goBack(_:)): return !tab.back.isEmpty
        case #selector(goForward(_:)): return !tab.forward.isEmpty
        case #selector(goUp(_:)): return tab.url.path != "/"
        case #selector(showPackageContents(_:)): return list.selectedPackageURL != nil
        case #selector(openSelection(_:)), #selector(cut(_:)), #selector(BrowserWindowController.copy(_:) as (BrowserWindowController) -> (Any?) -> Void), #selector(moveToTrash(_:)),
            #selector(toggleQuickLook(_:)), #selector(selectNone(_:)):
            return selected
        case #selector(goICloud(_:)): return SidebarView.iCloudDrive != nil
        case #selector(emptyTrash(_:)): return !TrashBin.everything().isEmpty
        case #selector(rename(_:)): return !list.selectedNames.isEmpty && (list.archiveIsNil || list.archiveEditable)
        case #selector(addToShelf(_:)): return selected && list.archiveIsNil
        case #selector(toggleDualPane(_:)):
            item.state = dual ? .on : .off
            return true
        case #selector(toggleBookmarksBar(_:)):
            item.title = AppSettings.bookmarksBar ? String(localized: "Hide Bookmarks Bar") : String(localized: "Show Bookmarks Bar")
            return true
        case #selector(bookmarkThisFolder(_:)):
            return !tab.isPage && tab.url.isFileURL && !Bookmarks.contains(tab.url)
        case #selector(toggleShelf(_:)):
            item.title = list.shelfShown ? String(localized: "Hide Shelf") : String(localized: "Show Shelf")
            return true
        case #selector(paste(_:)): return list.folder != nil && (list.archiveIsNil ? FileListController.canPaste : list.archiveEditable && Clipboard.hasFiles)
        case #selector(duplicate(_:)): return selected && list.archiveIsNil && list.url?.isFileURL == true
        case #selector(copyToOtherPane(_:)), #selector(moveToOtherPane(_:)): return dual && selected && list.archiveIsNil && otherPaneURL != nil
        case #selector(switchPane(_:)): return dual
        case #selector(newFolder(_:)): return list.folder != nil
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)): return tabs.count > 1
        case #selector(reopenClosedTab(_:)): return !closedTabs.isEmpty
        case #selector(showDetails(_:)):
            item.state = list.viewMode == .details ? .on : .off
            return true
        case #selector(showTiles(_:)):
            item.state = list.viewMode == .tiles ? .on : .off
            return true
        case #selector(showCards(_:)):
            item.state = list.viewMode == .cards ? .on : .off
            return true
        case #selector(showListStyle(_:)):
            item.state = list.viewMode == .list ? .on : .off
            return true
        case #selector(showColumns(_:)):
            item.state = list.viewMode == .columns ? .on : .off
            return true
        case #selector(zoomIn(_:)), #selector(zoomOut(_:)): return !tab.isPage
        case #selector(toggleAllGroups(_:)): return list.groupsApply && !list.groupCounts.isEmpty
        case #selector(toggleHidden(_:)):
            item.state = AppSettings.showHidden ? .on : .off
            return true
        case #selector(showProperties(_:)): return list.archiveIsNil && list.url != nil
        case #selector(togglePreviewPane(_:)):
            item.title = list.previewShown ? String(localized: "Hide Preview") : String(localized: "Show Preview")
            return true
        case #selector(toggleSidebar(_:)):
            item.title = sidebarShown ? String(localized: "Hide Sidebar") : String(localized: "Show Sidebar")
            return true
        default: return true
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
