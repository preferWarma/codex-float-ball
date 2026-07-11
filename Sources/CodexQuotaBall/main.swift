import AppKit

private enum Metrics {
    static let ballSize = NSSize(width: 88, height: 88)
    static let detailSize = NSSize(width: 252, height: 108)
    static let slideDistance: CGFloat = 22
    static let animationDuration: TimeInterval = 0.18
}

private extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            calibratedRed: CGFloat((hex >> 16) & 0xff) / 255,
            green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255,
            alpha: alpha
        )
    }
}

private final class DemoQuotaStore {
    struct Snapshot {
        let fiveHourPercent: Int
        let weeklyPercent: Int
        let fiveHourReset: Date
        let weeklyReset: Date
    }

    private enum Key {
        static let fiveHourPercent = "demo.fiveHourPercent"
        static let weeklyPercent = "demo.weeklyPercent"
        static let fiveHourReset = "demo.fiveHourReset"
        static let weeklyReset = "demo.weeklyReset"
        static let initialized = "demo.initialized"
    }

    private let defaults = UserDefaults.standard
    private(set) var snapshot: Snapshot
    var onChange: (() -> Void)?

    init() {
        if defaults.bool(forKey: Key.initialized) {
            snapshot = Snapshot(
                fiveHourPercent: defaults.integer(forKey: Key.fiveHourPercent),
                weeklyPercent: defaults.integer(forKey: Key.weeklyPercent),
                fiveHourReset: defaults.object(forKey: Key.fiveHourReset) as? Date ?? Date().addingTimeInterval(2 * 3600 + 38 * 60),
                weeklyReset: defaults.object(forKey: Key.weeklyReset) as? Date ?? Date().addingTimeInterval((6 * 24 + 17) * 3600)
            )
        } else {
            snapshot = Snapshot(
                fiveHourPercent: 59,
                weeklyPercent: 94,
                fiveHourReset: Date().addingTimeInterval(2 * 3600 + 38 * 60),
                weeklyReset: Date().addingTimeInterval((6 * 24 + 17) * 3600)
            )
            persist(snapshot)
            defaults.set(true, forKey: Key.initialized)
        }
    }

    func update(fivePercent: Int, weeklyPercent: Int, fiveResetAfter: TimeInterval, weeklyResetAfter: TimeInterval) {
        snapshot = Snapshot(
            fiveHourPercent: min(100, max(0, fivePercent)),
            weeklyPercent: min(100, max(0, weeklyPercent)),
            fiveHourReset: Date().addingTimeInterval(max(0, fiveResetAfter)),
            weeklyReset: Date().addingTimeInterval(max(0, weeklyResetAfter))
        )
        persist(snapshot)
        onChange?()
    }

    private func persist(_ value: Snapshot) {
        defaults.set(value.fiveHourPercent, forKey: Key.fiveHourPercent)
        defaults.set(value.weeklyPercent, forKey: Key.weeklyPercent)
        defaults.set(value.fiveHourReset, forKey: Key.fiveHourReset)
        defaults.set(value.weeklyReset, forKey: Key.weeklyReset)
    }
}

private protocol HoverReporting: AnyObject {
    func hoverBoundaryChanged()
}

private final class BallView: NSView {
    weak var hoverReporter: HoverReporting?
    var snapshot: DemoQuotaStore.Snapshot? { didSet { needsDisplay = true } }
    var isPinned = false { didSet { needsDisplay = true } }
    var onTogglePinned: (() -> Void)?
    var onMove: (() -> Void)?
    var onMoveEnded: (() -> Void)?
    var onEdit: (() -> Void)?
    var onQuit: (() -> Void)?

    private var tracking: NSTrackingArea?
    private var mouseDownLocation = NSPoint.zero
    private var windowOriginAtMouseDown = NSPoint.zero
    private var didDrag = false

