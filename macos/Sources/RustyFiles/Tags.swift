import AppKit

/// Tags (settings_view.rs `tags`): Finder's own tags, which every Mac app shares. rustyfiles
/// keeps the list it offers (names and colours), finds tagged files with Spotlight, and renames
/// or deletes a tag on every file that has it.
@MainActor
enum TagStore {
    struct Tag: Codable, Equatable {
        var name: String
        /// Finder's colour index: 0 none, 1 gray, 2 green, 3 purple, 4 blue, 5 yellow, 6 red, 7 orange.
        var color: Int
    }

    private static let key = "tagList"

    /// The tags offered in menus, the sidebar and Home: the user's own list, or Finder's
    /// coloured tags as this Mac names them.
    static var all: [Tag] {
        get {
            if let data = UserDefaults.standard.data(forKey: key), let list = try? JSONDecoder().decode([Tag].self, from: data) { return withUsed(list, own: true) }
            let names = NSWorkspace.shared.fileLabels
            return withUsed(names.indices.dropFirst().map { Tag(name: names[$0], color: $0) }, own: false)
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: key) }
            NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": "tagList"])
        }
    }

    // MARK: Krenaktron fork: the tags the files have (owner's report, 2026-12-23: his were "Verde" and "Azul", the app offered
    // "Green" and "Blue", which no file had)

    /// The tags found on this Mac's files, each with its colour.
    private static var used: [Tag] = []
    private static var lookedAt = Date.distantPast

    /// The list with the tags in use: macOS' own names give way to the one the files have in that colour; the others come after.
    static func withUsed(_ list: [Tag], own: Bool) -> [Tag] { merge(list, used, own: own) }

    nonisolated static func merge(_ list: [Tag], _ used: [Tag], own: Bool) -> [Tag] {
        var out = list
        let names = Set(used.map(\.name))
        if !own {
            for i in out.indices where !names.contains(out[i].name) {
                if let t = used.first(where: { u in u.color == out[i].color && !out.contains { $0.name == u.name } }) { out[i] = t }
            }
        }
        return out + used.filter { u in !out.contains { $0.name == u.name } }
    }

    /// Asks Spotlight which tags the files have, off the main thread; at most once a minute.
    static func lookForUsed(now: Bool = false) {
        guard now || Date().timeIntervalSince(lookedAt) > 60 else { return }
        lookedAt = Date()
        DispatchQueue.global(qos: .utility).async {
            let found = usedNow()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard found != used else { return }
                    used = found
                    NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": "tagList"])
                }
            }
        }
    }

    /// The most used first. A colour the files disagree on is the one most of them have.
    nonisolated private static func usedNow() -> [Tag] {
        var count: [String: Int] = [:], colours: [String: [Int: Int]] = [:]
        for path in find("kMDItemUserTags == \"*\"").prefix(20_000) {
            for (name, c) in TagColors.tags(path) {
                count[name, default: 0] += 1
                if c > 0 { colours[name, default: [:]][c, default: 0] += 1 }
            }
        }
        return count.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { Tag(name: $0.key, color: colours[$0.key]?.max { $0.value < $1.value }?.key ?? colour(named: $0.key)) }
    }

    /// A tag kept without its colour whose name is a colour's in some language ("Azul", "Bleu"): macOS made it as one of its own.
    nonisolated static func colour(named name: String) -> Int { byName[name.lowercased()] ?? 0 }

    nonisolated private static let byName: [String: Int] = {
        var out: [String: Int] = [:]
        for (i, english) in ["Gray", "Green", "Purple", "Blue", "Yellow", "Red", "Orange"].enumerated() {
            out[english.lowercased()] = i + 1
            for language in Bundle.main.localizations {
                guard let b = Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) else { continue }
                let word = b.localizedString(forKey: english, value: english, table: nil).lowercased()
                if out[word] == nil { out[word] = i + 1 }
            }
        }
        return out
    }()

    static func startLooking() {
        lookForUsed(now: true)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { lookForUsed() } }
        // (Spotlight takes a moment to know of a tag just put)
        NotificationCenter.default.addObserver(forName: .rfTagsChanged, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { lookForUsed(now: true) } }
        }
    }

    static func color(_ index: Int) -> NSColor? {
        let colors = NSWorkspace.shared.fileLabelColors
        return index > 0 && index < colors.count ? colors[index] : nil
    }

    static func color(of name: String) -> NSColor? { all.first { $0.name == name }.flatMap { color($0.color) } }

    static let colorNames: [String] = [
        String(localized: "No colour"), String(localized: "Gray"), String(localized: "Green"), String(localized: "Purple"),
        String(localized: "Blue"), String(localized: "Yellow"), String(localized: "Red"), String(localized: "Orange"),
    ]

    /// The files that carry `name`, from Spotlight (only what it indexes).
    nonisolated static func files(tagged name: String) -> [String] {
        let safe = name.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\\", with: "")
        return find("kMDItemUserTags == \"\(safe)\"")
    }

    nonisolated private static func find(_ query: String) -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = [query]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// Gives `new` in place of `old` (nil: takes it away) on every file that has `old`.
    nonisolated static func retag(_ old: String, to new: String?) {
        for path in files(tagged: old) {
            var u = URL(fileURLWithPath: path)
            var tags = (try? u.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
            tags.removeAll { $0 == old }
            if let new, !tags.contains(new) { tags.append(new) }
            try? (u as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
            u.removeAllCachedResourceValues()
        }
    }

    static func rename(_ i: Int) {
        var list = all
        guard list.indices.contains(i) else { return }
        let old = list[i].name
        guard let name = TagPrompt.ask(String(localized: "Rename the tag “\(old)”"), initial: old), name != old else { return }
        list[i].name = name
        all = list
        DispatchQueue.global(qos: .userInitiated).async { retag(old, to: name) }
    }

    static func recolor(_ i: Int) {
        var list = all
        guard list.indices.contains(i) else { return }
        let menu = NSMenu()
        for (c, title) in colorNames.enumerated() {
            let item = ClosureMenuItem(title: title) {
                list[i].color = c
                all = list
            }
            item.state = list[i].color == c ? .on : .off
            if let col = color(c) { item.image = TagStore.dot(col) }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    static func delete(_ i: Int) {
        var list = all
        guard list.indices.contains(i) else { return }
        let name = list[i].name
        let alert = NSAlert()
        alert.messageText = String(localized: "Delete the tag “\(name)”?")
        alert.informativeText = String(localized: "The tag is taken off every item. The files are not deleted.")
        alert.addButton(withTitle: String(localized: "Delete"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        list.remove(at: i)
        all = list
        DispatchQueue.global(qos: .userInitiated).async { retag(name, to: nil) }
    }

    static func add() {
        guard let name = TagPrompt.ask(String(localized: "New tag"), initial: ""), !all.contains(where: { $0.name == name }) else { return }
        all = all + [Tag(name: name, color: 0)]
    }

    static func dot(_ color: NSColor?) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in
            if let color {
                color.setFill()
                NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
            } else {
                NSColor.secondaryLabelColor.setStroke()
                NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5)).stroke()
            }
            return true
        }
    }

    /// The address of a tag's results page.
    static func url(_ name: String) -> URL {
        URL(string: "rustyfiles:tag/" + (name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name))!
    }

    /// The tag a results page shows, if `url` is one.
    nonisolated static func name(of url: URL) -> String? {
        guard url.scheme == "rustyfiles" else { return nil }
        let spec = url.absoluteString.dropFirst("rustyfiles:".count)
        guard spec.hasPrefix("tag/") else { return nil }
        return String(spec.dropFirst(4)).removingPercentEncoding
    }
}

@MainActor
enum TagPrompt {
    static func ask(_ title: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}

extension SettingsContent {
    static func tagRows() -> [SettingsRow] {
        let tags = TagStore.all
        return [
            .table(
                title: String(localized: "Tags"),
                detail: String(localized: "Finder’s tags, shared with every app on this Mac. Renaming or deleting a tag changes it on every file that has it."),
                icon: "tag",
                entries: tags.map { ($0.name, nil, TagStore.color($0.color)) },
                empty: String(localized: "No tags"),
                rowActions: [
                    (String(localized: "Rename…"), { TagStore.rename($0) }),
                    (String(localized: "Colour"), { TagStore.recolor($0) }),
                    (String(localized: "Delete"), { TagStore.delete($0) }),
                ],
                buttons: [(String(localized: "New tag…"), { TagStore.add() })]),
        ]
    }
}


/// A search for tags: "tag:red", "tag:red AND work", "tag:red OR blue NOT done", read left to
/// right as on Windows (tags.rs parse_query / eval_query); "etiket:" and "ve / veya / değil" too.
enum TagQuery {
    enum Join: Equatable { case and, or, not }

    /// The expression after "tag:", or nil when the search is not one for tags.
    static func expression(_ query: String) -> String? {
        let q = query.trimmingCharacters(in: .whitespaces)
        for prefix in ["tag:", "etiket:"] where q.lowercased().hasPrefix(prefix) {
            let rest = String(q.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? nil : rest
        }
        return nil
    }

    static func parse(_ text: String) -> [(Join, String)] {
        var out: [(Join, String)] = []
        var join = Join.or
        var name = ""
        func flush() {
            if !name.isEmpty { out.append((join, name)); name = "" }
        }
        for word in text.split(whereSeparator: \.isWhitespace).map(String.init) {
            switch word.lowercased() {
            case "and", "ve", "&", "&&": flush(); join = .and
            case "or", "veya", "|", "||": flush(); join = .or
            case "not", "değil", "degil", "!": flush(); join = .not
            default: name += (name.isEmpty ? "" : " ") + word
            }
        }
        flush()
        return out
    }

    static func eval(_ terms: [(Join, String)], with: (String) -> Set<String>, all: () -> Set<String>) -> Set<String> {
        var set = Set<String>()
        for (i, (join, name)) in terms.enumerated() {
            let tagged = with(name)
            switch join {
            case .or: set.formUnion(tagged)
            case .and: set.formIntersection(tagged)
            case .not:
                if i == 0 { set = all() }
                set.subtract(tagged)
            }
        }
        return set
    }

    /// The paths under `root` that the expression asks for; a tag is named as in `known`,
    /// whatever its letter case.
    nonisolated static func run(_ expr: String, under root: String, known: [String]) -> [String] {
        let inside = root == "/" ? "/" : root + "/"
        func tagged(_ name: String) -> Set<String> {
            let real = known.first { $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } ?? name
            return Set(TagStore.files(tagged: real).filter { $0.hasPrefix(inside) })
        }
        let result = eval(parse(expr), with: tagged, all: { known.reduce(into: Set<String>()) { $0.formUnion(tagged($1)) } })
        return result.sorted()
    }
}

// MARK: - Krenaktron fork: the Tags button's panel

/// Every tag with its colour as a switch: several can be given at once and the panel stays
/// open. On when every selected item has the tag, a dash when only some have it.
@MainActor
final class TagsFlyout: NSViewController {
    private let urls: [URL]
    private var boxes: [NSButton] = []

    init(urls: [URL]) {
        self.urls = urls
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static func show(from button: NSView, urls: [URL]) {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = TagsFlyout(urls: urls)
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func current() -> [Set<String>] {
        urls.map { Set((try? $0.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []) }
    }

    override func loadView() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        let title = NSTextField(labelWithString: urls.count == 1 ? urls[0].lastPathComponent : String(localized: "\(urls.count) items"))
        title.font = Metrics.textSmMedium
        title.lineBreakMode = .byTruncatingMiddle
        title.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
        stack.addArrangedSubview(title)
        let have = current()
        for tag in TagStore.all {
            let box = NSButton(checkboxWithTitle: tag.name, target: self, action: #selector(toggled(_:)))
            box.allowsMixedState = true
            // the colour as a dot inside the title, so the check box itself stays
            let dot = NSTextAttachment()
            dot.image = TagStore.dot(TagStore.color(tag.color))
            dot.bounds = NSRect(x: 0, y: -1, width: 12, height: 12)
            let title = NSMutableAttributedString(attachment: dot)
            title.append(NSAttributedString(string: "  " + tag.name, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]))
            box.attributedTitle = title
            let n = have.filter { $0.contains(tag.name) }.count
            box.state = n == 0 ? .off : (n == have.count ? .on : .mixed)
            box.identifier = NSUserInterfaceItemIdentifier(tag.name)
            boxes.append(box)
            stack.addArrangedSubview(box)
        }
        let edit = NSButton(title: String(localized: "Edit tags…"), target: self, action: #selector(editTags))
        edit.bezelStyle = .inline
        stack.addArrangedSubview(edit)
        stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        view = stack
    }

    @objc private func toggled(_ box: NSButton) {
        guard let name = box.identifier?.rawValue else { return }
        // a click on a dash (some have it) gives it to all
        if box.state == .mixed { box.state = .on }
        let on = box.state == .on
        for u in urls {
            var tags = (try? u.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
            tags.removeAll { $0 == name }
            if on { tags.append(name) }
            try? (u as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
        }
        NotificationCenter.default.post(name: .rfTagsChanged, object: nil)
    }

    @objc private func editTags() { AppDelegate.shared.frontController?.openSettings(page: .tags) }
}
