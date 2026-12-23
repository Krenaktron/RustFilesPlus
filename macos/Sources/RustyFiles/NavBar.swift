import AppKit

/// The address pill's breadcrumb (workspace.rs `breadcrumb`): ⌂ › Macintosh HD › Users › ali ›
/// Every separator, the one after the last segment too, opens a menu of the folders in that
/// place; the current folder's segment is medium weight in the text colour.
@MainActor
final class BreadcrumbView: HoverView {
    struct Segment {
        let title: String
        let url: URL
    }

    var segments: [Segment] = [] { didSet { needsLayout = true; needsDisplay = true } }
    var onNavigate: ((URL) -> Void)?
    var onHome: (() -> Void)?
    /// A click on empty space: the pill turns into a text field.
    var onEmptyClick: (() -> Void)?
    /// A middle click on a folder of the path: it opens in a new tab (issue 331).
    var onOpenInNewTab: ((URL) -> Void)?
    /// A right click on a folder of the path: the sidebar's menu for it (issue 331).
    var folderMenu: ((URL) -> NSMenu?)?

    private enum Part {
        case home
        case ellipsis
        case segment(Int)
        case separator(Int)
    }

    private var parts: [(Part, NSRect)] = []

    override var mouseDownCanMoveWindow: Bool { false }

