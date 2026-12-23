import AppKit
import Foundation
import ProxLockCore

@MainActor
public protocol ProxLockPopoverCoordinating: AnyObject {
    var snapshot: ProxLockSnapshot { get }
    var discoveredDevices: [DiscoveredBleDevice] { get }
    var lastStatusWarning: String? { get }
    var hasSavedPassword: Bool { get }
    var isAccessibilityTrusted: Bool { get }
    var isLaunchAtLoginEnabled: Bool { get }
    var isAutoUpdateEnabled: Bool { get }
    var updateState: ProxLockUpdateState { get }
    var pairingState: TargetPairingState { get }

    func refreshDeviceScan()
    func selectDevice(id: UUID?, name: String?)
    func updateConfig(_ transform: (inout ProxLockConfig) -> Void)
    /// While a lock or unlock limit is being dragged, the Mac must not lock.
    func setThresholdDragActive(_ active: Bool)
    func setPauseMode(until: Date?, active: Bool)
    func setLaunchAtLogin(_ enabled: Bool) throws
    func setAutoUpdate(_ enabled: Bool)
    func saveLoginPassword(utf8Bytes: inout [UInt8]) throws
    func clearLoginPassword() throws
    func openBluetoothSettings()
    func openBluetoothPrivacySettings()
    func openAccessibilitySettings()
    func handleUpdateAction()
    func describeError(_ error: Error) -> String
}

// MARK: - Native Styled Surfaces & Controls

/// Concentric 12pt-radius rounded card container using pure Auto Layout and appearance-aware drawing.
final class CardView: NSView {
    private let cornerRadius: CGFloat

    init(
        content: NSView,
        horizontalInset: CGFloat = 12,
        verticalInset: CGFloat = 10,
        cornerRadius: CGFloat = 12
    ) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)

        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)

        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: verticalInset),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalInset),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalInset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalInset)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let cardRect = bounds.insetBy(dx: 0.25, dy: 0.25)
        guard cardRect.width > 0, cardRect.height > 0 else { return }

        let path = NSBezierPath(roundedRect: cardRect, xRadius: cornerRadius, yRadius: cornerRadius)
        NSColor.controlBackgroundColor.withAlphaComponent(0.72).setFill()
        path.fill()

        NSColor.separatorColor.withAlphaComponent(0.35).setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }
}

/// Subtle 0.5pt hairline divider inside cards.
final class HairlineDivider: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.withAlphaComponent(0.55).setFill()
        NSRect(x: 0, y: 0.25, width: bounds.width, height: 0.5).fill()
    }
}

/// Compact capsule status pill (6pt status dot + crisp semibold label on subtle tinted surface).
final class StatusPillView: NSView {
    private let dotView = NSView()
    private let label = NSTextField(labelWithString: "Setup")

    var tintColor: NSColor = .systemOrange {
        didSet {
            label.textColor = tintColor
            needsDisplay = true
        }
    }

    var text: String = "Setup" {
        didSet {
            label.stringValue = text
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)

        dotView.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)

        addSubview(dotView)
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 20),
            dotView.widthAnchor.constraint(equalToConstant: 6),
            dotView.heightAnchor.constraint(equalToConstant: 6),
            dotView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            dotView.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -0.5)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let radius = bounds.height / 2.0
        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        tintColor.withAlphaComponent(0.13).setFill()
        bgPath.fill()

        let dotRect = dotView.frame
        if dotRect.width > 0 {
            tintColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
    }
}

/// Interactive status chip button for the compact 3-chip health strip (Bluetooth, Access, Password).
final class StatusChipButton: NSControl {
    enum HealthTone {
        case ready
        case attention
        case error
        case neutral
    }

    private let symbolView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let dotView = NSView()
    private var isPressed = false {
        didSet { needsDisplay = true }
    }

    var tone: HealthTone = .neutral {
        didSet {
            updateColors()
            needsDisplay = true
        }
    }

    init(title: String, symbolName: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.required, for: .vertical)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        dotView.translatesAutoresizingMaskIntoConstraints = false

        symbolView.translatesAutoresizingMaskIntoConstraints = false
        let config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
        symbolView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(config)
        symbolView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        let stack = NSStackView(views: [dotView, symbolView, titleLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            dotView.widthAnchor.constraint(equalToConstant: 5.5),
            dotView.heightAnchor.constraint(equalToConstant: 5.5),
            symbolView.widthAnchor.constraint(equalToConstant: 12),
            symbolView.heightAnchor.constraint(equalToConstant: 12),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6)
        ])

        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var accentColor: NSColor {
        switch tone {
        case .ready:
            return .systemGreen
        case .attention:
            return .systemOrange
        case .error:
            return .systemRed
        case .neutral:
            return .secondaryLabelColor
        }
    }

    private func updateColors() {
        switch tone {
        case .ready:
            symbolView.contentTintColor = .secondaryLabelColor
            titleLabel.textColor = .labelColor
        case .attention:
            symbolView.contentTintColor = .systemOrange
            titleLabel.textColor = .labelColor
        case .error:
            symbolView.contentTintColor = .systemRed
            titleLabel.textColor = .labelColor
        case .neutral:
            symbolView.contentTintColor = .secondaryLabelColor
            titleLabel.textColor = .secondaryLabelColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let rect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)

        let fillColor: NSColor
        let borderColor: NSColor
        switch tone {
        case .ready, .neutral:
            fillColor = NSColor.controlBackgroundColor.withAlphaComponent(isPressed ? 0.95 : 0.72)
            borderColor = NSColor.separatorColor.withAlphaComponent(0.35)
        case .attention:
            fillColor = NSColor.systemOrange.withAlphaComponent(isPressed ? 0.20 : 0.11)
            borderColor = NSColor.systemOrange.withAlphaComponent(0.35)
        case .error:
            fillColor = NSColor.systemRed.withAlphaComponent(isPressed ? 0.20 : 0.11)
            borderColor = NSColor.systemRed.withAlphaComponent(0.35)
        }

        fillColor.setFill()
        path.fill()
        borderColor.setStroke()
        path.lineWidth = 0.5
        path.stroke()

        let dotRect = convert(dotView.bounds, from: dotView)
        if dotRect.width > 0 {
            accentColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        guard isEnabled, wasPressed else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            sendAction(action, to: target)
        }
    }
}

/// Clean disclosure toggle bar for the collapsible `Settings` section.
final class SettingsDisclosureButton: NSControl {
    private let titleLabel = NSTextField(labelWithString: "Settings")
    private let chevronView = NSImageView()
    private var isPressed = false {
        didSet { needsDisplay = true }
    }