    override var isFlipped: Bool { false }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { hoverReporter?.hoverBoundaryChanged() }
    override func mouseExited(with event: NSEvent) { hoverReporter?.hoverBoundaryChanged() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = NSEvent.mouseLocation
        windowOriginAtMouseDown = window?.frame.origin ?? .zero
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - mouseDownLocation.x
        let dy = current.y - mouseDownLocation.y
        if hypot(dx, dy) > 3 { didDrag = true }
        guard didDrag else { return }

        var proposed = NSPoint(x: windowOriginAtMouseDown.x + dx, y: windowOriginAtMouseDown.y + dy)
        let proposedFrame = NSRect(origin: proposed, size: window.frame.size)
        let screen = NSScreen.screens.max { lhs, rhs in
            lhs.visibleFrame.intersection(proposedFrame).area < rhs.visibleFrame.intersection(proposedFrame).area
        } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            proposed.x = min(max(proposed.x, visible.minX), visible.maxX - window.frame.width)
            proposed.y = min(max(proposed.y, visible.minY), visible.maxY - window.frame.height)
        }
        window.setFrameOrigin(proposed)
        onMove?()
    }

    override func mouseUp(with event: NSEvent) {
        if didDrag { onMoveEnded?() } else { onTogglePinned?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu(title: "Codex 额度")
        let demoItem = NSMenuItem(title: "编辑演示额度…", action: #selector(editDemoData), keyEquivalent: "")
        demoItem.target = self
        menu.addItem(demoItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出", action: #selector(quitApplication), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func editDemoData() { onEdit?() }
    @objc private func quitApplication() { onQuit?() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)

        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let baseRect = bounds.insetBy(dx: 3.5, dy: 3.5)
        NSColor(hex: 0x151820, alpha: 0.98).setFill()
        NSBezierPath(ovalIn: baseRect).fill()

        drawProgressRing(center: center, radius: 36.2, width: 4.2,
                         track: NSColor(hex: 0x2C3140), color: NSColor(hex: 0x7478FF),
                         progress: CGFloat(snapshot?.weeklyPercent ?? 0) / 100)
        drawProgressRing(center: center, radius: 27.8, width: 4.0,
                         track: NSColor(hex: 0x263A34), color: NSColor(hex: 0x4DDE9A),
                         progress: CGFloat(snapshot?.fiveHourPercent ?? 0) / 100)

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let percent = "\(snapshot?.fiveHourPercent ?? 0)%"
        percent.draw(
            in: NSRect(x: 13, y: 39, width: bounds.width - 26, height: 23),
            withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 18, weight: .semibold),
                .foregroundColor: NSColor(hex: 0xF5F7FB),
                .paragraphStyle: paragraph
            ]
        )
        "5H".draw(
            in: NSRect(x: 20, y: 28, width: bounds.width - 40, height: 13),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .medium),
                .foregroundColor: NSColor(hex: 0xAEB5C4),
                .paragraphStyle: paragraph
            ]
        )

        if isPinned {
            let dotRect = NSRect(x: bounds.maxX - 18, y: 12, width: 8, height: 8)
            NSColor(hex: 0x4DDE9A).setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
    }

    private func drawProgressRing(center: NSPoint, radius: CGFloat, width: CGFloat, track: NSColor, color: NSColor, progress: CGFloat) {
        let trackPath = NSBezierPath()
        trackPath.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        trackPath.lineWidth = width
        track.setStroke()
        trackPath.stroke()

        let value = min(1, max(0, progress))
        guard value > 0 else { return }
        let progressPath = NSBezierPath()
        progressPath.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * value, clockwise: true)
        progressPath.lineWidth = width
        progressPath.lineCapStyle = .round
        color.setStroke()
        progressPath.stroke()
    }
}

private final class DetailView: NSView {
    weak var hoverReporter: HoverReporting?
    var snapshot: DemoQuotaStore.Snapshot? { didSet { needsDisplay = true } }
    var refreshedAt = Date() { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { false }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { hoverReporter?.hoverBoundaryChanged() }
    override func mouseExited(with event: NSEvent) { hoverReporter?.hoverBoundaryChanged() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor(hex: 0x191C25, alpha: 0.985).setFill()
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14)
        card.fill()
        NSColor(hex: 0x343948, alpha: 0.9).setStroke()
        card.lineWidth = 1
        card.stroke()

        drawText("CODEX 额度", frame: NSRect(x: 16, y: 80, width: 120, height: 18), size: 13, weight: .semibold, color: NSColor(hex: 0xF5F7FB))
        drawPill("演示数据", frame: NSRect(x: 177, y: 80, width: 59, height: 18))

        let value = snapshot
        drawRow(label: "5 小时", percent: value?.fiveHourPercent ?? 0,
                countdown: formatCountdown(to: value?.fiveHourReset ?? Date(), weekly: false), y: 55)
        drawRow(label: "每周", percent: value?.weeklyPercent ?? 0,
                countdown: formatCountdown(to: value?.weeklyReset ?? Date(), weekly: true), y: 32)

        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let update = "演示数据 · 更新 \(formatter.string(from: refreshedAt))"
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        update.draw(in: NSRect(x: 30, y: 8, width: bounds.width - 60, height: 14), withAttributes: [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor(hex: 0x7F8798),
            .paragraphStyle: paragraph
        ])
    }

