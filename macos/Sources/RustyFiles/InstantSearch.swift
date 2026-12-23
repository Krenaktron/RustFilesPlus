import AppKit

// Krenaktron fork: the instant search's settings (Settings › Instant search), its recent
// searches, the list of them under the search box and the quick choice of disks. Everything is
// kept in the app's defaults with the other settings, so Settings › Advanced › Export takes it.

/// Krenaktron fork: where a search looks (owner's three choices, 2026-12-23).
enum SearchScope: String, CaseIterable {
    /// The folder shown only; it and every folder below it; everything the search reaches.
    case folder, tree, all

    /// The two searches have the same three places. They differ in what they can read: ⚡ the disks with a file table, here and on
    /// the network's computers with RustFilesPlus Server; the magnifier any folder, here or on the network (owner, 2026-12-23).
    func title(instant: Bool) -> String {
        switch self {
        case .folder: String(localized: "This folder")
        case .tree: String(localized: "This folder + subfolders")
        case .all: instant ? String(localized: "NTFS disks + network") : String(localized: "This Mac + network")
        }
    }

    func icon(instant: Bool) -> String {
        switch self {
        case .folder: "folder"
        case .tree: "folders"
        case .all: instant ? "hard-drive" : "monitor"
        }
    }
}

extension AppSettings {
    private static var d: UserDefaults { .standard }

    private static func put(_ value: Any?, _ key: String) {
        if let value { d.set(value, forKey: key) } else { d.removeObject(forKey: key) }
        NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": key])
    }

    /// The results follow the typing (off: Enter or the Search button searches). Off by default
    /// (decision of the owner, 2026-12-13): searching at every pause made the Mac build the
    /// thumbnails of whole disks. Also the folder filter's.
    static var instantLive: Bool {
        get { d.object(forKey: "instantLive") == nil ? false : d.bool(forKey: "instantLive") }
        set { put(newValue, "instantLive") }
    }

    /// How long typing must pause before the results follow it, in milliseconds.
    static var instantDelay: Int {
        get { d.object(forKey: "instantDelay") == nil ? 4000 : d.integer(forKey: "instantDelay") }
        set { put(newValue, "instantDelay") }
    }

    /// System and hidden files ($RECYCLE.BIN, System Volume Information, names starting with a dot) are searched too.
    static var instantShowSystem: Bool {
        get { d.bool(forKey: "instantShowSystem") }
        set { put(newValue, "instantShowSystem") }
    }

    /// What the instant search leaves out: folders or files by path ("/Volumes/X/Old", "~/…"), or names with * and ?.
    static var instantExcluded: [String] {
        get { d.stringArray(forKey: "instantExcluded") ?? [] }
        set { put(newValue, "instantExcluded") }
    }

    /// The disks left out of the instant search (by volume UUID): a disk connected for the first time is searched.
    static var instantDisabledDisks: [String] {
        get { d.stringArray(forKey: "instantDisabledDisks") ?? [] }
        set { put(newValue, "instantDisabledDisks") }
    }

    /// Krenaktron fork: the search box beside the address stays shown (owner's decision, 2026-12-18: on by default); the ⚡
    /// and the magnifier only choose what it searches. Off: it shows while a search is typed.
    static var searchBoxAlwaysOpen: Bool {
        get { d.object(forKey: "searchBoxAlwaysOpen") == nil ? true : d.bool(forKey: "searchBoxAlwaysOpen") }
        set { put(newValue, "searchBoxAlwaysOpen") }
    }

    /// What the search box searches when it is not being typed in: the ⚡ or the magnifier chosen last.
    static var searchBoxKind: OmnibarView.Mode {
        get { d.string(forKey: "searchBoxKind") == "filter" ? .filter : .instant }
        set { d.set(newValue == .filter ? "filter" : "instant", forKey: "searchBoxKind") }
    }

    /// Krenaktron fork: where each search looks, chosen in the search box (the button beside the magnifier) or in Settings. A
    /// choice made when there were two (before 2026-12-23) is understood.
    static var instantScope: SearchScope {
        get { d.string(forKey: "instantScope").flatMap(SearchScope.init) ?? (d.bool(forKey: "instantInFolder") ? .tree : .all) }
        set { put(newValue.rawValue, "instantScope") }
    }