    var isExpanded: Bool = false {
        didSet {
            updateChevron()
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.required, for: .vertical)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.imageScaling = .scaleProportionallyDown

        addSubview(titleLabel)
        addSubview(chevronView)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 12),
            chevronView.heightAnchor.constraint(equalToConstant: 12)
        ])

        setAccessibilityRole(.disclosureTriangle)
        setAccessibilityLabel("Settings")
        updateChevron()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateChevron() {
        let symbol = isExpanded ? "chevron.down" : "chevron.right"
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        chevronView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: isExpanded ? "Collapse" : "Expand")?
            .withSymbolConfiguration(config)
        chevronView.contentTintColor = .tertiaryLabelColor
        titleLabel.textColor = isExpanded ? .labelColor : .secondaryLabelColor
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isPressed {
            let path = NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7)
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            path.fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        guard isEnabled, wasPressed else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            sendAction(action, to: target)
        }
    }
}

/// Quiet inline footer button that supports either subtle text styling or a compact emerald pill
/// when an update is available.
final class QuietFooterButton: NSControl {
    private let label = NSTextField(labelWithString: "")
    private var isPressed = false {
        didSet { needsDisplay = true }
    }

    var title: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            setAccessibilityLabel(newValue)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    var isHighlightedPill: Bool = false {
        didSet {
            updateLabelStyle()
            needsDisplay = true
        }
    }

    override var isEnabled: Bool {
        didSet {
            updateLabelStyle()
            needsDisplay = true
        }
    }

    init(title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = title
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -0.5)
        ])

        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        updateLabelStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateLabelStyle() {
        if isHighlightedPill {
            label.font = .systemFont(ofSize: 10.5, weight: .semibold)
            label.textColor = isEnabled ? .systemGreen : .tertiaryLabelColor
        } else {
            label.font = .systemFont(ofSize: 11, weight: .medium)
            label.textColor = isEnabled ? .secondaryLabelColor : .tertiaryLabelColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isHighlightedPill {
            let radius = bounds.height / 2.0
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
            NSColor.systemGreen.withAlphaComponent(isPressed ? 0.24 : 0.14).setFill()
            path.fill()
            NSColor.systemGreen.withAlphaComponent(0.35).setStroke()
            path.lineWidth = 0.5
            path.stroke()
        } else if isPressed {
            let path = NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5)
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            path.fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        guard isEnabled, wasPressed else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            sendAction(action, to: target)
        }
    }
}

/// Refined CoreGraphics RSSI capsule meter with crisp Lock and Unlock threshold tick marks.
final class RssiMeterView: NSView {
    private let minDbm: Double = -100.0
    private let maxDbm: Double = -35.0

    var smoothedRssi: Double? {
        didSet { needsDisplay = true }
    }
    var lockThreshold: Int = -75 {
        didSet { needsDisplay = true }
    }
    var unlockThreshold: Int = -65 {
        didSet { needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 12)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let trackHeight: CGFloat = 6
        let trackY = (bounds.height - trackHeight) / 2.0
        let trackRect = NSRect(x: 0, y: trackY, width: bounds.width, height: trackHeight)
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: trackHeight / 2.0, yRadius: trackHeight / 2.0)
        NSColor.labelColor.withAlphaComponent(0.11).setFill()
        trackPath.fill()

        if let rssi = smoothedRssi {
            let fraction = normalized(rssi)
            let fillWidth = max(trackHeight, trackRect.width * fraction)
            let fillRect = NSRect(x: trackRect.minX, y: trackRect.minY, width: fillWidth, height: trackRect.height)
            let fillColor: NSColor
            if rssi >= Double(unlockThreshold) {
                fillColor = .systemGreen
            } else if rssi >= Double(lockThreshold) {
                fillColor = .systemOrange
            } else {
                fillColor = .systemRed
            }
            fillColor.setFill()
            NSBezierPath(roundedRect: fillRect, xRadius: trackHeight / 2.0, yRadius: trackHeight / 2.0).fill()
        }

        drawMarker(at: Double(lockThreshold), color: .systemRed.withAlphaComponent(0.85), in: bounds)
        drawMarker(at: Double(unlockThreshold), color: .systemGreen.withAlphaComponent(0.9), in: bounds)
    }

    private func normalized(_ dbm: Double) -> CGFloat {
        let clamped = min(max(dbm, minDbm), maxDbm)
        return CGFloat((clamped - minDbm) / (maxDbm - minDbm))
    }

    private func drawMarker(at dbm: Double, color: NSColor, in rect: NSRect) {
        let x = rect.minX + rect.width * normalized(dbm)
        let marker = NSRect(x: x - 0.75, y: rect.minY + 1, width: 1.5, height: rect.height - 2)
        color.setFill()
        NSBezierPath(roundedRect: marker, xRadius: 0.75, yRadius: 0.75).fill()
    }
}

/// Tells a mouse drag from other changes, and reports when the drag begins and ends.
final class ThresholdSlider: NSSlider {
    var isDragging = false
    var onDragBegan: (() -> Void)?
    var onDragEnded: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        isDragging = true
        onDragBegan?()
        super.mouseDown(with: event) // tracks the drag and returns when the mouse is released
        isDragging = false
        onDragEnded?()
    }
}

// MARK: - PopoverViewController

@MainActor
public final class PopoverViewController: NSViewController, NSMenuDelegate {
    public static let popoverWidth: CGFloat = 332
    private static let outerInset: CGFloat = 14
    private static let contentWidth: CGFloat = popoverWidth - (outerInset * 2)
    private static let cardHorizontalInset: CGFloat = 12
    private static let cardVerticalInset: CGFloat = 10
    private static let cardInnerWidth: CGFloat = contentWidth - (cardHorizontalInset * 2)

    private let coordinator: any ProxLockPopoverCoordinating

    public var onPreferredContentSizeChanged: ((NSSize) -> Void)?
    public var onSettingsExpandedChanged: ((Bool) -> Void)?

    let mainStack = NSStackView()
    private var headerStack: NSStackView?
    private var settingsStack: NSStackView?
    private var settingsCard: CardView?
    private var footerRow: NSStackView?

    // Hero card controls
    let deviceTitleLabel = NSTextField(labelWithString: "No iPhone")
    let statusPill = StatusPillView()
    let rssiMeter = RssiMeterView()
    let rssiDetailLabel = NSTextField(labelWithString: "Choose iPhone")
    let pairingStatusLabel = NSTextField(labelWithString: "")
    let bluetoothSettingsButton = NSButton(title: "Bluetooth…", target: nil, action: nil)
    private var pairingRow: NSStackView?
    let unlockErrorLabel = NSTextField(wrappingLabelWithString: "")

    // Always-visible controls
    let pauseControl = NSSegmentedControl(labels: ["Active", "1h", "Paused"], trackingMode: .selectOne, target: nil, action: nil)
    let btChip = StatusChipButton(title: "Bluetooth", symbolName: "dot.radiowaves.left.and.right")
    let axChip = StatusChipButton(title: "Access", symbolName: "hand.raised")
    let pwChip = StatusChipButton(title: "Password", symbolName: "key.fill")
    let settingsToggleButton = SettingsDisclosureButton()

