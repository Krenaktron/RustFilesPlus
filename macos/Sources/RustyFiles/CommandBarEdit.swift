import AppKit

// Krenaktron fork: the command bar as the owner arranges it. Rows of items (the buttons,
// "your commands", fixed and flexible spacers), a height dragged at its bottom edge, rows that
// scroll sideways when they hold more than fits (chevrons at the ends, Shift + wheel), and an
// edit mode (right click on the bar › Customize): an × on each item, + and − per row, a
// floating palette with every item, drag and drop to place, move and take away.

extension Notification.Name {
    /// Settings › Appearance or Extras: edit the command bar of the window in front.
    static let rfCustomizeCommandBar = Notification.Name("krenaktron.customizeCommandBar")
}

/// What the bar holds and how it is saved (`commandBarRows`, `commandBarRowHeight`).
@MainActor
enum CommandBarModel {
    static let space = "space"
    static let flex = "flex"
    static let custom = "custom"
    static let groups = "groups"
    static let pasteboardType = NSPasteboard.PasteboardType("com.krenaktron.rustfilesplus.bar-item")

    /// Spacers may be there many times; every other item once.
    static func isUnique(_ id: String) -> Bool { id != space && id != flex }

    /// The bar as the original drew it: the left group, then the right one after the stretch.
    static func defaultRows(shows: (AppSettings.ToolbarButton) -> Bool) -> [[String]] {
        typealias T = AppSettings.ToolbarButton
        var row: [String] = []
        if shows(.new) { row += [T.new.rawValue, space] }
        let left: [T] = [.newFolder, .cut, .copy, .paste, .rename, .copyPath, .tags, .gather, .bulkRename, .compress, .extract,
                         .ungroup, .scripts, .share, .delete, .properties, .terminal, .hidden, .refresh, .undo, .redo, .selectAll,
                         .selectNone, .invertSelection, .extensions, .dualPane, .shelf]
        row += left.filter(shows).map(\.rawValue)
        row += [custom, flex, groups]
        row += [T.filter, .sort, .view].filter(shows).map(\.rawValue)
        if shows(.preview) { row += [space, T.preview.rawValue] }
        return [row]
    }

    /// The factory bar (Settings › Appearance › Default).
    static var factoryRows: [[String]] { defaultRows { !$0.optional } }

    static var all: [String] {
        AppSettings.ToolbarButton.allCases.map(\.rawValue) + [groups, custom]
    }

    static func title(_ id: String) -> String {
        switch id {
        case space: String(localized: "Fixed spacer")
        case flex: String(localized: "Flexible spacer")
        case custom: String(localized: "Your commands")
        case groups: String(localized: "Collapse all groups")
        default: AppSettings.ToolbarButton(rawValue: id)?.title ?? id
        }
    }

    static func icon(_ id: String) -> String {
        typealias T = AppSettings.ToolbarButton
        switch T(rawValue: id) {
        case .new: return "circle-plus"
        case .newFolder: return "folder-plus"
        case .cut: return "scissors"
        case .copy: return "copy"
        case .paste: return "clipboard-paste"
        case .rename: return "text-cursor-input"
        case .share: return "share-2"
        case .delete: return "trash"
        case .properties: return "wrench"
        case .terminal: return "square-terminal"
        case .hidden: return "eye"
        case .refresh: return "rotate-cw"
        case .undo: return "undo-2"
        case .redo: return "redo-2"
        case .selectAll: return "square-check"
        case .selectNone: return "square"
        case .invertSelection: return "arrow-left-right"
        case .extensions: return "file-type"
        case .dualPane: return "columns-2"
        case .shelf: return "inbox"
        case .filter: return "list-filter"
        case .sort: return "arrow-up-down"
        case .view: return "layout-grid"
        case .preview: return "panel-right"
        case .copyPath: return "clipboard-copy"
        case .tags: return "tag"
        case .gather: return "folder-input"
        case .bulkRename: return "pencil-line"
        case .compress: return "archive"
        case .scripts: return "scroll-text"
        case .extract: return "package-open"
        case .ungroup: return "ungroup"
        case nil:
            switch id {
            case space: return "separator-vertical"
            case flex: return "unfold-horizontal"
            case custom: return "zap"
            default: return "chevrons-down-up"
            }
        }
    }

    /// Puts `item` at `index` of row `row`; a button that is already elsewhere moves.
    static func insert(_ item: String, row: Int, at index: Int, from source: (row: Int, index: Int)? = nil) {
        var rows = AppSettings.commandBarRows
        guard rows.indices.contains(row) else { return }
        var at = index
        func take(_ r: Int, _ i: Int) {
            rows[r].remove(at: i)
            if r == row && i < at { at -= 1 }
        }
        if let s = source, rows.indices.contains(s.row), rows[s.row].indices.contains(s.index) {
            take(s.row, s.index)
        } else if isUnique(item) {
            for r in rows.indices.reversed() {
                for i in rows[r].indices.reversed() where rows[r][i] == item { take(r, i) }
            }
        }
        rows[row].insert(item, at: min(max(at, 0), rows[row].count))
        AppSettings.commandBarRows = rows
    }

    static func remove(row: Int, index: Int) {
        var rows = AppSettings.commandBarRows
        guard rows.indices.contains(row), rows[row].indices.contains(index) else { return }
        rows[row].remove(at: index)
        AppSettings.commandBarRows = rows
    }