    private func drawRow(label: String, percent: Int, countdown: String, y: CGFloat) {
        drawText(label, frame: NSRect(x: 16, y: y, width: 57, height: 17), size: 11.5, weight: .regular, color: NSColor(hex: 0xB8BFCD))
        drawText("\(percent)%", frame: NSRect(x: 76, y: y, width: 42, height: 17), size: 11.5, weight: .semibold, color: NSColor(hex: 0xF0F3F8), monospaced: true)
        drawText(countdown, frame: NSRect(x: 124, y: y, width: 112, height: 17), size: 11, weight: .regular, color: NSColor(hex: 0xA8B0C0), alignment: .right)
    }

    private func drawPill(_ text: String, frame: NSRect) {
        NSColor(hex: 0x2A3040).setFill()
        NSBezierPath(roundedRect: frame, xRadius: 9, yRadius: 9).fill()
        drawText(text, frame: NSRect(x: frame.minX, y: frame.minY + 2, width: frame.width, height: 13), size: 9, weight: .medium, color: NSColor(hex: 0xAEB8FF), alignment: .center)
    }

    private func drawText(_ text: String, frame: NSRect, size: CGFloat, weight: NSFont.Weight, color: NSColor, monospaced: Bool = false, alignment: NSTextAlignment = .left) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        let font = monospaced ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        text.draw(in: frame, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    private func formatCountdown(to date: Date, weekly: Bool) -> String {
        let seconds = max(0, date.timeIntervalSinceNow)
        if seconds <= 0 { return "等待重置" }
        if weekly && seconds >= 86_400 {
            let totalHours = Int(ceil(seconds / 3600))
            return "\(totalHours / 24)天\(totalHours % 24)小时后"
        }
        let totalMinutes = Int(ceil(seconds / 60))
        return "\(totalMinutes / 60)小时\(totalMinutes % 60)分后"
    }
}

private final class BallPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class DetailPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private enum ExpansionState: String {
    case collapsed
    case expanding
    case expanded
    case collapsing
    case pinned
}

private enum ExpansionSide {
    case left
    case right
}

private final class HoverController: NSObject, HoverReporting {
    private let ballPanel: BallPanel
    private let detailPanel: DetailPanel
    private let ballView: BallView
    private var state: ExpansionState = .collapsed
    private var pinnedIntent = false
    private var animationTimer: Timer?
    private var hoverPollTimer: Timer?
    private var transitionGeneration = 0
    private var expandedFrame = NSRect.zero
    private var collapsedFrame = NSRect.zero

    init(ballPanel: BallPanel, detailPanel: DetailPanel, ballView: BallView) {
        self.ballPanel = ballPanel
        self.detailPanel = detailPanel
        self.ballView = ballView
        super.init()
        recalculateFrames()
        detailPanel.setFrame(collapsedFrame, display: false)
    }

