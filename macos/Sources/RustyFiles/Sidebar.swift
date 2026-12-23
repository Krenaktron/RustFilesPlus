import AppKit

/// The sidebar (workspace.rs `sidebar`): Home, "Pinned" and its folders, the drives, Trash;
/// Settings below a divider at the bottom. Items are 32 high, rounded 6; the selected one
/// stands on a glass lens that slides from item to item (HyperGlass's sidebar lens). No
/// background of its own: the window's glass shows.
@MainActor
final class SidebarView: FlippedView {
    // Krenaktron fork: pinSection and pinSpacer, the Pinned zone's sections and spacers (PinBoard.swift)
    enum Kind { case home, place, pinned, cloud, drive, tag, tree, downloads, trash, settings, header, pinSection, pinSpacer, network, recents, airdrop, phone }

    struct Item {
        let kind: Kind
        let title: String
        let icon: String
        let url: URL?
        /// A tag's colour (drawn as a dot in place of the icon).
        var color: NSColor? = nil
        /// The folder tree: how deep, and whether it has folders inside (a chevron).
        var depth = 0
        var expandable = false
        /// Only headings have a section. Pinned also takes drops while folded (issue 1050).
        var section: AppSettings.SidebarSection? = nil
        var pinHeader: Bool { section == .pinned }
        var expanded = false
        /// A drive: how full it is (0…1) and "used / total", for its bar.
        var used: Double? = nil
        var space: String? = nil
        /// A drive that can be ejected: an eject button at the end of its row (Windows issue 406).
        var ejectable = false
        /// Krenaktron fork: a Pinned entry's id on the board, its colour, and whether it is a file.
        var pinID: String? = nil
        var tint: NSColor? = nil
        var isFile = false
        /// Krenaktron fork: a network share not mounted on this Mac (drawn quieter).
        var away = false
        var onBoard: Bool { pinID != nil }
    }

    /// A USB stick, a disc, a disk image, a server: what macOS can eject.
    static func isEjectable(_ url: URL) -> Bool {
        // Krenaktron fork: a share always is; its computer is not asked (Mounts)
        if Mounts.network(holding: url.path) != nil { return true }
        let v = try? url.resourceValues(forKeys: [.volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey, .volumeIsInternalKey])
        return v?.volumeIsEjectable == true || v?.volumeIsRemovable == true || v?.volumeIsLocal == false || v?.volumeIsInternal == false
    }

    /// The folder tree's open folders (paths), kept across starts.
    private var expanded: Set<String> = Set((UserDefaults.standard.stringArray(forKey: "treeExpanded") ?? []).filter { !($0 + "/").hasPrefix(Phones.root) }) {
        didSet { UserDefaults.standard.set(Array(expanded), forKey: "treeExpanded") }
    }

    func toggle(_ item: Item) {
        guard let p = item.url.map(Mounts.path) else { return }
        if expanded.contains(p) { expanded.remove(p) } else { expanded.insert(p) }
        reload()
    }