    static func addRow(below row: Int) {
        var rows = AppSettings.commandBarRows
        rows.insert([], at: min(row + 1, rows.count))
        AppSettings.commandBarRows = rows
    }

    /// Takes a row away; what it held goes to the row above (or below), nothing is lost.
    static func removeRow(_ row: Int) {
        var rows = AppSettings.commandBarRows
        guard rows.count > 1, rows.indices.contains(row) else { return }
        let items = rows.remove(at: row)
        if row > 0 { rows[row - 1] += items } else { rows[0] = items + rows[0] }
        AppSettings.commandBarRows = rows
    }

    /// The warning before the bar goes away (the last row taken away, or Hide): its rows,
    /// buttons and height are kept for when it comes back.
    static func confirmHide(in window: NSWindow?, then done: @escaping () -> Void = {}) {
        let a = NSAlert()
        a.messageText = String(localized: "Hide the command bar?")
        a.informativeText = String(localized: "The bar will no longer be seen, but its rows, buttons and height stay saved. To bring it back: right-click anywhere and choose Show the command bar, or turn it on in Settings › Appearance.")
        a.addButton(withTitle: String(localized: "Hide the bar"))
        a.addButton(withTitle: String(localized: "Cancel"))
        let finish: (NSApplication.ModalResponse) -> Void = { r in
            guard r == .alertFirstButtonReturn else { return }
            AppSettings.showCommandBar = false
            done()
        }
        if let window { a.beginSheetModal(for: window, completionHandler: finish) } else { finish(a.runModal()) }
    }
}

extension AppSettings {
    /// Krenaktron fork: the command bar's rows (item ids, `CommandBarModel`). Never empty: the
    /// last row is never taken away, the bar is hidden instead.
    static var commandBarRows: [[String]] {
        get {
            if let rows = UserDefaults.standard.array(forKey: "commandBarRows") as? [[String]], !rows.isEmpty { return rows }
            // before the owner arranged it: the bar as Settings › Appearance › Command bar buttons left it
            return CommandBarModel.defaultRows(shows: legacyShowsButton)
        }
        set { saveBar(newValue.isEmpty ? nil : newValue, "commandBarRows") }
    }

    /// When the window is too narrow for a row: "scroll" (sideways, chevrons at the ends) or
    /// "menu" (what does not fit waits in a » menu).
    static var commandBarOverflow: String {
        get { UserDefaults.standard.string(forKey: "commandBarOverflow") ?? "scroll" }
        set { saveBar(newValue == "scroll" ? nil : newValue, "commandBarOverflow") }
    }

    /// The height of one row of the command bar; 0: the app's own (44, compact 38).
    static var commandBarRowHeight: CGFloat {
        get { CGFloat(UserDefaults.standard.double(forKey: "commandBarRowHeight")) }
        set { saveBar(newValue <= 0 ? nil : Double(newValue.rounded()), "commandBarRowHeight") }
    }

    static var commandBarRowHeightInUse: CGFloat {
        let h = commandBarRowHeight
        return h > 0 ? min(max(h, CommandBarView.minRow), CommandBarView.maxRow) : Metrics.commandBarHeight
    }

    private static func saveBar(_ value: Any?, _ key: String) {
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": key])
    }
}

// MARK: - a row

/// One row of the bar. What does not fit goes down to another line of the same row; only when
/// the window is very narrow (under `wrapWidth`) does the row stay one line and scroll sideways,
/// with a chevron at each end.
@MainActor
final class CommandRowView: FlippedView {
    struct Entry {
        let id: String
        /// The item's place in the row's saved list (your commands are many buttons, one item).
        let index: Int
        let view: NSView
        var width: CGFloat
    }

    let strip = FlippedView()
    private let back = IconButton(icon: "chevron-left", size: NSSize(width: 20, height: 28), iconSize: 14, tooltip: nil)
    private let more = IconButton(icon: "chevron-right", size: NSSize(width: 20, height: 28), iconSize: 14, tooltip: nil)
    private(set) var entries: [Entry] = []
    private var offset: CGFloat = 0
    private var maxOffset: CGFloat = 0
    /// Room kept at the right of the last line for the edit controls (+ and −), on the bar's last row.
    var reserve: CGFloat = 0
    /// The height of one line.
    private(set) var lineHeight: CGFloat = 44
    static let chevron: CGFloat = 22
    /// Narrower than this the rows stop wrapping and scroll instead.
    static let wrapWidth: CGFloat = 420

