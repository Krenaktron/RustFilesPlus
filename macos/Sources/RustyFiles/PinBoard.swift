import AppKit

// Krenaktron fork: the sidebar's Pinned zone as a board. It holds folders AND files, sections
// with a title and a colour of the app's own ("Trabalhos", "Viagem"…), and spacers between them.
// A pin can carry a name of its own, shown only in the sidebar: the file or folder is never
// renamed. Everything is kept in the app's defaults ("pinBoard"), so Settings › Export takes it.

struct PinEntry: Codable, Equatable {
    enum Kind: String, Codable { case pin, section, spacer }
    var id = UUID().uuidString
    var kind: Kind
    /// A pin's file or folder.
    var path: String? = nil
    /// A pin's own name in the sidebar, or a section's title.
    var name: String? = nil
    /// A colour of PinColors (a section's colours its pins too).
    var color: String? = nil
    /// A section folded: its pins hidden.
    var folded: Bool? = nil
}

/// The app's own colours for sections and pins (not the system's tag colours): muted, readable
/// on the light and the dark themes.
@MainActor
enum PinColors {
    static let all: [(id: String, name: String, hex: UInt32)] = [
        ("red", String(localized: "Red"), 0xC8574F),
        ("orange", String(localized: "Orange"), 0xCF8640),
        ("yellow", String(localized: "Yellow"), 0xC4A840),
        ("green", String(localized: "Green"), 0x6C9C58),
        ("teal", String(localized: "Teal"), 0x4A9690),
        ("blue", String(localized: "Blue"), 0x5A80AA),
        ("plum", String(localized: "Plum"), 0x956A9C),
        ("rose", String(localized: "Rose"), 0xBF6B88),
        ("sand", String(localized: "Sand"), 0xA89070),
        ("gray", String(localized: "Gray"), 0x8A8A8A),
    ]

    static func color(_ id: String?) -> NSColor? {
        guard let id, let c = all.first(where: { $0.id == id }) else { return nil }
        return NSColor(srgbRed: CGFloat((c.hex >> 16) & 0xFF) / 255, green: CGFloat((c.hex >> 8) & 0xFF) / 255, blue: CGFloat(c.hex & 0xFF) / 255, alpha: 1)
    }

    /// A round swatch for the colour menus.
    static func swatch(_ id: String?) -> NSImage {
        let img = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            let dot = NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5))
            if let c = color(id) {
                c.setFill()
                dot.fill()
            } else {
                NSColor.secondaryLabelColor.setStroke()
                dot.lineWidth = 1
                dot.stroke()
            }
            return true
        }
        return img
    }

    /// The Colour submenu: none, then each colour.
    static func menu(_ b: MenuBuilder, current: String?, set: @escaping (String?) -> Void) {
        b.sub(String(localized: "Color"), "palette") { m in
            let none = m.add(String(localized: "No color"), checked: current == nil) { set(nil) }
            none.image = swatch(nil)
            for c in all {
                let i = m.add(c.name, checked: current == c.id) { set(c.id) }
                i.image = swatch(c.id)
            }
        }
    }
}

@MainActor
enum PinBoard {
    private static let key = "pinBoard"

    /// The board; the first time, from the plain list of pinned folders it replaces.
    static func load() -> [PinEntry] {
        if let json = UserDefaults.standard.string(forKey: key), let data = json.data(using: .utf8),
            let entries = try? JSONDecoder().decode([PinEntry].self, from: data)
        {
            return entries
        }
        return Pins.legacy().map { PinEntry(kind: .pin, path: $0.path) }
    }

    static func save(_ entries: [PinEntry]) {
        guard let data = try? JSONEncoder().encode(entries), let json = String(data: data, encoding: .utf8) else { return }
        UserDefaults.standard.set(json, forKey: key)
        // the plain list stays up to date for whatever still reads it
        UserDefaults.standard.set(entries.compactMap { $0.kind == .pin ? $0.path : nil }, forKey: "pinned")
        NotificationCenter.default.post(name: .rfPinsChanged, object: nil)
    }

    static func update(_ change: (inout [PinEntry]) -> Void) {
        var e = load()
        change(&e)
        save(e)
    }

    static func entry(_ id: String) -> PinEntry? { load().first { $0.id == id } }

