import AppKit
import ProxLockCore

/// One bar from far away (left) to at the desk (right). It shows both limits and the live signal, and
/// its handles and the gap between them can be dragged.
///
/// The bar never changes a limit itself. It reports how far a drag has moved since the mouse went down,
/// or an arrow key press, and draws whatever limits it is given back.
final class ProximityRangeBarView: NSView {
    enum Part: CaseIterable {
        case gap, lock, unlock // back to front
    }

    static let minDbm: Double = -100
    static let maxDbm: Double = -35
    static let height: CGFloat = 54
    static let knobDiameter: CGFloat = 24
    /// The knob view is a little larger than the knob, to leave room for its shadow.
    private static let knobViewSize: CGFloat = 30
    private static let trackCenterY: CGFloat = 15
    private static let trackHeight: CGFloat = 6

    private(set) var lockThreshold = -75
    private(set) var unlockThreshold = -65
    private(set) var signal: Double?
    private(set) var zone: RangeZone = .neutral
    private(set) var suggestion: RangeSuggestion?
    /// Height from 0 to 1 for each dBm on the bar, from weak to strong.
    private(set) var signalShape: [Double] = []
    private var shapeCounts: [Int: Int] = [:]

    var onDragBegan: (() -> Void)?
    /// Whole dB moved since the mouse went down, positive towards the desk.
    var onDragMoved: ((Part, Int) -> Void)?
    var onDragEnded: (() -> Void)?
    /// An arrow key or VoiceOver moved a part by one dBm.
    var onNudge: ((Part, Int) -> Void)?

    let lockHandle = RangeBarPartView(part: .lock)
    let unlockHandle = RangeBarPartView(part: .unlock)
    let gapHandle = RangeBarPartView(part: .gap)

    private var drag: (part: Part, originX: CGFloat, delta: Int)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        for part in Part.allCases {
            let handle = handle(for: part)
            handle.bar = self
            addSubview(handle)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        updateAccessibility()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(lockThreshold: Int, unlockThreshold: Int, signal: Double?, zone: RangeZone) {
        let limitsChanged = lockThreshold != self.lockThreshold || unlockThreshold != self.unlockThreshold
        guard limitsChanged || signal != self.signal || zone != self.zone else { return }
        self.lockThreshold = lockThreshold
        self.unlockThreshold = unlockThreshold
        self.signal = signal
        self.zone = zone
        if limitsChanged {
            positionHandles()
            window?.invalidateCursorRects(for: gapHandle)
        }
        updateAccessibility()
        needsDisplay = true
    }

    /// Marks suggested limits, over the shape of the signal they come from.
    func showSuggestion(_ suggestion: RangeSuggestion?, counts: [Int: Int]) {
        guard suggestion != self.suggestion || counts != shapeCounts else { return }
        self.suggestion = suggestion
        shapeCounts = counts
        signalShape = Self.shape(of: counts)
        needsDisplay = true
    }

    /// Smooths the counts a little, so a few hours of readings already give a calm curve.
    static func shape(of counts: [Int: Int]) -> [Double] {
        let smoothed = LearnedSignal.dbmRange.map { dbm in
            (-4...4).reduce(0.0) { sum, offset in
                sum + Double(counts[dbm + offset] ?? 0) * exp(-Double(offset * offset) / 4.5)
            }
        }
        guard let peak = smoothed.max(), peak > 0 else { return [] }
        return smoothed.map { $0 / peak }
    }

    func handle(for part: Part) -> RangeBarPartView {
        switch part {
        case .lock: return lockHandle
        case .unlock: return unlockHandle
        case .gap: return gapHandle
        }
    }

    // MARK: Geometry

    func x(forDbm dbm: Double) -> CGFloat {
        let clamped = min(max(dbm, Self.minDbm), Self.maxDbm)
        return bounds.width * CGFloat((clamped - Self.minDbm) / (Self.maxDbm - Self.minDbm))
    }

    override func layout() {
        super.layout()
        positionHandles()
    }

    private func positionHandles() {
        let lockX = x(forDbm: Double(lockThreshold))
        let unlockX = x(forDbm: Double(unlockThreshold))
        let size = Self.knobViewSize
        for (handle, center) in [(lockHandle, lockX), (unlockHandle, unlockX)] {
            handle.frame = NSRect(x: center - size / 2, y: Self.trackCenterY - size / 2, width: size, height: size)
        }
        // Full height, so the gap can still be grabbed above the handles when they are close together.
        gapHandle.frame = NSRect(x: lockX, y: 0, width: unlockX - lockX, height: bounds.height)
    }

    /// Where the signal's label is drawn. It stays inside the bar when the needle is at either end.
    func pillRect(for text: NSAttributedString) -> NSRect {
        let size = text.size()
        let width = ceil(size.width) + 14
        let height: CGFloat = 19
        let center = min(max(x(forDbm: signal ?? Self.minDbm), width / 2), bounds.width - width / 2)
        return NSRect(x: center - width / 2, y: bounds.height - height, width: width, height: height)
    }

    var signalText: NSAttributedString? {
        guard let signal else { return nil }
        return NSAttributedString(string: SignalText.dbm(Int(signal.rounded())), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: zone.pillTextColor
        ])
    }