    override init(frame: NSRect) {
        super.init(frame: frame)
        strip.clipsToBounds = true
        clipsToBounds = true
        addSubview(strip)
        [back, more].forEach(addSubview)
        back.action = { [weak self] _ in self?.page(-1) }
        more.action = { [weak self] _ in
            guard let self else { return }
            if self.hiddenEntries.isEmpty { self.page(1) } else { self.showMenu() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var overflows: Bool { maxOffset > 0 }

    /// The lines `widths` make in `room` (indices into `widths`), wrapping where they do not fit.
    static func lines(_ widths: [CGFloat], room: CGFloat, tail: CGFloat = 0) -> [[Int]] {
        var out = wrap(widths, room: room)
        // the last line leaves `tail` free at its right; what does not fit goes down one more line
        guard tail > 0, let last = out.last else { return out }
        var x: CGFloat = 8
        for (k, i) in last.enumerated() {
            x += (k == 0 ? 0 : 2) + widths[i]
            if k > 0 && x + 8 > room - tail {
                out[out.count - 1] = Array(last[..<k])
                out.append(Array(last[k...]))
                break
            }
        }
        return out
    }

    private static func wrap(_ widths: [CGFloat], room: CGFloat) -> [[Int]] {
        var out: [[Int]] = [[]]
        var x: CGFloat = 8
        for (i, w) in widths.enumerated() {
            let need = (out[out.count - 1].isEmpty ? 0 : 2) + w
            if !out[out.count - 1].isEmpty && x + need + 8 > room {
                out.append([])
                x = 8
            }
            x += (out[out.count - 1].isEmpty ? 0 : 2) + w
            out[out.count - 1].append(i)
        }
        return out
    }

    /// How many lines the row takes at `width`.
    static func lineCount(_ widths: [CGFloat], width: CGFloat, reserve: CGFloat) -> Int {
        guard width >= wrapWidth else { return 1 }
        return lines(widths, room: width, tail: reserve).count
    }

    /// Lays `entries` out: on each line the room left over goes to its flexible spacers; at a
    /// very narrow width one line that scrolls.
    func arrange(_ list: [Entry], buttonHeight: CGFloat, lineHeight lh: CGFloat) {
        entries = list
        lineHeight = lh
        for e in list where e.view.superview !== strip { strip.addSubview(e.view) }
        let wide = bounds.width
        let room = max(bounds.width - reserve, 0)
        var widths = list.map(\.width)
        var lineOf = Array(repeating: 0, count: list.count)
        let natural = 16 + widths.reduce(0, +) + CGFloat(max(list.count - 1, 0)) * 2
        if bounds.width >= Self.wrapWidth || natural <= room {
            maxOffset = 0
            offset = 0
            strip.frame = NSRect(x: 0, y: 0, width: wide, height: bounds.height)
            let all = Self.lines(list.map(\.width), room: wide, tail: reserve)
            for (n, line) in all.enumerated() {
                let used = 16 + line.reduce(0) { $0 + list[$1].width } + CGFloat(max(line.count - 1, 0)) * 2
                let flex = line.filter { list[$0].id == CommandBarModel.flex }
                let lineRoom = n == all.count - 1 ? room : wide
                if !flex.isEmpty, used < lineRoom {
                    for i in flex { widths[i] += (lineRoom - used) / CGFloat(flex.count) }
                }
                for i in line { lineOf[i] = n }
            }
        } else if AppSettings.commandBarOverflow == "menu" {
            // Settings › Appearance: what does not fit waits in the » menu (as Directory Opus does)
            maxOffset = 0
            offset = 0
            strip.frame = NSRect(x: 0, y: 0, width: max(room - Self.chevron, 0), height: bounds.height)
        } else {
            let c = Self.chevron
            strip.frame = NSRect(x: c, y: 0, width: max(room - 2 * c, 0), height: bounds.height)
            maxOffset = max(natural - strip.frame.width, 0)
            offset = min(max(offset, 0), maxOffset)
        }
        let asMenu = bounds.width < Self.wrapWidth && natural > room && AppSettings.commandBarOverflow == "menu"
        hiddenEntries = []
        var x: CGFloat = 8 - offset
        var line = 0
        for (i, e) in list.enumerated() {
            if lineOf[i] != line {
                line = lineOf[i]
                x = 8 - offset
            }
            let h = e.view is IconButton ? buttonHeight : lh
            // once one is left out, the rest after it too: the bar keeps its order
            if asMenu && (!hiddenEntries.isEmpty || x + widths[i] > strip.frame.width - 4) {
                e.view.isHidden = true
                hiddenEntries.append(e)
                continue
            }
            e.view.isHidden = false
            e.view.frame = NSRect(x: x, y: CGFloat(line) * lh + ((lh - h) / 2).rounded(), width: widths[i], height: h)
            entries[i].width = widths[i]
            x += widths[i] + 2
        }
        let c = Self.chevron
        back.isHidden = maxOffset == 0
        more.isHidden = maxOffset == 0 && hiddenEntries.isEmpty
        more.icon = asMenu ? "chevrons-right" : "chevron-right"
        more.toolTip = asMenu ? String(localized: "More buttons") : nil
        back.frame = NSRect(x: 1, y: (lh - 28) / 2, width: c - 2, height: 28)
        more.frame = NSRect(x: room - c + 1, y: (lh - 28) / 2, width: c - 2, height: 28)
        back.isEnabled = offset > 0.5
        more.isEnabled = asMenu || offset < maxOffset - 0.5
    }

    /// The items that did not fit, while they wait in the » menu.
    private var hiddenEntries: [Entry] = []

    /// The » menu: each item left out, with its icon and name; it does what its button does
    /// (a button that opens a menu opens it under the »).
    private func showMenu() {
        let b = MenuBuilder()
        for e in hiddenEntries {
            guard let button = e.view as? IconButton else { continue }
            let title = button.label ?? (e.id == CommandBarModel.custom ? button.toolTip ?? "" : CommandBarModel.title(e.id))
            b.add(title, button.icon, enabled: button.isEnabled, checked: button.isOn) { [weak self] in
                guard let self else { return }
                button.action?(self.more)
            }
        }
        more.pop(b.done(barItem: false))
    }

    /// An item's box in the row (your commands: the box of its buttons on its first line).
    func frame(ofIndex index: Int) -> NSRect? {
        let rects = entries.filter { $0.index == index }.map { strip.convert($0.view.frame, to: self) }
        guard var r = rects.first else { return nil }
        for o in rects.dropFirst() where abs(o.midY - r.midY) < 1 { r = r.union(o) }
        return r
    }

    func scroll(by dx: CGFloat) {
        guard maxOffset > 0 else { return }
        let o = min(max(offset + dx, 0), maxOffset)
        guard o != offset else { return }
        offset = o
        superview?.needsLayout = true
    }

    private func page(_ dir: CGFloat) { scroll(by: dir * max(strip.frame.width * 0.7, 60)) }

    /// A sideways swipe, or Shift + wheel, moves the row; anything else goes on as usual.
    override func scrollWheel(with event: NSEvent) {
        guard overflows else { return super.scrollWheel(with: event) }
        var d = event.scrollingDeltaX
        if d == 0 && (event.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.shift)) { d = event.scrollingDeltaY }
        guard d != 0 else { return super.scrollWheel(with: event) }
        scroll(by: -(event.hasPreciseScrollingDeltas ? d : d * 14))
    }
}

/// A spacer on the bar: a fixed one is a quiet line, a flexible one is seen only while editing.
/// Also the place of "your commands" while editing when there are none yet.
@MainActor
final class BarSpacerView: FlippedView {
    enum Kind { case fixed, flexible, emptyCommands }
    let kind: Kind
    var editing = false { didSet { needsDisplay = true } }
    var scale: CGFloat = 1 { didSet { needsDisplay = true } }

    init(_ kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        switch kind {
        case .fixed:
            p.divider.setFill()
            let h = (20 * scale).rounded()
            NSRect(x: (bounds.midX - 1).rounded(), y: ((bounds.height - h) / 2).rounded(), width: 2, height: h).fill()
        case .flexible:
            guard editing else { return }
            Draw.icon("unfold-horizontal", in: bounds, size: 12, color: p.textTertiary)
        case .emptyCommands:
            Draw.icon("zap", in: bounds, size: 14, color: p.textTertiary)
        }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

// MARK: - the height handle

/// The bar's bottom edge: drag it to make the rows taller or shorter (the buttons grow with
/// them); a double click gives the app's own height back.
@MainActor
final class BarHeightHandle: HoverView {
    weak var bar: CommandBarView?
    var editing = false { didSet { needsDisplay = true } }
    private var start: (y: CGFloat, height: CGFloat)?

    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    // Only while the bar is edited: otherwise the bar's bottom edge is just the edge
    override func hitTest(_ point: NSPoint) -> NSView? { editing ? super.hitTest(point) : nil }

    override func cursorUpdate(with event: NSEvent) {
        if editing { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard editing else { return }
        let p = Palette.of(self)
        let w: CGFloat = 28
        Draw.roundedRect(NSRect(x: bounds.midX - w / 2, y: bounds.height - 4, width: w, height: 3), radius: 1.5,
                         fill: start != nil ? p.accent : p.textTertiary)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            AppSettings.commandBarRowHeight = 0
            return
        }
        start = (event.locationInWindow.y, AppSettings.commandBarRowHeightInUse)
        NSCursor.resizeUpDown.set()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let bar else { return }
        // window points grow upward; the bar's own units carry the interface scale
        let dy = (start.y - event.locationInWindow.y) / max(bar.convert(NSSize(width: 0, height: 1), to: nil).height, 0.1)
        let lines = CGFloat(max(bar.lineCount, 1))
        let h = min(max(start.height + dy / lines, CommandBarView.minRow), CommandBarView.maxRow).rounded()
        if h != AppSettings.commandBarRowHeightInUse { AppSettings.commandBarRowHeight = h }
        NSCursor.resizeUpDown.set()
    }

    override func mouseUp(with event: NSEvent) {
        start = nil
        needsDisplay = true
    }
}

// MARK: - editing

/// Over the whole bar while it is edited: the × on each item, + and − on each row, the drop
/// line while dragging; a drag moves an item, onto the palette takes it away.
@MainActor
final class BarEditOverlay: FlippedView, NSDraggingSource {
    weak var bar: CommandBarView?
    private var press: (point: NSPoint, row: Int, index: Int)?
    private var dropLine: NSRect? { didSet { needsDisplay = true } }
    private var hover: NSPoint? { didSet { needsDisplay = true } }
    static let controls: CGFloat = 56

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([CommandBarModel.pasteboardType])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { hover = convert(event.locationInWindow, from: nil) }
    override func mouseExited(with event: NSEvent) { hover = nil }

    private var rowViews: [CommandRowView] { bar?.rowViews ?? [] }

    /// Every item's box on the bar, by row and saved index.
    private func items() -> [(row: Int, index: Int, rect: NSRect)] {
        var out: [(Int, Int, NSRect)] = []
        let rows = AppSettings.commandBarRows
        for (r, rv) in rowViews.enumerated() where r < rows.count {
            for i in rows[r].indices {
                guard let f = rv.frame(ofIndex: i) else { continue }
                let box = convert(f, from: rv).intersection(convert(rv.strip.frame, from: rv))
                if !box.isEmpty { out.append((r, i, box)) }
            }
        }
        return out
    }

    private func badge(_ r: NSRect) -> NSRect { NSRect(x: r.maxX - 9, y: r.minY + 1, width: 12, height: 12) }

    /// + and − live once, in the right corner of the bar's last line: + adds a row under it,
    /// − takes the last row away.
    private var lastLine: NSRect {
        guard let rv = rowViews.last else { return .zero }
        let f = rv.frame
        return NSRect(x: f.minX, y: f.maxY - rv.lineHeight, width: f.width, height: rv.lineHeight)
    }

    private var plus: NSRect {
        let l = lastLine
        return NSRect(x: l.maxX - Self.controls + 4, y: l.midY - 11, width: 22, height: 22)
    }

    private var minus: NSRect { plus.offsetBy(dx: 26, dy: 0) }

    /// Where a click counts for + and −: each half of the corner, the line's full height.
    private var plusHit: NSRect {
        let l = lastLine
        return NSRect(x: l.maxX - Self.controls, y: l.minY, width: Self.controls / 2, height: l.height)
    }

    private var minusHit: NSRect { plusHit.offsetBy(dx: Self.controls / 2, dy: 0) }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        // the bar while edited: a quiet wash, a line under each row
        p.hover.setFill()
        bounds.fill()
        if !rowViews.isEmpty {
            for (rect, icon, hit) in [(plus, "plus", plusHit), (minus, "minus", minusHit)] {
                let hot = hover.map { hit.contains($0) } ?? false
                if hot { Draw.roundedRect(rect, radius: Metrics.radiusSmall, fill: p.pressed) }
                Draw.icon(icon, in: rect, size: 14, color: hot ? p.text : p.textSecondary)
            }
        }
        let rows = AppSettings.commandBarRows
        for it in items() {
            let id = rows[it.row][it.index]
            let box = it.rect.insetBy(dx: 0.5, dy: 4.5)
            if id == CommandBarModel.flex || id == CommandBarModel.space || id == CommandBarModel.custom {
                let path = NSBezierPath(roundedRect: box, xRadius: Metrics.radiusSmall, yRadius: Metrics.radiusSmall)
                path.setLineDash([3, 2], count: 2, phase: 0)
                p.border.setStroke()
                path.stroke()
            }
            let b = badge(it.rect)
            let hot = hover.map { b.insetBy(dx: -5, dy: -5).contains($0) } ?? false
            let circle = NSBezierPath(ovalIn: b)
            (hot ? p.danger : p.windowBg).setFill()
            circle.fill()
            p.border.setStroke()
            circle.stroke()
            Draw.icon("x", in: b, size: 9, color: hot ? .white : p.textSecondary)
        }
        if let dropLine { Draw.roundedRect(dropLine, radius: 1, fill: p.accent) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { bar?.menu(for: event) }

    override func scrollWheel(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let rv = rowViews.first(where: { convert($0.frame, from: $0.superview).contains(pt) }) { rv.scrollWheel(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let rows = AppSettings.commandBarRows
        if !rowViews.isEmpty {
            let last = rows.count - 1
            if plusHit.contains(pt) { return CommandBarModel.addRow(below: last) }
            if minusHit.contains(pt) {
                if rows.count > 1 { return CommandBarModel.removeRow(last) }
                return CommandBarModel.confirmHide(in: window) { [weak self] in self?.bar?.endEditing() }
            }
        }
        let all = items()
        if let it = all.first(where: { badge($0.rect).insetBy(dx: -5, dy: -5).contains(pt) }) {
            return CommandBarModel.remove(row: it.row, index: it.index)
        }
        // the chevrons of a row that scrolls still scroll
        for rv in rowViews where rv.overflows {
            let local = rv.convert(pt, from: self)
            if local.x < CommandRowView.chevron { return rv.scroll(by: -max(rv.strip.frame.width * 0.7, 60)) }
            if local.x > rv.bounds.width - rv.reserve - CommandRowView.chevron && local.x < rv.bounds.width - rv.reserve {
                return rv.scroll(by: max(rv.strip.frame.width * 0.7, 60))
            }
        }
        if let it = all.first(where: { $0.rect.contains(pt) }) { press = (pt, it.row, it.index) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard hypot(pt.x - press.point.x, pt.y - press.point.y) > 3 else { return }
        self.press = nil
        guard let rect = items().first(where: { $0.row == press.row && $0.index == press.index })?.rect else { return }
        let pi = NSPasteboardItem()
        pi.setString("move:\(press.row):\(press.index)", forType: CommandBarModel.pasteboardType)
        let item = NSDraggingItem(pasteboardWriter: pi)
        // the picture of what is under the overlay: the item itself
        item.setDraggingFrame(rect, contents: bar?.snapshot(of: convert(rect, to: bar)) ?? NSImage(size: rect.size))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) { press = nil }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .move
    }

    // MARK: dropping

    /// The row under `pt` and the place in it.
    private func target(_ pt: NSPoint) -> (row: Int, index: Int, line: NSRect)? {
        guard !rowViews.isEmpty else { return nil }
        let r = rowViews.firstIndex(where: { pt.y < $0.frame.maxY }) ?? rowViews.count - 1
        let rv = rowViews[r]
        let rows = AppSettings.commandBarRows
        guard r < rows.count else { return nil }
        let all = rows[r].indices.compactMap { i in rv.frame(ofIndex: i).map { (i, convert($0, from: rv)) } }
        // the line under the pointer, of a row that wraps
        let lh = rv.lineHeight
        let line = max(floor((pt.y - rv.frame.minY) / lh), 0)
        let top = rv.frame.minY + line * lh
        let onLine = all.filter { $0.1.midY >= top && $0.1.midY < top + lh }
        let boxes = onLine.isEmpty ? all : onLine
        let h = lh - 12
        let y = top + 6
        if !onLine.isEmpty, let last = onLine.last, pt.x >= last.1.midX {
            return (r, last.0 + 1, NSRect(x: last.1.maxX + 1, y: y, width: 2, height: h))
        }
        if let hit = boxes.first(where: { pt.x < $0.1.midX }) {
            return (r, hit.0, NSRect(x: hit.1.minX - 2, y: y, width: 2, height: h))
        }
        let x = boxes.last.map { $0.1.maxX + 1 } ?? convert(rv.strip.frame, from: rv).minX + 8
        return (r, rows[r].count, NSRect(x: x, y: y, width: 2, height: h))
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let pt = convert(sender.draggingLocation, from: nil)
        let isNew = (sender.draggingPasteboard.string(forType: CommandBarModel.pasteboardType) ?? "").hasPrefix("new:")
        dropLine = target(pt)?.line
        // near the ends of a row that scrolls: it scrolls
        if let rv = rowViews.first(where: { convert($0.frame, from: $0.superview).contains(pt) }), rv.overflows {
            let local = rv.convert(pt, from: self)
            if local.x < CommandRowView.chevron + 10 { rv.scroll(by: -8) }
            if local.x > rv.bounds.width - rv.reserve - CommandRowView.chevron - 10 { rv.scroll(by: 8) }
        }
        return isNew ? .copy : .move
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { dropLine = nil }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropLine = nil
        guard let s = sender.draggingPasteboard.string(forType: CommandBarModel.pasteboardType),
              let t = target(convert(sender.draggingLocation, from: nil)) else { return false }
        let parts = s.split(separator: ":").map(String.init)
        if parts.first == "move", parts.count == 3, let r = Int(parts[1]), let i = Int(parts[2]) {
            let rows = AppSettings.commandBarRows
            guard rows.indices.contains(r), rows[r].indices.contains(i) else { return false }
            CommandBarModel.insert(rows[r][i], row: t.row, at: t.index, from: (r, i))
        } else if parts.first == "new", parts.count == 2 {
            CommandBarModel.insert(parts[1], row: t.row, at: t.index)
        }
        return true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) { dropLine = nil }
}

// MARK: - the palette

/// The floating panel with every item there is: drag one onto the bar; drag one from the bar
/// back here to take it away.
@MainActor
final class BarPalette: NSPanel, NSWindowDelegate {
    static var shared: BarPalette?
    weak var bar: CommandBarView?
    private let grid = PaletteGrid()
    private let root = FlippedView()
    private var backdrop: NSView?
    private var observer: Any?
    fileprivate var sized = false

    static func show(for bar: CommandBarView) {
        if let s = shared, s.bar !== bar { s.bar?.endEditing(closePalette: false) }
        let p = shared ?? BarPalette()
        shared = p
        p.bar = bar
        p.grid.rebuild()
        // the first time: every tile in sight, under the bar; then where and as big as the owner left it
        if !p.sized, let content = p.content {
            p.sized = true
            let width = 2 * PaletteContent.side + 8 * PaletteGrid.tile.width + 7 * PaletteGrid.gap
            let maxH = (bar.window?.screen?.visibleFrame.height ?? 900) * 0.6
            p.setContentSize(NSSize(width: width, height: min(content.fittingHeight(width: width), maxH)))
            if let w = bar.window {
                let onScreen = w.convertToScreen(bar.convert(bar.bounds, to: nil))
                let size = p.frame.size
                var o = NSPoint(x: onScreen.midX - size.width / 2, y: onScreen.minY - size.height - 12)
                if let vis = w.screen?.visibleFrame {
                    o.x = min(max(o.x, vis.minX + 8), vis.maxX - size.width - 8)
                    o.y = max(o.y, vis.minY + 8)
                }
                p.setFrameOrigin(o)
            }
        }
        p.orderFront(nil)
    }

    static func close() {
        shared?.orderOut(nil)
        shared = nil
    }

    private var content: PaletteContent? { root.subviews.compactMap { $0 as? PaletteContent }.first }

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
                   styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        // resized from any side or corner; the tiles flow to the width
        contentMinSize = NSSize(width: 200, height: 180)
        sized = setFrameUsingName("RFPCommandBarPalette")
        setFrameAutosaveName("RFPCommandBarPalette")
        title = String(localized: "Customize the command bar")
        isFloatingPanel = true
        hidesOnDeactivate = true
        isReleasedWhenClosed = false
        delegate = self
        let content = PaletteContent(grid: grid)
        content.onDone = { [weak self] in self?.bar?.endEditing() }
        content.onDefault = {
            AppSettings.commandBarRows = CommandBarModel.factoryRows
            AppSettings.commandBarRowHeight = 0
        }
        content.autoresizingMask = [.width, .height]
        root.addSubview(content)
        contentView = root
        content.frame = root.bounds
        applyMaterial()
        observer = NotificationCenter.default.addObserver(forName: .rfSettingsChanged, object: nil, queue: .main) { [weak self] n in
            let key = n.userInfo?["key"] as? String
            guard key == "material" || key == "theme" else { return }
            MainActor.assumeIsolated { self?.applyMaterial() }
        }
    }

    /// The same material as the app's windows (Settings › Appearance): Liquid Glass, translucent,
    /// or solid; the Black theme is always solid.
    private func applyMaterial() {
        backdrop?.removeFromSuperview()
        backdrop = nil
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
        isOpaque = material == .solid
        backgroundColor = material == .solid ? .windowBackgroundColor : .clear
        content?.solidFill = material == .solid
        if let view {
            view.frame = root.bounds
            view.autoresizingMask = [.width, .height]
            root.addSubview(view, positioned: .below, relativeTo: nil)
            backdrop = view
        }
        invalidateShadow()
    }

    func windowWillClose(_ notification: Notification) {
        let b = bar
        BarPalette.shared = nil
        b?.endEditing(closePalette: false)
    }
}

/// A small button of the palette's footer, as the bar's Search button: 22 points, 12-point
/// text; the main one in the accent colour, the other quiet.
@MainActor
private final class PaletteButton: HoverView {
    let title: String
    let primary: Bool
    var action: (() -> Void)?
    private var pressed = false { didSet { needsDisplay = true } }

    init(_ title: String, primary: Bool) {
        self.title = title
        self.primary = primary
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var width: CGFloat { Draw.textWidth(title, font: primary ? Metrics.textXsSemibold : Metrics.textXs) + 20 }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        if primary {
            p.accent.withAlphaComponent(pressed ? 0.75 : hovered ? 0.9 : 1).setFill()
            path.fill()
        } else {
            (pressed ? p.pressed : hovered ? p.hover : .clear).setFill()
            path.fill()
            p.border.setStroke()
            path.stroke()
        }
        Draw.text(title, in: bounds, font: primary ? Metrics.textXsSemibold : Metrics.textXs,
                  color: primary ? p.accentText : p.text, align: .center)
    }

    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
}

/// The palette's inside: the items, then a footer with the hint (small, centred) over Default and
/// Done (at the right). One margin all round.
@MainActor
private final class PaletteContent: FlippedView {
    let grid: PaletteGrid
    var onDone: (() -> Void)?
    var onDefault: (() -> Void)?
    var solidFill = true { didSet { needsDisplay = true } }
    private let note = NSTextField(wrappingLabelWithString: "")
    private let reset = PaletteButton(String(localized: "Default"), primary: false)
    private let done = PaletteButton(String(localized: "Done"), primary: true)
    private let scroll = NSScrollView()
    /// Under the see-through title bar.
    private let top: CGFloat = 28
    /// The one margin: at the sides, under the title, round the footer.
    static let side: CGFloat = 14
    static let small = NSFont(descriptor: Metrics.textXs.fontDescriptor, size: 10.5) ?? Metrics.textXs

    init(grid: PaletteGrid) {
        self.grid = grid
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        note.alignment = .center
        setNote()
        reset.action = { [weak self] in self?.onDefault?() }
        done.action = { [weak self] in self?.onDone?() }
        scroll.documentView = grid
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        [scroll, note, reset, done].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setNote() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineHeightMultiple = 1.15
        note.attributedStringValue = NSAttributedString(
            string: String(localized: "Drag items onto the bar, or move them along it. To take one away, click its × or drag it back here. Drag the bar's bottom edge to change its height."),
            attributes: [.font: Self.small, .foregroundColor: Palette.of(self).textTertiary, .paragraphStyle: style])
    }

    private func footer(width: CGFloat) -> CGFloat {
        note.preferredMaxLayoutWidth = width - 2 * Self.side
        return Self.side + note.intrinsicContentSize.height + 8 + 22 + Self.side
    }

    /// The height that shows every tile at `width`.
    func fittingHeight(width: CGFloat) -> CGFloat {
        top + grid.height(for: width - 2 * Self.side) + footer(width: width)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard solidFill else { return }
        Palette.of(self).contentBg.setFill()
        dirtyRect.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        setNote()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width, m = Self.side
        let fh = footer(width: w)
        let nh = note.intrinsicContentSize.height
        let by = bounds.height - m - 22
        done.frame = NSRect(x: w - m - max(done.width, 64), y: by, width: max(done.width, 64), height: 22)
        reset.frame = NSRect(x: done.frame.minX - 6 - reset.width, y: by, width: reset.width, height: 22)
        note.frame = NSRect(x: m, y: by - 8 - nh, width: w - 2 * m, height: nh)
        // the scroll view spans the window, the tiles keep the margin inside it
        scroll.frame = NSRect(x: 0, y: top, width: w, height: max(bounds.height - top - fh + m, 0))
        grid.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(grid.height(for: w - 2 * m), scroll.contentSize.height))
    }
}

/// The items as tiles (icon over its name): the organisers first, then the buttons. A tile
/// already on the bar is dimmed (dragging it moves it). Dropping a bar item here takes it away.
@MainActor
private final class PaletteGrid: FlippedView {
    private var tiles: [PaletteTile] = []
    private var heads: [NSTextField] = []
    /// The smallest tile; the tiles widen to fill the row, so they line up with the margin.
    static let tile = NSSize(width: 68, height: 50)
    static let gap: CGFloat = 4
    private var observer: Any?
    private static let organisers = [CommandBarModel.space, CommandBarModel.flex]

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([CommandBarModel.pasteboardType])
        observer = NotificationCenter.default.addObserver(forName: .rfSettingsChanged, object: nil, queue: .main) { [weak self] n in
            let key = n.userInfo?["key"] as? String
            guard key == "commandBarRows" else { return }
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func rebuild() {
        tiles.forEach { $0.removeFromSuperview() }
        heads.forEach { $0.removeFromSuperview() }
        heads = [String(localized: "Organizers"), String(localized: "Buttons")].map {
            let t = NSTextField(labelWithString: $0)
            t.font = NSFont(descriptor: Metrics.textXsSemibold.fontDescriptor, size: 11) ?? Metrics.textXsSemibold
            t.textColor = Palette.of(self).textSecondary
            addSubview(t)
            return t
        }
        tiles = (Self.organisers + CommandBarModel.all).map { PaletteTile(id: $0) }
        tiles.forEach(addSubview)
        refresh()
        needsLayout = true
    }

    private func refresh() {
        let used = Set(AppSettings.commandBarRows.joined())
        for t in tiles { t.used = CommandBarModel.isUnique(t.id) && used.contains(t.id) }
    }

    private func columns(_ room: CGFloat) -> Int { max(Int((room + Self.gap) / (Self.tile.width + Self.gap)), 1) }

    private static let head: CGFloat = 14 + 4
    private static let between: CGFloat = 10

    /// The height the tiles take in `room` (the width inside the margins).
    func height(for room: CGFloat) -> CGFloat {
        let cols = columns(room)
        func rows(_ n: Int) -> CGFloat {
            let r = CGFloat((n + cols - 1) / cols)
            return r * Self.tile.height + max(r - 1, 0) * Self.gap
        }
        return Self.head + rows(Self.organisers.count) + Self.between + Self.head + rows(max(tiles.count - Self.organisers.count, 0)) + 4
    }

    override func layout() {
        super.layout()
        let m = PaletteContent.side, gap = Self.gap, th = Self.tile.height
        let room = bounds.width - 2 * m
        let cols = columns(room)
        let tw = ((room - CGFloat(cols - 1) * gap) / CGFloat(cols)).rounded(.down)
        var y: CGFloat = 0
        var col = 0
        var section = -1
        let org = Set(Self.organisers)
        for t in tiles {
            let s = org.contains(t.id) ? 0 : 1
            if s != section {
                if col != 0 { y += th; col = 0 }
                if section >= 0 { y += Self.between }
                section = s
                heads[s].frame = NSRect(x: m, y: y, width: room, height: 14)
                y += Self.head
            } else if col == 0 {
                y += gap
            }
            t.frame = NSRect(x: m + CGFloat(col) * (tw + gap), y: y, width: tw, height: th)
            col += 1
            if col == cols { col = 0; y += th }
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        (sender.draggingPasteboard.string(forType: CommandBarModel.pasteboardType) ?? "").hasPrefix("move:") ? .move : []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let s = sender.draggingPasteboard.string(forType: CommandBarModel.pasteboardType), s.hasPrefix("move:") else { return false }
        let parts = s.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return false }
        CommandBarModel.remove(row: parts[0], index: parts[1])
        return true
    }
}

@MainActor
private final class PaletteTile: HoverView, NSDraggingSource {
    let id: String
    var used = false { didSet { needsDisplay = true } }
    private var press: NSPoint?

    init(id: String) {
        self.id = id
        super.init(frame: .zero)
        toolTip = CommandBarModel.title(id)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    // the palette is never the key window: the first press already drags
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        if hovered { Draw.roundedRect(bounds, radius: Metrics.radiusSmall, fill: p.hover) }
        // on the bar already: clearly faded, so it does not read as one to take
        let color = used ? p.textTertiary.withAlphaComponent(0.4) : p.text
        Draw.icon(CommandBarModel.icon(id), in: NSRect(x: 0, y: 7, width: bounds.width, height: 18), size: 15, color: color)
        // the whole name, on two lines when it needs them
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [.font: PaletteContent.small,
                                                    .foregroundColor: used ? p.textTertiary.withAlphaComponent(0.4) : p.textSecondary,
                                                    .paragraphStyle: style]
        NSAttributedString(string: CommandBarModel.title(id), attributes: attrs)
            .draw(with: NSRect(x: 4, y: 27, width: bounds.width - 8, height: 22), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override func mouseDown(with event: NSEvent) { press = convert(event.locationInWindow, from: nil) }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard hypot(pt.x - press.x, pt.y - press.y) > 3 else { return }
        self.press = nil
        let pi = NSPasteboardItem()
        pi.setString("new:\(id)", forType: CommandBarModel.pasteboardType)
        let item = NSDraggingItem(pasteboardWriter: pi)
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) { press = nil }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

