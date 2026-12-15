import AppKit

/// Krenaktron fork: a log of every file operation the app records for undo, and of every undo and
/// redo with its result, in ~/Library/Logs/RustFilesPlus/operations.log (Console.app shows it live,
/// under Log Reports). Without it, what happened to a folder could only be guessed. Local only,
/// never sent anywhere; kept under 5 MB (the older half goes to operations.1.log).
enum OpLog {
    nonisolated static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/RustFilesPlus")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("operations.log")
    }()
    nonisolated private static let queue = DispatchQueue(label: "rfp.oplog")
    nonisolated private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    nonisolated static func write(_ text: String) {
        let line = "\(stamp.string(from: Date())) \(text)\n"
        queue.async {
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 5_000_000 {
                let old = url.deletingLastPathComponent().appendingPathComponent("operations.1.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data(line.utf8))
                try? h.close()
            } else {
                fm.createFile(atPath: url.path, contents: Data(line.utf8))
            }
        }
    }

    nonisolated static func describe(_ op: FileOp) -> String {
        switch op {
        case .moves(let pairs): return "moves[" + pairs.map { "\($0.from.path) -> \($0.to.path)" }.joined(separator: "; ") + "]"
        case .trash(let urls): return "trash[" + urls.map(\.path).joined(separator: "; ") + "]"
        case .discard(let urls): return "discard-if-empty[" + urls.map(\.path).joined(separator: "; ") + "]"
        case .group(let ops): return "group{" + ops.map(describe).joined(separator: " | ") + "}"
        }
    }

    /// Extras › Show Operations Log: opens the log in Console.app (live).
    @MainActor static func show() {
        if !FileManager.default.fileExists(atPath: url.path) { write("log opened") ; Thread.sleep(forTimeInterval: 0.1) }
        let console = URL(fileURLWithPath: "/System/Applications/Utilities/Console.app")
        NSWorkspace.shared.open([url], withApplicationAt: console, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// An undo that would send to the Trash a folder that has items in it now (`FileOp.discard`).
struct DiscardRefused: LocalizedError {
    let name: String
    var errorDescription: String? { String(localized: "Not undone: “\(name)” has items in it now.") }
}