    // Collapsible Settings controls
    let devicePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let scanButton = NSButton(frame: .zero)
    let forgetButton = NSButton(frame: .zero)

    let lockSlider = ThresholdSlider(value: -75, minValue: -95, maxValue: -50, target: nil, action: nil)
    let lockValueLabel = NSTextField(labelWithString: "-75 dBm")
    let unlockSlider = ThresholdSlider(value: -65, minValue: -90, maxValue: -40, target: nil, action: nil)
    let unlockValueLabel = NSTextField(labelWithString: "-65 dBm")
    let delaySlider = NSSlider(value: 3, minValue: 1, maxValue: 30, target: nil, action: nil)
    let delayValueLabel = NSTextField(labelWithString: "3s")

    let walkAwayControl = NSSegmentedControl(labels: ["Lock + Sleep", "Screensaver"], trackingMode: .selectOne, target: nil, action: nil)
    let manualGuardSwitch = NSSwitch()
    let activityGuardSwitch = NSSwitch()
    let launchAtLoginSwitch = NSSwitch()
    let autoUpdateSwitch = NSSwitch()
    let clearPasswordButton = NSButton(title: "Clear", target: nil, action: nil)
    private var clearPasswordRow: NSStackView?
    private var clearPasswordDivider: HairlineDivider?

    // Quiet footer controls
    let versionLabel = NSTextField(labelWithString: "")
    let updateButton = QuietFooterButton(title: "Update")
    let quitButton = QuietFooterButton(title: "Quit")

    public private(set) var isSettingsExpanded: Bool = false

    private final class DeviceMenuEntry: NSObject {
        let id: UUID?
        let name: String

        init(id: UUID?, name: String) {
            self.id = id
            self.name = name
        }
    }

    private struct DeviceMenuSignatureItem: Equatable {
        let id: UUID?
        let title: String
    }

    /// Replaced in tests, which can't dismiss a modal alert.
    var showErrorAlert: @MainActor (_ title: String, _ message: String) -> Void = PopoverViewController.runErrorAlert

    private var isSyncingControls = false
    /// Limits when the current slider drag began, and what they become if it is released now.
    private var thresholdDrag: (start: ProxLockConfig, preview: ProxLockConfig)?
    private(set) var isDeviceMenuOpen = false
    private var needsDeferredDeviceRender = false
    private var lastDeviceMenuSignature: [DeviceMenuSignatureItem] = []