    static func segments(for url: URL) -> [Segment] {
        // Krenaktron fork: on a network share the path says it all; each level asked of the computer held the window
        if let m = Mounts.network(holding: url.path) {
            var p = m.path
            let inside = url.path.dropFirst(m.path.count).split(separator: "/")
            return [Segment(title: (m.path as NSString).lastPathComponent, url: m.url)] + inside.enumerated().map { i, c in
                p += "/" + c
                let folder = i < inside.count - 1 || url.hasDirectoryPath
                return Segment(title: c.replacingOccurrences(of: ":", with: "/"), url: URL(fileURLWithPath: p, isDirectory: folder))
            }
        }
        if let phone = Phones.place(of: url) {
            var p = phone.archive.path
            return [Segment(title: phone.archive.lastPathComponent, url: phone.archive)] + phone.inner.split(separator: "/").map { c in
                p += "/" + c
                return Segment(title: String(c), url: URL(fileURLWithPath: p, isDirectory: true))
            }
        }
        var result: [Segment] = []
        var u = url.standardizedFileURL
        // (at most 256 levels: never a walk that does not end, issue 429)
        for _ in 0..<256 {
            let isVolume = (try? u.resourceValues(forKeys: [.isVolumeKey]).isVolume) ?? false
            if isVolume || u.path == "/" {
                let name = (try? u.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? u.lastPathComponent
                result.append(Segment(title: name, url: u))
                break
            }
            result.append(Segment(title: FileManager.default.displayName(atPath: u.path), url: u))
            // the parent by path: a URL above the root can come back as "/.." (issue 429)
            let up = (u.path as NSString).deletingLastPathComponent
            if up.isEmpty || up == u.path { break }
            u = URL(fileURLWithPath: up, isDirectory: true)
        }
        return result.reversed()
    }

    private static let homeW: CGFloat = 14 + 8
    private static let sepW: CGFloat = 12 + 8

    private func segW(_ s: String, last: Bool) -> CGFloat {
        Draw.textWidth(s, font: last ? Metrics.textSmMedium : Metrics.textSm) + 12
    }

    override func layout() {
        super.layout()
        parts = []
        let h = bounds.height
        let boxH: CGFloat = 26
        let y = (h - boxH) / 2
        // Leading segments fold into "…" while the whole trail does not fit (gap_0p5 between parts).
        let widths = segments.enumerated().map { segW($0.element.title, last: $0.offset == segments.count - 1) + 2 + Self.sepW + 2 }
        var first = 0
        let fixed = Self.homeW + 2 + Self.sepW + 2
        let ellipsisW = Draw.textWidth("…", font: Metrics.textSm) + 12 + 2 + Self.sepW + 2
        while first < segments.count - 1 && fixed + (first > 0 ? ellipsisW : 0) + widths[first...].reduce(0, +) > bounds.width {
            first += 1
        }
        var x: CGFloat = 0
        func add(_ part: Part, _ w: CGFloat) {
            parts.append((part, NSRect(x: x, y: y, width: w, height: boxH)))
            x += w + 2
        }
        add(.home, Self.homeW)
        add(.separator(-1), Self.sepW)
        if first > 0 {
            add(.ellipsis, Draw.textWidth("…", font: Metrics.textSm) + 12)
            add(.separator(first - 1), Self.sepW)
        }
        for i in first..<segments.count {
            add(.segment(i), segW(segments[i].title, last: i == segments.count - 1))
            add(.separator(i), Self.sepW)
        }
    }

    private func part(at p: NSPoint) -> (Part, NSRect)? { parts.first { $0.1.contains(p) } }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let hoveredRect = hoverPoint.flatMap(part(at:))?.1
        for (part, r) in parts {
            let hot = r == hoveredRect
            if hot { Draw.roundedRect(r, radius: Metrics.radiusSmall, fill: p.hover) }
            switch part {
            case .home:
                Draw.icon("house", in: r, size: 14, color: hot ? p.text : p.textSecondary)
            case .separator:
                Draw.icon("chevron-right", in: r, size: 12, color: p.textTertiary)
            case .ellipsis:
                Draw.text("…", in: r, font: Metrics.textSm, color: hot ? p.text : p.textSecondary, align: .center)
            case .segment(let i):
                let last = i == segments.count - 1
                Draw.text(
                    segments[i].title, in: r.insetBy(dx: 6, dy: 0), font: last ? Metrics.textSmMedium : Metrics.textSm,
                    color: (last || hot) ? p.text : p.textSecondary)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let (part, r) = part(at: convert(event.locationInWindow, from: nil)) else {
            onEmptyClick?()
            return
        }
        switch part {
        case .home: onHome?()
        case .segment(let i): onNavigate?(segments[i].url)
        case .ellipsis: popFolders(of: segments.count > 1 ? segments[0].url : nil, at: r, plus: Array(segments.dropLast()))
        case .separator(let i):
            let url = i < 0 ? segments.first?.url : segments[i].url
            popFolders(of: url, at: r, plus: [])
        }
    }

    /// The folder of the path under `event`, if it is one on disk (not Home, Settings, a search…).
    private func folder(at event: NSEvent) -> URL? {
        guard let (part, _) = part(at: convert(event.locationInWindow, from: nil)), case .segment(let i) = part else { return nil }
        let url = segments[i].url
        var dir: ObjCBool = false
        return url.isFileURL && FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue ? url : nil
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, let url = folder(at: event) else { return super.otherMouseUp(with: event) }
        onOpenInNewTab?(url)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let url = folder(at: event) else { return nil }
        return folderMenu?(url)
    }

    /// The folders in `url` as a menu under `r` (listed off the main thread).
    private func popFolders(of url: URL?, at r: NSRect, plus earlier: [Segment]) {
        let menu = NSMenu()
        for s in earlier { menu.addItem(item(s.title, s.url)) }
        if !earlier.isEmpty { menu.addItem(.separator()) }
        guard let url else { return }
        let path = url.path
        Task.detached(priority: .userInitiated) {
            let folder = try? Folder.open(path: path, column: .name, ascending: true, foldersFirst: true, showHidden: false)
            let dirs: [(String, String)] = folder.map { f in
                (0..<f.count()).compactMap { r in
                    guard let it = f.item(row: r), it.isDir, let p = f.childPath(row: r) else { return nil }
                    return (it.name, p)
                }
            } ?? []
            await MainActor.run { [weak self] in
                guard let self else { return }
                for (name, p) in dirs.prefix(200) { menu.addItem(self.item(name, URL(fileURLWithPath: p))) }
                if menu.items.isEmpty {
                    let none = NSMenuItem(title: String(localized: "No folders"), action: nil, keyEquivalent: "")
                    none.isEnabled = false
                    menu.addItem(none)
                }
                menu.popUp(positioning: nil, at: NSPoint(x: r.minX, y: r.maxY + 4), in: self)
            }
        }
    }

    private func item(_ title: String, _ url: URL) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(menuNavigate(_:)), keyEquivalent: "")
        i.target = self
        i.representedObject = url
        i.image = Icons.menu("folder")
        return i
    }

    @objc private func menuNavigate(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { onNavigate?(url) }
    }
}

/// The address pill (workspace.rs `omnibar`): a capsule in `content_bg` with a 1 px border
/// (accent while typing), the breadcrumb, a divider and the two mode buttons.
@MainActor
final class OmnibarView: FlippedView, NSTextFieldDelegate {
    // Krenaktron fork: `instant` is the instant search of NTFS disks (NtfsDisks.swift)
    enum Mode { case breadcrumb, path, filter, instant }