    func hoverBoundaryChanged() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.018) { [weak self] in
            self?.reconcileHover()
        }
    }

    func togglePinned() {
        if pinnedIntent || state == .pinned {
            pinnedIntent = false
            ballView.isPinned = false
            if pointerInsideInteractiveUnion() {
                if state == .pinned { state = .expanded }
            } else {
                collapse()
            }
        } else {
            pinnedIntent = true
            ballView.isPinned = true
            expand()
        }
    }

    func ballMoved() {
        animationTimer?.invalidate()
        animationTimer = nil
        recalculateFrames()
        switch state {
        case .collapsed:
            detailPanel.setFrame(collapsedFrame, display: false)
        case .collapsing:
            detailPanel.setFrame(collapsedFrame, display: false)
            detailPanel.orderOut(nil)
            state = .collapsed
            stopHoverPolling()
        case .expanding, .expanded, .pinned:
            detailPanel.setFrame(expandedFrame, display: true)
            state = pinnedIntent ? .pinned : .expanded
        }
    }

    func refreshGeometryForScreens() {
        recalculateFrames()
        if state == .expanded || state == .pinned || state == .expanding {
            detailPanel.setFrame(expandedFrame, display: true)
        } else {
            detailPanel.setFrame(collapsedFrame, display: false)
        }
    }

    private func reconcileHover() {
        guard !pinnedIntent, state != .pinned else { return }
        if pointerInsideInteractiveUnion() { expand() } else { collapse() }
    }

    private func pointerInsideInteractiveUnion() -> Bool {
        let point = NSEvent.mouseLocation
        if ballPanel.frame.contains(point) { return true }
        guard detailPanel.isVisible else { return false }
        if detailPanel.frame.contains(point) { return true }
        if state == .expanding && expandedFrame.contains(point) { return true }
        return false
    }

    private func expand() {
        if state == .expanded || state == .pinned {
            state = pinnedIntent ? .pinned : .expanded
            return
        }
        recalculateFrames()
        if state == .collapsed {
            detailPanel.setFrame(collapsedFrame, display: false)
        }
        detailPanel.orderFront(nil)
        ballPanel.orderFront(nil)
        state = .expanding
        startHoverPolling()
        animateDetail(to: expandedFrame.origin, duration: Metrics.animationDuration) { [weak self] in
            guard let self else { return }
            self.state = self.pinnedIntent ? .pinned : .expanded
        }
    }

    private func collapse() {
        guard state != .collapsed, state != .collapsing, !pinnedIntent else { return }
        state = .collapsing
        animateDetail(to: collapsedFrame.origin, duration: Metrics.animationDuration) { [weak self] in
            guard let self, !self.pinnedIntent else { return }
            self.detailPanel.orderOut(nil)
            self.state = .collapsed
            self.stopHoverPolling()
        }
    }

    private func animateDetail(to target: NSPoint, duration: TimeInterval, completion: @escaping () -> Void) {
        animationTimer?.invalidate()
        transitionGeneration += 1
        let generation = transitionGeneration
        let start = detailPanel.frame.origin
        let distance = hypot(target.x - start.x, target.y - start.y)
        let fullDistance = max(1, hypot(expandedFrame.origin.x - collapsedFrame.origin.x, expandedFrame.origin.y - collapsedFrame.origin.y))
        let adjustedDuration = duration * max(0.25, min(1, distance / fullDistance))
        if distance < 0.5 {
            detailPanel.setFrameOrigin(target)
            completion()
            return
        }

        let started = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self, generation == self.transitionGeneration else {
                timer.invalidate()
                return
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let t = min(1, elapsed / adjustedDuration)
            let eased = 1 - pow(1 - t, 3)
            let point = NSPoint(
                x: start.x + (target.x - start.x) * eased,
                y: start.y + (target.y - start.y) * eased
            )
            self.detailPanel.setFrameOrigin(point)
            if t >= 1 {
                timer.invalidate()
                self.animationTimer = nil
                completion()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func recalculateFrames() {
        let ball = ballPanel.frame
        let screen = NSScreen.screens.max { lhs, rhs in
            lhs.visibleFrame.intersection(ball).area < rhs.visibleFrame.intersection(ball).area
        } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? ball.insetBy(dx: -1000, dy: -1000)
        let roomOnLeft = ball.minX - visible.minX
        let side: ExpansionSide = roomOnLeft >= Metrics.detailSize.width ? .left : .right
        var expandedOrigin = NSPoint(
            x: side == .left ? ball.minX - Metrics.detailSize.width : ball.maxX,
            y: ball.midY - Metrics.detailSize.height / 2
        )
        expandedOrigin.y = min(max(expandedOrigin.y, visible.minY), visible.maxY - Metrics.detailSize.height)
        expandedFrame = NSRect(origin: expandedOrigin, size: Metrics.detailSize)
        let shift = side == .left ? Metrics.slideDistance : -Metrics.slideDistance
        collapsedFrame = NSRect(origin: NSPoint(x: expandedOrigin.x + shift, y: expandedOrigin.y), size: Metrics.detailSize)
    }

    private func startHoverPolling() {
        guard hoverPollTimer == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.reconcileHover()
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverPollTimer = timer
    }

    private func stopHoverPolling() {
        hoverPollTimer?.invalidate()
        hoverPollTimer = nil
    }
}

private final class QuotaEditorView: NSView {
    let fivePercent = NSTextField(string: "59")
    let fiveHours = NSTextField(string: "2")
    let fiveMinutes = NSTextField(string: "38")
    let weeklyPercent = NSTextField(string: "94")
    let weeklyDays = NSTextField(string: "6")
    let weeklyHours = NSTextField(string: "17")
    let weeklyMinutes = NSTextField(string: "0")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func configure() {
        addLabel("5 小时剩余", x: 0, y: 132, width: 105)
        addField(fivePercent, x: 120, y: 128, width: 55)
        addLabel("%", x: 181, y: 132, width: 20)

        addLabel("5 小时重置", x: 0, y: 94, width: 105)
        addField(fiveHours, x: 120, y: 90, width: 50)
        addLabel("小时", x: 176, y: 94, width: 38)
        addField(fiveMinutes, x: 220, y: 90, width: 50)
        addLabel("分钟", x: 276, y: 94, width: 38)

        addLabel("每周剩余", x: 0, y: 56, width: 105)
        addField(weeklyPercent, x: 120, y: 52, width: 55)
        addLabel("%", x: 181, y: 56, width: 20)

        addLabel("每周重置", x: 0, y: 18, width: 105)
        addField(weeklyDays, x: 120, y: 14, width: 42)
        addLabel("天", x: 168, y: 18, width: 20)
        addField(weeklyHours, x: 194, y: 14, width: 42)
        addLabel("时", x: 242, y: 18, width: 20)
        addField(weeklyMinutes, x: 268, y: 14, width: 42)
        addLabel("分", x: 316, y: 18, width: 20)
    }

    func populate(from snapshot: DemoQuotaStore.Snapshot) {
        fivePercent.stringValue = "\(snapshot.fiveHourPercent)"
        weeklyPercent.stringValue = "\(snapshot.weeklyPercent)"
        let fiveTotalMinutes = max(0, Int(ceil(snapshot.fiveHourReset.timeIntervalSinceNow / 60)))
        fiveHours.stringValue = "\(fiveTotalMinutes / 60)"
        fiveMinutes.stringValue = "\(fiveTotalMinutes % 60)"
        let weeklyTotalMinutes = max(0, Int(ceil(snapshot.weeklyReset.timeIntervalSinceNow / 60)))
        weeklyDays.stringValue = "\(weeklyTotalMinutes / (24 * 60))"
        weeklyHours.stringValue = "\((weeklyTotalMinutes / 60) % 24)"
        weeklyMinutes.stringValue = "\(weeklyTotalMinutes % 60)"
    }

    private func addLabel(_ value: String, x: CGFloat, y: CGFloat, width: CGFloat) {
        let label = NSTextField(labelWithString: value)
        label.frame = NSRect(x: x, y: y, width: width, height: 18)
        addSubview(label)
    }

    private func addField(_ field: NSTextField, x: CGFloat, y: CGFloat, width: CGFloat) {
        field.frame = NSRect(x: x, y: y, width: width, height: 24)
        field.alignment = .right
        addSubview(field)
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = DemoQuotaStore()
    private var ballPanel: BallPanel!
    private var detailPanel: DetailPanel!
    private var ballView: BallView!
    private var detailView: DetailView!
    private var hoverController: HoverController!
    private var refreshTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        createPanels()
        wireInteractions()
        refreshDisplay()
        scheduleTenSecondRefresh()
        ballPanel.orderFrontRegardless()
        NotificationCenter.default.addObserver(self, selector: #selector(screenLayoutChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
    }

    private func createPanels() {
        let ballOrigin = restoredBallOrigin()
        ballPanel = BallPanel(
            contentRect: NSRect(origin: ballOrigin, size: Metrics.ballSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configure(panel: ballPanel)
        ballPanel.level = .statusBar
        ballPanel.hasShadow = false
        ballPanel.ignoresMouseEvents = false
        ballView = BallView(frame: NSRect(origin: .zero, size: Metrics.ballSize))
        ballPanel.contentView = ballView

        detailPanel = DetailPanel(
            contentRect: NSRect(origin: .zero, size: Metrics.detailSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configure(panel: detailPanel)
        detailPanel.level = .floating
        detailPanel.hasShadow = true
        detailPanel.ignoresMouseEvents = false
        detailView = DetailView(frame: NSRect(origin: .zero, size: Metrics.detailSize))
        detailPanel.contentView = detailView

        hoverController = HoverController(ballPanel: ballPanel, detailPanel: detailPanel, ballView: ballView)
        ballView.hoverReporter = hoverController
        detailView.hoverReporter = hoverController
    }

    private func configure(panel: NSPanel) {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
    }

    private func wireInteractions() {
        ballView.onTogglePinned = { [weak self] in self?.hoverController.togglePinned() }
        ballView.onMove = { [weak self] in self?.hoverController.ballMoved() }
        ballView.onMoveEnded = { [weak self] in self?.saveBallOrigin() }
        ballView.onEdit = { [weak self] in self?.showEditor() }
        ballView.onQuit = { NSApp.terminate(nil) }
        store.onChange = { [weak self] in self?.refreshDisplay() }
    }

    private func refreshDisplay() {
        let snapshot = store.snapshot
        ballView.snapshot = snapshot
        detailView.snapshot = snapshot
        detailView.refreshedAt = Date()
    }

    private func scheduleTenSecondRefresh() {
        refreshTimer?.invalidate()
        let repeating = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            self?.refreshDisplay()
        }
        RunLoop.main.add(repeating, forMode: .common)
        refreshTimer = repeating
    }

    private func showEditor() {
        NSApp.activate(ignoringOtherApps: true)
        let editor = QuotaEditorView(frame: NSRect(x: 0, y: 0, width: 350, height: 158))
        editor.populate(from: store.snapshot)
        let alert = NSAlert()
        alert.messageText = "编辑演示额度"
        alert.informativeText = "数据只保存到本机 UserDefaults；不会读取 ChatGPT/Codex 登录 Cookie 或私有账户接口。"
        alert.alertStyle = .informational
        alert.accessoryView = editor
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        guard let fivePercent = Int(editor.fivePercent.stringValue),
              let fiveHours = Int(editor.fiveHours.stringValue),
              let fiveMinutes = Int(editor.fiveMinutes.stringValue),
              let weeklyPercent = Int(editor.weeklyPercent.stringValue),
              let weeklyDays = Int(editor.weeklyDays.stringValue),
              let weeklyHours = Int(editor.weeklyHours.stringValue),
              let weeklyMinutes = Int(editor.weeklyMinutes.stringValue),
              (0...100).contains(fivePercent), (0...100).contains(weeklyPercent),
              fiveHours >= 0, (0...59).contains(fiveMinutes),
              weeklyDays >= 0, (0...23).contains(weeklyHours), (0...59).contains(weeklyMinutes) else {
            NSSound.beep()
            let error = NSAlert()
            error.messageText = "输入无效"
            error.informativeText = "百分比应为 0–100；分钟应为 0–59；每周小时应为 0–23。"
            error.runModal()
            return
        }
        store.update(
            fivePercent: fivePercent,
            weeklyPercent: weeklyPercent,
            fiveResetAfter: TimeInterval((fiveHours * 60 + fiveMinutes) * 60),
            weeklyResetAfter: TimeInterval(((weeklyDays * 24 + weeklyHours) * 60 + weeklyMinutes) * 60)
        )
    }

    private func restoredBallOrigin() -> NSPoint {
        let defaults = UserDefaults.standard
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        guard defaults.object(forKey: "ball.origin.x") != nil,
              defaults.object(forKey: "ball.origin.y") != nil else {
            return NSPoint(x: visible.maxX - Metrics.ballSize.width - 24, y: visible.maxY - Metrics.ballSize.height - 70)
        }
        let x = defaults.double(forKey: "ball.origin.x")
        let y = defaults.double(forKey: "ball.origin.y")
        return NSPoint(
            x: min(max(CGFloat(x), visible.minX), visible.maxX - Metrics.ballSize.width),
            y: min(max(CGFloat(y), visible.minY), visible.maxY - Metrics.ballSize.height)
        )
    }

    private func saveBallOrigin() {
        UserDefaults.standard.set(ballPanel.frame.origin.x, forKey: "ball.origin.x")
        UserDefaults.standard.set(ballPanel.frame.origin.y, forKey: "ball.origin.y")
    }

    @objc private func screenLayoutChanged() {
        let visible = ballPanel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        if let visible, !visible.intersects(ballPanel.frame) {
            let origin = NSPoint(x: visible.maxX - Metrics.ballSize.width - 24, y: visible.maxY - Metrics.ballSize.height - 70)
            ballPanel.setFrameOrigin(origin)
            saveBallOrigin()
        }
        hoverController.refreshGeometryForScreens()
    }
}

private extension NSRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
