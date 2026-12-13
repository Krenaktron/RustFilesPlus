import AppKit

// Krenaktron fork: Extras › Uninstall rustyfiles…. Removes the NTFS reading service and puts the
// app in the Trash. Two boxes, both off: the permissions given in System Settings are kept
// unless asked (macOS keeps them for the app's signature, so a reinstall or an update finds them
// given), and so are the settings, bookmarks and the NTFS indexes kept on this Mac. The scripts
// folder (/Users/Shared) is the person's own files: never removed.
@MainActor
enum Uninstall {
    static var bundleID: String { LegacyID.current }
    /// Before 1.0 the fork kept rustyfiles' id (com.rustyfiles.mac): its permissions and leftovers go too.
    static var ids: [String] { [bundleID, LegacyID.old] }

    static func ask() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Uninstall RustFilesPlus?")
        alert.informativeText = String(localized: "The NTFS reading service is removed and the app goes to the Trash. Your scripts folder stays. macOS asks for your password when there is something of the system to remove.\n\nPermissions kept, a new install or an update finds them given. Reset, it asks for them again. Before deleting the settings, export a backup (Settings › Advanced).")
        let reset = NSButton(checkboxWithTitle: String(localized: "Reset the permissions in System Settings"), target: nil, action: nil)
        reset.state = .off
        let data = NSButton(checkboxWithTitle: String(localized: "Delete settings, bookmarks and NTFS indexes"), target: nil, action: nil)
        data.state = .off
        let stack = NSStackView(views: [reset, data])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 320, height: 48)
        alert.accessoryView = stack
        alert.addButton(withTitle: String(localized: "Uninstall"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.buttons[0].hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run(resetPermissions: reset.state == .on, deleteData: data.state == .on)
    }

    static func run(resetPermissions: Bool, deleteData: Bool) {
        // root's part, behind one password: the service, and the permissions kept in the system's list
        var root: [String] = []
        if FileManager.default.fileExists(atPath: "/Library/LaunchDaemons/com.krenaktron.rustyfiles.mfthelper.plist") || NtfsDisks.shared.serviceInstalled,
            let script = Bundle.main.url(forResource: "uninstall", withExtension: "sh", subdirectory: "ntfs-service") {
            root.append("/bin/bash " + NtfsDisks.shellQuoted(script.path))
        }
        if resetPermissions { root += ids.map { "/usr/bin/tccutil reset All \($0)" } }
        if !root.isEmpty {
            guard NtfsDisks.shared.runAsAdmin(root.joined(separator: " ; "), failure: String(localized: "RustFilesPlus could not be uninstalled")) else { return }
        }
        // the account's own list of permissions (Desktop, notifications…)
        if resetPermissions {
            for id in ids {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                p.arguments = ["reset", "All", id]
                try? p.run()
                p.waitUntilExit()
            }
        }
        if deleteData {
            let fm = FileManager.default
            let home = fm.homeDirectoryForCurrentUser
            for rel in ["Library/Application Support/rustyfiles"] + ids.map({ "Library/Caches/\($0)" }) {
                try? fm.removeItem(at: home.appendingPathComponent(rel))
            }
            for id in ids { UserDefaults.standard.removePersistentDomain(forName: id) }
            UserDefaults.standard.synchronize()
        }
        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in
            Task { @MainActor in
                // the settings deleted stay deleted: nothing is saved on the way out
                if deleteData { UserDefaults.standard.removePersistentDomain(forName: bundleID) }
                exit(0)
            }
        }
    }
}