    // MARK: Drawing

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let lockX = x(forDbm: Double(lockThreshold))
        let unlockX = x(forDbm: Double(unlockThreshold))
        let track = NSRect(
            x: 0, y: Self.trackCenterY - Self.trackHeight / 2,
            width: bounds.width, height: Self.trackHeight
        )

        drawSignalShape(above: track.midY)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: track, xRadius: Self.trackHeight / 2, yRadius: Self.trackHeight / 2).addClip()
        let segments: [(RangeZone, CGFloat, CGFloat)] = [
            (.red, 0, lockX), (.yellow, lockX, unlockX), (.green, unlockX, bounds.width)
        ]
        for (segment, from, to) in segments {
            segment.trackColor(isActive: segment == zone).setFill()
            NSRect(x: from, y: track.minY, width: to - from, height: track.height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        if let suggestion {
            PopoverColor.suggestion.setFill()
            for limit in [suggestion.suggestedLock, suggestion.suggestedUnlock] {
                let mark = NSRect(x: x(forDbm: Double(limit)) - 1, y: 0, width: 2, height: 32)
                NSBezierPath(roundedRect: mark, xRadius: 1, yRadius: 1).fill()
            }
        }

        guard let signal, let signalText else { return }
        let needleWidth: CGFloat = 2.5
        let needleX = min(max(x(forDbm: signal) - needleWidth / 2, 0), bounds.width - needleWidth)
        let needle = NSRect(x: needleX, y: 2, width: needleWidth, height: 29)
        zone.needleColor.setFill()
        NSBezierPath(roundedRect: needle, xRadius: needleWidth / 2, yRadius: needleWidth / 2).fill()

        let pill = pillRect(for: signalText)
        zone.pillFillColor.setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        let ring = NSBezierPath(
            roundedRect: pill.insetBy(dx: 0.5, dy: 0.5),
            xRadius: pill.height / 2 - 0.5, yRadius: pill.height / 2 - 0.5
        )
        zone.pillRingColor.setStroke()
        ring.stroke()
        let textSize = signalText.size()
        signalText.draw(at: NSPoint(x: pill.midX - textSize.width / 2, y: pill.midY - textSize.height / 2))
    }

    private func drawSignalShape(above baseline: CGFloat) {
        guard !signalShape.isEmpty else { return }
        let height: CGFloat = 19 // stays below the signal's label
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 0, y: baseline))
        for (dbm, share) in zip(LearnedSignal.dbmRange, signalShape) {
            path.line(to: NSPoint(x: x(forDbm: Double(dbm)), y: baseline + height * CGFloat(share)))
        }
        path.line(to: NSPoint(x: bounds.width, y: baseline))
        path.close()
        PopoverColor.signalShape.setFill()
        path.fill()
    }

    // MARK: Dragging

    fileprivate func beginDrag(_ part: Part, at x: CGFloat) {
        guard drag == nil else { return }
        drag = (part, x, 0)
        onDragBegan?()
    }

    fileprivate func continueDrag(at x: CGFloat) {
        guard let drag, bounds.width > 0 else { return }
        let dbPerPoint = (Self.maxDbm - Self.minDbm) / Double(bounds.width)
        let delta = Int((Double(x - drag.originX) * dbPerPoint).rounded())
        guard delta != drag.delta else { return }
        self.drag?.delta = delta
        onDragMoved?(drag.part, delta)
    }

    fileprivate func endDrag() {
        guard drag != nil else { return }
        drag = nil
        onDragEnded?()
    }

    /// Forgets a drag whose mouse button is still down, because the popover closed under it.
    func cancelDrag() {
        drag = nil
    }

    // MARK: Accessibility

    private func updateAccessibility() {
        let place: String
        switch zone {
        case .green: place = ", in range"
        case .yellow: place = ", near the edge of range"
        case .red: place = ", out of range"
        case .neutral: place = ""
        }
        let reading = signal.map { SignalText.dbm(Int($0.rounded())) + place } ?? "no signal"
        setAccessibilityLabel("iPhone signal: \(reading)")

        let lock = SignalText.dbm(lockThreshold)
        let unlock = SignalText.dbm(unlockThreshold)
        lockHandle.describe(value: lockThreshold, text: lock, range: ProxLockConfig.lockThresholdRange)
        unlockHandle.describe(value: unlockThreshold, text: unlock, range: ProxLockConfig.unlockThresholdRange)
        gapHandle.describe(
            value: lockThreshold,
            text: "\(unlockThreshold - lockThreshold) dB, from \(lock) to \(unlock)",
            range: ProxLockConfig.lockThresholdRange
        )
    }
}