    /// The folders inside `dir` (not hidden, not packages), by name.
    nonisolated private static func subfolders(_ dir: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        let fm = FileManager.default
        // Krenaktron fork: in /Volumes the shares are folders, known without asking their computers
        let shares = dir.path == "/Volumes" ? Set(Mounts.recent().filter { $0.isNetwork && $0.browsable }.map(\.path)) : []
        let all = shares.isEmpty
            ? (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
            : ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }.map { dir.appendingPathComponent($0, isDirectory: true) }
        return all.filter {
            if shares.contains($0.path) { return true }
            let v = try? $0.resourceValues(forKeys: Set(keys))
            return v?.isDirectory == true && v?.isPackage != true
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        .prefix(400).map { $0 }
    }

    /// Krenaktron fork (owner's request, 2026-12-18): whether a closed folder of the tree has a subfolder, by path, found off
    /// the main thread. rustyfiles took every closed folder for one with subfolders (no disk read per row), so empty ones
    /// showed the ">" as well; now a folder with none loses it as soon as that is known.
    private var hasSubfolder: [String: Bool] = [:]
    private var checking: Set<String> = []
    private var toCheck: [String] = []

    /// Whether `dir` holds at least one folder (not hidden, not a package), as `subfolders` counts them: read until the first.
    nonisolated private static func anySubfolder(_ dir: URL) -> Bool {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants])
        else { return false }
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true && v?.isPackage != true { return true }
        }
        return false
    }

    /// The closed folders shown whose subfolders are not known yet, looked at off the main thread; the tree is rebuilt only
    /// when one has none (its ">" goes).
    private func checkSubfolders() {
        let paths = Array(Set(toCheck.filter { hasSubfolder[$0] == nil && !checking.contains($0) }))
        toCheck.removeAll()
        guard !paths.isEmpty else { return }
        checking.formUnion(paths)
        Task.detached(priority: .utility) {
            var found: [String: Bool] = [:]
            for p in paths { found[p] = Self.anySubfolder(URL(fileURLWithPath: p)) }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.checking.subtract(paths)
                self.hasSubfolder.merge(found) { $1 }
                if found.values.contains(false) { self.reload() }
            }
        }
    }

    /// Krenaktron fork: the subfolders of a folder open in the tree on a network share: the ones known from the last time (nil:
    /// none yet) at once, and asked again off the main thread; the tree is drawn again when they changed.
    private func kidsOnNetwork(_ dir: URL, _ path: String) -> [URL]? {
        if askingKids.insert(path).inserted {
            Task.detached(priority: .utility) {
                let now = Self.subfolders(dir)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.askingKids.remove(path)
                    guard self.networkKids[path] != now else { return }
                    self.networkKids[path] = now
                    self.reloadSoon(0.1)
                }
            }
        }
        return networkKids[path]
    }
    private var networkKids: [String: [URL]] = [:]
    private var askingKids: Set<String> = []

    private func treeItems(_ dir: URL, depth: Int, title: String? = nil, icon: String = "folder") -> [Item] {
        let path = Mounts.path(dir)
        let open = expanded.contains(path)
        // Krenaktron fork: a folder on a network share is read off the main thread (kidsOnNetwork)
        let remote = Mounts.network(holding: path) != nil
        let found = !open ? [] : remote ? kidsOnNetwork(dir, path) : Self.subfolders(dir)
        let kids = found ?? []
        // a closed folder: its ">" until it is known to have no subfolder
        if !open, hasSubfolder[path] == nil {
            if toCheck.isEmpty { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.checkSubfolders() } } }
            toCheck.append(path)
        }
        let hasKids = open ? found?.isEmpty != true : (hasSubfolder[path] ?? true)
        var out = [Item(kind: .tree, title: title ?? Mounts.title(path), icon: icon, url: dir,
                        depth: depth, expandable: hasKids, expanded: open)]
        for k in kids { out += treeItems(k, depth: depth + 1) }
        return out
    }

    /// Appearance › Follow the open folder: the tree opens down to it.
    func follow(_ url: URL) {
        guard AppSettings.showsSection(.tree), AppSettings.treeFollows, url.isFileURL, Phones.place(of: url) == nil else { return }
        let target = Mounts.path(url)
        let roots = [FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path, "/"]
        guard let root = roots.first(where: { target == $0 || target.hasPrefix($0 == "/" ? "/" : $0 + "/") }) else { return }
        var add: [String] = []
        // by path, so it ends at "/" whatever a URL above the root comes back as (issue 429:
        // "/.." and then "/../.." made the same walk endless, here on the main thread)
        var d = (target as NSString).deletingLastPathComponent
        while d.count >= root.count, d.hasPrefix(root) {
            add.append(d)
            if d == root || d == "/" { break }
            let up = (d as NSString).deletingLastPathComponent
            if up.isEmpty || up == d { break }
            d = up
        }
        let new = Set(add).subtracting(expanded)
        guard !new.isEmpty else { return }
        expanded.formUnion(new)
        reload()
    }

    /// How the two places without a folder are named among the hidden ones.
    static let recentsPlace = "rustyfiles:recents", airdropPlace = "rustyfiles:airdrop"

    var onEmptyTrash: (() -> Void)?
    var onSelect: ((Item) -> Void)?
    var onEject: ((URL) -> Void)?

    private static let ejectStateChanged = Notification.Name("rfSidebarEjectStateChanged")
    private static var ejecting: Set<String> = []

    /// Something in the sidebar started or ended being ejected or connected to.
    static func busyChanged() { NotificationCenter.default.post(name: ejectStateChanged, object: nil) }

    static func isEjecting(_ volume: URL) -> Bool { ejecting.contains(Mounts.path(volume)) }

    static func beginEject(_ volume: URL) -> Bool {
        guard ejecting.insert(Mounts.path(volume)).inserted else { return false }
        NotificationCenter.default.post(name: ejectStateChanged, object: nil)
        return true
    }

    static func endEject(_ volume: URL) {
        ejecting.remove(Mounts.path(volume))
        NotificationCenter.default.post(name: ejectStateChanged, object: nil)
    }

    @objc private func refreshEjectIndicators() { list.refreshEjectIndicators() }
    var onOpenInNewTab: ((URL) -> Void)?
    var onOpenInNewWindow: ((URL) -> Void)?
    var onDiskUsage: ((URL) -> Void)?

    /// The menu of a folder in the sidebar, which the address bar's segments show too (issue
    /// 331): open here / in a new tab / in a new window, pin, copy the path, Terminal,
    /// Properties and Disk usage. Callers add their own items to the end.
    func folderMenu(_ url: URL, pinnable: Bool = true, open: @escaping () -> Void) -> MenuBuilder {
        let b = MenuBuilder()
        b.add(String(localized: "Open"), "square-arrow-out-up-right", open)
        b.add(String(localized: "Open in new tab"), "square-plus") { [weak self] in self?.onOpenInNewTab?(url) }
        b.add(String(localized: "Open in new window"), "app-window") { [weak self] in self?.onOpenInNewWindow?(url) }
        b.separator()
        if pinnable {
            let pinned = MenuActions.isPinned(url)
            b.add(pinned ? String(localized: "Unpin from sidebar") : String(localized: "Pin to sidebar"), pinned ? "pin-off" : "pin") {
                MenuActions.setPinned(url, !pinned)
            }
        }
        b.add(String(localized: "Copy path"), "clipboard-copy") { MenuActions.copyPaths([url]) }
        b.add(String(localized: "Open in Terminal"), "square-terminal") { MenuActions.openInTerminal(url) }
        b.add(String(localized: "Properties"), "wrench", key: "i") { PropertiesWindow.show([url]) }
        b.add(String(localized: "Disk usage"), "chart-pie") { [weak self] in self?.onDiskUsage?(url) }
        NetServers.menu(b, for: url) // Krenaktron fork: a network share in the instant search
        return b
    }
    var selectedURL: URL? {
        didSet {
            if let u = selectedURL, u != oldValue { follow(u) }
            list.needsDisplay = true
            bottom.needsDisplay = true
            placeLens(animated: true)
        }
    }

    private let scroll = NSScrollView()
    /// The scrolled content: the lens, and over it the items.
    private let document = FlippedView()
    /// A row's lens: 32 high, so rounded 14 (glass.rs `LENS_MAX_RADIUS`).
    private let lens = LensView(cornerRadius: 14)
    private let list = SidebarListView()
    private let divider = Divider()
    private let bottom = SidebarListView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        document.addSubview(lens)
        document.addSubview(list)
        lens.isHidden = true
        scroll.documentView = document
        list.owner = self
        bottom.owner = self
        [scroll, divider, bottom].forEach(addSubview)
        // Krenaktron fork: the Trash is always in sight, over Settings (it was the last row of the list, after the tags, seen only by
        // scrolling to the end: owner's report, 2026-12-23)
        bottom.items = [Item(kind: .trash, title: String(localized: "Trash"), icon: "trash", url: TrashBin.url),
                        Item(kind: .settings, title: String(localized: "Settings"), icon: "settings", url: BrowserTab.settingsURL)]
        bottom.hasLens = false
        reload()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(self, selector: #selector(mountsChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refreshEjectIndicators), name: Self.ejectStateChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(volumesChanged), name: .rfPinsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(volumesChanged), name: .rfNetworkPlacesChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(volumesChanged), name: .rfPhonesChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged(_:)), name: .rfSettingsChanged, object: nil)
        // Krenaktron fork: the folder tree follows moves, copies, renames and deletes made in the app
        NotificationCenter.default.addObserver(self, selector: #selector(foldersChanged(_:)), name: .rfFoldersChanged, object: nil)
    }

    /// Krenaktron fork: the tree was built once and never looked at the disk again, so a folder
    /// moved into another stayed where it was in the tree. A folder that changed and is open in
    /// the tree (its subfolders are listed) lists them again.
    @objc private func foldersChanged(_ note: Notification) {
        guard let changed = note.object as? Set<String> else { return }
        treeChanged(changed)
    }

    /// Also called by the window when a folder it watches changes (a change made outside the app).
    func treeChanged(_ paths: Set<String>) {
        // Krenaktron fork: a closed folder whose contents changed may have gained or lost its subfolders: looked at again
        var known = false
        for p in paths where hasSubfolder.removeValue(forKey: p) != nil { known = true }
        guard AppSettings.showsSection(.tree), known || !paths.isDisjoint(with: expanded) else { return }
        reloadSoon(0.2)
    }

    /// Krenaktron fork: several reasons to draw the sidebar again in a row (a computer connects up to five shares at once) draw it once.
    private func reloadSoon(_ delay: Double) {
        treeReload?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.reload() } }
        treeReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    @objc private func mountsChanged() { reloadSoon(0.15) }
    private var treeReload: DispatchWorkItem?

    @objc private func settingsChanged(_ note: Notification) {
        if ["addons", "sidebarSectionOrder", "sidebarHidden", "sidebarFolded", "sidebarTree", "tagList", "hiddenPlaces", "sidebarDriveSpace", "compactSidebar", "sidebarTextPercent", "nameTruncation", "pinBoard", "import"].contains(AppSettings.changedKey(note)) { reload() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func volumesChanged() { reload() }

    /// A pinned folder's icon: the known folders have their own (on macOS icons), as in Finder.
    static func placeIcon(_ url: URL) -> String {
        let fm = FileManager.default
        let known: [(FileManager.SearchPathDirectory, String)] = [
            (.desktopDirectory, "place-desktop"), (.downloadsDirectory, "place-downloads"), (.documentDirectory, "place-documents"),
            (.picturesDirectory, "place-pictures"), (.musicDirectory, "place-music"), (.moviesDirectory, "place-movies"),
        ]
        let path = Mounts.path(url)
        for (dir, icon) in known where fm.urls(for: dir, in: .userDomainMask).first?.standardizedFileURL.path == path { return icon }
        return path == fm.homeDirectoryForCurrentUser.standardizedFileURL.path ? "place-home" : "folder"
    }

    func reload() {
        let fm = FileManager.default
        var items: [Item] = [Item(kind: .home, title: String(localized: "Home"), icon: "house", url: BrowserTab.homeURL)]
        // Krenaktron fork: the Finder's two other places
        if !AppSettings.hiddenPlaces.contains(Self.recentsPlace) {
            items.append(Item(kind: .recents, title: String(localized: "Recents"), icon: "clock", url: SmartFolder.recents))
        }
        if !AppSettings.hiddenPlaces.contains(Self.airdropPlace), AirDrop.isThere {
            items.append(Item(kind: .airdrop, title: "AirDrop", icon: "radio", url: nil))
        }

        func addSection(_ section: AppSettings.SidebarSection, _ title: String, rows: () -> [Item]) {
            let expanded = !AppSettings.isSidebarSectionFolded(section)
            items.append(Item(kind: .header, title: title, icon: "", url: nil, section: section, expanded: expanded))
            if expanded { items += rows() }
        }

        for section in AppSettings.sidebarSectionOrder where AppSettings.showsSection(section) {
            switch section {
            case .libraries:
                if !AppSettings.hidesPlace(URL(fileURLWithPath: "/Applications")) {
                    items.append(Item(kind: .place, title: fm.displayName(atPath: "/Applications"), icon: "app-window-mac", url: URL(fileURLWithPath: "/Applications")))
                }
                if let lib = fm.urls(for: .libraryDirectory, in: .userDomainMask).first, !AppSettings.hidesPlace(lib) {
                    items.append(Item(kind: .place, title: String(localized: "Library"), icon: "library", url: lib))
                }
            case .pinned:
                addSection(.pinned, String(localized: "Pinned")) { Self.boardItems() }
            case .cloud:
                let clouds = Self.cloudPlaces()
                if !clouds.isEmpty {
                    addSection(.cloud, String(localized: "Cloud")) {
                        clouds.map { Item(kind: .cloud, title: $0.title, icon: "cloud", url: $0.url) }
                    }
                }
            case .drives:
                let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsLocalKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey]
                // no .skipHiddenVolumes: macOS hides browsable volumes from that list, e.g. virtiofs
                // shared folders (issue 1023) - filter on volumeIsBrowsable ourselves instead
                // Krenaktron fork: the kernel's list (Mounts): a share's computer is not asked while the window waits
                let mounts = Mounts.all().filter(\.browsable)
                let remote = Set(mounts.filter(\.isNetwork).map(\.path))
                let volumes = mounts.map(\.url)
                if !volumes.isEmpty {
                    addSection(.drives, String(localized: "Drives")) {
                        volumes.filter { !AppSettings.hidesPlace($0) }.map { v in
                            if remote.contains(v.path) {
                                var item = Item(kind: .drive, title: v.lastPathComponent, icon: "server", url: v)
                                item.ejectable = true
                                return item
                            }
                            let values = try? v.resourceValues(forKeys: Set(keys))
                            let icon = values?.volumeIsLocal == false ? "server" : "hard-drive"
                            var item = Item(kind: .drive, title: values?.volumeLocalizedName ?? v.lastPathComponent, icon: icon, url: v)
                            // a usage bar under the name (red above 90 %); a server that does not answer gets none
                            if values?.volumeIsLocal != false, let total = values?.volumeTotalCapacity, total > 0, let free = values?.volumeAvailableCapacity {
                                let used = max(total - free, 0)
                                item.used = Double(used) / Double(total)
                                item.space = "\(formatSize(bytes: UInt64(used))) / \(formatSize(bytes: UInt64(total)))"
                            }
                            item.ejectable = Self.isEjectable(v)
                            return item
                        } + Phones.shared.list.map { Item(kind: .phone, title: $0.name, icon: "smartphone", url: Phones.url($0)) }
                    }
                }
            case .network:
                // Krenaktron fork: the computers of the local network and their shares
                let found = NetworkPlaces.items()
                if !found.isEmpty { addSection(.network, String(localized: "Network")) { found } }
            case .tree:
                addSection(.tree, String(localized: "Folders")) {
                    treeItems(fm.homeDirectoryForCurrentUser, depth: 0, icon: "house")
                        + treeItems(URL(fileURLWithPath: "/"), depth: 0, title: (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? "/", icon: "hard-drive")
                }
            case .tags:
                let tags = TagStore.all
                if !tags.isEmpty {
                    addSection(.tags, String(localized: "Tags")) {
                        tags.map { Item(kind: .tag, title: $0.name, icon: "tag", url: TagStore.url($0.name), color: TagStore.color($0.color)) }
                    }
                }
            }
        }
        defer { needsLayout = true }
        // HyperDownload's page, once the add-on is installed (above Trash, as on Windows)
        if HyperDownload.isInstalled {
            items.append(Item(kind: .downloads, title: "HyperDownload", icon: "download", url: BrowserTab.downloadsURL))
        }
        list.items = items
        needsLayout = true
    }

    static var iCloudDrive: URL? {
        let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// The cloud folders this Mac syncs: iCloud Drive, then each File Provider root under
    /// ~/Library/CloudStorage by its provider's name (the account added when one has several).
    static func cloudPlaces() -> [(title: String, url: URL)] {
        let fm = FileManager.default
        let lib = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        var out: [(String, URL)] = []
        if let icloud = iCloudDrive { out.append(("iCloud Drive", icloud)) }
        let roots = ((try? fm.contentsOfDirectory(at: lib.appendingPathComponent("CloudStorage"), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let names: [String: String] = ["GoogleDrive": "Google Drive", "OneDrive": "OneDrive", "Dropbox": "Dropbox", "Box": "Box", "pCloudDrive": "pCloud Drive"]
        let providers = roots.map { $0.lastPathComponent.split(separator: "-", maxSplits: 1).map(String.init) }
        for (url, parts) in zip(roots, providers) {
            let provider = names[parts[0]] ?? parts[0]
            let several = providers.filter { $0[0] == parts[0] }.count > 1
            let title = several && parts.count > 1 ? "\(provider) (\(parts[1]))" : provider
            out.append((title, url))
        }
        return out.filter { !AppSettings.hidesPlace($0.1) }
    }

    override func layout() {
        super.layout()
        // bottom block: divider (mx_2) then Settings in a px_2 py_1 wrapper
        let bottomH = bottom.contentHeight
        bottom.frame = NSRect(x: 0, y: bounds.height - bottomH, width: bounds.width, height: bottomH)
        divider.frame = NSRect(x: 8, y: bottom.frame.minY - 1, width: bounds.width - 16, height: 1)
        scroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: divider.frame.minY)
        document.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(list.contentHeight, scroll.contentSize.height))
        list.frame = document.bounds
        placeLens(animated: false)
    }

    private func placeLens(animated: Bool) {
        lens.move(to: list.selectedRect ?? .zero, animated: animated && !inLiveResize)
    }

    func clicked(_ item: Item) {
        // Krenaktron fork: a pinned file opens in its app; a section folds
        if item.kind == .pinSection, let id = item.pinID { return PinBoard.toggleFold(id) }
        if item.kind == .pinSpacer { return }
        if item.kind == .airdrop { return AirDrop.open() }
        // Krenaktron fork: a network computer, or a share not mounted yet
        if item.kind == .network, item.url?.isFileURL != true {
            return NetworkPlaces.clicked(item, window: window) { [weak self] in self?.onSelect?(Item(kind: .drive, title: "", icon: "", url: $0)) }
        }
        if item.isFile, let url = item.url {
            NSWorkspace.shared.open(url)
            return
        }
        onSelect?(item)
    }

    /// Krenaktron fork: a pinned file's folder, with it selected.
    var onReveal: ((URL) -> Void)?

    /// Krenaktron fork: the Pinned zone's rows, from the board: sections (their pins hidden
    /// while folded), spacers, folders and files, each pin in its own or its section's colour.
    static func boardItems() -> [Item] {
        let fm = FileManager.default
        var out: [Item] = []
        var sectionColor: NSColor?
        var folded = false
        for e in PinBoard.load() {
            switch e.kind {
            case .section:
                sectionColor = PinColors.color(e.color)
                folded = e.folded ?? false
                out.append(Item(kind: .pinSection, title: e.name ?? "", icon: "", url: nil, expanded: !folded, pinID: e.id, tint: sectionColor))
            case .spacer:
                if !folded { out.append(Item(kind: .pinSpacer, title: "", icon: "", url: nil, pinID: e.id)) }
            case .pin:
                guard !folded, let path = e.path else { continue }
                let url = NetworkPins.url(path)
                var isDir: ObjCBool = false
                let exists: Bool
                if Mounts.network(holding: path) != nil {
                    let k = NetworkPins.kind(path)
                    exists = k?.exists ?? false
                    isDir = ObjCBool(k?.isDirectory ?? false)
                } else {
                    exists = fm.fileExists(atPath: path, isDirectory: &isDir)
                }
                let isFile = exists && !isDir.boolValue || (!exists && !url.pathExtension.isEmpty)
                let package = isDir.boolValue && ItemDisplay.isPackageDirectory(named: url.lastPathComponent)
                out.append(Item(kind: .pinned, title: e.name ?? Mounts.title(path),
                                icon: isFile || package ? "file" : placeIcon(url), url: url,
                                pinID: e.id, tint: PinColors.color(e.color) ?? sectionColor, isFile: isFile || package))
            }
        }
        return out
    }

    /// File URLs compared in their standard form; other places (Settings) as they are.
    static func norm(_ u: URL) -> URL { u.isFileURL ? URL(fileURLWithPath: Mounts.path(u), isDirectory: false) : u }
}

/// One column of sidebar items (`px_2`, `py_1`, `gap_0p5`).
@MainActor
final class SidebarListView: HoverView {
    weak var owner: SidebarView?
    /// The item a drag is over (drawn as a drop target).
    private var dropIndex: Int? { didSet { if dropIndex != oldValue { needsDisplay = true } } }
    var items: [SidebarView.Item] = [] { didSet { refreshEjectIndicators() } }
    private final class EjectIndicator: NSProgressIndicator {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private var ejectIndicators: [String: EjectIndicator] = [:]

    func refreshEjectIndicators() {
        needsDisplay = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let rows = rects()
        var active: Set<String> = []
        for (i, item) in items.enumerated() {
            guard let url = item.url else { continue }
            let connecting = item.kind == .network && ConnectServer.connecting.contains(url)
            guard connecting || item.ejectable && SidebarView.isEjecting(url) else { continue }
            let path = connecting ? url.absoluteString : Mounts.path(url)
            active.insert(path)
            let spinner = ejectIndicators[path] ?? EjectIndicator(frame: .zero)
            spinner.frame = ejectRect(i, row: rows[i])
            if ejectIndicators[path] == nil {
                spinner.style = .spinning
                spinner.controlSize = .small
                spinner.isIndeterminate = true
                spinner.setAccessibilityLabel(connecting ? String(localized: "Connecting to \(item.title)") : String(localized: "Ejecting…"))
                addSubview(spinner)
                spinner.startAnimation(nil)
                ejectIndicators[path] = spinner
            }
        }
        for path in Set(ejectIndicators.keys).subtracting(active) {
            ejectIndicators.removeValue(forKey: path)?.removeFromSuperview()
        }
    }
    /// The list in the scroll view has a lens under its selected item; the bottom one draws
    /// the Fluent selection (fill and pill) itself.
    var hasLens = true

    /// The places' names, at Settings › Appearance › Sidebar text size.
    static var itemFont: NSFont {
        let pct = AppSettings.sidebarTextPercent
        return pct == 100 ? Metrics.textSm : NSFontManager.shared.convert(Metrics.textSm, toSize: (Metrics.textSm.pointSize * CGFloat(pct) / 100).rounded())
    }

    private func rects() -> [NSRect] {
        var y: CGFloat = 4
        return items.map { item in
            let compact = AppSettings.compactSidebar
            var h: CGFloat = item.kind == .header ? (compact ? 6 : 12) + 16 + 4 : (compact ? 24 : 32)
            // Krenaktron fork: a section's title is a little lower than a heading; a spacer is a gap
            if item.kind == .pinSection { h = (compact ? 4 : 8) + 16 + 4 }
            if item.kind == .pinSpacer { h = compact ? 8 : 14 }
            // a drive's bar, and its numbers under it (Settings › Show drive space in numbers)
            if item.used != nil { h = AppSettings.sidebarDriveSpace ? 54 : 38 }
            let r = NSRect(x: 8, y: y, width: bounds.width - 16, height: h)
            y += h + 2
            return r
        }
    }

    var contentHeight: CGFloat { (rects().last?.maxY ?? 0) + 4 }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        registerForDraggedTypes([.fileURL] + ArchiveDrag.draggedTypes)
    }

    /// Where files dropped on item `i` go (a folder, a drive), or nil (Home, Settings).
    private func dropURL(_ i: Int) -> URL? {
        let item = items[i]
        if item.kind == .tag { return item.url }
        guard let url = item.url, url.isFileURL, item.kind != .header, item.kind != .phone else { return nil }
        return url
    }

    private func dragOperation(_ info: NSDraggingInfo) -> NSDragOperation {
        let pt = convert(info.draggingLocation, from: nil)
        // near the top or the bottom edge, the list scrolls under the drag (Windows issue 301)
        if let clip = enclosingScrollView?.contentView {
            let v = visibleRect, edge: CGFloat = 28
            let dy: CGFloat = pt.y < v.minY + edge ? -12 : (pt.y > v.maxY - edge ? 12 : 0)
            if dy != 0 {
                let y = min(max(clip.bounds.origin.y + dy, 0), max(bounds.height - clip.bounds.height, 0))
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
                enclosingScrollView?.reflectScrolledClipView(clip)
            }
        }
        let urls = FileListController.droppedURLs(info)
        fileDrag = !urls.isEmpty
        // on the "Pinned" header or one of its sections, folders and files get pinned (Krenaktron fork: files too)
        if let h = rowIndex(at: pt), items[h].pinHeader || items[h].kind == .pinSection || items[h].kind == .pinSpacer {
            dropIndex = urls.isEmpty || items[h].kind == .pinSpacer ? nil : h
            return dropIndex == nil ? [] : .link
        }
        // Krenaktron fork: files dropped on AirDrop are sent
        if let h = rowIndex(at: pt), items[h].kind == .airdrop {
            dropIndex = urls.isEmpty ? nil : h
            return dropIndex == nil ? [] : .copy
        }
        dropIndex = index(at: pt).flatMap { dropURL($0) != nil ? $0 : nil }
        // out of an archive: into folders and drives only
        if ArchiveDrag.carries(info) {
            if let i = dropIndex, items[i].kind == .trash || items[i].kind == .tag { dropIndex = nil }
            return dropIndex == nil ? [] : .copy
        }
        guard let i = dropIndex, let dest = dropURL(i), !urls.isEmpty else { return [] }
        if items[i].kind == .trash { return .delete }
        if items[i].kind == .tag { return .link }
        return FileListController.dropKind(info, urls, into: dest) == .copy ? .copy : .move
    }

    // (asked again while the pointer rests, so the edge keeps scrolling)
    override func wantsPeriodicDraggingUpdates() -> Bool { true }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dragOperation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dragOperation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropIndex = nil
        fileDrag = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        dropIndex = nil
        fileDrag = false
    }

    /// While files are dragged over the sidebar, the "Pinned" header says it takes them.
    private var fileDrag = false { didSet { if fileDrag != oldValue { needsDisplay = true } } }

    private static func folders(_ urls: [URL]) -> [URL] {
        urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { $0.isDirectory == true && $0.isPackage != true } ?? false }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer {
            dropIndex = nil
            fileDrag = false
        }
        if ArchiveDrag.carries(sender) {
            guard let i = dropIndex, let dest = dropURL(i) else { return false }
            ArchiveDrag.drop(into: dest, window: window)
            return true
        }
        let urls = FileListController.droppedURLs(sender)
        if let i = dropIndex, items[i].pinHeader {
            PinBoard.add(urls)
            return true
        }
        if let i = dropIndex, items[i].kind == .airdrop {
            AirDrop.send(urls)
            return true
        }
        if let i = dropIndex, items[i].kind == .pinSection {
            PinBoard.add(urls, toSection: items[i].pinID)
            return true
        }
        guard let i = dropIndex, let dest = dropURL(i) else { return false }
        if items[i].kind == .tag {
            // dropped on a tag: the files get it
            let name = items[i].title
            for u in urls {
                var tags = (try? u.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
                if !tags.contains(name) { tags.append(name) }
                try? (u as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
            }
            // Krenaktron fork: the lists show the new tag colours at once
            NotificationCenter.default.post(name: .rfTagsChanged, object: nil)
            return true
        }
        if items[i].kind == .trash {
            DispatchQueue.global(qos: .userInitiated).async {
                let pairs = (try? FileOps.trash(urls)) ?? []
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        FileUndo.shared.record(.moves(pairs), title: String(localized: "Move to Trash"))
                        FileOps.notifyChanged(pairs.flatMap { [$0.from.deletingLastPathComponent(), $0.to.deletingLastPathComponent()] })
                    }
                }
            }
            return true
        }
        Transfer(FileListController.dropKind(sender, urls, into: dest), urls, into: dest).start(window: window) { _ in }
        return true
    }

    /// The selected item's box, where the lens goes.
    var selectedRect: NSRect? {
        guard hasLens else { return nil }
        let selected = owner?.selectedURL.map(SidebarView.norm)
        return zip(items, rects()).first { $0.0.url.map(SidebarView.norm) == selected && $0.0.kind != .header }?.1
    }

    private func rowIndex(at p: NSPoint) -> Int? {
        rects().firstIndex { $0.contains(p) }
    }

    private func index(at p: NSPoint) -> Int? {
        rowIndex(at: p).flatMap { items[$0].kind == .header ? nil : $0 }
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let hot = hoverPoint.flatMap(rowIndex(at:))
        let selected = owner?.selectedURL.map(SidebarView.norm)
        for (i, (item, r)) in zip(items, rects()).enumerated() {
            if item.kind == .header {
                if item.pinHeader, fileDrag {
                    if dropIndex == i { Draw.roundedRect(r, radius: Metrics.radiusSmall, fill: p.selection) }
                    Draw.icon("pin", in: NSRect(x: r.minX + 8, y: r.minY + 12, width: 12, height: 16), size: 12, color: p.accent)
                    Draw.text(String(localized: "Drop here to pin"), in: NSRect(x: r.minX + 24, y: r.minY + 12, width: r.width - 32, height: 16),
                              font: Metrics.textXsSemibold, color: p.accent)
                    continue
                }
                let y = r.minY + (AppSettings.compactSidebar ? 6 : 12)
                let color = hot == i ? p.textSecondary : p.textTertiary
                Draw.text(item.title, in: NSRect(x: r.minX + 8, y: y, width: r.width - 32, height: 16), font: Metrics.textXsSemibold, color: color)
                Draw.icon(item.expanded ? "chevron-down" : "chevron-right",
                          in: NSRect(x: r.maxX - 20, y: y, width: 12, height: 16), size: 12, color: color)
                continue
            }
            // Krenaktron fork: a section of Pinned: its colour as a dot, its title, a chevron
            if item.kind == .pinSection {
                if dropIndex == i { Draw.roundedRect(r, radius: Metrics.radiusSmall, fill: p.selection) }
                if let to = pinTarget, to == i, let from = pinPress?.index, from != to {
                    p.accent.setFill()
                    NSRect(x: r.minX + 4, y: (from < to ? r.maxY : r.minY) - 1, width: r.width - 8, height: 2).fill()
                }
                let y = r.minY + (AppSettings.compactSidebar ? 4 : 8)
                // Krenaktron fork (owner's request, 2026-12-18): the title in a pill, as the address and search boxes, in
                // its section's colour (a faint fill, a finer edge) so the sections stand apart; neutral without a colour
                let pill = NSRect(x: r.minX + 2, y: y - 4, width: r.width - 4, height: 24).insetBy(dx: 0.5, dy: 0.5)
                let pillPath = NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2)
                let tone = item.tint ?? p.textTertiary
                tone.withAlphaComponent(p.dark ? 0.16 : 0.12).setFill()
                pillPath.fill()
                tone.withAlphaComponent(p.dark ? 0.45 : 0.35).setStroke()
                pillPath.lineWidth = 1
                pillPath.stroke()
                var x = r.minX + 10
                if let c = item.tint {
                    c.setFill()
                    NSBezierPath(roundedRect: NSRect(x: x, y: y + 4, width: 8, height: 8), xRadius: 2, yRadius: 2).fill()
                    x += 14
                }
                let color = item.tint ?? (hot == i ? p.textSecondary : p.textTertiary)
                Draw.text(item.title, in: NSRect(x: x, y: y, width: r.maxX - 24 - x, height: 16), font: Metrics.textXsSemibold, color: color)
                if hot == i || !item.expanded {
                    Draw.icon(item.expanded ? "chevron-down" : "chevron-right", in: NSRect(x: r.maxX - 20, y: y, width: 12, height: 16), size: 12, color: p.textTertiary)
                }
                continue
            }
            if item.kind == .pinSpacer {
                if let to = pinTarget, to == i, let from = pinPress?.index, from != to {
                    p.accent.setFill()
                    NSRect(x: r.minX + 4, y: r.midY - 1, width: r.width - 8, height: 2).fill()
                } else {
                    // always seen, quietly (the owner's request: spacers organise when they show);
                    // a little stronger under the pointer, where it can be grabbed and right-clicked
                    (hot == i ? p.border : p.divider).setFill()
                    NSRect(x: r.minX + 12, y: r.midY.rounded(.down), width: r.width - 24, height: 1).fill()
                }
                continue
            }
            // a pin being moved: a line where it will go (after the target moving down, before it moving up)
            if let to = pinTarget, to == i, let from = pinPress?.index, from != to {
                let y = from < to ? r.maxY - 1 : r.minY - 1
                p.accent.setFill()
                NSBezierPath(roundedRect: NSRect(x: r.minX + 4, y: y, width: r.width - 8, height: 2), xRadius: 1, yRadius: 1).fill()
            }
            // the selected item stands on the lens: no fill, no pill
            let isSelected = item.url.map { SidebarView.norm($0) == selected } ?? false
            if dropIndex == i {
                // a drop target: the selection fill with an accent outline
                Draw.roundedRect(r, radius: Metrics.radiusSmall, fill: p.selection)
                p.accent.setStroke()
                let ring = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: Metrics.radiusSmall, yRadius: Metrics.radiusSmall)
                ring.lineWidth = 1
                ring.stroke()
            } else if isSelected && (!hasLens || !AppSettings.isGlass) {
                Draw.roundedRect(r, radius: Metrics.radiusSmall, fill: p.selection)
                Draw.selectionPill(in: r, accent: p.accent)
            } else if isSelected && !p.dark {
                Draw.roundedRect(r, radius: 14, fill: p.tabActive.withAlphaComponent(0.60))
            } else if !isSelected && hot == i {
                Draw.roundedRect(r, radius: Metrics.radiusSmall, fill: p.hover)
            }
            // px_2, icon 16, gap_2, text_sm
            let iconColor: NSColor = item.tint ?? ((item.kind == .home || item.kind == .recents || item.kind == .airdrop || item.kind == .place || item.kind == .pinned || item.kind == .cloud) ? p.accent : p.textSecondary)
            if item.kind == .tag {
                let dot = NSRect(x: r.minX + 8 + 2, y: r.midY - 6, width: 12, height: 12)
                if let c = item.color {
                    c.setFill()
                    NSBezierPath(ovalIn: dot).fill()
                } else {
                    p.textSecondary.setStroke()
                    NSBezierPath(ovalIn: dot.insetBy(dx: 0.5, dy: 0.5)).stroke()
                }
            } else if item.kind == .tree || item.kind == .network {
                // indented by depth; a chevron before the folders that have folders inside
                let x = r.minX + 4 + CGFloat(item.depth) * 14
                if item.expandable {
                    Draw.icon(item.expanded ? "chevron-down" : "chevron-right", in: NSRect(x: x, y: r.minY, width: 12, height: r.height), size: 12, color: p.textTertiary)
                }
                Draw.icon(item.icon, in: NSRect(x: x + 14, y: r.minY, width: 16, height: r.height), size: 16, color: item.kind == .network ? (item.away ? p.textTertiary : p.textSecondary) : p.accent)
                Draw.text(item.title, in: NSRect(x: x + 14 + 16 + 8, y: r.minY, width: max(r.maxX - (x + 38) - (item.url.map(ConnectServer.connecting.contains) == true ? 26 : 4), 0), height: r.height), font: Self.itemFont, color: item.away ? p.textSecondary : p.text)
                continue
            } else {
                Draw.icon(item.icon, in: NSRect(x: r.minX + 8, y: r.minY, width: 16, height: r.height), size: 16, color: iconColor)
            }
            // (an ejectable drive's name and bar make room for its eject button)
            let ejectW: CGFloat = item.ejectable ? 22 : 0
            if item.ejectable, let url = item.url, !SidebarView.isEjecting(url) {
                let hotEject = hoverPoint.map { ejectRect(i).contains($0) } ?? false
                Draw.icon("eject", in: ejectRect(i), size: 14, color: hotEject ? p.text : p.textTertiary)
            }
            if let used = item.used {
                // the name, a 2 px bar 5 under it, the numbers 2 under that (workspace.rs sidebar drives)
                let x = r.minX + 8 + 16 + 8, w = r.width - 40 - ejectW
                Draw.text(item.title, in: NSRect(x: x, y: r.minY + 6, width: w, height: 20), font: Self.itemFont, color: p.text)
                let bar = NSRect(x: x, y: r.minY + 6 + 20 + 3, width: w, height: 2)
                Draw.roundedRect(bar, radius: 1, fill: p.pressed)
                Draw.roundedRect(NSRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(min(max(used, 0), 1)), height: 2), radius: 1, fill: used > 0.9 ? p.danger : p.accent)
                if AppSettings.sidebarDriveSpace, let space = item.space {
                    Draw.text(space, in: NSRect(x: x, y: bar.maxY + 2, width: w, height: 16), font: Metrics.textXs, color: p.textTertiary)
                }
                continue
            }
            // Krenaktron fork: names cut by Extras › Name Truncation, as in every view
            let nameW = r.width - 40 - ejectW
            let mode = AppSettings.nameTruncation
            let shown = mode == .keepExtension ? NameFit.line(item.title, width: nameW, font: Self.itemFont, mode: mode) : item.title
            Draw.text(shown, in: NSRect(x: r.minX + 8 + 16 + 8, y: r.minY, width: nameW, height: r.height), font: Self.itemFont, color: p.text,
                      truncation: mode == .middle ? .byTruncatingMiddle : .byTruncatingTail)
        }
    }

    /// Where an ejectable drive's eject button is: at the end of its row, centred on the name.
    private func ejectRect(_ i: Int, row: NSRect? = nil) -> NSRect {
        let r = row ?? rects()[i]
        let midY = items[i].used != nil ? r.minY + 6 + 10 : r.midY
        return NSRect(x: r.maxX - 8 - 16, y: midY - 8, width: 16, height: 16)
    }

    /// A middle click on a place opens it in a new tab (issue 325).
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, let i = index(at: convert(event.locationInWindow, from: nil)), let url = items[i].url, !items[i].isFile, items[i].kind != .network || url.isFileURL else { return }
        owner?.onOpenInNewTab?(url)
    }

    // MARK: pinned folders reordered by dragging one onto another (workspace.rs `move_pin`)

    /// Where the pointer went down on a pinned folder, and the pin it is over once it moved.
    private var pinPress: (index: Int, at: NSPoint)?
    private var pressedSection: AppSettings.SidebarSection?
    override var mouseDownCanMoveWindow: Bool { false }
    private var pinTarget: Int? { didSet { if pinTarget != oldValue { needsDisplay = true } } }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let i = rowIndex(at: p)
        pressedSection = i.flatMap { items[$0].section }
        pinPress = i.flatMap { items[$0].onBoard ? ($0, p) : nil }
        pinTarget = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press = pinPress else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard pinTarget != nil || hypot(p.x - press.at.x, p.y - press.at.y) > 4 else { return }
        autoscroll(with: event)
        // the nearest pin up or down the list, so the ends are easy to reach
        let pins = items.indices.filter { items[$0].onBoard }
        let r = rects()
        pinTarget = pins.min { abs(r[$0].midY - p.y) < abs(r[$1].midY - p.y) } ?? press.index
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            pinPress = nil
            pinTarget = nil
            pressedSection = nil
        }
        if let press = pinPress, let to = pinTarget {
            if to != press.index, let from = items[press.index].pinID, let onto = items[to].pinID { PinBoard.move(from, onto: onto) }
            return
        }
        let p = convert(event.locationInWindow, from: nil)
        guard let i = rowIndex(at: p) else { return }
        if let section = items[i].section {
            if pressedSection == section { AppSettings.toggleSidebarSection(section) }
            return
        }
        if items[i].ejectable, let url = items[i].url, ejectRect(i).insetBy(dx: -4, dy: -4).contains(p) {
            owner?.onEject?(url)
            return
        }
        // the tree's chevron opens and closes; the rest of the row goes there
        if items[i].kind == .tree, items[i].expandable, chevronRect(i).insetBy(dx: -4, dy: -6).contains(p) {
            owner?.toggle(items[i])
            return
        }
        owner?.clicked(items[i])
    }

    /// Krenaktron fork: what a pin's menu adds: its name in the sidebar, its colour, spacing, unpin.
    private func pinItems(_ b: MenuBuilder, id: String) {
        let entry = PinBoard.entry(id)
        b.add(String(localized: "Rename in sidebar…"), "pencil") { PinBoard.rename(id) }
        if entry?.name != nil {
            b.add(String(localized: "Use its own name"), "rotate-ccw") { PinBoard.edit(id) { $0.name = nil } }
        }
        PinColors.menu(b, current: entry?.color) { c in PinBoard.edit(id) { $0.color = c } }
        b.add(String(localized: "Add spacer below"), "separator-horizontal") { PinBoard.addSpacer(after: id) }
        b.add(String(localized: "New section below…"), "heading") { PinBoard.newSection(after: id) }
        b.add(String(localized: "Remove from sidebar"), "pin-off") { PinBoard.remove(id) }
    }

    /// Krenaktron fork: the menus of the Pinned heading, a section and a spacer.
    private func boardMenu(_ item: SidebarView.Item) -> NSMenu? {
        let b = MenuBuilder()
        if item.pinHeader {
            b.add(String(localized: "Pin folder or file…"), "pin") { PinBoard.choose() }
            b.add(String(localized: "New section…"), "heading") { PinBoard.newSection() }
            b.add(String(localized: "Add spacer"), "separator-horizontal") { PinBoard.addSpacer() }
            return b.done()
        }
        guard let id = item.pinID else { return nil }
        if item.kind == .pinSection {
            let entry = PinBoard.entry(id)
            b.add(String(localized: "Pin folder or file here…"), "pin") { PinBoard.choose(toSection: id) }
            b.add(item.expanded ? String(localized: "Fold") : String(localized: "Unfold"), item.expanded ? "chevron-up" : "chevron-down") { PinBoard.toggleFold(id) }
            b.separator()
            b.add(String(localized: "Rename section…"), "pencil") { PinBoard.rename(id) }
            PinColors.menu(b, current: entry?.color) { c in PinBoard.edit(id) { $0.color = c } }
            b.add(String(localized: "Add spacer below"), "separator-horizontal") { PinBoard.addSpacer(after: id) }
            b.add(String(localized: "New section below…"), "heading") { PinBoard.newSection(after: id) }
            b.separator()
            b.add(String(localized: "Remove section (keep its pins)"), "trash") { PinBoard.remove(id) }
            return b.done()
        }
        if item.kind == .pinSpacer {
            b.add(String(localized: "Remove spacer"), "trash") { PinBoard.remove(id) }
            return b.done()
        }
        return nil
    }

    private func chevronRect(_ i: Int) -> NSRect {
        let r = rects()[i]
        return NSRect(x: r.minX + 4 + CGFloat(items[i].depth) * 14, y: r.midY - 6, width: 12, height: 12)
    }

    private func finderMenu(_ item: SidebarView.Item, _ owner: SidebarView) -> NSMenu? {
        guard [.trash, .recents, .airdrop, .phone].contains(item.kind) else { return nil }
        let b = MenuBuilder()
        b.add(String(localized: "Open"), "square-arrow-out-up-right") { owner.clicked(item) }
        if let url = item.url {
            b.add(String(localized: "Open in new tab"), "square-plus") { owner.onOpenInNewTab?(url) }
            b.add(String(localized: "Open in new window"), "app-window") { owner.onOpenInNewWindow?(url) }
        }
        if item.kind == .phone { return b.done() }
        b.separator()
        if item.kind == .trash {
            // the Trash of each connected disk that has something in it
            for d in TrashBin.disks {
                b.add(String(localized: "Trash of “\(d.name)”"), "hard-drive") { owner.onSelect?(SidebarView.Item(kind: .trash, title: "", icon: "", url: d.trash)) }
            }
            b.add(String(localized: "Empty Trash…"), "trash", enabled: !TrashBin.everything().isEmpty) { owner.onEmptyTrash?() }
        } else {
            b.add(String(localized: "Hide this place"), "eye-off") {
                AppSettings.hiddenPlaces.append(item.kind == .recents ? SidebarView.recentsPlace : SidebarView.airdropPlace)
            }
        }
        return b.done()
    }

    /// A place that is a folder (pinned, a drive, Applications, Library) gets the Windows app's
    /// sidebar menu (workspace.rs): open here / in a new tab / in a new window, pin or unpin,
    /// copy the path, Terminal; a drive that can be ejected also offers Eject. Home, Trash and
    /// Settings have none, as on Windows.
    override func menu(for event: NSEvent) -> NSMenu? {
        // Krenaktron fork: the Pinned heading, its sections and spacers have menus of their own
        if let i = rowIndex(at: convert(event.locationInWindow, from: nil)), let m = boardMenu(items[i]) { return m }
        // Krenaktron fork: a network computer, or a share not mounted yet
        if let i = index(at: convert(event.locationInWindow, from: nil)), items[i].kind == .network, items[i].url?.isFileURL != true, let owner {
            return NetworkPlaces.menu(items[i], window: window) { [weak owner] in owner?.onSelect?(SidebarView.Item(kind: .drive, title: "", icon: "", url: $0)) }
        }
        // Krenaktron fork: the Trash's menu (it had none), and the ones of Recents and AirDrop
        if let i = index(at: convert(event.locationInWindow, from: nil)), let owner, let m = finderMenu(items[i], owner) { return m }
        guard let i = index(at: convert(event.locationInWindow, from: nil)), let url = items[i].url, url.isFileURL,
            items[i].kind != .trash, let owner
        else { return nil }
        let item = items[i]
        if item.isFile, let id = item.pinID {
            // a pinned file: open it, its folder, its path; its sidebar name and colour
            let b = MenuBuilder()
            b.add(String(localized: "Open"), "square-arrow-out-up-right") { NSWorkspace.shared.open(url) }
            b.add(String(localized: "Show in folder"), "folder-search") { owner.onReveal?(url) }
            b.add(String(localized: "Copy path"), "clipboard-copy") { MenuActions.copyPaths([url]) }
            b.add(String(localized: "Properties"), "wrench") { PropertiesWindow.show([url]) }
            b.separator()
            pinItems(b, id: id)
            return b.done()
        }
        let b = owner.folderMenu(url, pinnable: item.kind != .drive && item.kind != .network) { owner.clicked(item) }
        if let id = item.pinID {
            b.separator()
            pinItems(b, id: id)
        }
        // a cloud folder, a drive, Applications or Library can be hidden on its own (issue 141)
        if [.cloud, .drive, .place].contains(item.kind) {
            b.separator()
            b.add(String(localized: "Hide this place"), "eye-off") { AppSettings.hiddenPlaces.append(url.standardizedFileURL.path) }
        }
        if item.kind == .drive {
            if item.ejectable {
                b.separator()
                let busy = SidebarView.isEjecting(url)
                b.add(busy ? String(localized: "Ejecting…") : String(localized: "Eject"), "eject", enabled: !busy) { owner.onEject?(url) }
            }
        }
        return b.done()
    }
}