    static func edit(_ id: String, _ change: @escaping (inout PinEntry) -> Void) {
        update { e in
            if let i = e.firstIndex(where: { $0.id == id }) { change(&e[i]) }
        }
    }

    static func remove(_ id: String) { update { $0.removeAll { $0.id == id } } }

    /// Files and folders pinned: at the end, or at the end of a section.
    static func add(_ urls: [URL], toSection section: String? = nil) {
        update { e in
            let have = Set(e.compactMap { $0.path.map { URL(fileURLWithPath: $0).standardizedFileURL.path } })
            let new = urls.map(\.standardizedFileURL).filter { !have.contains($0.path) }.map { PinEntry(kind: .pin, path: $0.path) }
            guard !new.isEmpty else { return }
            if let section, let s = e.firstIndex(where: { $0.id == section }) {
                let end = e[(s + 1)...].firstIndex { $0.kind == .section } ?? e.count
                e.insert(contentsOf: new, at: end)
            } else {
                e += new
            }
        }
    }

    static func newSection(after id: String? = nil) {
        guard let title = ask(String(localized: "New section"), String(localized: "The section's title, e.g. Work or Trip."), value: "") else { return }
        update { e in
            let s = PinEntry(kind: .section, name: title)
            if let id, let i = e.firstIndex(where: { $0.id == id }) {
                // after the whole section it is in
                let end = e[(i + 1)...].firstIndex { $0.kind == .section } ?? e.count
                e.insert(s, at: e[i].kind == .section ? end : i + 1)
            } else {
                e.append(s)
            }
        }
    }

    static func addSpacer(after id: String? = nil) {
        update { e in
            let s = PinEntry(kind: .spacer)
            if let id, let i = e.firstIndex(where: { $0.id == id }) { e.insert(s, at: i + 1) } else { e.append(s) }
        }
    }

    /// A section's title, or a pin's name in the sidebar only (empty: back to its real name).
    static func rename(_ id: String) {
        guard let entry = entry(id) else { return }
        let real = entry.path.map { FileManager.default.displayName(atPath: $0) } ?? ""
        let isPin = entry.kind == .pin
        guard let value = ask(
            isPin ? String(localized: "Name in the sidebar") : String(localized: "Section title"),
            isPin ? String(localized: "Only the sidebar shows it: “\(real)” keeps its name. Empty: its own name again.") : "",
            value: entry.name ?? (isPin ? real : ""))
        else { return }
        edit(id) { $0.name = value.isEmpty || value == real ? nil : value }
    }

    /// Drag in the sidebar: `from` takes the place of `onto`. A section moves with its pins.
    static func move(_ from: String, onto: String) {
        update { e in
            guard let a = e.firstIndex(where: { $0.id == from }), let b = e.firstIndex(where: { $0.id == onto }), a != b else { return }
            if e[a].kind == .section {
                let blockEnd = e[(a + 1)...].firstIndex { $0.kind == .section } ?? e.count
                guard !(a..<blockEnd).contains(b) else { return }
                let block = Array(e[a..<blockEnd])
                e.removeSubrange(a..<blockEnd)
                // into the place of the target's section (before it going up, after it going down)
                let t = e.firstIndex { $0.id == onto }!
                let head = e[...t].lastIndex { $0.kind == .section }
                let at: Int
                if b < a {
                    at = head ?? 0
                } else {
                    at = e[(t + 1)...].firstIndex { $0.kind == .section } ?? e.count
                }
                e.insert(contentsOf: block, at: at)
            } else {
                e.insert(e.remove(at: a), at: b)
            }
        }
    }

    static func toggleFold(_ id: String) { edit(id) { $0.folded = !($0.folded ?? false) } }

    private static func ask(_ title: String, _ info: String, value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespaces)
    }

    /// The pinned files and folders, in order (Home's quick access, "is it pinned?").
    static var urls: [URL] { load().compactMap { $0.kind == .pin ? $0.path.map { URL(fileURLWithPath: $0) } : nil } }

    /// A file or folder chosen in a panel, pinned.
    static func choose(toSection section: String? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Pin")
        guard panel.runModal() == .OK else { return }
        add(panel.urls, toSection: section)
    }
}