/// A part of the bar that can be dragged, or moved with the arrow keys: a round handle, or the gap.
final class RangeBarPartView: NSView {
    let part: ProximityRangeBarView.Part
    fileprivate weak var bar: ProximityRangeBarView?
    /// Shown once the keyboard is used, not after a click.
    private var showsFocus = false {
        didSet { if showsFocus != oldValue { needsDisplay = true } }
    }

    fileprivate init(part: ProximityRangeBarView.Part) {
        self.part = part
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        switch part {
        case .lock:
            setAccessibilityLabel("Lock below")
            toolTip = "Your Mac locks when the signal is weaker than this"
        case .unlock:
            setAccessibilityLabel("Unlock above")
            toolTip = "Your Mac unlocks when the signal is stronger than this"
        case .gap:
            setAccessibilityLabel("Gap, moves both limits")
            toolTip = "Drag to move both limits"
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    fileprivate func describe(value: Int, text: String, range: ClosedRange<Int>) {
        let changed = accessibilityValueDescription() != text
        setAccessibilityValue(NSNumber(value: value))
        setAccessibilityValueDescription(text)
        setAccessibilityMinValue(NSNumber(value: range.lowerBound))
        setAccessibilityMaxValue(NSNumber(value: range.upperBound))
        if changed, window != nil {
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }

    private var knobRect: NSRect {
        let diameter = ProximityRangeBarView.knobDiameter
        return NSRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2, width: diameter, height: diameter)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard part != .gap else {
            if showsFocus {
                drawFocus(NSBezierPath(roundedRect: NSRect(x: 0, y: 8, width: bounds.width, height: 14), xRadius: 4, yRadius: 4))
            }
            return
        }

        let knob = NSBezierPath(ovalIn: knobRect)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.30)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 3
        shadow.set()
        NSColor.adaptive(0xFFFFFF, 0xECEEF1).setFill()
        knob.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.black.withAlphaComponent(0.16).setStroke()
        let edge = NSBezierPath(ovalIn: knobRect.insetBy(dx: 0.25, dy: 0.25))
        edge.lineWidth = 0.5
        edge.stroke()

        // The knob is light in Dark Mode too, so its symbol has one colour.
        let symbol = part == .lock ? "lock.fill" : "lock.open.fill"
        let tint = part == .lock
            ? NSColor(srgbRed: 0.776, green: 0.157, blue: 0.157, alpha: 1)
            : NSColor(srgbRed: 0.106, green: 0.498, blue: 0.212, alpha: 1)
        let configuration = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) {
            image.draw(in: NSRect(
                x: knobRect.midX - image.size.width / 2, y: knobRect.midY - image.size.height / 2,
                width: image.size.width, height: image.size.height
            ))
        }
        if showsFocus {
            drawFocus(NSBezierPath(ovalIn: knobRect.insetBy(dx: -1, dy: -1)))
        }
    }

    private func drawFocus(_ path: NSBezierPath) {
        NSColor.keyboardFocusIndicatorColor.setStroke()
        path.lineWidth = 2.5
        path.stroke()
    }

    // MARK: Mouse

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        guard part != .gap, let superview else { return hit }
        return NSBezierPath(ovalIn: knobRect).contains(convert(point, from: superview)) ? hit : nil
    }

    override func resetCursorRects() {
        if part == .gap {
            addCursorRect(bounds, cursor: .openHand)
        } else {
            addCursorRect(knobRect, cursor: .resizeLeftRight)
        }
    }

    override func mouseDown(with event: NSEvent) {
        showsFocus = false
        guard let bar else { return }
        bar.beginDrag(part, at: bar.convert(event.locationInWindow, from: nil).x)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let bar else { return }
        bar.continueDrag(at: bar.convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) {
        bar?.endDrag()
    }

    // MARK: Keyboard and VoiceOver

    override var acceptsFirstResponder: Bool { true }

    /// Like the system's own sliders: Tab stops here only with keyboard navigation turned on. Otherwise
    /// opening the popover would put the arrow keys on a limit.
    override var canBecomeKeyView: Bool { super.canBecomeKeyView && NSApp.isFullKeyboardAccessEnabled }

    override func becomeFirstResponder() -> Bool {
        showsFocus = NSApp.currentEvent?.type == .keyDown
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        showsFocus = false
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        let step: Int
        switch event.specialKey {
        case NSEvent.SpecialKey.leftArrow, NSEvent.SpecialKey.downArrow: step = -1
        case NSEvent.SpecialKey.rightArrow, NSEvent.SpecialKey.upArrow: step = 1
        default:
            super.keyDown(with: event)
            return
        }
        showsFocus = true
        bar?.onNudge?(part, step)
    }

    override func accessibilityPerformIncrement() -> Bool {
        bar?.onNudge?(part, 1)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        bar?.onNudge?(part, -1)
        return true
    }
}