/// Krenaktron fork: macOS' AirDrop: its window, and sending files with it.
@MainActor
enum AirDrop {
    private static let app = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app")
    static let isThere = FileManager.default.fileExists(atPath: app.path)
    static func open() { NSWorkspace.shared.open(app) }
    static func send(_ urls: [URL]) { NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls) }
}

/// The pinned folders, kept in the user defaults. The first run pins the usual places.
@MainActor
enum Pins {
    private static let key = "pinned"

    /// Krenaktron fork: the pinned files and folders now come from the board (PinBoard.swift).
    static func load() -> [URL] { PinBoard.urls }

    /// The plain list the board was made from the first time.
    static func legacy() -> [URL] {
        if let paths = UserDefaults.standard.stringArray(forKey: key) {
            return paths.map { URL(fileURLWithPath: $0) }
        }
        let fm = FileManager.default
        let dirs: [FileManager.SearchPathDirectory] = [.desktopDirectory, .downloadsDirectory, .documentDirectory, .picturesDirectory, .musicDirectory, .moviesDirectory]
        return dirs.compactMap { fm.urls(for: $0, in: .userDomainMask).first }.filter { fm.fileExists(atPath: $0.path) }
    }

    static func save(_ urls: [URL]) {
        UserDefaults.standard.set(urls.map(\.path), forKey: key)
    }