    static var searchScope: SearchScope {
        get { d.string(forKey: "searchScope").flatMap(SearchScope.init) ?? (d.bool(forKey: "searchEverywhere") ? .all : .tree) }
        set { put(newValue.rawValue, "searchScope") }
    }

    /// The last searches, newest first.
    static var instantRecent: [String] {
        get { d.stringArray(forKey: "instantRecent") ?? [] }
        set { put(newValue, "instantRecent") }
    }
}

extension String {
    /// Krenaktron fork: the ⚡ of a text as a sign in the text's colour, never as an emoji (owner's rule).
    var plainBolt: String { replacingOccurrences(of: "⚡", with: "⚡\u{FE0E}") }
}

@MainActor
enum RecentSearches {
    static let most = 30

    static func add(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        var list = AppSettings.instantRecent.filter { $0.caseInsensitiveCompare(q) != .orderedSame }
        list.insert(q, at: 0)
        AppSettings.instantRecent = Array(list.prefix(most))
    }

    static func remove(_ query: String) {
        AppSettings.instantRecent = AppSettings.instantRecent.filter { $0 != query }
    }

    /// The recent searches that hold what is typed (all of them for an empty box), the typed text itself left out.
    static func matching(_ text: String) -> [String] {
        let t = text.trimmingCharacters(in: .whitespaces)
        let all = AppSettings.instantRecent
        guard !t.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(t) && $0.caseInsensitiveCompare(t) != .orderedSame }
    }
}

// MARK: - the list of recent searches under the box

/// A list hanging under the search box while it is typed in: the recent searches holding the
/// text. It never takes the keyboard (the box keeps it): ↑ ↓ move in it, Enter picks, Esc closes.
@MainActor
final class SuggestionList: NSObject {
    private var window: NSPanel?
    private let view = SuggestionView()
    private(set) var items: [String] = []
    var onPick: ((String) -> Void)?
    var onRemove: ((String) -> Void)?

    var isShown: Bool { window?.isVisible == true }
    var highlighted: String? { view.highlighted.flatMap { items.indices.contains($0) ? items[$0] : nil } }

    func show(_ items: [String], under anchor: NSView) {
        self.items = Array(items.prefix(10))
        guard !self.items.isEmpty, let parent = anchor.window else { return hide() }
        let w = window ?? makeWindow()
        view.items = self.items
        view.highlighted = nil
        view.onPick = { [weak self] i in
            guard let self, self.items.indices.contains(i) else { return }
            let q = self.items[i]
            self.hide()
            self.onPick?(q)
        }
        view.onRemove = { [weak self] i in
            guard let self, self.items.indices.contains(i) else { return }
            self.onRemove?(self.items[i])
        }
        let frame = anchor.window?.convertToScreen(anchor.convert(anchor.bounds, to: nil)) ?? .zero
        let h = CGFloat(self.items.count) * SuggestionView.rowHeight + 8
        // as wide as the box, up to a comfortable reading width
        w.setFrame(NSRect(x: frame.minX, y: frame.minY - h - 4, width: min(frame.width, 520), height: h), display: true)
        if w.parent == nil { parent.addChildWindow(w, ordered: .above) }
        w.orderFront(nil)
        view.needsDisplay = true
    }

    func hide() {
        guard let w = window else { return }
        w.parent?.removeChildWindow(w)
        w.orderOut(nil)
    }

    /// ↑ / ↓: the highlighted row moves (none: the typed text stays as it is).
    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        let n = items.count
        if let h = view.highlighted {
            let next = h + delta
            view.highlighted = next < 0 || next >= n ? nil : next
        } else {
            view.highlighted = delta > 0 ? 0 : n - 1
        }
        view.needsDisplay = true
    }

    private func makeWindow() -> NSPanel {
        let w = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = true
        w.level = .popUpMenu
        w.becomesKeyOnlyIfNeeded = true
        w.contentView = view
        window = w
        return w
    }
}