    // Krenaktron fork (owner's decision, 2026-12-18): two boxes in the same style. The address at the left takes the
    // width that is left (the breadcrumb; a path typed has a field of its own there), so the full address of a result
    // stays in view; the search box at the right is about 35 characters wide. ⚡ (instant search of NTFS disks) and the
    // magnifier (this folder and its subfolders) sit between them, outside the address: they open the search box and
    // choose what it searches. Settings › Instant search › Search box always open (on by default) keeps the box shown.
    let breadcrumb = BreadcrumbView()
    /// The search box's field.
    let field = NSTextField()
    /// Krenaktron fork: Go to a path, typed in the address box.
    let pathField = NSTextField()
    let commandButton = IconButton(icon: "square-chevron-right", size: NSSize(width: 28, height: 28), iconSize: 15, tooltip: String(localized: "Go to a path"))
    let searchButton = IconButton(icon: "search", size: NSSize(width: 28, height: 28), iconSize: 15, tooltip: String(localized: "Search folder by folder: this Mac and the network"))
    /// Krenaktron fork: the instant search of every NTFS disk, from their MFT.
    let instantButton = IconButton(icon: "zap", size: NSSize(width: 28, height: 28), iconSize: 15, tooltip: String(localized: "Instant search: NTFS disks and network"))
    /// Krenaktron fork: inside the box while searching: clears it; the recent searches; the disks searched.
    let clearButton = IconButton(icon: "x", size: NSSize(width: 24, height: 24), iconSize: 13, tooltip: String(localized: "Clear"))
    let recentButton = IconButton(icon: "clock", size: NSSize(width: 24, height: 24), iconSize: 13, tooltip: String(localized: "Recent searches"))
    let disksButton = IconButton(icon: "hard-drive", size: NSSize(width: 24, height: 24), iconSize: 13, tooltip: String(localized: "Disks searched"))
    /// Krenaktron fork: where the search looks, this folder or everything: its icon says which, a click chooses (2026-12-23).
    let scopeButton = IconButton(icon: "folder", size: NSSize(width: 24, height: 24), iconSize: 13)
    /// Another place was chosen (for ⚡: true): results on screen are searched again there.
    var onScope: ((Bool) -> Void)?
    /// Krenaktron fork: × while results are shown: the search is left, back to the folder as it was.
    var onLeave: (() -> Void)?
    /// Krenaktron fork: the classic Search button at the end of the box (what Enter does).
    let goButton = SearchGoButton(String(localized: "Search"))
    private var filterTimer: DispatchWorkItem?
    private let suggestions = SuggestionList()
    /// The text Enter last searched (search as you type off): Enter again on it goes to the results.
    private var submitted: String?
    /// Krenaktron fork: the search box's place (the recent searches open under it).
    private let searchArea = FlippedView()
    /// Krenaktron fork: the box's hint, drawn here (the field's own placeholder sits at the top of the field and takes no
    /// transparency): smaller than the text, faint, in the middle of the box; clicks go through it to the field.
    private let hintLabel = PassThroughLabel(labelWithString: "")
    private var hintFont: NSFont {
        NSFont(descriptor: Metrics.textSm.fontDescriptor, size: (Metrics.textSm.pointSize * 0.65).rounded()) ?? Metrics.textXs
    }
    private var addressRect = NSRect.zero
    private var searchRect = NSRect.zero

    private(set) var mode: Mode = .breadcrumb
    /// Krenaktron fork: what the search box searches when it is not being typed in (the ⚡ or the magnifier chosen last).
    private(set) var searchKind: Mode = AppSettings.searchBoxKind
    var currentPath = ""
    var onSubmitPath: ((String) -> Void)?
    var onFilter: ((String) -> Void)?
    /// Enter in the filter: the folder and every folder under it are searched.
    var onSearch: ((String) -> Void)?
    /// Krenaktron fork: each change of the instant search's text.
    var onInstant: ((String) -> Void)?
    /// Krenaktron fork: Enter, a recent search picked, the box cleared: searched at once, without the wait.
    var onInstantNow: ((String) -> Void)?
    /// Krenaktron fork: the instant search's box text (what it searches, or why it cannot yet).
    var instantHint: (() -> String)?

