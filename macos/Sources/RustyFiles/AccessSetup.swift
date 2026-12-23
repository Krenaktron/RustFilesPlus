import AppKit
import Network
import Security
import UserNotifications

// Krenaktron fork: the macOS permissions the app needs, step by step, in a window of its own.
// Each step says whether it is done (checked again every second), opens System Settings on the
// very list it belongs to, and puts the app there first where macOS lets it: the switch is the
// only thing left to turn on. Started by "Step by step", it goes on to the next step by itself
// as each one is done. Opens by itself at launch while a needed one is missing (it can be told
// not to), and from Extras › System Access….

extension AppSettings {
    /// Open the access window at launch while something it needs is missing.
    static var accessSetupAtLaunch: Bool {
        get { UserDefaults.standard.object(forKey: "accessSetupAtLaunch") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "accessSetupAtLaunch") }
    }
}

@MainActor
enum AccessStep: Int, CaseIterable {
    case appDisk, service, serviceDisk, notifications, network

    enum State { case done, missing, unknown }

    var title: String {
        switch self {
        case .appDisk: String(localized: "Full Disk Access for RustFilesPlus")
        case .service: String(localized: "NTFS reading service")
        case .serviceDisk: String(localized: "Full Disk Access for the NTFS reading service")
        case .notifications: String(localized: "Notifications")
        case .network: String(localized: "Local network")
        }
    }

    var icon: String {
        switch self {
        case .appDisk: "shield-check"
        case .service: "hard-drive"
        case .serviceDisk: "shield-check"
        case .notifications: "bell"
        case .network: "network"
        }
    }

    var optional: Bool { self == .notifications || self == .network }

    var detail: String {
        switch self {
        case .appDisk:
            String(localized: "Desktop, Documents, Downloads, iCloud Drive, external disks and network volumes without macOS asking folder by folder. Turn on RustFilesPlus in the list (or drag the icon into it).")
        case .service:
            String(localized: "Reads the NTFS disks' file table for the instant search, read-only. Installed once; macOS asks for your password in its own window.")
        case .serviceDisk:
            String(localized: "Without it macOS refuses the disk to the service. Turn on com.krenaktron.rustyfiles.mfthelper in the list (or drag the icon into it).")
        case .notifications:
            String(localized: "Optional: Ferry's questions and files received. macOS asks once; choose Allow.")
        case .network:
            String(localized: "Optional: Ferry finds your other devices on this network. macOS asks once; choose Allow.")
        }
    }
}

@MainActor
final class AccessSetup: NSObject, NSWindowDelegate {
    static let shared = AccessSetup()

    static let helperPath = "/Library/PrivilegedHelperTools/com.krenaktron.rustyfiles.mfthelper"
    private static let settingsPane = "x-apple.systempreferences:com.apple.preference.security?"

    private var window: NSWindow?
    private var content: AccessSetupView?
    private var timer: Timer?
    /// "Step by step": the step being done now; the next one is opened when it is done.
    private(set) var guided: AccessStep?
    private var notificationStatus: UNAuthorizationStatus = .notDetermined
    private var browser: NWBrowser?
    private var networkState: AccessStep.State = .unknown
    private var lastStates: [AccessStep: AccessStep.State] = [:]

    // MARK: what is done

    func state(_ step: AccessStep) -> AccessStep.State {
        switch step {
        case .appDisk:
            return Self.hasFullDiskAccess() ? .done : .missing
        case .service:
            guard NtfsDisks.shared.serviceInstalled else { return .missing }
            return Self.serviceIsCurrent() ? .done : .missing
        case .serviceDisk:
            if NtfsDisks.shared.serviceDenied { return .missing }
            if NtfsDisks.shared.serviceReadOK { return .done }
            return .unknown
        case .notifications:
            switch notificationStatus {
            case .authorized, .provisional, .ephemeral: return .done
            case .denied: return .missing
            default: return .unknown
            }
        case .network:
            return networkState
        }
    }

    func stateText(_ step: AccessStep) -> String {
        switch (step, state(step)) {
        case (.service, .missing) where NtfsDisks.shared.serviceInstalled:
            return String(localized: "Installed, an older version: install it again")
        case (.serviceDisk, .unknown):
            return NtfsDisks.shared.serviceInstalled
                ? String(localized: "Checked when an NTFS disk is read (connect one)")
                : String(localized: "Install the service first")
        case (_, .done): return String(localized: "Allowed")
        case (_, .missing): return String(localized: "Not allowed yet")
        case (.notifications, .unknown), (.network, .unknown): return String(localized: "Not asked yet")
        default: return String(localized: "Not checked yet")
        }
    }

