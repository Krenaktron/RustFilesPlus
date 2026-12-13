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

    let breadcrumb = BreadcrumbView()
    let field = NSTextField()
    let commandButton = IconButton(icon: "square-chevron-right", size: NSSize(width: 28, height: 28), iconSize: 15, tooltip: String(localized: "Go to a path"))
    let searchButton = IconButton(icon: "search", size: NSSize(width: 28, height: 28), iconSize: 15, tooltip: String(localized: "Filter this folder"))
    /// Krenaktron fork: the instant search of every NTFS disk, from their MFT.
    let instantButton = IconButton(icon: "zap", size: NSSize(width: 28, height: 28), iconSize: 15, tooltip: String(localized: "Instant search of NTFS disks"))
    /// Krenaktron fork: inside the box while searching: clears it; the recent searches; the disks searched.
    let clearButton = IconButton(icon: "x", size: NSSize(width: 24, height: 24), iconSize: 13, tooltip: String(localized: "Clear"))
    let recentButton = IconButton(icon: "clock", size: NSSize(width: 24, height: 24), iconSize: 13, tooltip: String(localized: "Recent searches"))
    let disksButton = IconButton(icon: "hard-drive", size: NSSize(width: 24, height: 24), iconSize: 13, tooltip: String(localized: "Disks searched"))
    /// Krenaktron fork: the classic Search button at the end of the box (what Enter does).
    let goButton = SearchGoButton(String(localized: "Search"))
    private var filterTimer: DispatchWorkItem?
    private let suggestions = SuggestionList()
    /// The text Enter last searched (search as you type off): Enter again on it goes to the results.
    private var submitted: String?
    private let divider = Divider()

    private(set) var mode: Mode = .breadcrumb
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

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Metrics.textSm
        field.delegate = self
        field.isHidden = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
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
        for b in [clearButton, recentButton, disksButton] {
            b.tint = { $0.textSecondary }
            b.isHidden = true
        }
        clearButton.action = { [weak self] _ in self?.clearText() }
        recentButton.action = { [weak self] b in self?.showRecentMenu(from: b) }
        disksButton.action = { b in InstantDisksFlyout.show(from: b) }
        goButton.isHidden = true
        goButton.action = { [weak self] in self?.submitSearch(fromButton: true) }
        suggestions.onPick = { [weak self] q in self?.pickRecent(q) }
        suggestions.onRemove = { [weak self] q in
            RecentSearches.remove(q)
            self?.updateSuggestions()
        }
        [breadcrumb, field, divider, commandButton, searchButton, instantButton, clearButton, recentButton, disksButton, goButton].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        let h = bounds.height
        // pl_2 … gap_1 · divider (mx_1) · 28 · 28 · pr_1
        var right = bounds.width - 4
        searchButton.frame = NSRect(x: right - 28, y: (h - 28) / 2, width: 28, height: 28)
        right -= 28
        instantButton.frame = NSRect(x: right - 28, y: (h - 28) / 2, width: 28, height: 28)
        right -= 28
        commandButton.frame = NSRect(x: right - 28, y: (h - 28) / 2, width: 28, height: 28)
        right -= 28 + 4
        divider.frame = NSRect(x: right - 1, y: (h - 18) / 2, width: 1, height: 18)
        right -= 1 + 4 + 4
        let content = NSRect(x: 8, y: 0, width: max(right - 8, 0), height: h)
        breadcrumb.frame = content
        // the box's own buttons, right to left, at the end of the text
        var fieldRight = content.maxX
        if !goButton.isHidden {
            let w = goButton.intrinsicContentSize.width
            goButton.frame = NSRect(x: fieldRight - w, y: (h - 22) / 2, width: w, height: 22)
            fieldRight -= w + 4
        }
        for b in [disksButton, recentButton, clearButton] where !b.isHidden {
            b.frame = NSRect(x: fieldRight - 24, y: (h - 24) / 2, width: 24, height: 24)
            fieldRight -= 24
        }
        let fh: CGFloat = 20
        field.frame = NSRect(x: content.minX + 4, y: (h - fh) / 2, width: max(fieldRight - content.minX - 8, 0), height: fh)
    }

    /// Krenaktron fork: Enter in a search box, or its Search button.
    private func submitSearch(fromButton: Bool) {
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

    /// Krenaktron fork: which of the box's own buttons show (× only with text in the box).
    private func updateFieldButtons() {
        let searching = mode == .instant || mode == .filter
        clearButton.isHidden = !searching || field.stringValue.isEmpty
        recentButton.isHidden = mode != .instant
        disksButton.isHidden = mode != .instant
        goButton.isHidden = !searching
        needsLayout = true
    }

    private func clearText() {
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

    /// The recent searches holding the typed text, under the box (only while typing in it).
    private func updateSuggestions() {
        let t = field.stringValue
        guard mode == .instant, !t.trimmingCharacters(in: .whitespaces).isEmpty, window?.firstResponder === field.currentEditor() else {
            return suggestions.hide()
        }
        suggestions.show(RecentSearches.matching(t), under: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        p.contentBg.setFill()
        path.fill()
        (mode == .breadcrumb ? p.border : p.accent).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func begin(_ m: Mode) {
        mode = m
        breadcrumb.isHidden = true
        field.isHidden = false
        searchButton.isOn = m == .filter
        commandButton.isOn = m == .path
        instantButton.isOn = m == .instant
        submitted = nil
        defer { updateFieldButtons() }
        if m == .path {
            field.placeholderString = nil
            field.stringValue = currentPath
        } else if m == .instant {
            // the box says what the instant search covers; a search already shown keeps its text
            field.placeholderString = instantHint?()
            field.stringValue = instantQuery
        } else {
            field.placeholderString = AppSettings.instantLive
                ? String(localized: "Filter by name · Enter searches subfolders")
                : String(localized: "Name · Enter or Search looks in this folder and its subfolders")
            field.stringValue = ""
        }
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        needsDisplay = true
    }

    /// The filter box opened with `text` already typed (Settings › Typing in a folder filters it).
    func begin(filterWith text: String) {
        if mode != .filter { begin(.filter) }
        field.stringValue += text
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        onFilter?(field.stringValue)
    }

    /// Back to the breadcrumb (a filter is cleared).
    func end() {
        if mode == .filter { onFilter?("") }
        // Krenaktron fork: a search left is kept among the recent ones
        if mode == .instant { RecentSearches.add(field.stringValue) }
        suggestions.hide()
        defer { updateFieldButtons() }
        mode = .breadcrumb
        field.isHidden = true
        breadcrumb.isHidden = false
        searchButton.isOn = false
        commandButton.isOn = false
        instantButton.isOn = false
        needsDisplay = true
    }

    /// Krenaktron fork: the text of the instant search shown in the tab (the box opens with it).
    var instantQuery = ""

    /// Krenaktron fork: a disk was read or removed: the instant box says so at once.
    func refreshInstantHint() {
        if mode == .instant { field.placeholderString = instantHint?() }
    }

    func controlTextDidChange(_ note: Notification) {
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
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if mode == .path {
                let text = field.stringValue
                end()
                onSubmitPath?(text)
            } else {
                submitSearch(fromButton: false)
            }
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
        if mode == .path { end() }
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
    override var intrinsicContentSize: NSSize { NSSize(width: Draw.textWidth(title, font: Metrics.textXsSemibold) + 20, height: 22) }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let path = NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3)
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