@MainActor
final class SuggestionView: FlippedView {
    static let rowHeight: CGFloat = 26
    var items: [String] = []
    var highlighted: Int?
    var onPick: ((Int) -> Void)?
    var onRemove: ((Int) -> Void)?
    private var hover: Int?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    private func row(at p: NSPoint) -> Int? {
        let i = Int((p.y - 4) / Self.rowHeight)
        return items.indices.contains(i) ? i : nil
    }

    /// The small × at a row's right end forgets that search.
    private func removeRect(_ i: Int) -> NSRect {
        NSRect(x: bounds.width - 28, y: 4 + CGFloat(i) * Self.rowHeight + 3, width: 20, height: 20)
    }

    override func mouseMoved(with event: NSEvent) {
        let h = row(at: convert(event.locationInWindow, from: nil))
        if h != hover { hover = h; needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = row(at: p) else { return }
        if removeRect(i).contains(p) { onRemove?(i) } else { onPick?(i) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        p.cardBg.setFill()
        bg.fill()
        p.border.setStroke()
        bg.lineWidth = 1
        bg.stroke()
        let font = Metrics.textSm
        for (i, q) in items.enumerated() {
            let r = NSRect(x: 4, y: 4 + CGFloat(i) * Self.rowHeight, width: bounds.width - 8, height: Self.rowHeight)
            if i == highlighted || i == hover {
                (i == highlighted ? p.selection : p.hover).setFill()
                NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            }
            Draw.icon("clock", in: NSRect(x: r.minX + 4, y: r.minY, width: 22, height: r.height), size: 13, color: p.textSecondary)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: p.text]
            let h = (q as NSString).size(withAttributes: attrs).height
            (q as NSString).draw(
                with: NSRect(x: r.minX + 30, y: r.midY - h / 2, width: r.width - 64, height: h),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
            if i == hover { Draw.icon("x", in: removeRect(i), size: 12, color: p.textSecondary) }
        }
    }
}

// MARK: - which disks the instant search covers (the disk button in the box)

@MainActor
final class InstantDisksFlyout: NSViewController {
    static func show(from button: NSView) {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = InstantDisksFlyout()
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private static let width: CGFloat = 300
    private static let margin: CGFloat = 16

    /// What the list shows: the disks of this Mac and the shares, connected now.
    private var shown: [String] = []
    private static var now: [String] {
        NtfsDisks.connectedDisks.map(\.uuid) + AppSettings.netServers.flatMap { a in
            NetServers.shared.connectedDisks(a).flatMap { d in d.shares.map { "\(a)|\($0)" } }
        }
    }

    override func loadView() {
        view = NSView()
        fill()
        // a disk or a share connected or ejected while the list is open comes in or goes at once (owner, 2026-12-19)
        for name in [Notification.Name.rfNetServersChanged, .rfNtfsIndexChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(connectedChanged), name: name, object: nil)
        }
    }

    @objc private func connectedChanged() {
        if Self.now != shown { fill() }
    }

    private func fill() {
        shown = Self.now
        view.subviews.forEach { $0.removeFromSuperview() }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        // every row as wide as the popover, so long names truncate instead of pushing a row out of line
        func add(_ v: NSView, gap: CGFloat? = nil) {
            stack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
            if let gap { stack.setCustomSpacing(gap, after: v) }
        }
        func heading(_ text: String) -> NSTextField {
            let t = NSTextField(labelWithString: text)
            t.font = Metrics.textSmMedium
            t.lineBreakMode = .byTruncatingMiddle
            return t
        }
        func note(_ text: String) -> NSTextField {
            let t = NSTextField(wrappingLabelWithString: text)
            t.textColor = .secondaryLabelColor
            t.font = Metrics.textXs
            t.preferredMaxLayoutWidth = Self.width
            return t
        }
        func box(_ title: String, on: Bool, id: String, enabled: Bool = true) -> NSButton {
            let b = NSButton(checkboxWithTitle: title, target: self, action: #selector(toggled(_:)))
            b.state = on ? .on : .off
            b.identifier = NSUserInterfaceItemIdentifier(id)
            b.isEnabled = enabled
            b.lineBreakMode = .byTruncatingMiddle
            return b
        }

        // only what is connected now: this Mac's NTFS disks, then the network computers that answer (owner's choice,
        // 2026-12-18); the ones away come back by themselves when connected again
        add(heading(String(localized: "This Mac")))
        let here = NtfsDisks.connectedDisks
        if here.isEmpty { add(note(String(localized: "No NTFS disk connected"))) }
        for d in here { add(box(d.name, on: d.enabled, id: "disk:" + d.uuid)) }
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(16, after: last) }

        // Krenaktron fork: the network computers, each with its shares
        let net = NetServers.shared
        let answering = AppSettings.netServers.filter { !net.connectedDisks($0).isEmpty }
        add(heading(String(localized: "Network")))
        if answering.isEmpty { add(note(String(localized: "No network computer connected"))) }
        for address in answering {
            let shares = net.connectedDisks(address).flatMap { d in
                d.shares.map { (share: $0, label: net.diskNames(address, share: $0)) }
            }
            let who = note(NetworkPlaces.shared.name(ofHost: NetServers.host(of: address)) ?? address)
            add(who)
            for s in shares {
                add(box("\(s.share) · \(s.label)", on: net.isOn(address, s.share), id: "share:\(address)|\(s.share)"))
            }
        }
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(16, after: last) }
        add(note(AppSettings.netServers.isEmpty
            ? String(localized: "Disks of another computer: right-click one of its shares › Include in Instant Search.")
            : String(localized: "The same choice as Settings › Instant search. Another computer: right-click one of its shares › Include in Instant Search.")))
        // the same margin on the four sides (owner, 2026-12-19): the stack's own insets were not kept, its rows' fixed width
        // filled the popover from edge to edge
        let root = view
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.margin),
            root.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: Self.margin),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.margin),
            root.bottomAnchor.constraint(equalTo: stack.bottomAnchor, constant: Self.margin),
        ])
        // the popover follows, also when a row goes (the view's own fitting size kept the height it had)
        let size = stack.fittingSize
        preferredContentSize = NSSize(width: size.width + 2 * Self.margin, height: size.height + 2 * Self.margin)
    }

    @objc private func toggled(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        if id.hasPrefix("disk:") {
            NtfsDisks.shared.setEnabled(String(id.dropFirst(5)), sender.state == .on)
        } else if id.hasPrefix("share:") {
            let p = id.dropFirst(6).split(separator: "|", maxSplits: 1).map(String.init)
            if p.count == 2 { NetServers.shared.setShare(p[0], p[1], on: sender.state == .on) }
        }
    }
}