    /// The app may read a file only Full Disk Access opens (TCC's own database). Trying it is
    /// also what lists the app under Full Disk Access, switched off, for the person to turn on.
    /// (The account's own TCC.db stays closed even with it on macOS 27: the system one, and
    /// Safari's bookmarks, open only with it.)
    nonisolated static func hasFullDiskAccess() -> Bool {
        let files = [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            NSHomeDirectory() + "/Library/Safari/Bookmarks.plist",
            NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db",
        ]
        for f in files {
            if let h = FileHandle(forReadingAtPath: f) {
                try? h.close()
                return true
            }
        }
        return false
    }

    /// The service installed is signed as the one inside this app: to macOS (and its Full Disk
    /// Access) the same program. An older one, signed another way, is installed again.
    nonisolated static func serviceIsCurrent() -> Bool {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/rf-mft-helper")
        var b: SecStaticCode?
        var i: SecStaticCode?
        var req: SecRequirement?
        guard SecStaticCodeCreateWithPath(bundled as CFURL, [], &b) == errSecSuccess, let b,
            SecStaticCodeCreateWithPath(URL(fileURLWithPath: helperPath) as CFURL, [], &i) == errSecSuccess, let i,
            SecCodeCopyDesignatedRequirement(b, [], &req) == errSecSuccess, let req
        else { return false }
        return SecStaticCodeCheckValidity(i, [], req) == errSecSuccess
    }

    var neededMissing: Bool {
        AccessStep.allCases.contains { !$0.optional && state($0) == .missing }
    }

    // MARK: the window

    /// At launch: the window, when something needed is missing (and it may open by itself).
    func showIfNeeded() {
        // a development copy run outside its app has no notifications to ask about: asking ends it (2026-12-23)
        guard Bundle.main.bundleIdentifier != nil else { return }
        _ = Self.hasFullDiskAccess()
        guard AppSettings.accessSetupAtLaunch, neededMissing else { return }
        show()
    }

    func show() {
        refreshNotifications()
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        w.title = String(localized: "System Access")
        w.minSize = NSSize(width: 640, height: 520)
        w.isReleasedWhenClosed = false
        w.delegate = self
        let v = AccessSetupView(setup: self)
        w.contentView = v
        content = v
        window = w
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { AccessSetup.shared.tick() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .rfNtfsIndexChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: NSApplication.didBecomeActiveNotification, object: nil)
        tick()
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        guided = nil
        NotificationCenter.default.removeObserver(self)
        window = nil
        content = nil
    }

    @objc private func changed() { tick() }

    /// Back from System Settings: a service that was refused the disk tries again.
    @objc private func cameBack() {
        refreshNotifications()
        if NtfsDisks.shared.serviceDenied { NtfsDisks.shared.rescan() }
        tick()
    }

    private func tick() {
        let now = Dictionary(uniqueKeysWithValues: AccessStep.allCases.map { ($0, state($0)) })
        if now != lastStates {
            lastStates = now
            content?.reload()
        }
        if let g = guided, now[g] == .done { advance(from: g) }
    }

