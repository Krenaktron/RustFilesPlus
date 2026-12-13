import AppKit

// Krenaktron fork: the list scrolls by itself, slowly and evenly, so that macOS makes the
// thumbnail of every file that passes on screen (Quick Look keeps them on disk afterwards). A
// button in the top bar shows the direction and the speed; a crowded screen may need a very
// slow speed, so the slider goes from half a point a second up to fast, on a log scale.

extension AppSettings {
    enum ScrollDirection: String, CaseIterable { case down, up, right, left }

    static var autoScrollDirection: ScrollDirection {
        get { UserDefaults.standard.string(forKey: "autoScrollDirection").flatMap(ScrollDirection.init(rawValue:)) ?? .down }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "autoScrollDirection") }
    }

    /// Points a second.
    static var autoScrollSpeed: Double {
        get { UserDefaults.standard.object(forKey: "autoScrollSpeed") as? Double ?? 40 }
        set { UserDefaults.standard.set(min(max(newValue, AutoScroller.slowest), AutoScroller.fastest), forKey: "autoScrollSpeed") }
    }
}

@MainActor
final class AutoScroller {
    static let shared = AutoScroller()
    static let slowest = 0.5
    static let fastest = 4000.0
    static let changed = Notification.Name("rustyfiles.autoScrollChanged")

    /// The list being scrolled: asked on every step, so switching tab or pane follows along.
    private var target: (() -> NSScrollView?)?
    private var timer: Timer?
    /// What is left of a step smaller than a pixel, carried to the next one (very slow speeds).
    private var carry: CGFloat = 0

    var isRunning: Bool { timer != nil }

    func start(_ target: @escaping () -> NSScrollView?) {
        self.target = target
        carry = 0
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func step() {
        guard let sv = target?(), let doc = sv.documentView else { return }
        let clip = sv.contentView
        carry += CGFloat(AppSettings.autoScrollSpeed / 60)
        // whole backing pixels only, so the slowest speeds still move (one pixel now and then)
        let scale = sv.window?.backingScaleFactor ?? 2
        let move = (carry * scale).rounded(.down) / scale
        guard move > 0 else { return }
        carry -= move
        var o = clip.bounds.origin
        let maxY = max(doc.frame.height - clip.bounds.height, 0), maxX = max(doc.frame.width - clip.bounds.width, 0)
        let flipped = doc.isFlipped
        switch AppSettings.autoScrollDirection {
        case .down: o.y += flipped ? move : -move
        case .up: o.y += flipped ? -move : move
        case .right: o.x += move
        case .left: o.x -= move
        }
        let clamped = NSPoint(x: min(max(o.x, 0), maxX), y: min(max(o.y, 0), maxY))
        // the end reached: it stops by itself
        if clamped == clip.bounds.origin { return stop() }
        clip.scroll(to: clamped)
        sv.reflectScrolledClipView(clip)
    }
}

/// The panel under the top bar's button: direction, speed, start and stop.
@MainActor
final class AutoScrollFlyout: NSViewController, NSTextFieldDelegate {
    private var target: () -> NSScrollView?
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1000, target: nil, action: nil)
    private let field = NSTextField()
    private let run = NSButton(title: "", target: nil, action: nil)
    private var arrows: [AppSettings.ScrollDirection: IconButton] = [:]

