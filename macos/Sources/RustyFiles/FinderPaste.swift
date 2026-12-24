import AppKit
import ApplicationServices

/// Krenaktron fork (owner, 2026-12-23): files cut here and pasted in the Finder with ⌘V are moved, not copied. The Finder has no Cut: its
/// ⌘V always copies and its ⌥⌘V moves, and nothing on the pasteboard changes that. While something cut here waits to be pasted, and
/// only then, a ⌘V pressed in the Finder is handed to it as ⌥⌘V: the Finder does the move, asks about names taken and undoes it (⌘Z).
/// Needs macOS' Accessibility permission; off until chosen (Settings › Files and folders).
enum FinderPaste {
    private static let lock = NSLock()
    /// The pasteboard change the cut made; nil: nothing waits, and no key is looked at.
    nonisolated(unsafe) private static var waiting: Int?
    nonisolated(unsafe) private static var handed = false
    nonisolated(unsafe) private static var tap: CFMachPort?

    /// Whether a paste was handed to the Finder since the cut.
    static var wasHanded: Bool { lock.withLock { handed } }

    /// Asks for the permission, with macOS' own window, when it is not given yet.
    @MainActor
    static func askPermission() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Something was cut (`change`: the pasteboard's), or nothing waits any more.
    @MainActor
    static func wait(for change: Int?) {
        let on = change != nil && AppSettings.finderPasteMoves && AXIsProcessTrusted()
        lock.withLock {
            waiting = on ? change : nil
            handed = false
        }
        if on && tap == nil { listen() }
        if let tap { CGEvent.tapEnable(tap: tap, enable: on) }
    }

    /// The keys are seen on a thread of their own: a busy window must never hold up what is typed anywhere on the Mac.
    @MainActor
    private static func listen() {
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
            callback: { _, type, event, _ in
                FinderPaste.seen(type, event)
                return Unmanaged.passUnretained(event)
            }, userInfo: nil)
        else { return }
        tap = port
        nonisolated(unsafe) let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CFRunLoopRun()
        }
        thread.name = "rf-finder-paste"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private static func seen(_ type: CGEventType, _ event: CGEvent) {
        guard let change = lock.withLock({ waiting }) else { return }
        // macOS turns a listener off when it was slow once
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard type == .keyDown, event.flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate]) == .maskCommand else { return }
        var length = 0
        var typed = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &typed)
        // (what was copied since, in any app, is copied by the Finder as always)
        guard length == 1, typed[0] == 0x76 || typed[0] == 0x56, NSPasteboard.general.changeCount == change,
            let finder = NSWorkspace.shared.frontmostApplication, finder.bundleIdentifier == "com.apple.finder", !writing(in: finder.processIdentifier)
        else { return }
        event.flags.insert(.maskAlternate)
        lock.withLock { handed = true }
    }

    /// Whether text is being typed there (a name, the search field): that ⌘V is left alone, and so is one of which nothing is known.
    private static func writing(in pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var focused: CFTypeRef?, role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXFocusedUIElement" as CFString, &focused) == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return true }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.2)
        guard AXUIElementCopyAttributeValue(element, "AXRole" as CFString, &role) == .success, let role = role as? String else { return true }
        return ["AXTextField", "AXTextArea", "AXComboBox"].contains(role)
    }
}
