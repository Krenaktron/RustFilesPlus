import AppKit

/// Krenaktron fork: a Markdown file in the preview pane, formatted (headings, emphasis, lists,
/// quotes, code, tables, links) instead of showing its marks. Read with macOS's own Markdown
/// parser (Foundation, full syntax), which gives each piece of text the block it belongs to but
/// no look and no line breaks between blocks: both are put in here.
enum Markdown {
    static let baseSize: CGFloat = 13

    nonisolated static func render(_ source: String) -> NSAttributedString? {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: true, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: source, options: options) else { return nil }
        let out = NSMutableAttributedString()
        var lastBlock: Int?
        var lastRow: Int?
        var lastStyle = NSParagraphStyle()
        var seenItems = Set<Int>()
        let columns = columnStops(parsed)

        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            let parts = run.presentationIntent?.components ?? []
            let block = parts.first?.identity
            let table = parts.first(where: { if case .table = $0.kind { return true }; return false })?.identity
            let style = paragraphStyle(parts, stops: table.flatMap { columns[$0] } ?? [])

            if block != lastBlock {
                // a new cell of the same table row: a tab; any other new block: a new line
                let row = parts.first(where: { if case .tableRow = $0.kind { return true }; if case .tableHeaderRow = $0.kind { return true }; return false })?.identity
                if out.length > 0 {
                    let sameRow = row != nil && row == lastRow
                    out.append(NSAttributedString(string: sameRow ? "\t" : "\n", attributes: [.paragraphStyle: lastStyle, .font: font(size: baseSize)]))
                }
                lastRow = row
                // a list item's first text gets its bullet or number
                if let item = parts.first(where: { if case .listItem = $0.kind { return true }; return false }), !seenItems.contains(item.identity) {
                    seenItems.insert(item.identity)
                    out.append(NSAttributedString(string: marker(parts, item: item) + "\t", attributes: [
                        .font: font(size: baseSize), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
                    ]))
                }
                lastBlock = block
            }
            lastStyle = style
            out.append(NSAttributedString(string: text, attributes: attributes(run, parts: parts, style: style)))
        }
        return out
    }

    nonisolated private static func font(size: CGFloat, bold: Bool = false, italic: Bool = false, mono: Bool = false) -> NSFont {
        var f = mono ? NSFont.monospacedSystemFont(ofSize: size * 0.92, weight: bold ? .semibold : .regular)
            : NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        if italic { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
        return f
    }

    nonisolated private static func attributes(_ run: AttributedString.Runs.Run, parts: [PresentationIntent.IntentType], style: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        var size = baseSize
        var bold = false
        var mono = false
        var color = NSColor.labelColor
        var codeBlock = false
        for p in parts {
            switch p.kind {
            case .header(let level):
                size = [0, 22, 18, 15.5, 14, 13, 12][min(max(level, 1), 6)]
                bold = true
            case .codeBlock:
                mono = true
                codeBlock = true
            case .blockQuote:
                color = .secondaryLabelColor
            case .tableHeaderRow:
                bold = true
            default: break
            }
        }
        let inline = run.inlinePresentationIntent ?? []
        if inline.contains(.stronglyEmphasized) { bold = true }
        if inline.contains(.code) { mono = true }
        var a: [NSAttributedString.Key: Any] = [
            .font: font(size: size, bold: bold, italic: inline.contains(.emphasized), mono: mono),
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        if inline.contains(.strikethrough) { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if mono { a[.backgroundColor] = NSColor.quaternaryLabelColor.withAlphaComponent(codeBlock ? 0.35 : 0.5) }
        if let link = run.link { a[.link] = link }
        if run.imageURL != nil || parts.contains(where: { if case .thematicBreak = $0.kind { return true }; return false }) {
            a[.foregroundColor] = NSColor.tertiaryLabelColor
        }
        return a
    }

    /// Lists indented by their depth, quotes and code a step in, space after each block and more
    /// before a heading; table cells on tab stops.
    /// Each table's tab stops: every column as wide as its widest cell, and a gap.
    nonisolated private static func columnStops(_ parsed: AttributedString) -> [Int: [CGFloat]] {
        var widths: [Int: [Int: CGFloat]] = [:]
        var cell: (table: Int, cell: Int, column: Int, width: CGFloat)?
        func close() {
            if let c = cell { widths[c.table, default: [:]][c.column] = max(widths[c.table]?[c.column] ?? 0, c.width) }
        }
        for run in parsed.runs {
            let parts = run.presentationIntent?.components ?? []
            guard let t = parts.first(where: { if case .table = $0.kind { return true }; return false }),
                let c = parts.first(where: { if case .tableCell = $0.kind { return true }; return false }),
                case .tableCell(let column) = c.kind
            else { continue }
            if cell?.cell != c.identity { close(); cell = (t.identity, c.identity, column, 0) }
            let header = parts.contains { if case .tableHeaderRow = $0.kind { return true }; return false }
            let w = NSAttributedString(string: String(parsed[run.range].characters), attributes: [.font: font(size: baseSize, bold: header)]).size().width
            cell?.width += w
        }
        close()
        return widths.mapValues { cols in
            var x: CGFloat = 0
            return (0..<(cols.keys.max() ?? 0)).map { i in x += (cols[i] ?? 0) + 18; return x }
        }
    }

    nonisolated private static func paragraphStyle(_ parts: [PresentationIntent.IntentType], stops: [CGFloat]) -> NSParagraphStyle {
        let s = NSMutableParagraphStyle()
        let depth = parts.filter { if case .listItem = $0.kind { return true }; return false }.count
        var indent = CGFloat(depth) * 18
        for p in parts {
            switch p.kind {
            case .blockQuote, .codeBlock: indent += 12
            case .header(let level): s.paragraphSpacingBefore = level <= 2 ? 10 : 6
            default: break
            }
        }
        s.paragraphSpacing = 6
        if depth > 0 {
            // the marker hangs in front of the item's text
            s.firstLineHeadIndent = indent - 14
            s.headIndent = indent
            s.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
        } else {
            s.firstLineHeadIndent = indent
            s.headIndent = indent
        }
        if !stops.isEmpty {
            s.paragraphSpacing = 2
            s.tabStops = stops.map { NSTextTab(textAlignment: .left, location: $0) }
        }
        return s
    }

    /// "•" (then "◦" one level in), or the item's number in an ordered list.
    nonisolated private static func marker(_ parts: [PresentationIntent.IntentType], item: PresentationIntent.IntentType) -> String {
        guard case .listItem(let ordinal) = item.kind else { return "•" }
        // the list holding this item is the next part after it (outward)
        if let i = parts.firstIndex(where: { $0.identity == item.identity }), i + 1 < parts.count, case .orderedList = parts[i + 1].kind {
            return "\(ordinal)."
        }
        let depth = parts.filter { if case .listItem = $0.kind { return true }; return false }.count
        return depth % 2 == 1 ? "•" : "◦"
    }
}