    /// `from` takes the place of `onto` (by path: the drawn list may be from before).
    static func move(_ from: URL, onto: URL) {
        var list = load()
        guard let a = list.firstIndex(where: { $0.standardizedFileURL == from.standardizedFileURL }),
            let b = list.firstIndex(where: { $0.standardizedFileURL == onto.standardizedFileURL }), a != b
        else { return }
        list.insert(list.remove(at: a), at: b)
        save(list)
        NotificationCenter.default.post(name: .rfPinsChanged, object: nil)
    }
}

/// The 6 px handle on the sidebar's right edge.
@MainActor
/// The gap between the two panes of a dual pane: dragged, it moves the split (workspace.rs,
/// Windows issue 284); a double click puts it back in the middle.
final class PaneDivider: FlippedView {
    /// The pointer's x (y when `stacked`) in the superview's coordinates while dragging; nil: back to the middle.
    var onDrag: ((CGFloat?) -> Void)?
    /// The panes are one above the other: the divider runs across and moves up and down.
    var stacked = false {
        didSet { if stacked != oldValue { window?.invalidateCursorRects(for: self) } }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: stacked ? .resizeUpDown : .resizeLeftRight) }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDrag?(nil) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let sv = superview else { return }
        let p = sv.convert(event.locationInWindow, from: nil)
        onDrag?(stacked ? p.y : p.x)
    }
}