    /// The search box is shown: always (the setting), or while a search is being typed.
    private var searchOpen: Bool { AppSettings.searchBoxAlwaysOpen || mode == .instant || mode == .filter }
    private var searching: Bool { mode == .instant || mode == .filter }
    /// What the search box does now: the search being typed, else the kind chosen last.
    private var boxKind: Mode { searching ? mode : searchKind }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for f in [field, pathField] {
            f.isBordered = false
            f.drawsBackground = false
            f.focusRingType = .none
            f.font = Metrics.textSm
            f.delegate = self
            f.cell?.isScrollable = true
            f.cell?.wraps = false
        }
        pathField.isHidden = true
        commandButton.tint = { $0.textSecondary }
        searchButton.tint = { $0.textSecondary }
        instantButton.tint = { $0.textSecondary }
        instantButton.action = { [weak self] _ in
            guard let self else { return }
            self.mode == .instant ? self.end() : self.begin(.instant)
        }
        commandButton.action = { [weak self] _ in self?.begin(.path) }
        searchButton.action = { [weak self] _ in
            guard let self else { return }
            self.mode == .filter ? self.end() : self.begin(.filter)
        }
        breadcrumb.onEmptyClick = { [weak self] in self?.begin(.path) }
        for b in [clearButton, recentButton, disksButton, scopeButton] {
            b.tint = { $0.textSecondary }
            b.isHidden = true
        }
        // round, as the boxes are pills
        for b in [commandButton, searchButton, instantButton, clearButton, recentButton, disksButton, scopeButton] { b.round = true }
        clearButton.action = { [weak self] _ in self?.clearText() }
        recentButton.action = { [weak self] b in self?.showRecentMenu(from: b) }
        disksButton.action = { b in InstantDisksFlyout.show(from: b) }
        scopeButton.action = { [weak self] b in self?.showScopeMenu(from: b) }
        goButton.isHidden = true
        goButton.action = { [weak self] in self?.submitSearch(fromButton: true) }
        suggestions.onPick = { [weak self] q in self?.pickRecent(q) }
        suggestions.onRemove = { [weak self] q in
            RecentSearches.remove(q)
            self?.updateSuggestions()
        }
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.isSelectable = false
        hintLabel.drawsBackground = false
        [searchArea, breadcrumb, pathField, field, hintLabel, commandButton, searchButton, instantButton, clearButton, recentButton, disksButton, scopeButton, goButton]
            .forEach(addSubview)
        NotificationCenter.default.addObserver(forName: .rfSettingsChanged, object: nil, queue: .main) { [weak self] note in
            let key = AppSettings.changedKey(note)
            MainActor.assumeIsolated {
                guard let self, ["searchBoxAlwaysOpen", "instantLive", "instantScope", "searchScope", "import"].contains(key) else { return }
                self.showIdleBox()
                self.refreshHint()
                self.updateFieldButtons()
                self.needsDisplay = true
            }
        }
        showIdleBox()
        updateFieldButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }

    /// The gap between a box's edge and what is inside it, the same on every side.
    private let inset: CGFloat = 4
    /// Where the text is written in each box: a pill inside the box, as high as it, between its buttons.
    private var addressTextRect = NSRect.zero
    private var searchTextRect = NSRect.zero

    /// About 35 characters of text, and the box's own buttons.
    private var searchBoxWidth: CGFloat {
        let b = bounds.height - 2 * inset
        return Draw.textWidth(String(repeating: "n", count: 35), font: Metrics.textSm) + 24
            + 3 * b + 2 * inset + goButton.intrinsicContentSize.width + 3 * b + 3 * inset
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        // every button is round, as high as the box less the same gap above and below
        let b = h - 2 * inset
        let fh: CGFloat = 20
        func at(_ x: CGFloat) -> NSRect { NSRect(x: x, y: inset, width: b, height: b) }
        // the search box at the right (never more than 45% of the row: a narrow window keeps room for the address);
        // with it closed, ⚡ and the magnifier stay at the end of the row, round, to open it
        var right = bounds.width
        if searchOpen {
            let w = min(searchBoxWidth, bounds.width * 0.45)
            searchRect = NSRect(x: right - w, y: 0, width: w, height: h)
            right -= w + 8
            // left: ⚡, the magnifier and where they look, inside the box
            instantButton.frame = at(searchRect.minX + inset)
            searchButton.frame = at(searchRect.minX + inset + b)
            scopeButton.frame = at(searchButton.frame.maxX)
            let textLeft = scopeButton.frame.maxX + inset
            // right: Search (a pill), the disks, the recent searches, ×
            var x = searchRect.maxX - inset
            if !goButton.isHidden {
                let w = goButton.intrinsicContentSize.width
                goButton.frame = NSRect(x: x - w, y: inset, width: w, height: b)
                x -= w
            }
            for button in [disksButton, recentButton, clearButton] where !button.isHidden {
                button.frame = at(x - b)
                x -= b
            }
            searchTextRect = NSRect(x: textLeft, y: 0, width: max(x - inset - textLeft, 0), height: h)
        } else {
            searchRect = .zero
            searchTextRect = .zero
            searchButton.frame = at(right - b)
            instantButton.frame = at(right - 2 * b)
            right -= 2 * b + 8
        }
        searchArea.frame = searchRect
        field.frame = NSRect(x: searchTextRect.minX + 12, y: (h - fh) / 2, width: max(searchTextRect.width - 24, 0), height: fh)
        let lh = ceil(hintFont.ascender - hintFont.descender + hintFont.leading) + 2
        hintLabel.frame = NSRect(x: field.frame.minX, y: ((h - lh) / 2).rounded(), width: field.frame.width, height: lh)
        // the address box: the rest; Go to a path at its end, round
        addressRect = NSRect(x: 0, y: 0, width: max(right, 0), height: h)
        commandButton.frame = at(addressRect.maxX - inset - b)
        addressTextRect = NSRect(x: 0, y: 0, width: max(commandButton.frame.minX - inset, 0), height: h)
        let content = NSRect(x: 10, y: 0, width: max(addressTextRect.width - 16, 0), height: h)
        breadcrumb.frame = content
        pathField.frame = NSRect(x: content.minX + 2, y: (h - fh) / 2, width: max(content.width - 4, 0), height: fh)
    }

    /// Krenaktron fork: Enter in a search box, or its Search button.
    private func submitSearch(fromButton: Bool) {
        // the box shown but not being typed in: its Search button searches what it holds
        if !searching { begin(searchKind, keepText: true) }
        if mode == .instant {
            // a recent search highlighted in the list under the box is taken
            if !fromButton, let q = suggestions.highlighted {
                pickRecent(q)
                return
            }
            let text = field.stringValue
            suggestions.hide()
            if !fromButton && (AppSettings.instantLive || submitted == text) {
                // Enter leaves the box for the list; typed faster than the wait, it searches first
                if submitted != text { onInstantNow?(text) }
                RecentSearches.add(text)
                end()
            } else {
                // Enter (or the button) searches; Enter again goes to the results
                submitted = text
                RecentSearches.add(text)
                onInstantNow?(text)
            }
        } else if mode == .filter {
            // Enter in the filter searches the subfolders too (Location::Search)
            filterTimer?.cancel()
            let text = field.stringValue
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
                window?.makeFirstResponder(nil)
                return
            }
            end()
            onSearch?(text)
        }
    }

    /// Krenaktron fork: what the search box shows and which of its buttons (× with text in the box or results shown).
    private func updateFieldButtons() {
        let open = searchOpen
        let instant = boxKind == .instant
        field.isHidden = !open
        searchArea.isHidden = !open
        clearButton.isHidden = !open || (field.stringValue.isEmpty && shownQuery == nil)
        recentButton.isHidden = !open || !instant
        disksButton.isHidden = !open || !instant
        scopeButton.isHidden = !open
        scopeButton.icon = scope.icon(instant: instant)
        scopeButton.toolTip = scope.title(instant: instant)
        goButton.isHidden = !open
        // the kind of the box shown is lit; with the box closed, none
        instantButton.isOn = open && instant
        searchButton.isOn = open && boxKind == .filter
        commandButton.isOn = mode == .path
        updateHint()
        needsLayout = true
        needsDisplay = true
    }

    /// The search box while nobody types in it: the search whose results the tab shows, or empty.
    private func showIdleBox() {
        guard !searching else { return }
        setHint(searchKind == .instant ? instantHint?() : filterPlaceholder)
        field.stringValue = shownQuery ?? ""
    }

    /// Krenaktron fork: where the search of the box looks.
    private var scope: SearchScope { boxKind == .instant ? AppSettings.instantScope : AppSettings.searchScope }

    private func showScopeMenu(from b: IconButton) {
        let instant = boxKind == .instant
        let menu = NSMenu()
        for s in SearchScope.allCases {
            let item = ClosureMenuItem(title: s.title(instant: instant)) { [weak self] in
                guard let self, s != self.scope else { return }
                if instant { AppSettings.instantScope = s } else { AppSettings.searchScope = s }
                self.onScope?(instant)
            }
            item.image = Icons.menu(s.icon(instant: instant))
            item.state = s == scope ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }

    private var filterPlaceholder: String {
        switch AppSettings.searchScope {
        case .all: String(localized: "Name · Enter or Search looks on this Mac and the network")
        case .folder: String(localized: "Name · Enter or Search looks in this folder")
        case .tree: AppSettings.instantLive
            ? String(localized: "Filter by name · Enter searches subfolders")
            : String(localized: "Name · Enter or Search looks in this folder and its subfolders")
        }
    }

    /// ×: clears the box; with results shown it also leaves the search, back to the folder (owner, 2026-12-23).
    private func clearText() {
        filterTimer?.cancel()
        if shownQuery != nil {
            field.stringValue = ""
            end()
            onLeave?()
            return
        }
        if !searching { begin(searchKind, keepText: true) }
        field.stringValue = ""
        submitted = nil
        suggestions.hide()
        if mode == .filter { onFilter?("") }
        if mode == .instant { onInstantNow?("") }
        window?.makeFirstResponder(field)
        updateFieldButtons()
    }

    private func pickRecent(_ q: String) {
        if mode != .instant { begin(.instant) }
        field.stringValue = q
        field.currentEditor()?.selectedRange = NSRange(location: (q as NSString).length, length: 0)
        suggestions.hide()
        submitted = q
        RecentSearches.add(q)
        onInstantNow?(q)
        updateFieldButtons()
    }

    private func showRecentMenu(from b: IconButton) {
        let menu = NSMenu()
        let recent = AppSettings.instantRecent
        if recent.isEmpty {
            let none = NSMenuItem(title: String(localized: "No recent searches"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for q in recent {
            menu.addItem(ClosureMenuItem(title: q) { [weak self] in self?.pickRecent(q) })
        }
        if !recent.isEmpty {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: String(localized: "Clear recent searches")) { AppSettings.instantRecent = [] })
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }

    /// The recent searches holding the typed text, under the search box (only while typing in it).
    private func updateSuggestions() {
        let t = field.stringValue
        guard mode == .instant, !t.trimmingCharacters(in: .whitespaces).isEmpty, window?.firstResponder === field.currentEditor() else {
            return suggestions.hide()
        }
        suggestions.show(RecentSearches.matching(t), under: searchArea)
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        // the two boxes in the same style: the one being typed in has the accent's edge
        func box(_ rect: NSRect, active: Bool) {
            guard rect.width > 0 else { return }
            let r = rect.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
            p.contentBg.setFill()
            path.fill()
            (active ? p.accent : p.border).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        box(addressRect, active: mode == .path)
        box(searchRect, active: searching)
        // where the text is written: a pill inside each box, as high as it, in the tone the boxes had; the rest of the box
        // (its buttons) a step towards the text colour, lighter on dark, darker on light
        func inner(_ outer: NSRect, _ rect: NSRect, active: Bool) {
            guard outer.width > 0, rect.width > 0 else { return }
            let o = outer.insetBy(dx: 0.5, dy: 0.5)
            let outerPath = NSBezierPath(roundedRect: o, xRadius: o.height / 2, yRadius: o.height / 2)
            NSGraphicsContext.saveGraphicsState()
            outerPath.addClip()
            (p.contentBg.blended(withFraction: 0.07, of: p.text) ?? p.contentBg).setFill()
            outerPath.fill()
            let r = rect.insetBy(dx: 0.5, dy: 0.5)
            let textPath = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
            p.contentBg.setFill()
            textPath.fill()
            NSGraphicsContext.restoreGraphicsState()
            (active ? p.accent : p.border).setStroke()
            outerPath.lineWidth = 1
            outerPath.stroke()
        }
        inner(addressRect, addressTextRect, active: mode == .path)
        inner(searchRect, searchTextRect, active: searching)
    }

    /// Krenaktron fork: the hint in the search box, about two thirds of the text's size and faint (owner's choice), in the
    /// middle of the box.
    private func setHint(_ text: String?) {
        field.placeholderString = nil
        hintLabel.stringValue = text ?? ""
        hintLabel.font = hintFont
        hintLabel.textColor = Palette.of(self).text.withAlphaComponent(0.32)
        updateHint()
    }

    /// The hint shows while the box is shown and empty, as a placeholder does.
    private func updateHint() {
        hintLabel.isHidden = field.isHidden || !field.stringValue.isEmpty || hintLabel.stringValue.isEmpty
        // a hint longer than the box (a computer that refused this Mac, and the way back) is read whole on hover
        field.toolTip = hintLabel.isHidden ? nil : hintLabel.stringValue
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        hintLabel.textColor = Palette.of(self).text.withAlphaComponent(0.32)
        needsDisplay = true
    }

    func begin(_ m: Mode) { begin(m, keepText: false) }

    /// `keepText`: the box was shown already (always open) and is being typed into: what it holds stays.
    private func begin(_ m: Mode, keepText: Bool) {
        // one thing at a time, as before: a path typed ends a search (a filter is cleared), a search ends a path
        if m == .path, searching { end() }
        if m != .path, mode == .path { endPath() }
        // Krenaktron fork: from one search to the other, the text typed goes along (owner, 2026-12-23)
        let switching = searching && mode != m
        if switching {
            filterTimer?.cancel()
            suggestions.hide()
            if mode == .filter { onFilter?("") }
        }
        mode = m
        submitted = nil
        defer { updateFieldButtons() }
        if m == .path {
            breadcrumb.isHidden = true
            pathField.isHidden = false
            pathField.stringValue = currentPath
            window?.makeFirstResponder(pathField)
            pathField.currentEditor()?.selectAll(nil)
            return
        }
        searchKind = m
        AppSettings.searchBoxKind = m
        // the box says what the search covers; a search already shown keeps its text
        setHint(m == .instant ? instantHint?() : filterPlaceholder)
        if !keepText, field.stringValue.isEmpty { field.stringValue = shownQuery ?? "" }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if window?.firstResponder !== field.currentEditor() { window?.makeFirstResponder(field) }
        if !keepText { field.currentEditor()?.selectAll(nil) }
        // Search as you type: the other search follows the text at once, as if it had just been typed
        if switching, AppSettings.instantLive, !field.stringValue.isEmpty {
            if m == .instant { onInstant?(field.stringValue) } else if shownQuery == nil { onFilter?(field.stringValue) }
        }
    }

    /// The filter box opened with `text` already typed (Settings › Typing in a folder filters it).
    func begin(filterWith text: String) {
        if mode != .filter {
            begin(.filter)
            field.stringValue = ""
        }
        field.stringValue += text
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        onFilter?(field.stringValue)
        updateFieldButtons()
    }

    /// The address box back to the breadcrumb.
    private func endPath() {
        pathField.isHidden = true
        breadcrumb.isHidden = false
        if mode == .path { mode = .breadcrumb }
    }

    /// Back to the breadcrumb (a filter is cleared); the search box stays shown when it is always open.
    func end() {
        if mode == .filter { onFilter?("") }
        // Krenaktron fork: a search left is kept among the recent ones
        if mode == .instant { RecentSearches.add(field.stringValue) }
        suggestions.hide()
        defer { updateFieldButtons() }
        let typing = window?.firstResponder === field.currentEditor() || window?.firstResponder === pathField.currentEditor()
        mode = .breadcrumb
        endPath()
        showIdleBox()
        // the keyboard leaves the box (Esc, a tab changed): the list takes it back
        if typing { window?.makeFirstResponder(nil) }
    }

    /// Krenaktron fork: the text of the search, of either kind, whose results the tab shows (nil: it shows no results). The box
    /// opens with it.
    var shownQuery: String? {
        didSet {
            guard oldValue != shownQuery else { return }
            if !searching { field.stringValue = shownQuery ?? "" }
            updateFieldButtons()
        }
    }

    /// Krenaktron fork: a disk was read or removed: the instant box says so at once.
    func refreshInstantHint() {
        if boxKind == .instant { setHint(instantHint?()) }
    }

    /// Krenaktron fork: the hint of the search the box makes now, whichever it is (where it looks was changed).
    private func refreshHint() { setHint(boxKind == .instant ? instantHint?() : filterPlaceholder) }

    /// Krenaktron fork: a click in the search box shown (always open) starts typing in it, as the ⚡ or the magnifier would.
    func controlTextDidBeginEditing(_ note: Notification) {
        if (note.object as? NSTextField) === field, !searching { begin(searchKind, keepText: true) }
    }

    func controlTextDidChange(_ note: Notification) {
        guard (note.object as? NSTextField) === field else { return }
        // Krenaktron fork: the filter follows the typing only with Search as you type, after its wait
        if mode == .filter, AppSettings.instantLive {
            filterTimer?.cancel()
            let text = field.stringValue
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.mode == .filter else { return }
                self.onFilter?(text)
            }
            filterTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(AppSettings.instantDelay, 0)), execute: work)
        }
        if mode == .instant {
            submitted = nil
            if AppSettings.instantLive { onInstant?(field.stringValue) }
            updateSuggestions()
        }
        updateFieldButtons()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control === pathField {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                let text = pathField.stringValue
                end()
                onSubmitPath?(text)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                end()
                return true
            default:
                return false
            }
        }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            submitSearch(fromButton: false)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            // Krenaktron fork: Esc closes the list of recent searches first
            if suggestions.isShown {
                suggestions.hide()
                return true
            }
            end()
            return true
        case #selector(NSResponder.moveDown(_:)) where mode == .instant && suggestions.isShown:
            suggestions.move(1)
            return true
        case #selector(NSResponder.moveUp(_:)) where mode == .instant && suggestions.isShown:
            suggestions.move(-1)
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ note: Notification) {
        if (note.object as? NSTextField) === pathField {
            if mode == .path { end() }
            return
        }
        // Krenaktron fork: the list under the box goes with the typing; the search is kept among the recent ones
        if mode == .instant {
            suggestions.hide()
            RecentSearches.add(field.stringValue)
        }
    }
}