    init(target: @escaping () -> NSScrollView?) {
        self.target = target
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static func show(from button: NSView, target: @escaping () -> NSScrollView?) {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = AutoScrollFlyout(target: target)
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    /// Slider position (0…1000) ↔ points a second, on a log scale.
    private static func speed(_ pos: Double) -> Double {
        AutoScroller.slowest * pow(AutoScroller.fastest / AutoScroller.slowest, pos / 1000)
    }

    private static func position(_ speed: Double) -> Double {
        1000 * log(speed / AutoScroller.slowest) / log(AutoScroller.fastest / AutoScroller.slowest)
    }

    private static func format(_ v: Double) -> String {
        v < 10 ? String(format: "%.1f", v) : String(format: "%.0f", v)
    }

    override func loadView() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)

        let title = NSTextField(labelWithString: String(localized: "Auto scroll"))
        title.font = Metrics.textSmMedium
        let note = NSTextField(wrappingLabelWithString: String(localized: "Scrolls the list by itself so macOS makes the thumbnail of every file that passes. Slower for crowded screens."))
        note.font = Metrics.textXs
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 340
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(note)

        // direction: four arrows, the chosen one lit
        let dirLabel = NSTextField(labelWithString: String(localized: "Direction"))
        dirLabel.font = Metrics.textXsSemibold
        dirLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(dirLabel)
        let dirs = NSStackView()
        dirs.spacing = 4
        let icons: [(AppSettings.ScrollDirection, String, String)] = [
            (.up, "arrow-up", String(localized: "Up")), (.down, "arrow-down", String(localized: "Down")),
            (.left, "arrow-left", String(localized: "Left")), (.right, "arrow-right", String(localized: "Right")),
        ]
        for (dir, icon, tip) in icons {
            let b = IconButton(icon: icon, size: NSSize(width: 32, height: 28), iconSize: 15, tooltip: tip)
            b.tint = { $0.text }
            b.action = { [weak self] _ in
                AppSettings.autoScrollDirection = dir
                self?.refresh()
            }
            b.widthAnchor.constraint(equalToConstant: 32).isActive = true
            b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            arrows[dir] = b
            dirs.addArrangedSubview(b)
        }
        stack.addArrangedSubview(dirs)

        // speed: the slider from very slow to fast, and the number itself, editable
        let speedLabel = NSTextField(labelWithString: String(localized: "Speed (points a second)"))
        speedLabel.font = Metrics.textXsSemibold
        speedLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(speedLabel)
        let row = NSStackView()
        row.spacing = 8
        let slow = NSTextField(labelWithString: String(localized: "Very slow"))
        slow.font = Metrics.textXs
        slow.textColor = .secondaryLabelColor
        let fast = NSTextField(labelWithString: String(localized: "Fast"))
        fast.font = Metrics.textXs
        fast.textColor = .secondaryLabelColor
        slider.target = self
        slider.action = #selector(slid(_:))
        slider.isContinuous = true
        slider.widthAnchor.constraint(equalToConstant: 170).isActive = true
        stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 400).isActive = true
        field.delegate = self
        field.alignment = .right
        field.font = Metrics.textSm
        field.widthAnchor.constraint(equalToConstant: 64).isActive = true
        field.target = self
        field.action = #selector(typed(_:))
        [slow, slider, fast, field].forEach(row.addArrangedSubview)
        stack.addArrangedSubview(row)

        run.bezelStyle = .rounded
        run.target = self
        run.action = #selector(toggle(_:))
        run.keyEquivalent = "\r"
        stack.addArrangedSubview(run)
        view = stack
        refresh()
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: AutoScroller.changed, object: nil)
    }

    @objc private func changed() { refresh() }

    private func refresh() {
        let dir = AppSettings.autoScrollDirection
        for (d, b) in arrows { b.isOn = d == dir }
        let v = AppSettings.autoScrollSpeed
        slider.doubleValue = Self.position(v)
        if field.currentEditor() == nil { field.stringValue = Self.format(v) }
        run.title = AutoScroller.shared.isRunning ? String(localized: "Stop") : String(localized: "Start")
    }

    @objc private func slid(_ s: NSSlider) {
        let v = Self.speed(s.doubleValue)
        // easy numbers: tenths below 10, whole numbers above
        AppSettings.autoScrollSpeed = v < 10 ? (v * 10).rounded() / 10 : v.rounded()
        field.stringValue = Self.format(AppSettings.autoScrollSpeed)
    }

    @objc private func typed(_ f: NSTextField) {
        let v = Double(f.stringValue.replacingOccurrences(of: ",", with: ".")) ?? AppSettings.autoScrollSpeed
        AppSettings.autoScrollSpeed = v
        f.stringValue = Self.format(AppSettings.autoScrollSpeed)
        slider.doubleValue = Self.position(AppSettings.autoScrollSpeed)
    }

    func controlTextDidEndEditing(_ obj: Notification) { typed(field) }

    @objc private func toggle(_ sender: NSButton) {
        if AutoScroller.shared.isRunning { AutoScroller.shared.stop() } else { AutoScroller.shared.start(target) }
    }
}