final class SidebarResizeHandle: FlippedView {
    var onDrag: ((CGFloat) -> Void)?
    private var start: (x: CGFloat, width: CGFloat)?
    var currentWidth: () -> CGFloat = { Metrics.sidebarWidth }

    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func mouseDown(with event: NSEvent) { start = (event.locationInWindow.x, currentWidth()) }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        onDrag?(min(max(start.width + event.locationInWindow.x - start.x, Metrics.sidebarMin), Metrics.sidebarMax))
    }

    override func mouseUp(with event: NSEvent) { start = nil }
}

/// Dual pane: the pane's own folder above it (Windows' dual_pane_paths, discussion 732). The
/// address bar shows only the active pane's; this says where the other one is. A click on it
/// makes that pane the active one.
@MainActor
final class PanePathStrip: FlippedView {
    var text = "" { didSet { if text != oldValue { needsDisplay = true; toolTip = text } } }
    var active = false { didSet { if active != oldValue { needsDisplay = true } } }
    var onClick: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingHead
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Metrics.textXs, .foregroundColor: active ? p.text : p.textSecondary, .paragraphStyle: style,
        ]
        let h = (text as NSString).size(withAttributes: attrs).height
        (text as NSString).draw(in: NSRect(x: 12, y: (bounds.height - h) / 2, width: bounds.width - 24, height: h), withAttributes: attrs)
    }
}