    private func refreshNotifications() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let status = s.authorizationStatus
            Task { @MainActor in AccessSetup.shared.notificationStatus = status }
        }
    }

    // MARK: doing a step

    /// Opens the place the step is done in (System Settings on its list, macOS' own question).
    func perform(_ step: AccessStep) {
        switch step {
        case .appDisk:
            _ = Self.hasFullDiskAccess()
            open(Self.settingsPane + "Privacy_AllFiles")
        case .service:
            NtfsDisks.shared.installService()
            tick()
        case .serviceDisk:
            // a read the service is refused lists it under Full Disk Access too
            if NtfsDisks.shared.serviceInstalled { NtfsDisks.shared.rescan() }
            open(Self.settingsPane + "Privacy_AllFiles")
        case .notifications:
            UNUserNotificationCenter.current().getNotificationSettings { s in
                let status = s.authorizationStatus
                Task { @MainActor in
                    if status == .notDetermined {
                        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                            Task { @MainActor in AccessSetup.shared.refreshNotifications() }
                        }
                    } else {
                        AccessSetup.shared.open("x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=" + LegacyID.current)
                    }
                }
            }
        case .network:
            askNetwork()
            open(Self.settingsPane + "Privacy_LocalNetwork")
        }
    }

    /// Looking for Ferry on the network is what makes macOS ask (and list the app).
    private func askNetwork() {
        browser?.cancel()
        let b = NWBrowser(for: .bonjour(type: "_rustyfiles._udp", domain: nil), using: NWParameters())
        b.stateUpdateHandler = { state in
            Task { @MainActor in
                switch state {
                case .ready: AccessSetup.shared.networkState = .done
                case .waiting(let e), .failed(let e):
                    if case .dns(let code) = e, code == -65570 { AccessSetup.shared.networkState = .missing }
                default: break
                }
                AccessSetup.shared.tick()
            }
        }
        b.start(queue: .main)
        browser = b
    }

    private func open(_ s: String) {
        if let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }

    /// "Step by step": the first step not done yet, then each next one as the one before is done.
    func startGuided() {
        guard let first = AccessStep.allCases.first(where: { state($0) != .done }) else {
            guided = nil
            content?.reload()
            return
        }
        guided = first
        content?.reload()
        perform(first)
    }

    func skip() {
        guard let g = guided else { return }
        advance(from: g)
    }

    private func advance(from step: AccessStep) {
        let rest = AccessStep.allCases.filter { $0.rawValue > step.rawValue && state($0) != .done }
        guided = rest.first
        content?.reload()
        if let next = guided {
            perform(next)
        } else {
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

// MARK: - the view

@MainActor
final class AccessSetupView: FlippedView {
    private weak var setup: AccessSetup?
    private var cards: [NSView] = []
    private let intro = NSTextField(wrappingLabelWithString: "")
    private var footer: ControlRow?
    private let atLaunch = LiquidSwitch(isOn: AppSettings.accessSetupAtLaunch)
    private let atLaunchLabel = NSTextField(labelWithString: String(localized: "Open this window at launch while something needed is missing"))

    init(setup: AccessSetup) {
        self.setup = setup
        super.init(frame: .zero)
        intro.font = Metrics.textSm
        intro.stringValue = String(localized: "What RustFilesPlus needs from macOS. Each button opens System Settings on the right list, with RustFilesPlus already in it: turn its switch on. \"Step by step\" goes through them in order and moves on by itself when each one is done.")
        addSubview(intro)
        atLaunch.onChange = { AppSettings.accessSetupAtLaunch = $0 }
        atLaunchLabel.font = Metrics.textXs
        addSubview(atLaunch)
        addSubview(atLaunchLabel)
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func reload() {
        guard let setup else { return }
        cards.forEach { $0.removeFromSuperview() }
        cards = AccessStep.allCases.map { step in
            let state = setup.state(step)
            var controls: [NSView] = []
            if step == .appDisk { controls.append(DragFileIcon(url: Bundle.main.bundleURL)) }
            if step == .serviceDisk, FileManager.default.fileExists(atPath: AccessSetup.helperPath) {
                controls.append(DragFileIcon(url: URL(fileURLWithPath: AccessSetup.helperPath)))
            }
            if state != .done {
                let label = step == .service
                    ? (NtfsDisks.shared.serviceInstalled ? String(localized: "Install again…") : String(localized: "Install…"))
                    : String(localized: "Open Settings")
                controls.append(PlainButton(label) { setup.perform(step) })
            }
            let number = "\(step.rawValue + 1). " + step.title + (step.optional ? " (" + String(localized: "optional") + ")" : "")
            let now = setup.guided == step ? "  ← " + String(localized: "now") : ""
            let card = SettingsCardView(
                title: number + now,
                detail: step.detail + "\n" + setup.stateText(step),
                icon: state == .done ? "circle-check" : step.icon,
                control: controls.isEmpty ? nil : ControlRow(controls))
            card.marked = setup.guided == step
            addSubview(card)
            return card
        }
        footer?.removeFromSuperview()
        var buttons: [NSView] = []
        if setup.guided != nil {
            buttons.append(PlainButton(String(localized: "Skip this step")) { setup.skip() })
        } else if AccessStep.allCases.contains(where: { setup.state($0) != .done }) {
            buttons.append(PlainButton(String(localized: "Step by step")) { setup.startGuided() })
        }
        buttons.append(PlainButton(String(localized: "Close")) { [weak self] in self?.window?.close() })
        let f = ControlRow(buttons)
        addSubview(f)
        footer = f
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width - 48
        intro.preferredMaxLayoutWidth = w
        let ih = intro.intrinsicContentSize.height
        intro.frame = NSRect(x: 24, y: 20, width: w, height: ih)
        var y = 20 + ih + 16
        for card in cards {
            let h = (card as? SettingsCardView)?.height(for: w) ?? 64
            card.frame = NSRect(x: 24, y: y, width: w, height: h)
            y += h + 8
        }
        let bottom = bounds.height - 20 - 32
        atLaunch.frame = NSRect(x: 24, y: bottom + 6, width: 46, height: 20)
        atLaunchLabel.sizeToFit()
        atLaunchLabel.frame.origin = NSPoint(x: 24 + 46 + 10, y: bottom + 8)
        if let footer {
            let s = footer.intrinsicContentSize
            footer.frame = NSRect(x: bounds.width - 24 - s.width, y: bottom, width: s.width, height: s.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        p.windowBg.setFill()
        bounds.fill()
        intro.textColor = p.text
        atLaunchLabel.textColor = p.textSecondary
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

/// A file's icon that can be dragged out (into a list of System Settings), with a hand cursor.
@MainActor
final class DragFileIcon: NSView, NSDraggingSource {
    let url: URL
    private let image: NSImage

    init(url: URL) {
        self.url = url
        image = NSWorkspace.shared.icon(forFile: url.path)
        super.init(frame: .zero)
        toolTip = String(localized: "Drag into the list in System Settings") + "\n" + url.path
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 36, height: 36) }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds.insetBy(dx: 2, dy: 2))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
