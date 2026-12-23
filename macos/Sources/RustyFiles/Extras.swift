import AppKit
import Darwin

// Krenaktron fork: the Extras menu and what it switches (name truncation, Finder tag colours).
// Kept in this one file so the fork's changes to upstream files stay a few lines each.

extension Notification.Name {
    /// A file's Finder tags were changed from this app: lists re-read their tag colours.
    static let rfTagsChanged = Notification.Name("rustyfiles.tagsChanged")
}

// MARK: Settings

/// How a name too long for its place is cut (Extras › Name Truncation).
enum NameTruncation: String, CaseIterable {
    /// "A very long na…", upstream's behaviour.
    case end
    /// "A very…ame.pdf", as Finder cuts.
    case middle
    /// "A very long n….pdf": the name is cut but its extension always shows, so a file's
    /// type can be read even in a narrow column.
    case keepExtension

    var title: String {
        switch self {
        case .end: String(localized: "At the End (Long file na…)")
        case .middle: String(localized: "In the Middle (Long fi…ame.pdf)")
        case .keepExtension: String(localized: "Keep the Extension (Long file n….pdf)")
        }
    }
}

extension AppSettings {
    /// Extras › Name Truncation. Defaults to keeping the extension, the owner's choice.
    static var nameTruncation: NameTruncation {
        get { UserDefaults.standard.string(forKey: "nameTruncation").flatMap(NameTruncation.init(rawValue:)) ?? .keepExtension }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "nameTruncation")
            NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": "nameTruncation"])
        }
    }

    /// Extras › Name Truncation › Keep at Least: the fewest characters of a name kept before the
    /// "…" ("R….pdf" with 1, the default), however narrow its place.
    static var nameMinKeep: Int {
        get { UserDefaults.standard.object(forKey: "nameMinKeep") as? Int ?? 1 }
        set {
            UserDefaults.standard.set(max(newValue, 0), forKey: "nameMinKeep")
            NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": "nameTruncation"])
        }
    }

    /// Extras › Show Tag Colors: Finder's coloured dots beside tagged names, in every view.
    static var showTagColors: Bool {
        get { UserDefaults.standard.object(forKey: "showTagColors") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "showTagColors")
            NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": "showTagColors"])
        }
    }
}

// MARK: The Extras menu

@MainActor
final class ExtrasMenu: NSObject, NSMenuItemValidation {
    static let shared = ExtrasMenu()