/// The 48 px row under the tabs: sidebar toggle · back · forward · up · refresh · address
/// pill · status centre. (On Windows the toggle is in the title bar's lead column; here the
/// window buttons are there.)
@MainActor
final class NavBarView: FlippedView {
    let sidebarToggle = IconButton(icon: "panel-left", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Show or hide the sidebar"))
    let back = IconButton(icon: "arrow-left", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Back"))
    let forward = IconButton(icon: "arrow-right", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Forward"))
    let up = IconButton(icon: "arrow-up", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Up"))
    let refresh = IconButton(icon: "rotate-cw", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Refresh"))
    let omnibar = OmnibarView()
    let statusCenter = IconButton(icon: "list-checks", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Operations"))
    /// Krenaktron fork: the list scrolls by itself, so macOS makes every thumbnail (AutoScroll.swift).
    let autoScroll = IconButton(icon: "chevrons-down", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Auto scroll (makes the thumbnails)"))

    override init(frame: NSRect) {
        super.init(frame: frame)
        [sidebarToggle, back, forward, up, refresh, omnibar, statusCenter, autoScroll].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        // px_2, gap_1; the pill is flex with mx_1
        let h = bounds.height
        var x: CGFloat = 8
        for b in [sidebarToggle, back, forward, up, refresh] {
            b.frame = NSRect(x: x, y: (h - 32) / 2, width: 32, height: 32)
            x += 32 + 4
        }
        var right = bounds.width - 8 - 32
        statusCenter.frame = NSRect(x: right, y: (h - 32) / 2, width: 32, height: 32)
        right -= 32 + 4
        autoScroll.frame = NSRect(x: right, y: (h - 32) / 2, width: 32, height: 32)
        x += 4
        let oh: CGFloat = Metrics.compact ? 32 : 36
        omnibar.frame = NSRect(x: x, y: (h - oh) / 2, width: max(right - 4 - 4 - x, 160), height: oh)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }
}

/// Krenaktron fork: the classic Search button inside the search box: 22 high, small radius,
/// the accent colour, a short word.
@MainActor
final class SearchGoButton: HoverView {
    let title: String
    var action: (() -> Void)?
    private var pressed = false { didSet { needsDisplay = true } }

    init(_ title: String) {
        self.title = title
        super.init(frame: .zero)
        toolTip = title + " (Enter)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: Draw.textWidth(title, font: Metrics.textXsSemibold) + 28, height: 22) }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        // Krenaktron fork: a pill, as the box it sits in
        let path = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        p.accent.withAlphaComponent(pressed ? 0.75 : hovered ? 0.9 : 1).setFill()
        path.fill()
        Draw.text(title, in: bounds, font: Metrics.textXsSemibold, color: p.accentText, align: .center)
    }

    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
}

/// Krenaktron fork: a label that lets clicks through to what is under it (the search box's hint over its field).
final class PassThroughLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