// MARK: - Settings › Instant search

extension SettingsContent {
    static func instantSearchRows() -> [SettingsRow] {
        let delays = [0, 300, 500, 1000, 2000, 3000, 4000, 5000]
        var rows: [SettingsRow] = [
            .card(
                title: String(localized: "Search box always open"),
                detail: String(localized: "Beside the address. ⚡ and the magnifier choose how it searches; the button next to them, where. Off: it opens with them.").plainBolt,
                icon: "search",
                control: .toggle(get: { AppSettings.searchBoxAlwaysOpen }, set: { AppSettings.searchBoxAlwaysOpen = $0 })),
            .card(
                title: String(localized: "The magnifier looks in"),
                detail: String(localized: "Opens one folder after another, on this Mac and on the network: it finds everything, and takes longer in big places."), icon: "search",
                control: .choice(
                    options: SearchScope.allCases.map { ($0.rawValue, $0.title(instant: false)) },
                    get: { AppSettings.searchScope.rawValue }, set: { AppSettings.searchScope = SearchScope(rawValue: $0) ?? .tree })),
            .card(
                title: String(localized: "Instant search looks in"),
                detail: String(localized: "Reads the disks’ file table and answers at once: NTFS disks, and network computers with RustFilesPlus Server."), icon: "zap",
                control: .choice(
                    options: SearchScope.allCases.map { ($0.rawValue, $0.title(instant: true)) },
                    get: { AppSettings.instantScope.rawValue }, set: { AppSettings.instantScope = SearchScope(rawValue: $0) ?? .all })),
            .card(
                title: String(localized: "Search as you type"),
                detail: String(localized: "Off: the results come with Enter or the Search button. Also for the folder filter."), icon: "zap",
                control: .toggle(get: { AppSettings.instantLive }, set: { AppSettings.instantLive = $0 })),
            .card(
                title: String(localized: "Wait after typing"),
                detail: String(localized: "How long typing pauses before the results follow it. Longer is calmer while typing."), icon: "timer",
                control: .choice(
                    options: delays.map { (String($0), $0 == 0 ? String(localized: "No wait") : $0 >= 1000 ? "\($0 / 1000) s" : "\($0) ms") },
                    get: { String(AppSettings.instantDelay) },
                    set: { AppSettings.instantDelay = Int($0) ?? 4000 })),
            .card(
                title: String(localized: "Recent searches"),
                detail: String(localized: "Listed under the box while typing, and in its clock menu."), icon: "clock",
                control: .buttons([(String(localized: "Clear"), { AppSettings.instantRecent = [] })])),
            .section(String(localized: "Disks")),
        ]
        let disks = NtfsDisks.connectedDisks
        if disks.isEmpty {
            rows.append(.card(title: String(localized: "No NTFS disk connected"), detail: String(localized: "Connect one: it is listed here."), icon: "hard-drive", control: .none))
        }
        for disk in disks {
            rows.append(.card(
                title: disk.name,
                detail: String(localized: "NTFS · connected"),
                icon: "hard-drive",
                control: .toggle(get: { !AppSettings.instantDisabledDisks.contains(disk.uuid) }, set: { NtfsDisks.shared.setEnabled(disk.uuid, $0) })))
        }
        rows += NetServers.settingsRows()
        rows += [
            .section(String(localized: "Left out")),
            .card(
                title: String(localized: "Search system and hidden files"),
                detail: String(localized: "$RECYCLE.BIN, System Volume Information, names starting with a dot…"), icon: "eye-off",
                control: .toggle(get: { AppSettings.instantShowSystem }, set: { AppSettings.instantShowSystem = $0 })),
            .list(
                title: String(localized: "Excluded"),
                detail: String(localized: "A folder or file leaves out all that is in it. A name (with * and ?) leaves out every file and folder called so, on every disk: node_modules, *.tmp."),
                icon: "folder-x",
                entries: AppSettings.instantExcluded.map { ($0, $0.hasPrefix("/") || $0.hasPrefix("~") ? String(localized: "Folder or file") : String(localized: "Name")) },
                empty: String(localized: "Nothing excluded"),
                remove: { i in
                    var l = AppSettings.instantExcluded
                    if l.indices.contains(i) { l.remove(at: i) }
                    AppSettings.instantExcluded = l
                },
                buttons: [
                    (String(localized: "Add folder or file…"), { InstantExclusionPrompt.addPath() }),
                    (String(localized: "Add name…"), { InstantExclusionPrompt.addName() }),
                ]),
            .section(String(localized: "Reading service")),
            .card(
                title: NtfsDisks.shared.serviceInstalled ? String(localized: "Installed") : String(localized: "Not installed"),
                detail: String(localized: "Reads the MFT of NTFS disks, read-only. It needs Full Disk Access (System Settings › Privacy & Security)."),
                icon: "shield",
                control: .buttons(NtfsDisks.shared.serviceInstalled
                    ? [(String(localized: "Read disks again"), { NtfsDisks.shared.rescan() }), (String(localized: "Remove…"), { NtfsDisks.shared.removeService() })]
                    : [(String(localized: "Install…"), { NtfsDisks.shared.installService() })])),
        ]
        return rows
    }
}

@MainActor
enum InstantExclusionPrompt {
    static func addPath() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Exclude")
        guard panel.runModal() == .OK else { return }
        add(panel.urls.map(\.path))
    }

    static func addName() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Name to leave out")
        alert.informativeText = String(localized: "Every file and folder with this name is left out, on every disk. * stands for any letters, ? for one.")
        let field = NSTextField(string: "")
        field.placeholderString = "node_modules, *.tmp"
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Add"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        add(field.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    private static func add(_ entries: [String]) {
        var l = AppSettings.instantExcluded
        for e in entries where !e.isEmpty && !l.contains(e) { l.append(e) }
        AppSettings.instantExcluded = l
    }
}