    static func make() -> NSMenu {
        let m = NSMenu(title: String(localized: "Extras"))
        let names = NSMenu(title: String(localized: "Name Truncation"))
        for mode in NameTruncation.allCases {
            let i = NSMenuItem(title: mode.title, action: #selector(pickTruncation(_:)), keyEquivalent: "")
            i.target = shared
            i.representedObject = mode.rawValue
            names.addItem(i)
        }
        names.addItem(.separator())
        let keep = NSMenu(title: String(localized: "Keep at Least"))
        for n in NameFit.minKeepChoices {
            let i = NSMenuItem(title: n == 1 ? String(localized: "1 character") : String(localized: "\(n) characters"), action: #selector(pickMinKeep(_:)), keyEquivalent: "")
            i.target = shared
            i.tag = n
            keep.addItem(i)
        }
        let keepItem = NSMenuItem(title: keep.title, action: nil, keyEquivalent: "")
        keepItem.submenu = keep
        names.addItem(keepItem)
        let namesItem = NSMenuItem(title: names.title, action: nil, keyEquivalent: "")
        namesItem.submenu = names
        m.addItem(namesItem)
        let tags = NSMenuItem(title: String(localized: "Show Tag Colors"), action: #selector(toggleTagColors(_:)), keyEquivalent: "")
        tags.target = shared
        m.addItem(tags)
        let awake = NSMenuItem(title: String(localized: "Keep Disks Awake"), action: #selector(toggleKeepAwake(_:)), keyEquivalent: "")
        awake.target = shared
        m.addItem(awake)
        // the instant search's reading service (NtfsDisks.swift)
        m.addItem(.separator())
        for (title, action) in [
            (String(localized: "System Access…"), #selector(openAccessSetup(_:))),
            (String(localized: "Install NTFS Reading Service…"), #selector(installNtfsService(_:))),
            (String(localized: "Read NTFS Disks Again"), #selector(rescanNtfs(_:))),
            (String(localized: "Show Operations Log"), #selector(showOpLog(_:))),
            (String(localized: "Remove NTFS Reading Service…"), #selector(removeNtfsService(_:))),
            (String(localized: "Uninstall RustFilesPlus…"), #selector(uninstallApp(_:))),
        ] {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = shared
            m.addItem(i)
        }
        return m
    }

    @objc func openAccessSetup(_ sender: NSMenuItem) { AccessSetup.shared.show() }
    @objc func uninstallApp(_ sender: NSMenuItem) { Uninstall.ask() }
    @objc func installNtfsService(_ sender: NSMenuItem) { NtfsDisks.shared.installService() }
    @objc func rescanNtfs(_ sender: NSMenuItem) { NtfsDisks.shared.rescan() }
    @objc func removeNtfsService(_ sender: NSMenuItem) { NtfsDisks.shared.removeService() }

    @objc func pickTruncation(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = NameTruncation(rawValue: raw) else { return }
        AppSettings.nameTruncation = mode
    }

    @objc func pickMinKeep(_ sender: NSMenuItem) { AppSettings.nameMinKeep = sender.tag }

    @objc func toggleTagColors(_ sender: NSMenuItem) {
        AppSettings.showTagColors.toggle()
    }

    /// Turns the reads on and off; with no disk chosen yet, Settings › General opens on them.
    /// Krenaktron fork: the file operations log, in Console.app (OpLog.swift).
    @objc func showOpLog(_ sender: Any?) { OpLog.show() }

    @objc func toggleKeepAwake(_ sender: NSMenuItem) {
        DiskKeepAwake.isOn.toggle()
        if DiskKeepAwake.isOn && DiskKeepAwake.chosen.isEmpty { DiskKeepAwake.openSettings() }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(pickTruncation(_:)) {
            item.state = (item.representedObject as? String) == AppSettings.nameTruncation.rawValue ? .on : .off
        } else if item.action == #selector(pickMinKeep(_:)) {
            item.state = item.tag == AppSettings.nameMinKeep ? .on : .off
        } else if item.action == #selector(toggleTagColors(_:)) {
            item.state = AppSettings.showTagColors ? .on : .off
        } else if item.action == #selector(toggleKeepAwake(_:)) {
            item.state = DiskKeepAwake.isOn ? .on : .off
        } else if item.action == #selector(rescanNtfs(_:)) || item.action == #selector(removeNtfsService(_:)) {
            return NtfsDisks.shared.serviceInstalled
        }
        return true
    }
}

// MARK: Name truncation

enum NameFit {
    /// The extension worth keeping in sight: short, letters and digits only ("pdf", "jpeg",
    /// "mp4"). "Project v2.0 final" has none, nor ".zshrc".
    static func keptExtension(_ name: String) -> String? {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        guard !ext.isEmpty, ext.count <= 8, !stem.isEmpty, ext.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return ext
    }

    static let minKeepChoices = [0, 1, 2, 3, 4, 5, 6, 8, 10]

    /// `name` itself when `fits` takes it, else the longest cut of it by `mode` that fits.
    static func fitted(_ name: String, mode: NameTruncation, fits: (String) -> Bool) -> String {
        guard !fits(name) else { return name }
        // Krenaktron fork: never fewer than Keep at Least characters before the "…"
        let minKeep = max(UserDefaults.standard.object(forKey: "nameMinKeep") as? Int ?? 1, 0)
        /// The cut keeping the most characters (k of n, binary search) that still fits.
        func longest(_ n: Int, _ make: (Int) -> String) -> String {
            var lo = min(minKeep, max(n - 1, 0)), hi = max(n - 1, 0)
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if fits(make(mid)) { lo = mid } else { hi = mid - 1 }
            }
            return make(lo)
        }
        let chars = Array(name)
        switch mode {
        case .end:
            return longest(chars.count) { trimmed(chars.prefix($0)) + "…" }
        case .middle:
            return longest(chars.count) { k in trimmed(chars.prefix((k + 1) / 2)) + "…" + String(chars.suffix(k / 2)) }
        case .keepExtension:
            guard let ext = keptExtension(name) else { return fitted(name, mode: .end, fits: fits) }
            let stem = Array((name as NSString).deletingPathExtension)
            return longest(stem.count) { trimmed(stem.prefix($0)) + "…." + ext }
        }
    }

    private static func trimmed(_ s: ArraySlice<Character>) -> String {
        var t = s
        while let last = t.last, last == " " { t = t.dropLast() }
        return String(t)
    }

    /// For one line `width` wide.
    static func line(_ name: String, width: CGFloat, font: NSFont, mode: NameTruncation) -> String {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        return fitted(name, mode: mode) { ceil(($0 as NSString).size(withAttributes: attrs).width) <= width }
    }

    /// For `maxLines` word-wrapped lines `width` wide (the grid's names).
    static func lines(_ name: String, width: CGFloat, maxLines: Int, font: NSFont, mode: NameTruncation) -> String {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: p]
        let lineH = ceil(font.ascender - font.descender + font.leading)
        let limit = lineH * CGFloat(maxLines) + 1
        let box = NSSize(width: width, height: .greatestFiniteMagnitude)
        return fitted(name, mode: mode) {
            ($0 as NSString).boundingRect(with: box, options: [.usesLineFragmentOrigin], attributes: attrs).height <= limit
        }
    }
}

/// A name label that cuts by Extras › Name Truncation. Only drawing changes: the field keeps the
/// whole name, so renaming edits the real name.
final class NameField: NSTextField {
    override class var cellClass: AnyClass? {
        get { NameFieldCell.self }
        set {}
    }
}

final class NameFieldCell: NSTextFieldCell {
    // No stored instance properties here, on purpose: AppKit copies cells byte for byte
    // (NSCopyObject), so a Swift String or object kept in the cell is released twice and the
    // app crashes (seen 2026-12-12). The cut text is drawn by a new plain cell instead.

    /// Cut names already measured, shared by every name label (drawn on the main thread only).
    private static var cuts: [String: String] = [:]

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let mode = AppSettings.nameTruncation
        let lines = (controlView as? NSTextField)?.maximumNumberOfLines ?? 1
        guard mode != .end, lines >= 0, (controlView as? NSControl)?.currentEditor() == nil else {
            return super.drawInterior(withFrame: cellFrame, in: controlView)
        }
        let name = stringValue
        let oneLine = lines == 1 || !wraps
        if oneLine && mode == .middle {
            // AppKit cuts one line in the middle itself
            let c = plainCell(name, lineBreak: .byTruncatingMiddle)
            c.wraps = false
            return c.drawInterior(withFrame: cellFrame, in: controlView)
        }
        let font = self.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        // the cell keeps a 2 px line fragment padding on each side
        let width = max(drawingRect(forBounds: cellFrame).width - 4, 1)
        let key = "\(mode.rawValue)|\(oneLine ? 1 : lines)|\(width)|\(font.fontName)|\(font.pointSize)|\(name)"
        let shown: String
        if let known = Self.cuts[key] {
            shown = known
        } else {
            if oneLine {
                // a cell's own size is held to the width it is given, so one line is measured
                // by the text's width instead
                shown = NameFit.line(name, width: width, font: font, mode: mode)
            } else {
                // several lines are measured by a cell laid out like the one that draws, so
                // AppKit never cuts the text a second time (an own measure was a little short:
                // "Uba….jp…")
                let probe = plainCell(name, lineBreak: .byWordWrapping)
                probe.truncatesLastVisibleLine = false
                let tall = NSRect(x: 0, y: 0, width: cellFrame.width, height: 10_000)
                let maxH = CGFloat(max(lines, 1)) * ceil(NSLayoutManager().defaultLineHeight(for: font)) + 1
                shown = NameFit.fitted(name, mode: mode) { candidate in
                    probe.stringValue = candidate
                    return probe.cellSize(forBounds: tall).height <= maxH
                }
            }
            // a few screens of names; emptied rather than grown without end
            if Self.cuts.count > 4000 { Self.cuts.removeAll(keepingCapacity: true) }
            Self.cuts[key] = shown
        }
        guard shown != name else { return super.drawInterior(withFrame: cellFrame, in: controlView) }
        let c = plainCell(shown, lineBreak: oneLine ? .byTruncatingTail : .byWordWrapping)
        if oneLine { c.wraps = false }
        c.drawInterior(withFrame: cellFrame, in: controlView)
    }

    /// A plain cell that looks like this one, showing `text`.
    private func plainCell(_ text: String, lineBreak: NSLineBreakMode) -> NSTextFieldCell {
        let c = NSTextFieldCell(textCell: text)
        c.font = font
        c.textColor = textColor
        c.alignment = alignment
        c.wraps = wraps
        c.isScrollable = false
        c.lineBreakMode = lineBreak
        c.truncatesLastVisibleLine = truncatesLastVisibleLine
        c.backgroundStyle = backgroundStyle
        c.isBezeled = false
        c.drawsBackground = false
        c.controlSize = controlSize
        c.baseWritingDirection = baseWritingDirection
        return c
    }
}

// MARK: Tag colours

enum TagColors {
    private static let attribute = "com.apple.metadata:_kMDItemUserTags"

    /// The colour of each tag name this Mac knows (Finder's list, or the user's own in Settings).
    @MainActor static func knownColors() -> [String: Int] {
        Dictionary(TagStore.all.map { ($0.name, $0.color) }, uniquingKeysWith: { first, _ in first })
    }

    /// Finder's colour indexes (1 gray … 7 orange) of the file's tags, in their order; tags
    /// without a colour are left out. Finder keeps each tag as "Name\nIndex" in an extended
    /// attribute; a tag written without its index takes the colour its name has on this Mac.
    nonisolated static func read(_ path: String, known: [String: Int]) -> [Int] {
        let size = getxattr(path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var data = Data(count: size)
        let got = data.withUnsafeMutableBytes { getxattr(path, attribute, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return got > 0 ? colors(of: data.prefix(got), known: known) : []
    }

    /// The tags kept in the attribute, each as "Name\nIndex".
    nonisolated private static func entries(_ data: Data) -> [String] {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String] ?? []
    }

    /// The tags of the file at `path`, each with its colour (0: none, or not said).
    nonisolated static func tags(_ path: String) -> [(String, Int)] {
        let size = getxattr(path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var data = Data(count: size)
        let got = data.withUnsafeMutableBytes { getxattr(path, attribute, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return got <= 0 ? [] : entries(data.prefix(got)).compactMap { e in
            let parts = e.split(separator: "\n", omittingEmptySubsequences: false)
            guard let name = parts.first, !name.isEmpty else { return nil }
            return (String(name), parts.count > 1 ? Int(parts[1]).flatMap { (1...7).contains($0) ? $0 : nil } ?? 0 : 0)
        }
    }

    nonisolated static func names(of data: Data) -> [String] {
        entries(data).map { String($0.split(separator: "\n", omittingEmptySubsequences: false).first ?? "") }.filter { !$0.isEmpty }
    }

    nonisolated static func colors(of data: Data, known: [String: Int]) -> [Int] {
        entries(data).compactMap { entry in
            let parts = entry.split(separator: "\n", omittingEmptySubsequences: false)
            let name = String(parts.first ?? "")
            // a tag set by name (setResourceValue(.tagNamesKey), the Tags panel, other apps) is
            // stored as "Name\n0": like Finder, it takes the colour its name has on this Mac
            // (2026-12-13: four tags showed one dot, the other three stored with 0)
            let stored = parts.count > 1 ? Int(parts[parts.count - 1]) : nil
            let index = stored.flatMap { (1...7).contains($0) ? $0 : nil } ?? known[name]
            return index.flatMap { (1...7).contains($0) ? $0 : nil }
        }
    }

    /// Every tagged name in `dir`: its tag colours.
    nonisolated static func folder(_ dir: URL, known: [String: Int]) -> [String: [Int]] {
        // on a computer with RustFilesPlus Server: all at once, instead of listing the folder again and one question per item,
        // which kept the share busy for seconds while the next folder waited (2026-12-20)
        if let tagged = folderTags(path: dir.path) {
            return Dictionary(tagged.map { ($0.item, colors(of: $0.data, known: known)) }, uniquingKeysWith: { a, _ in a }).filter { !$0.value.isEmpty }
        }
        return folderHere(dir, known: known)
    }

    /// The same, asked of macOS item by item.
    nonisolated static func folderHere(_ dir: URL, known: [String: Int]) -> [String: [Int]] {
        var out: [String: [Int]] = [:]
        for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            let c = read(dir.appendingPathComponent(n).path, known: known)
            if !c.isEmpty { out[n] = c }
        }
        return out
    }

    /// Overlapping dots, as Finder draws them: at most three, each ringed in the background so
    /// the one under it stays readable.
    static let maxDots = 3

    static func width(_ count: Int, diameter: CGFloat) -> CGFloat {
        count == 0 ? 0 : diameter + CGFloat(min(count, maxDots) - 1) * diameter * 0.55
    }

    @MainActor static func draw(_ colors: [Int], x: CGFloat, midY: CGFloat, diameter: CGFloat, ring: NSColor) {
        let shown = Array(colors.prefix(maxDots))
        for (i, index) in shown.enumerated().reversed() {
            guard let color = TagStore.color(index) else { continue }
            let r = NSRect(x: x + CGFloat(i) * diameter * 0.55, y: midY - diameter / 2, width: diameter, height: diameter)
            let ringPath = NSBezierPath(ovalIn: r.insetBy(dx: -1, dy: -1))
            ring.setFill()
            ringPath.fill()
            color.setFill()
            NSBezierPath(ovalIn: r).fill()
        }
    }
}

/// Tag dots as a view, for places where they sit above other views (a tile's picture).
final class TagDotsView: NSView {
    var colors: [Int] = [] {
        didSet {
            guard colors != oldValue else { return }
            isHidden = colors.isEmpty
            needsDisplay = true
        }
    }
    var diameter: CGFloat = 10

    var fittingWidth: CGFloat { TagColors.width(colors.count, diameter: diameter) + 2 }

    override func draw(_ dirtyRect: NSRect) {
        TagColors.draw(colors, x: 1, midY: bounds.midY, diameter: diameter, ring: Palette.of(self).contentBg)
    }

    // the dots never take a click: the row or tile under them does
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Krenaktron fork: icons that never take a drop

/// An item's picture in the lists. A plain NSImageView signs itself up for dropped pictures and
/// file promises, so a drag that passed over a folder's icon went to the icon (which takes
/// nothing) instead of the list, and dropping a folder on another folder did nothing. This one
/// never signs up: the drop goes to the list under it.
final class ListIconView: NSImageView {
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        unregisterDraggedTypes()
    }
}
