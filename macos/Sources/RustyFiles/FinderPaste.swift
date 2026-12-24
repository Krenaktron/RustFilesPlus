import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Krenaktron fork (owner, 2026-12-23): files cut here and pasted in the Finder with ⌘V are moved, not copied. The Finder has no Cut: its
/// ⌘V always copies and its ⌥⌘V ("Move Item Here") moves, and nothing on the pasteboard changes that. While something cut here waits to be
/// pasted and the Finder is in front, and only then, ⌘V is a hot key of this app, which chooses that command in the Finder's own menu:
/// the Finder does the move, asks about names taken and undoes it (⌘Z).
///
/// No key is listened to: macOS only says that the hot key was pressed. (Changing the key on its way to the Finder worked with the
/// permission to control the whole Mac, but macOS 27 lets a person allow the Finder alone, and then neither the keys pressed there nor
/// keys sent to it get through; its menu does.) Off until chosen (Settings › Files and folders).
@MainActor
enum FinderPaste {
    nonisolated private static let signature = OSType(0x5246_5056) // "RFPV"
    private static let finder = "com.apple.finder"
    /// The pasteboard change the cut made; nil: nothing waits.
    private static var waiting: Int?
    /// Whether a move was asked of the Finder since the cut.
    private(set) static var wasHanded = false
    private static var hotKey: EventHotKeyRef?
    private static var watching = false
    private static let queue = DispatchQueue(label: "rf.finder-paste", qos: .userInteractive)

    /// Takes the person to the place where macOS gives the permission (its own question does not always show), with the app at hand.
    static func askPermission() {
        guard !AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        if let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(pane) }
    }

    /// Something was cut (`change`: the pasteboard's), or nothing waits any more.
    static func wait(for change: Int?) {
        waiting = change != nil && AppSettings.finderPasteMoves && AXIsProcessTrusted() ? change : nil
        wasHanded = false
        if waiting != nil && !watching {
            watching = true
            listen()
        }
        frontChanged()
    }

    private static func listen() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { frontChanged() }
        }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            // (the app's other global shortcut, Finderlike.swift, goes on to its own handler)
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard id.signature == FinderPaste.signature else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { FinderPaste.pressed() }
            return noErr
        }, 1, &pressed, nil, nil)
    }

    /// ⌘V is this app's only while it has something to do with it: at any other time, and in any other app, it is not touched.
    private static func frontChanged() {
        let front = NSWorkspace.shared.frontmostApplication
        guard waiting != nil, front?.bundleIdentifier == finder, let pid = front?.processIdentifier else { return release() }
        guard hotKey == nil else { return }
        // taken only when the Finder's menu can be reached: a ⌘V taken and not answered would be a key that does nothing
        queue.async {
            let reached = paste(in: pid, moving: true) != nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard reached, waiting != nil, hotKey == nil, let key = keyCode(of: "v"),
                        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                    else { return }
                    RegisterEventHotKey(key, UInt32(cmdKey), EventHotKeyID(signature: signature, id: 1), GetEventDispatcherTarget(), 0, &hotKey)
                }
            }
        }
    }

    private static func release() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    private static func pressed() {
        guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == finder else { return release() }
        // (what was copied since, in any app, is copied by the Finder as always)
        let ours = waiting != nil && waiting == NSPasteboard.general.changeCount
        if ours { wasHanded = true }
        let pid = front.processIdentifier
        queue.async {
            // text pasted in a name or in the search field is just pasted
            let moving = ours && !writing(in: pid)
            guard let item = paste(in: pid, moving: moving) ?? paste(in: pid, moving: false) else { return }
            AXUIElementPerformAction(item, "AXPress" as CFString)
        }
    }

    nonisolated private static func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    /// The Finder's Paste, or its Move Item Here: known by their keys (⌘V, ⌥⌘V), whatever the language.
    nonisolated private static func paste(in pid: pid_t, moving: Bool) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        guard let bar = get(app, "AXMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        for top in get(bar as! AXUIElement, "AXChildren") as? [AXUIElement] ?? [] {
            for menu in get(top, "AXChildren") as? [AXUIElement] ?? [] {
                for item in get(menu, "AXChildren") as? [AXUIElement] ?? []
                where (get(item, "AXMenuItemCmdChar") as? String)?.uppercased() == "V" && get(item, "AXMenuItemCmdModifiers") as? Int == (moving ? 2 : 0) {
                    return item
                }
            }
        }
        return nil
    }

    /// Whether text is being typed there.
    nonisolated private static func writing(in pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        guard let focused = get(app, "AXFocusedUIElement"), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        return ["AXTextField", "AXTextArea", "AXComboBox"].contains(get(focused as! AXUIElement, "AXRole") as? String ?? "")
    }

    /// The key that types `letter` on the keyboard in use (not everywhere where it is on an American one).
    private static func keyCode(of letter: String) -> UInt32? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(), let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            return (0..<UInt16(51)).first { code in
                var dead: UInt32 = 0, length = 0
                var typed = [UniChar](repeating: 0, count: 4)
                UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &typed)
                return String(utf16CodeUnits: typed, count: length) == letter
            }.map(UInt32.init)
        }
    }
}
