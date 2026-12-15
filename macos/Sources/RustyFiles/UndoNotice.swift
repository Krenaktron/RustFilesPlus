import AppKit

/// Krenaktron fork: after an undo or a redo (⌘Z, ⇧⌘Z, the Edit menu or the command bar), a short
/// notice at the bottom of the window says what was undone or redone. Undoing "New Folder" sends the
/// new folder to the Trash, as Finder does, and with nothing on screen it looked as if folders
/// vanished by themselves.
@MainActor
final class UndoNotice: NSView {
    private static var current: UndoNotice?

    static func start() {
        let m = FileUndo.shared.manager
        let center = NotificationCenter.default
        center.addObserver(forName: .NSUndoManagerDidUndoChange, object: m, queue: .main) { _ in
            MainActor.assumeIsolated {
                // after an undo, what was undone is the next redo
                let name = FileUndo.shared.manager.redoActionName
                show(name.isEmpty ? String(localized: "Undone") : String(localized: "Undone: \(name)"))
            }
        }
        center.addObserver(forName: .NSUndoManagerDidRedoChange, object: m, queue: .main) { _ in
            MainActor.assumeIsolated {
                let name = FileUndo.shared.manager.undoActionName
                show(name.isEmpty ? String(localized: "Redone") : String(localized: "Redone: \(name)"))
            }
        }
    }

    private let label = NSTextField(labelWithString: "")

    private static func show(_ text: String) {
        guard let content = (NSApp.keyWindow ?? NSApp.mainWindow)?.contentView else { return }
        current?.removeFromSuperview()
        let notice = UndoNotice(text: text, in: content)
        current = notice
        content.addSubview(notice)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak notice] in
            guard let notice else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                notice.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    notice.removeFromSuperview()
                    if current === notice { current = nil }
                }
            })
        }
    }

    private init(text: String, in content: NSView) {
        super.init(frame: .zero)
        let p = Palette.of(content)
        wantsLayer = true
        layer?.backgroundColor = p.cardBg.cgColor
        layer?.borderColor = p.border.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 3
        label.stringValue = text
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.textColor = p.text
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(label)
        // measured from the text itself, with room to spare (the label's own size came out short)
        let font = label.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let text = (text as NSString).size(withAttributes: [.font: font])
        let tw = ceil(text.width) + 8, th = ceil(text.height) + 2
        let w = min(tw + 28, content.bounds.width - 40)
        let h = th + 14
        // near the bottom of the window, whichever way its content view counts
        let y = content.isFlipped ? content.bounds.height - 44 - h : 44
        frame = NSRect(x: (content.bounds.width - w) / 2, y: y, width: w, height: h)
        label.frame = NSRect(x: 14, y: 7, width: w - 28, height: th)
        autoresizingMask = content.isFlipped ? [.minXMargin, .maxXMargin, .minYMargin] : [.minXMargin, .maxXMargin, .maxYMargin]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // clicks go through to what is under it
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