    public init(coordinator: any ProxLockPopoverCoordinating) {
        self.coordinator = coordinator
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 260))
        self.view = root

        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 10
        mainStack.detachesHiddenViews = true
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        let bottomConstraint = mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.outerInset)
        bottomConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.outerInset),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.outerInset),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.outerInset),
            bottomConstraint,
            mainStack.widthAnchor.constraint(equalToConstant: Self.contentWidth)
        ])

        let heroCard = buildHeroCard()
        let pauseBar = buildPauseControl()
        let healthStrip = buildHealthChipStrip()
        let settingsPanel = buildSettingsCard()
        self.settingsCard = settingsPanel
        let footer = buildFooterRow()
        self.footerRow = footer

        mainStack.addArrangedSubview(heroCard)
        mainStack.addArrangedSubview(pauseBar)
        mainStack.addArrangedSubview(healthStrip)
        mainStack.addArrangedSubview(settingsToggleButton)
        mainStack.addArrangedSubview(footer)

        for subview in [heroCard, pauseBar, healthStrip, settingsToggleButton, settingsPanel, footer] {
            subview.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        }
        mainStack.setCustomSpacing(6, after: settingsToggleButton)

        // Progressive disclosure: auto-expand Settings ONLY when unconfigured (first run).
        let shouldAutoExpand = (coordinator.snapshot.config.selectedDeviceID == nil)
        setSettingsExpanded(shouldAutoExpand, animatedResize: false)

        wireActions()
        render(snapshot: coordinator.snapshot)
        renderDiscoveredDevices(coordinator.discoveredDevices, snapshot: coordinator.snapshot)
        updatePreferredContentSize()
    }

    public func setSettingsExpanded(_ expanded: Bool, animatedResize: Bool = true) {
        isSettingsExpanded = expanded
        settingsToggleButton.isExpanded = expanded

        guard let settingsCard, let footerRow else { return }
        if expanded {
            if settingsCard.superview !== mainStack {
                if let footerIndex = mainStack.arrangedSubviews.firstIndex(of: footerRow) {
                    mainStack.insertArrangedSubview(settingsCard, at: footerIndex)
                } else {
                    mainStack.addArrangedSubview(settingsCard)
                }
            }
            settingsCard.isHidden = false
        } else {
            if settingsCard.superview === mainStack {
                mainStack.removeArrangedSubview(settingsCard)
                settingsCard.removeFromSuperview()
            }
            settingsCard.isHidden = true
        }
        onSettingsExpandedChanged?(expanded)

        if animatedResize && isViewLoaded {
            updatePreferredContentSize()
        }
    }

    @discardableResult
    public func updatePreferredContentSize() -> NSSize {
        guard isViewLoaded else { return preferredContentSize }
        mainStack.needsLayout = true
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        let targetHeight = ceil(mainStack.fittingSize.height + (Self.outerInset * 2))
        let targetSize = NSSize(width: Self.popoverWidth, height: targetHeight)
        if preferredContentSize != targetSize {
            preferredContentSize = targetSize
            onPreferredContentSizeChanged?(targetSize)
        }
        return targetSize
    }

    // MARK: - Section Builders

    private func makeCard(_ content: NSView) -> CardView {
        CardView(
            content: content,
            horizontalInset: Self.cardHorizontalInset,
            verticalInset: Self.cardVerticalInset,
            cornerRadius: 12
        )
    }

    private func makeSpacer() -> NSView {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        spacer.setContentHuggingPriority(.init(1), for: .vertical)
        spacer.setContentCompressionResistancePriority(.init(1), for: .vertical)
        let heightConstraint = spacer.heightAnchor.constraint(equalToConstant: 1)
        heightConstraint.priority = .defaultLow
        heightConstraint.isActive = true
        return spacer
    }

    private func makeHorizontalRow(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = spacing
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func makeCardStack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func configureFixedHorizontalControl(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .vertical)
    }

    private func configureTruncatingLabel(_ label: NSTextField) {
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
    }

    private func buildHeroCard() -> CardView {
        deviceTitleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        configureTruncatingLabel(deviceTitleLabel)

        let topRow = makeHorizontalRow([deviceTitleLabel, makeSpacer(), statusPill], spacing: 8)

        rssiMeter.translatesAutoresizingMaskIntoConstraints = false
        rssiMeter.heightAnchor.constraint(equalToConstant: 12).isActive = true

        rssiDetailLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        rssiDetailLabel.textColor = .secondaryLabelColor
        configureTruncatingLabel(rssiDetailLabel)

        pairingStatusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        pairingStatusLabel.textColor = .secondaryLabelColor
        configureTruncatingLabel(pairingStatusLabel)

        bluetoothSettingsButton.controlSize = .small
        bluetoothSettingsButton.bezelStyle = .rounded
        bluetoothSettingsButton.toolTip = "Open macOS Bluetooth Settings to pair your iPhone once so its Bluetooth ID stays permanent"
        configureFixedHorizontalControl(bluetoothSettingsButton)

        let pairingRow = makeHorizontalRow([pairingStatusLabel, makeSpacer(), bluetoothSettingsButton], spacing: 6)
        pairingRow.toolTip = bluetoothSettingsButton.toolTip
        self.pairingRow = pairingRow

        unlockErrorLabel.translatesAutoresizingMaskIntoConstraints = false
        unlockErrorLabel.font = .systemFont(ofSize: 11)
        unlockErrorLabel.textColor = .systemOrange
        unlockErrorLabel.preferredMaxLayoutWidth = Self.cardInnerWidth
        unlockErrorLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        unlockErrorLabel.isHidden = true

        let stack = makeCardStack([topRow, rssiMeter, rssiDetailLabel], spacing: 7)
        stack.setCustomSpacing(4, after: rssiMeter)
        self.headerStack = stack

        NSLayoutConstraint.activate([
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            rssiMeter.widthAnchor.constraint(equalTo: stack.widthAnchor),
            rssiDetailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            pairingRow.widthAnchor.constraint(equalToConstant: Self.cardInnerWidth),
            unlockErrorLabel.widthAnchor.constraint(equalToConstant: Self.cardInnerWidth)
        ])

        return makeCard(stack)
    }

    private func buildPauseControl() -> NSView {
        pauseControl.translatesAutoresizingMaskIntoConstraints = false
        pauseControl.controlSize = .small
        pauseControl.segmentStyle = .rounded
        pauseControl.segmentDistribution = .fillEqually
        pauseControl.setContentCompressionResistancePriority(.required, for: .vertical)
        return pauseControl
    }

    private func buildHealthChipStrip() -> NSView {
        let strip = NSStackView(views: [btChip, axChip, pwChip])
        strip.orientation = .horizontal
        strip.alignment = .centerY
        strip.distribution = .fillEqually
        strip.spacing = 6
        strip.translatesAutoresizingMaskIntoConstraints = false
        return strip
    }

    private func buildSettingsCard() -> CardView {
        // 1. iPhone picker row with compact SF Symbol icon buttons
        devicePopup.translatesAutoresizingMaskIntoConstraints = false
        devicePopup.controlSize = .small
        devicePopup.font = .systemFont(ofSize: 12)
        devicePopup.lineBreakMode = .byTruncatingTail
        devicePopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        devicePopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        devicePopup.setContentCompressionResistancePriority(.required, for: .vertical)

        let iconConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        configureIconButton(
            scanButton,
            symbolName: "arrow.clockwise",
            config: iconConfig,
            label: "Scan",
            tooltip: "Scan for nearby iPhones and re-check Bluetooth pairing"
        )
        configureIconButton(
            forgetButton,
            symbolName: "xmark",
            config: iconConfig,
            label: "Forget",
            tooltip: "Forget selected iPhone"
        )

        let pickerRow = makeHorizontalRow([devicePopup, scanButton, forgetButton], spacing: 4)

        // 2. Concise threshold sliders
        lockSlider.controlSize = .small
        lockSlider.isContinuous = true
        unlockSlider.controlSize = .small
        unlockSlider.isContinuous = true
        delaySlider.controlSize = .small
        delaySlider.isContinuous = true

        let lockRow = makeSliderRow(title: "Lock", slider: lockSlider, valueLabel: lockValueLabel)
        let unlockRow = makeSliderRow(title: "Unlock", slider: unlockSlider, valueLabel: unlockValueLabel)
        let delayRow = makeSliderRow(title: "Delay", slider: delaySlider, valueLabel: delayValueLabel)

        // 3. Walk-Away action segmented control
        walkAwayControl.translatesAutoresizingMaskIntoConstraints = false
        walkAwayControl.controlSize = .small
        walkAwayControl.segmentStyle = .rounded
        walkAwayControl.segmentDistribution = .fillEqually
        walkAwayControl.setContentCompressionResistancePriority(.required, for: .vertical)

        // 4. Single-line switches (explanations in tooltips)
        let manualRow = makeSwitchRow(
            title: "Manual-Lock Guard",
            tooltip: "Stay locked until your iPhone leaves and returns",
            toggle: manualGuardSwitch
        )
        let activityRow = makeSwitchRow(
            title: "Activity Guard",
            tooltip: "Never lock while typing or moving the mouse",
            toggle: activityGuardSwitch
        )
        let loginRow = makeSwitchRow(
            title: "Launch at Login",
            tooltip: "Start ProxLock automatically when you sign in",
            toggle: launchAtLoginSwitch
        )
        let updateRow = makeSwitchRow(
            title: "Update Automatically",
            tooltip: "Install new versions while you use your Mac with your iPhone nearby. ProxLock restarts for a moment.",
            toggle: autoUpdateSwitch
        )

        // 5. Keychain Clear action (shown cleanly when password is saved)
        let pwClearLabel = NSTextField(labelWithString: "Keychain Password")
        pwClearLabel.font = .systemFont(ofSize: 11.5)
        pwClearLabel.textColor = .secondaryLabelColor
        configureTruncatingLabel(pwClearLabel)

        clearPasswordButton.controlSize = .small
        clearPasswordButton.bezelStyle = .rounded
        clearPasswordButton.toolTip = "Remove saved login password from local Keychain"
        configureFixedHorizontalControl(clearPasswordButton)

        let clearRow = makeHorizontalRow([pwClearLabel, makeSpacer(), clearPasswordButton], spacing: 6)
        let clearDivider = HairlineDivider()
        self.clearPasswordRow = clearRow
        self.clearPasswordDivider = clearDivider

        let divider1 = HairlineDivider()
        let divider2 = HairlineDivider()

        let stack = makeCardStack(
            [
                pickerRow,
                divider1,
                lockRow, unlockRow, delayRow,
                walkAwayControl,
                divider2,
                manualRow, activityRow, loginRow, updateRow
            ],
            spacing: 8
        )
        self.settingsStack = stack

        let fullWidthViews: [NSView] = [
            pickerRow, divider1, lockRow, unlockRow, delayRow,
            walkAwayControl, divider2, manualRow, activityRow, loginRow, updateRow
        ]
        for subview in fullWidthViews {
            subview.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        clearDivider.widthAnchor.constraint(equalToConstant: Self.cardInnerWidth).isActive = true
        clearRow.widthAnchor.constraint(equalToConstant: Self.cardInnerWidth).isActive = true

        return makeCard(stack)
    }

    private func configureIconButton(
        _ button: NSButton,
        symbolName: String,
        config: NSImage.SymbolConfiguration,
        label: String,
        tooltip: String
    ) {
        button.title = ""
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: label)?
            .withSymbolConfiguration(config)
        button.imagePosition = .imageOnly
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.toolTip = tooltip
        button.setAccessibilityLabel(label)
        configureFixedHorizontalControl(button)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 26),
            button.heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    private func buildFooterRow() -> NSStackView {
        let shortVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.5"
        versionLabel.stringValue = "v\(shortVersion)"
        versionLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        versionLabel.textColor = .tertiaryLabelColor
        configureTruncatingLabel(versionLabel)

        let dot = NSTextField(labelWithString: "·")
        dot.font = .systemFont(ofSize: 11, weight: .medium)
        dot.textColor = .quaternaryLabelColor
        configureFixedHorizontalControl(dot)

        return makeHorizontalRow([versionLabel, makeSpacer(), updateButton, dot, quitButton], spacing: 2)
    }

    private func makeSliderRow(title: String, slider: NSSlider, valueLabel: NSTextField) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11.5)
        label.textColor = .secondaryLabelColor
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        label.widthAnchor.constraint(equalToConstant: 44).isActive = true

        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.required, for: .vertical)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        valueLabel.alignment = .right
        configureFixedHorizontalControl(valueLabel)
        valueLabel.widthAnchor.constraint(equalToConstant: 50).isActive = true

        return makeHorizontalRow([label, slider, valueLabel], spacing: 8)
    }

    private func makeSwitchRow(title: String, tooltip: String, toggle: NSSwitch) -> NSStackView {
        let titleField = NSTextField(labelWithString: title)
        titleField.font = .systemFont(ofSize: 12, weight: .regular)
        titleField.toolTip = tooltip
        configureTruncatingLabel(titleField)

        toggle.controlSize = .small
        toggle.toolTip = tooltip
        configureFixedHorizontalControl(toggle)

        let row = makeHorizontalRow([titleField, makeSpacer(), toggle], spacing: 8)
        row.toolTip = tooltip
        return row
    }

    // MARK: - Wiring

    private func wireActions() {
        settingsToggleButton.target = self
        settingsToggleButton.action = #selector(handleToggleSettings)

        btChip.target = self
        btChip.action = #selector(handleOpenBluetoothSettings)

        axChip.target = self
        axChip.action = #selector(handleOpenAccessibilitySettings)

        pwChip.target = self
        pwChip.action = #selector(handleSetPassword)

        devicePopup.target = self
        devicePopup.action = #selector(handleDeviceSelectionChanged)

        bluetoothSettingsButton.target = self
        bluetoothSettingsButton.action = #selector(handleOpenBluetoothPairingSettings)

        scanButton.target = self
        scanButton.action = #selector(handleScanRefresh)

        forgetButton.target = self
        forgetButton.action = #selector(handleForgetDevice)

        lockSlider.target = self
        lockSlider.action = #selector(handleLockSliderChanged)

        unlockSlider.target = self
        unlockSlider.action = #selector(handleUnlockSliderChanged)

        for slider in [lockSlider, unlockSlider] {
            slider.onDragBegan = { [weak self] in self?.coordinator.setThresholdDragActive(true) }
            slider.onDragEnded = { [weak self] in self?.finishThresholdDrag() }
        }

        delaySlider.target = self
        delaySlider.action = #selector(handleDelaySliderChanged)

        pauseControl.target = self
        pauseControl.action = #selector(handlePauseControlChanged)

        walkAwayControl.target = self
        walkAwayControl.action = #selector(handleWalkAwayChanged)

        manualGuardSwitch.target = self
        manualGuardSwitch.action = #selector(handleManualGuardToggled)

        activityGuardSwitch.target = self
        activityGuardSwitch.action = #selector(handleActivityGuardToggled)

        launchAtLoginSwitch.target = self
        launchAtLoginSwitch.action = #selector(handleLaunchAtLoginToggled)

        autoUpdateSwitch.target = self
        autoUpdateSwitch.action = #selector(handleAutoUpdateToggled)

        clearPasswordButton.target = self
        clearPasswordButton.action = #selector(handleClearPassword)

        updateButton.target = self
        updateButton.action = #selector(handleUpdateTapped)

        quitButton.target = self
        quitButton.action = #selector(handleQuit)
    }

    // MARK: - Rendering

    public func render(snapshot: ProxLockSnapshot) {
        isSyncingControls = true
        defer { isSyncingControls = false }

        let (stateText, stateColor) = Self.describeState(snapshot)
        statusPill.text = stateText
        statusPill.tintColor = stateColor

        if let name = snapshot.config.selectedDeviceName, snapshot.config.selectedDeviceID != nil {
            deviceTitleLabel.stringValue = name
        } else {
            deviceTitleLabel.stringValue = "No iPhone"
        }

        renderThresholds(thresholdDrag?.preview ?? snapshot.config)
        rssiMeter.smoothedRssi = snapshot.smoothedRssi

        if let raw = snapshot.rawRssi, let smoothed = snapshot.smoothedRssi {
            let smoothedInt = Int(smoothed.rounded())
            rssiDetailLabel.stringValue = "\(smoothedInt) dBm"
            let suffix = snapshot.isActivitySuppressed ? " · Activity Guard" : ""
            let tip = "Raw \(raw) dBm · Smoothed \(smoothedInt) dBm\(suffix)"
            rssiDetailLabel.toolTip = tip
            rssiMeter.toolTip = tip
        } else if snapshot.scanMode == .lowPowerBackoff {
            rssiDetailLabel.stringValue = "Desk idle"
            rssiDetailLabel.toolTip = "Activity Guard low-power BLE pause while typing or moving mouse"
            rssiMeter.toolTip = rssiDetailLabel.toolTip
        } else if snapshot.config.selectedDeviceID != nil {
            rssiDetailLabel.stringValue = "Waiting…"
            rssiDetailLabel.toolTip = "Waiting for iPhone Bluetooth signal"
            rssiMeter.toolTip = rssiDetailLabel.toolTip
        } else {
            rssiDetailLabel.stringValue = "Choose iPhone"
            rssiDetailLabel.toolTip = "Select your iPhone in Settings below"
            rssiMeter.toolTip = rssiDetailLabel.toolTip
        }

        let pairingRowChanged = updatePairingRowVisibility(snapshot: snapshot)

        let previousErrorHidden = unlockErrorLabel.isHidden
        let previousErrorText = unlockErrorLabel.stringValue

        let errorMessage: String?
        if snapshot.isAutoUnlockLockedOut {
            errorMessage = "Auto-unlock paused after \(snapshot.consecutiveUnconfirmedUnlockAttempts) failed attempts. Unlock manually or update password."
        } else if let warning = coordinator.lastStatusWarning, !warning.isEmpty {
            errorMessage = warning
        } else if snapshot.typedPasswordDidNotUnlock, coordinator.hasSavedPassword {
            errorMessage = "ProxLock typed your saved password, but the Mac stayed locked. If your password changed, click Password to update it."
        } else if case let .failed(updateError) = coordinator.updateState {
            errorMessage = updateError
        } else {
            errorMessage = nil
        }

        if let errorMessage {
            unlockErrorLabel.stringValue = errorMessage
            unlockErrorLabel.isHidden = false
            if let headerStack, unlockErrorLabel.superview !== headerStack {
                headerStack.addArrangedSubview(unlockErrorLabel)
            }
        } else {
            unlockErrorLabel.stringValue = ""
            unlockErrorLabel.isHidden = true
            if let headerStack, unlockErrorLabel.superview === headerStack {
                headerStack.removeArrangedSubview(unlockErrorLabel)
                unlockErrorLabel.removeFromSuperview()
            }
        }
        unlockErrorLabel.invalidateIntrinsicContentSize()

        let delayInt = Int(snapshot.config.lockDelaySeconds.rounded())
        delaySlider.integerValue = delayInt
        delayValueLabel.stringValue = "\(delayInt)s"

        switch snapshot.state {
        case .paused(let until):
            pauseControl.selectedSegment = (until != nil) ? 1 : 2
        default:
            pauseControl.selectedSegment = 0
        }

        walkAwayControl.selectedSegment = (snapshot.config.walkAwayAction == .instantLockAndSleep) ? 0 : 1
        manualGuardSwitch.state = snapshot.config.manualLockGuardEnabled ? .on : .off
        activityGuardSwitch.state = snapshot.config.activityGuardEnabled ? .on : .off
        launchAtLoginSwitch.state = coordinator.isLaunchAtLoginEnabled ? .on : .off
        autoUpdateSwitch.state = coordinator.isAutoUpdateEnabled ? .on : .off
        forgetButton.isEnabled = (snapshot.config.selectedDeviceID != nil)

        // 3-chip health strip
        switch snapshot.bluetoothState {
        case .poweredOn:
            btChip.tone = .ready
            btChip.toolTip = "Bluetooth ready (click to open settings)"
        case .unauthorized:
            btChip.tone = .attention
            btChip.toolTip = "Bluetooth permission needed (click to grant)"
        case .poweredOff:
            btChip.tone = .error
            btChip.toolTip = "Bluetooth is powered off (click to open settings)"
        default:
            btChip.tone = .neutral
            btChip.toolTip = "Bluetooth: \(snapshot.bluetoothState.rawValue.capitalized)"
        }

        if coordinator.isAccessibilityTrusted {
            axChip.tone = .ready
            axChip.toolTip = "Accessibility granted (click to open settings)"
        } else {
            axChip.tone = .attention
            axChip.toolTip = "Accessibility permission required for auto-unlock (click to grant)"
        }

        let hasPw = coordinator.hasSavedPassword
        pwChip.tone = hasPw ? .ready : .attention
        pwChip.toolTip = hasPw
            ? "Login password saved in local Keychain (click to change)"
            : "Set Mac login password in local Keychain for auto-unlock"

        let clearRowChanged = updateClearPasswordRowVisibility(hasSavedPassword: hasPw)
        renderUpdateButton(coordinator.updateState)

        let layoutChanged = (previousErrorHidden != unlockErrorLabel.isHidden)
            || (previousErrorText != unlockErrorLabel.stringValue)
            || pairingRowChanged
            || clearRowChanged
        if isViewLoaded && layoutChanged {
            updatePreferredContentSize()
        }
    }

    private func renderThresholds(_ config: ProxLockConfig) {
        rssiMeter.lockThreshold = config.lockThreshold
        rssiMeter.unlockThreshold = config.unlockThreshold
        lockSlider.integerValue = config.lockThreshold
        lockValueLabel.stringValue = "\(config.lockThreshold) dBm"
        unlockSlider.integerValue = config.unlockThreshold
        unlockValueLabel.stringValue = "\(config.unlockThreshold) dBm"
    }

    private func updatePairingRowVisibility(snapshot: ProxLockSnapshot) -> Bool {
        guard let headerStack, let pairingRow else { return false }
        let hasDevice = (snapshot.config.selectedDeviceID != nil)
        let pairingState = coordinator.pairingState
        let shouldShow: Bool
        if !hasDevice {
            shouldShow = false
        } else {
            switch pairingState {
            case .unconfigured, .paired:
                shouldShow = false
            case .checking:
                shouldShow = true
                pairingStatusLabel.stringValue = "Checking Bluetooth pairing…"
                pairingStatusLabel.textColor = .secondaryLabelColor
                pairingStatusLabel.toolTip = "Verifying whether macOS holds a permanent Bluetooth bond for this iPhone."
                bluetoothSettingsButton.title = "Bluetooth…"
                bluetoothSettingsButton.isEnabled = true
            case .unpaired:
                shouldShow = true
                pairingStatusLabel.stringValue = "Temporary ID · pair in Bluetooth Settings"
                pairingStatusLabel.textColor = .systemOrange
                pairingStatusLabel.toolTip = "Open Settings > Bluetooth on your iPhone, then connect it once in macOS Bluetooth Settings (or use the same Apple Account) so its ID stays permanent. Then re-select your iPhone in Settings below."
                bluetoothSettingsButton.title = "Bluetooth…"
                bluetoothSettingsButton.isEnabled = true
            case let .unverified(reason):
                shouldShow = true
                pairingStatusLabel.stringValue = "Unverified ID · pair in Bluetooth Settings"
                pairingStatusLabel.textColor = .systemOrange
                pairingStatusLabel.toolTip = reason
                bluetoothSettingsButton.title = "Bluetooth…"
                bluetoothSettingsButton.isEnabled = true
            }
        }

        let currentlyAttached = (pairingRow.superview === headerStack)
        if shouldShow && !currentlyAttached {
            if unlockErrorLabel.superview === headerStack,
               let errIdx = headerStack.arrangedSubviews.firstIndex(of: unlockErrorLabel) {
                headerStack.insertArrangedSubview(pairingRow, at: errIdx)
            } else {
                headerStack.addArrangedSubview(pairingRow)
            }
            pairingRow.isHidden = false
            return true
        } else if !shouldShow && currentlyAttached {
            headerStack.removeArrangedSubview(pairingRow)
            pairingRow.removeFromSuperview()
            pairingRow.isHidden = true
            return true
        }
        return false
    }

    private func updateClearPasswordRowVisibility(hasSavedPassword: Bool) -> Bool {
        guard let settingsStack, let clearRow = clearPasswordRow, let clearDivider = clearPasswordDivider else {
            return false
        }
        clearPasswordButton.isEnabled = hasSavedPassword
        let currentlyAttached = (clearRow.superview === settingsStack)
        if hasSavedPassword && !currentlyAttached {
            settingsStack.addArrangedSubview(clearDivider)
            settingsStack.addArrangedSubview(clearRow)
            return true
        } else if !hasSavedPassword && currentlyAttached {
            settingsStack.removeArrangedSubview(clearRow)
            clearRow.removeFromSuperview()
            settingsStack.removeArrangedSubview(clearDivider)
            clearDivider.removeFromSuperview()
            return true
        }
        return false
    }

    private func renderUpdateButton(_ updateState: ProxLockUpdateState) {
        switch updateState {
        case .idle:
            updateButton.title = "Update"
            updateButton.isHighlightedPill = false
            updateButton.isEnabled = true
            updateButton.toolTip = "Check GitHub for ProxLock updates"
        case .checking:
            updateButton.title = "Checking…"
            updateButton.isHighlightedPill = false
            updateButton.isEnabled = false
            updateButton.toolTip = "Checking for updates"
        case .upToDate:
            updateButton.title = "Up to Date"
            updateButton.isHighlightedPill = false
            updateButton.isEnabled = true
            updateButton.toolTip = "ProxLock is up to date (click to check again)"
        case .available(let release):
            updateButton.title = "Update v\(release.version)"
            updateButton.isHighlightedPill = true
            updateButton.isEnabled = true
            updateButton.toolTip = "Download and install ProxLock v\(release.version)"
        case let .downloading(_, progress):
            let pct = Int((progress * 100).rounded())
            updateButton.title = "Downloading \(pct)%"
            updateButton.isHighlightedPill = false
            updateButton.isEnabled = false
            updateButton.toolTip = "Downloading signed update"
        case .verifying:
            updateButton.title = "Verifying…"
            updateButton.isHighlightedPill = false
            updateButton.isEnabled = false
            updateButton.toolTip = "Verifying SHA-256 and code signature"
        case .installing:
            updateButton.title = "Restarting…"
            updateButton.isHighlightedPill = false
            updateButton.isEnabled = false
            updateButton.toolTip = "Swapping app bundle and relaunching"
        case .failed(let reason):
            updateButton.title = "Retry Update"
            updateButton.isHighlightedPill = false
            updateButton.isEnabled = true
            updateButton.toolTip = reason
        }
    }

    public func renderDiscoveredDevices(_ devices: [DiscoveredBleDevice], snapshot: ProxLockSnapshot) {
        if isDeviceMenuOpen {
            needsDeferredDeviceRender = true
            return
        }

        // Build explicit NSMenuItems with representedObject UUIDs (never addItem(withTitle:),
        // which silently deduplicates identical titles and shifts indices).
        var entries: [(entry: DeviceMenuEntry, title: String)] = []
        var signature: [DeviceMenuSignatureItem] = []

        let selectedID = snapshot.config.selectedDeviceID
        var seenIDs = Set<UUID>()

        if let selectedID {
            let liveMatch = devices.first(where: { $0.id == selectedID })
            let savedName = liveMatch?.isNamedDevice == true
                ? liveMatch!.name
                : (snapshot.config.selectedDeviceName ?? liveMatch?.name ?? "Saved iPhone")
            let rssiText = liveMatch?.rssi.map { " (\($0) dBm)" } ?? " (offline)"
            let title = "\(savedName)\(rssiText)"
            entries.append((DeviceMenuEntry(id: selectedID, name: savedName), title))
            signature.append(DeviceMenuSignatureItem(id: selectedID, title: title))
            seenIDs.insert(selectedID)
        } else {
            let title = "Select iPhone…"
            entries.append((DeviceMenuEntry(id: nil, name: ""), title))
            signature.append(DeviceMenuSignatureItem(id: nil, title: title))
        }

        for device in devices where !seenIDs.contains(device.id) {
            let tag = device.isBonded ? "Paired" : (device.isConnected ? "Ready" : (device.continuityCategory ?? "Apple"))
            let rssiSuffix = device.rssi.map { " (\($0) dBm · \(tag))" } ?? " · \(tag)"
            let title = "\(device.name)\(rssiSuffix)"
            entries.append((DeviceMenuEntry(id: device.id, name: device.name), title))
            signature.append(DeviceMenuSignatureItem(id: device.id, title: title))
            seenIDs.insert(device.id)
        }

        if signature == lastDeviceMenuSignature, devicePopup.menu != nil {
            if devicePopup.indexOfSelectedItem != 0 {
                isSyncingControls = true
                defer { isSyncingControls = false }
                devicePopup.selectItem(at: 0)
            }
            return
        }

        isSyncingControls = true
        defer { isSyncingControls = false }

        let menu = NSMenu()
        menu.delegate = self
        for itemData in entries {
            let item = NSMenuItem(title: itemData.title, action: nil, keyEquivalent: "")
            item.representedObject = itemData.entry
            menu.addItem(item)
        }

        devicePopup.menu = menu
        devicePopup.selectItem(at: 0)
        lastDeviceMenuSignature = signature
    }

    // MARK: - NSMenuDelegate

    public func menuWillOpen(_ menu: NSMenu) {
        if menu === devicePopup.menu {
            isDeviceMenuOpen = true
        }
    }

    public func menuDidClose(_ menu: NSMenu) {
        if menu === devicePopup.menu {
            isDeviceMenuOpen = false
            if needsDeferredDeviceRender {
                needsDeferredDeviceRender = false
                Task { @MainActor [weak self] in
                    guard let self, !self.isDeviceMenuOpen else { return }
                    self.renderDiscoveredDevices(self.coordinator.discoveredDevices, snapshot: self.coordinator.snapshot)
                }
            }
        }
    }

    // MARK: - Actions

    @objc private func handleToggleSettings() {
        setSettingsExpanded(!isSettingsExpanded, animatedResize: true)
    }

    @objc private func handleDeviceSelectionChanged() {
        guard !isSyncingControls else { return }
        guard let entry = devicePopup.selectedItem?.representedObject as? DeviceMenuEntry,
              let id = entry.id else {
            return
        }
        coordinator.selectDevice(id: id, name: entry.name)
    }

    @objc private func handleOpenBluetoothPairingSettings() {
        coordinator.openBluetoothSettings()
    }

    @objc private func handleScanRefresh() {
        coordinator.refreshDeviceScan()
    }

    @objc private func handleForgetDevice() {
        needsDeferredDeviceRender = false
        coordinator.selectDevice(id: nil, name: nil)
        renderDiscoveredDevices(coordinator.discoveredDevices, snapshot: coordinator.snapshot)
    }

    @objc private func handleLockSliderChanged() {
        guard !isSyncingControls else { return }
        let value = lockSlider.integerValue
        changeThresholds(with: lockSlider) { $0.setLockThreshold(value) }
    }

    @objc private func handleUnlockSliderChanged() {
        guard !isSyncingControls else { return }
        let value = unlockSlider.integerValue
        changeThresholds(with: unlockSlider) { $0.setUnlockThreshold(value) }
    }

    /// A drag is only previewed, always from the limits it began with, so overshooting can't push the
    /// other limit away for good and the Mac can't lock mid-drag. Arrow keys and VoiceOver apply directly.
    private func changeThresholds(with slider: ThresholdSlider, _ change: (inout ProxLockConfig) -> Void) {
        guard slider.isDragging else {
            coordinator.updateConfig(change)
            return
        }
        let start = thresholdDrag?.start ?? coordinator.snapshot.config
        var preview = start
        change(&preview)
        thresholdDrag = (start, preview)
        renderThresholds(preview)
    }

    /// Applies the previewed limits first, so locking resumes on the new ones. The popover can close
    /// with the mouse still down, so closing it ends the drag too.
    public func finishThresholdDrag() {
        if let preview = thresholdDrag?.preview {
            thresholdDrag = nil
            coordinator.updateConfig {
                $0.setLockThreshold(preview.lockThreshold)
                $0.setUnlockThreshold(preview.unlockThreshold)
            }
        }
        coordinator.setThresholdDragActive(false)
    }

    @objc private func handleDelaySliderChanged() {
        guard !isSyncingControls else { return }
        let value = TimeInterval(delaySlider.integerValue)
        coordinator.updateConfig { $0.setLockDelaySeconds(value) }
    }

    @objc private func handlePauseControlChanged() {
        guard !isSyncingControls else { return }
        switch pauseControl.selectedSegment {
        case 0:
            coordinator.setPauseMode(until: nil, active: true)
        case 1:
            coordinator.setPauseMode(until: Date().addingTimeInterval(3600), active: false)
        default:
            coordinator.setPauseMode(until: nil, active: false)
        }
    }

    @objc private func handleWalkAwayChanged() {
        guard !isSyncingControls else { return }
        let action: WalkAwayAction = (walkAwayControl.selectedSegment == 0) ? .instantLockAndSleep : .screensaver
        coordinator.updateConfig { $0.walkAwayAction = action }
    }

    @objc private func handleManualGuardToggled() {
        guard !isSyncingControls else { return }
        let enabled = (manualGuardSwitch.state == .on)
        coordinator.updateConfig { $0.manualLockGuardEnabled = enabled }
    }

    @objc private func handleActivityGuardToggled() {
        guard !isSyncingControls else { return }
        let enabled = (activityGuardSwitch.state == .on)
        coordinator.updateConfig { $0.activityGuardEnabled = enabled }
    }

    @objc private func handleLaunchAtLoginToggled() {
        guard !isSyncingControls else { return }
        let target = (launchAtLoginSwitch.state == .on)
        do {
            try coordinator.setLaunchAtLogin(target)
        } catch {
            launchAtLoginSwitch.state = coordinator.isLaunchAtLoginEnabled ? .on : .off
            presentErrorAlert(title: "Launch at Login Failed", message: coordinator.describeError(error))
        }
    }

    @objc private func handleAutoUpdateToggled() {
        guard !isSyncingControls else { return }
        coordinator.setAutoUpdate(autoUpdateSwitch.state == .on)
    }

    @objc private func handleOpenBluetoothSettings() {
        if coordinator.snapshot.bluetoothState == .unauthorized {
            coordinator.openBluetoothPrivacySettings()
        } else {
            coordinator.openBluetoothSettings()
        }
    }

    @objc private func handleOpenAccessibilitySettings() {
        coordinator.openAccessibilitySettings()
    }

    @objc private func handleSetPassword() {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = coordinator.hasSavedPassword ? "Change Mac Login Password" : "Set Mac Login Password"
        alert.informativeText = "Stored locally in macOS Login Keychain (This Device Only; never synced to iCloud) so ProxLock can unlock when your iPhone returns."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Save to Keychain")
        alert.addButton(withTitle: "Cancel")

        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "macOS login password"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else {
            field.stringValue = ""
            return
        }

        var utf8Bytes = Array(field.stringValue.utf8)
        field.stringValue = ""
        defer { SecureBytes.wipeArray(&utf8Bytes) }
        savePassword(utf8Bytes: &utf8Bytes)
    }

    func savePassword(utf8Bytes: inout [UInt8]) {
        do {
            try coordinator.saveLoginPassword(utf8Bytes: &utf8Bytes)
            render(snapshot: coordinator.snapshot)
        } catch {
            render(snapshot: coordinator.snapshot) // the previous password may already be gone
            presentErrorAlert(title: "Keychain Save Failed", message: coordinator.describeError(error))
        }
    }

    @objc private func handleClearPassword() {
        do {
            try coordinator.clearLoginPassword()
            render(snapshot: coordinator.snapshot)
        } catch {
            presentErrorAlert(title: "Keychain Clear Failed", message: coordinator.describeError(error))
        }
    }

    @objc private func handleUpdateTapped() {
        coordinator.handleUpdateAction()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }

    private func presentErrorAlert(title: String, message: String) {
        showErrorAlert(title, message)
    }

    private static func runErrorAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private static func describeState(_ snapshot: ProxLockSnapshot) -> (String, NSColor) {
        switch snapshot.state {
        case .unconfigured:
            return ("Setup", .systemOrange)
        case .paused(let until):
            if let until {
                let mins = max(1, Int(ceil(until.timeIntervalSinceNow / 60.0)))
                return ("Paused \(mins)m", .secondaryLabelColor)
            }
            return ("Paused", .secondaryLabelColor)
        case .scanning:
            return ("Scanning", .secondaryLabelColor)
        case .presentUnlocked:
            return ("Present", .systemGreen)
        case .awayGrace:
            return ("Away", .systemOrange)
        case .lockedByProxLock:
            return ("Locked", .systemBlue)
        case .lockedManually:
            return (snapshot.manualLockAwaitingDeparture ? "Manual" : "Locked", .systemBlue)
        case .unlocking:
            return ("Unlocking", .systemGreen)
        case .unlockCooldown:
            return ("Cooldown", .systemOrange)
        }
    }
}
