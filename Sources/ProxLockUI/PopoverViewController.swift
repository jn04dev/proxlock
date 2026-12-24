import AppKit
import Foundation
import ProxLockCore

@MainActor
public protocol ProxLockPopoverCoordinating: AnyObject {
    var snapshot: ProxLockSnapshot { get }
    var discoveredDevices: [DiscoveredBleDevice] { get }
    var lastStatusWarning: ProxLockWarning? { get }
    var hasSavedPassword: Bool { get }
    var isAccessibilityTrusted: Bool { get }
    var isLaunchAtLoginEnabled: Bool { get }
    var isAutoUpdateEnabled: Bool { get }
    var updateState: ProxLockUpdateState { get }
    var pairingState: TargetPairingState { get }
    var learnedSignal: LearnedSignal { get }
    /// The last suggestion that was turned down.
    var dismissedSuggestion: RangeSuggestion? { get }

    /// Nearby devices are only looked for while the iPhone picker is on screen.
    func setPickerVisible(_ visible: Bool)
    func refreshDeviceScan()
    func selectDevice(id: UUID?, name: String?)
    func updateConfig(_ transform: (inout ProxLockConfig) -> Void)
    /// While a lock or unlock limit is being dragged, the Mac must not lock.
    func setThresholdDragActive(_ active: Bool)
    func dismissSuggestion(_ suggestion: RangeSuggestion)
    func resetLearnedSignal()
    func setPauseMode(until: Date?, active: Bool)
    func setLaunchAtLogin(_ enabled: Bool) throws
    func setAutoUpdate(_ enabled: Bool)
    func saveLoginPassword(utf8Bytes: inout [UInt8]) throws
    func clearLoginPassword() throws
    func openBluetoothSettings()
    func openBluetoothPrivacySettings()
    func openAccessibilitySettings()
    func openLockScreenSettings()
    func handleUpdateAction()
    func describeError(_ error: Error) -> String
}

@MainActor
public final class PopoverViewController: NSViewController {
    public static let popoverWidth: CGFloat = 320
    private static let inset: CGFloat = 18
    static let contentWidth: CGFloat = popoverWidth - inset * 2

    let coordinator: any ProxLockPopoverCoordinating

    public var onPreferredContentSizeChanged: ((NSSize) -> Void)?

    let mainStack = NSStackView()
    private let wash = RangeWashView()

    // Header
    let statusDot = StatusDotView()
    let headlineLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(wrappingLabelWithString: "")
    let pauseButton = HeaderIconButton(symbolName: "pause.fill", label: "Pause")
    let settingsButton = HeaderIconButton(symbolName: "slider.horizontal.3", label: "Settings")
    let pauseControl = NSSegmentedControl(labels: ["For 1 hour", "Until I resume"], trackingMode: .selectOne, target: nil, action: nil)

    let banner = AttentionBannerView(width: PopoverViewController.contentWidth)

    // Range
    let scheduleControls = ScheduleControlsView(width: PopoverViewController.contentWidth)
    let suggestionBar = SuggestionBarView()
    let rangeBar = ProximityRangeBarView()
    let lockValueLabel = NSTextField(labelWithString: "")
    let gapValueLabel = NSTextField(labelWithString: "")
    let unlockValueLabel = NSTextField(labelWithString: "")

    // Settings
    let settingsStack = NSStackView()
    let phoneRow = SettingsValueRow(title: "Phone")
    let phonePicker = PhonePickerView(width: PopoverViewController.contentWidth)
    let delayRow = SettingsValueRow(title: "Wait before locking")
    let delaySlider = NSSlider(
        value: 3,
        minValue: ProxLockConfig.lockDelayRange.lowerBound,
        maxValue: ProxLockConfig.lockDelayRange.upperBound,
        target: nil, action: nil
    )
    private var delaySliderRow: NSView!
    let leaveRow = SettingsValueRow(title: "When I leave")
    let passwordRow = SettingsValueRow(title: "Login password")
    let activityGuardSwitch = NSSwitch()
    let manualGuardSwitch = NSSwitch()
    let scheduleSwitch = NSSwitch()
    let learnedRow = SettingsValueRow(title: "Learned signal")
    let launchAtLoginSwitch = NSSwitch()
    let autoUpdateSwitch = NSSwitch()
    let versionLabel = NSTextField(labelWithString: "")
    let updateButton = QuietTextButton(title: "Check for updates")
    let quitButton = QuietTextButton(title: "Quit")

    public private(set) var isSettingsExpanded = false
    private(set) var isPhonePickerOpen = false
    private(set) var isDelaySliderOpen = false
    private var isPopoverOpen = false
    private var isPickerReportedVisible = false

    /// Replaced in tests, which can't answer a modal dialog or an open menu.
    var showErrorAlert: @MainActor (_ title: String, _ message: String) -> Void = PopoverViewController.runErrorAlert
    lazy var showPasswordPrompt: @MainActor () -> Void = { [weak self] in self?.runPasswordPrompt() }
    var showMenu: @MainActor (_ menu: NSMenu, _ row: NSView) -> Void = PopoverViewController.popUp

    /// Replaced in tests, where the time of day matters.
    var now: @MainActor () -> Date = { Date() }

    var thresholdDrag: ThresholdDrag?
    /// The limits someone chose to look at. Forgotten when the popover closes.
    var chosenWindow: LimitsWindow?
    /// Can be undone until the popover closes.
    var appliedSuggestion: AppliedSuggestion?

    /// Everything that can change the popover's height. The live signal changes several times a second
    /// and must not cause a new layout each time.
    private struct LayoutInputs: Equatable {
        var detail = ""
        var isPaused = false
        var attention: [AttentionItem] = []
        var isSettingsExpanded = false
        var isPhonePickerOpen = false
        var isDelaySliderOpen = false
        var phoneCount = 0
        var isScheduleShown = false
        var isSuggestionShown = false
    }

    private var lastLayoutInputs = LayoutInputs()

    public init(coordinator: any ProxLockPopoverCoordinating) {
        self.coordinator = coordinator
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Building

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 200))
        view = root

        wash.frame = root.bounds
        wash.autoresizingMask = [.width, .height]
        root.addSubview(wash)

        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 14
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)
        let bottom = mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.inset)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.inset),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.inset),
            mainStack.widthAnchor.constraint(equalToConstant: Self.contentWidth),
            bottom
        ])

        pauseControl.translatesAutoresizingMaskIntoConstraints = false
        pauseControl.segmentDistribution = .fillEqually
        pauseControl.setAccessibilityLabel("Pause length")

        buildSettings()
        addFullWidth([buildHeader(), pauseControl, banner, scheduleControls, buildRange(), suggestionBar, settingsStack], to: mainStack)

        // On first run, Settings opens on the list of iPhones.
        let needsPhone = coordinator.snapshot.config.selectedDeviceID == nil
        isSettingsExpanded = needsPhone
        isPhonePickerOpen = needsPhone

        wireActions()
        render(snapshot: coordinator.snapshot)
        updatePreferredContentSize()
    }

    private func addFullWidth(_ views: [NSView], to stack: NSStackView) {
        for subview in views {
            stack.addArrangedSubview(subview)
            subview.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        }
    }

    private func buildHeader() -> NSView {
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false

        headlineLabel.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        headlineLabel.lineBreakMode = .byTruncatingTail
        headlineLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = PopoverColor.secondaryText
        detailLabel.isSelectable = false
        detailLabel.maximumNumberOfLines = 2
        detailLabel.cell?.truncatesLastVisibleLine = true
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The dot, two buttons and the space between them take the rest of the row.
        let textLeft = StatusDotView.diameter + 8
        let textWidth = Self.contentWidth - textLeft - 62 - 8
        detailLabel.preferredMaxLayoutWidth = textWidth

        for subview in [statusDot, headlineLabel, detailLabel, pauseButton, settingsButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(subview)
        }
        let fitsButtons = header.bottomAnchor.constraint(equalTo: header.topAnchor, constant: 30)
        fitsButtons.priority = .defaultLow
        NSLayoutConstraint.activate([
            statusDot.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: -StatusDotView.haloWidth),
            statusDot.centerYAnchor.constraint(equalTo: headlineLabel.centerYAnchor),
            headlineLabel.topAnchor.constraint(equalTo: header.topAnchor),
            headlineLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: textLeft),
            headlineLabel.widthAnchor.constraint(equalToConstant: textWidth),
            detailLabel.topAnchor.constraint(equalTo: headlineLabel.bottomAnchor, constant: 2),
            detailLabel.leadingAnchor.constraint(equalTo: headlineLabel.leadingAnchor),
            detailLabel.widthAnchor.constraint(equalToConstant: textWidth),
            detailLabel.bottomAnchor.constraint(lessThanOrEqualTo: header.bottomAnchor),
            settingsButton.topAnchor.constraint(equalTo: header.topAnchor),
            settingsButton.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            settingsButton.bottomAnchor.constraint(lessThanOrEqualTo: header.bottomAnchor),
            pauseButton.topAnchor.constraint(equalTo: header.topAnchor),
            pauseButton.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -2),
            fitsButtons
        ])
        return header
    }

    private func buildRange() -> NSView {
        let columns = NSStackView(views: [
            makeReadout(title: "Lock below", value: lockValueLabel, alignment: .leading),
            makeReadout(title: "Gap", value: gapValueLabel, alignment: .centerX),
            makeReadout(title: "Unlock above", value: unlockValueLabel, alignment: .trailing)
        ])
        columns.orientation = .horizontal
        columns.distribution = .fillEqually
        columns.alignment = .top
        columns.spacing = 8

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addFullWidth([rangeBar, columns], to: stack)
        return stack
    }

    private func makeReadout(title: String, value: NSTextField, alignment: NSLayoutConstraint.Attribute) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 11.5)
        titleLabel.textColor = PopoverColor.secondaryText
        value.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        value.textColor = PopoverColor.primaryText
        let column = NSStackView(views: [titleLabel, value])
        column.orientation = .vertical
        column.alignment = alignment
        column.spacing = 1
        return column
    }

    private func buildSettings() {
        settingsStack.orientation = .vertical
        settingsStack.alignment = .leading
        settingsStack.spacing = 0
        settingsStack.translatesAutoresizingMaskIntoConstraints = false

        delaySlider.controlSize = .small
        delaySlider.isContinuous = true
        delaySlider.setAccessibilityLabel("Wait before locking")
        delaySliderRow = makeDelaySliderRow()

        let topLine = HairlineView()
        let bottomLine = HairlineView()
        let footer = buildFooter()
        let switches: [(String, String, NSSwitch)] = [
            ("Stay unlocked while I\u{2019}m typing", "Never lock while you type or move the mouse", activityGuardSwitch),
            ("Respect locking by hand", "After you lock the Mac yourself, stay locked until your iPhone leaves and comes back", manualGuardSwitch),
            ("Different limits by time", "Use other limits on the days and hours you choose", scheduleSwitch),
            ("Open at login", "Start ProxLock when you sign in to your Mac", launchAtLoginSwitch),
            ("Update automatically", "Install new versions while you use your Mac with your iPhone nearby. ProxLock restarts for a moment.", autoUpdateSwitch)
        ]
        let switchRows = switches.map { makeSwitchRow(title: $0.0, help: $0.1, toggle: $0.2) }

        addFullWidth(
            [topLine, phoneRow, phonePicker, delayRow, delaySliderRow, leaveRow, passwordRow, learnedRow] + switchRows + [bottomLine, footer],
            to: settingsStack
        )
        settingsStack.setCustomSpacing(7, after: topLine)
        learnedRow.toolTip = "How long ProxLock has watched the signal while you use this Mac, to suggest limits. "
            + "It keeps only how often each strength was seen, on this Mac."
        settingsStack.setCustomSpacing(6, after: phonePicker)
        settingsStack.setCustomSpacing(8, after: switchRows[switchRows.count - 1])
        settingsStack.setCustomSpacing(10, after: bottomLine)
    }

    private func makeDelaySliderRow() -> NSView {
        let range = ProxLockConfig.lockDelayRange
        let ends = [range.lowerBound, range.upperBound].map { bound -> NSTextField in
            let label = NSTextField(labelWithString: "\(Int(bound))s")
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = PopoverColor.secondaryText
            return label
        }
        let row = NSStackView(views: [ends[0], delaySlider, ends[1]])
        row.orientation = .horizontal
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return row
    }

    private func makeSwitchRow(title: String, help: String, toggle: NSSwitch) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        label.textColor = PopoverColor.primaryText
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toggle.controlSize = .small
        toggle.setAccessibilityLabel(title)

        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        for subview in [label, toggle] {
            subview.toolTip = help
            subview.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(subview)
            subview.centerYAnchor.constraint(equalTo: row.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: SettingsValueRow.height),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -8),
            toggle.trailingAnchor.constraint(equalTo: row.trailingAnchor)
        ])
        return row
    }

    private func buildFooter() -> NSView {
        // Only a test bundle has no version of its own.
        versionLabel.stringValue = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.1"
        versionLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        versionLabel.textColor = PopoverColor.secondaryText
        versionLabel.setAccessibilityLabel("ProxLock version \(versionLabel.stringValue)")
        quitButton.toolTip = "Quit ProxLock"

        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        for subview in [versionLabel, updateButton, quitButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(subview)
            subview.centerYAnchor.constraint(equalTo: footer.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            footer.heightAnchor.constraint(equalToConstant: 22),
            versionLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            updateButton.leadingAnchor.constraint(greaterThanOrEqualTo: versionLabel.trailingAnchor, constant: 8),
            updateButton.trailingAnchor.constraint(equalTo: quitButton.leadingAnchor, constant: -14),
            quitButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor)
        ])
        return footer
    }

    private func wireActions() {
        let actions: [(NSControl, Selector)] = [
            (pauseButton, #selector(togglePause)),
            (pauseControl, #selector(pauseLengthChanged)),
            (settingsButton, #selector(toggleSettings)),
            (phoneRow, #selector(togglePhonePicker)),
            (phonePicker.refreshButton, #selector(refreshScan)),
            (phonePicker.forgetButton, #selector(forgetPhone)),
            (delayRow, #selector(toggleDelaySlider)),
            (delaySlider, #selector(delayChanged)),
            (leaveRow, #selector(chooseWalkAwayAction)),
            (passwordRow, #selector(editPassword)),
            (activityGuardSwitch, #selector(activityGuardToggled)),
            (manualGuardSwitch, #selector(manualGuardToggled)),
            (launchAtLoginSwitch, #selector(launchAtLoginToggled)),
            (autoUpdateSwitch, #selector(autoUpdateToggled)),
            (updateButton, #selector(updateTapped)),
            (quitButton, #selector(quit))
        ]
        for (control, action) in actions {
            control.target = self
            control.action = action
        }

        phonePicker.onSelect = { [weak self] in self?.selectPhone($0) }
        banner.onAction = { [weak self] in self?.carryOut($0) }
        banner.onHeightChanged = { [weak self] in self?.updatePreferredContentSize() }
        wireLimits()
    }

    // MARK: - Opening and Closing

    public func popoverWillOpen() {
        _ = view // loading it decides whether Settings starts open
        isPopoverOpen = true
        reportPickerVisibility()
        render(snapshot: coordinator.snapshot)
        updatePreferredContentSize()
    }

    /// The popover can close with the mouse button still down, so closing it ends a drag too.
    public func popoverDidClose() {
        finishThresholdDrag()
        chosenWindow = nil
        appliedSuggestion = nil
        isPopoverOpen = false
        // Opening the popover again must not start a scan nobody asked for.
        isPhonePickerOpen = coordinator.snapshot.config.selectedDeviceID == nil
        isDelaySliderOpen = false
        reportPickerVisibility()
        render(snapshot: coordinator.snapshot)
    }

    public func setSettingsExpanded(_ expanded: Bool) {
        isSettingsExpanded = expanded
        if !expanded {
            isPhonePickerOpen = coordinator.snapshot.config.selectedDeviceID == nil
            isDelaySliderOpen = false
        }
        reportPickerVisibility()
        render(snapshot: coordinator.snapshot)
    }

    func setPhonePickerOpen(_ open: Bool) {
        isPhonePickerOpen = open
        reportPickerVisibility()
        render(snapshot: coordinator.snapshot)
    }

    private func reportPickerVisibility() {
        let isVisible = isPopoverOpen && isSettingsExpanded && isPhonePickerOpen
        guard isVisible != isPickerReportedVisible else { return }
        isPickerReportedVisible = isVisible
        coordinator.setPickerVisible(isVisible)
    }

    @discardableResult
    public func updatePreferredContentSize() -> NSSize {
        guard isViewLoaded else { return preferredContentSize }
        view.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.popoverWidth, height: ceil(mainStack.fittingSize.height + Self.inset * 2))
        if preferredContentSize != size {
            preferredContentSize = size
            onPreferredContentSizeChanged?(size)
        }
        return size
    }

    // MARK: - Rendering

    public func render(snapshot: ProxLockSnapshot) {
        guard isViewLoaded else { return }
        let config = snapshot.config
        renderRange(snapshot)
        renderSuggestion(snapshot)

        let isPaused: Bool
        if case let .paused(until) = snapshot.state {
            isPaused = true
            pauseControl.selectedSegment = until == nil ? 1 : 0
        } else {
            isPaused = false
        }
        pauseControl.isHidden = !isPaused
        pauseButton.symbolName = isPaused ? "play.fill" : "pause.fill"
        pauseButton.isOn = isPaused
        pauseButton.setLabel(isPaused ? "Resume" : "Pause")
        pauseButton.isEnabled = config.selectedDeviceID != nil
        rangeBar.alphaValue = isPaused ? 0.48 : 1

        let attention = AttentionItem.current(for: snapshot, coordinator: coordinator)
        banner.show(attention)
        banner.isHidden = attention.isEmpty

        settingsStack.isHidden = !isSettingsExpanded
        settingsButton.isOn = isSettingsExpanded
        settingsButton.setAccessibilityExpanded(isSettingsExpanded)
        renderSettings(snapshot)
        renderUpdate(coordinator.updateState)

        let inputs = LayoutInputs(
            detail: detailLabel.stringValue, isPaused: isPaused, attention: attention,
            isSettingsExpanded: isSettingsExpanded, isPhonePickerOpen: isPhonePickerOpen,
            isDelaySliderOpen: isDelaySliderOpen, phoneCount: phonePicker.rows.count,
            isScheduleShown: !scheduleControls.isHidden, isSuggestionShown: !suggestionBar.isHidden
        )
        if inputs != lastLayoutInputs {
            lastLayoutInputs = inputs
            updatePreferredContentSize()
        }
    }

    /// Everything that depends on the limits. During a drag these are the previewed ones.
    ///
    /// The headline follows the limits that apply now. The bar shows the chosen ones, and stays without
    /// a live colour while those don't apply.
    func renderRange(_ snapshot: ProxLockSnapshot) {
        let config = thresholdDrag?.preview ?? snapshot.config
        let now = now()
        let status = PopoverStatus.describe(snapshot, config: config, isAdjustingLimits: thresholdDrag != nil, now: now)
        statusDot.zone = status.zone
        wash.zone = status.zone
        headlineLabel.stringValue = status.headline
        headlineLabel.textColor = status.zone.headingColor
        detailLabel.stringValue = status.detail
        detailLabel.toolTip = config.selectedDeviceName

        let shown = shownWindow
        let active = config.activeWindow(at: now)
        let limits = config.limits(in: shown)
        scheduleControls.isHidden = !config.scheduleEnabled || isPhonePickerOpen // room for the list on a small screen
        scheduleControls.update(config: config, shown: shown, active: active)
        rangeBar.update(
            lockThreshold: limits.lock,
            unlockThreshold: limits.unlock,
            signal: config.selectedDeviceID == nil ? nil : snapshot.smoothedRssi,
            zone: shown == active ? status.zone : .neutral
        )
        lockValueLabel.stringValue = SignalText.dbm(limits.lock)
        gapValueLabel.stringValue = "\(limits.unlock - limits.lock) dB"
        unlockValueLabel.stringValue = SignalText.dbm(limits.unlock)

        if let raw = snapshot.rawRssi, let smoothed = snapshot.smoothedRssi {
            let guarded = snapshot.isActivitySuppressed ? ". Staying unlocked while you use your Mac." : ""
            rangeBar.toolTip = "Signal \(SignalText.dbm(Int(smoothed.rounded()))), last reading \(SignalText.dbm(raw))\(guarded)"
        } else {
            rangeBar.toolTip = nil
        }
    }

    private func renderSettings(_ snapshot: ProxLockSnapshot) {
        let config = snapshot.config
        phoneRow.value = config.selectedDeviceID == nil ? "Choose iPhone" : (config.selectedDeviceName ?? "Saved iPhone")
        phoneRow.toolTip = config.selectedDeviceID == nil ? nil : config.selectedDeviceName
        phoneRow.isExpanded = isPhonePickerOpen
        phonePicker.isHidden = !isPhonePickerOpen
        renderPhonePicker(coordinator.discoveredDevices, snapshot: snapshot)

        let delay = Int(config.lockDelaySeconds.rounded())
        delayRow.value = SignalText.seconds(delay)
        delayRow.isExpanded = isDelaySliderOpen
        delaySliderRow.isHidden = !isDelaySliderOpen
        delaySlider.integerValue = delay
        delaySlider.setAccessibilityValueDescription(SignalText.seconds(delay))

        leaveRow.value = Self.title(for: config.walkAwayAction)
        passwordRow.value = coordinator.hasSavedPassword ? "Saved" : "Not set"
        activityGuardSwitch.state = config.activityGuardEnabled ? .on : .off
        manualGuardSwitch.state = config.manualLockGuardEnabled ? .on : .off
        scheduleSwitch.state = config.scheduleEnabled ? .on : .off
        learnedRow.isHidden = isPhonePickerOpen
        learnedRow.value = SignalText.duration(coordinator.learnedSignal.activeSeconds)
        launchAtLoginSwitch.state = coordinator.isLaunchAtLoginEnabled ? .on : .off
        autoUpdateSwitch.state = coordinator.isAutoUpdateEnabled ? .on : .off
    }

    private func renderPhonePicker(_ devices: [DiscoveredBleDevice], snapshot: ProxLockSnapshot) {
        guard isPhonePickerOpen else {
            phonePicker.show([]) // starts in a fresh order next time
            return
        }
        var entries: [PhonePickerView.Entry] = []
        let selectedID = snapshot.config.selectedDeviceID
        if let selectedID {
            let live = devices.first { $0.id == selectedID }
            let liveName = live.flatMap { $0.isNamedDevice ? $0.name : nil }
            entries.append(PhonePickerView.Entry(
                id: selectedID,
                name: liveName ?? snapshot.config.selectedDeviceName ?? live?.name ?? "Saved iPhone",
                detail: live?.rssi.map(SignalText.dbm) ?? "Not nearby",
                isSelected: true
            ))
        }
        for device in devices where !entries.contains(where: { $0.id == device.id }) {
            let kind = device.isBonded ? "Paired" : (device.isConnected ? "Ready" : (device.continuityCategory ?? "Apple"))
            entries.append(PhonePickerView.Entry(
                id: device.id,
                name: device.name,
                detail: device.rssi.map { "\(SignalText.dbm($0)) \u{00B7} \(kind)" } ?? kind,
                isSelected: false
            ))
        }
        phonePicker.show(entries)
        phonePicker.forgetButton.isEnabled = selectedID != nil

        phonePicker.statusLabel.stringValue = PopoverStatus.bluetoothHeadline(snapshot.bluetoothState)
            ?? (coordinator.pairingState == .checking ? "Checking pairing\u{2026}" : "Looking nearby\u{2026}")
    }

    private func renderUpdate(_ state: ProxLockUpdateState) {
        var isEnabled = true
        var isProminent = false
        let title: String
        let help: String
        switch state {
        case .idle:
            title = "Check for updates"
            help = "Look for a new version of ProxLock on GitHub"
        case .checking:
            title = "Checking\u{2026}"
            help = "Looking for a new version"
            isEnabled = false
        case .upToDate:
            title = "Up to date"
            help = "Click to check again"
        case let .available(release):
            title = "Install \(release.version)"
            help = "Download and install ProxLock \(release.version)"
            isProminent = true
        case let .downloading(_, progress):
            title = "Downloading \(Int((progress * 100).rounded()))%"
            help = "Downloading the signed update"
            isEnabled = false
        case .verifying:
            title = "Verifying\u{2026}"
            help = "Checking the update\u{2019}s checksum and signature"
            isEnabled = false
        case .installing:
            title = "Restarting\u{2026}"
            help = "Replacing ProxLock and opening it again"
            isEnabled = false
        case let .failed(reason):
            title = "Retry update"
            help = reason
        }
        updateButton.isEnabled = isEnabled
        updateButton.isProminent = isProminent
        updateButton.update(title: title)
        updateButton.toolTip = help

        // The footer is out of sight while Settings is closed.
        settingsButton.showsBadge = isProminent && !isSettingsExpanded
        settingsButton.setLabel(isProminent ? "Settings, update available" : "Settings")
    }

    static func title(for action: WalkAwayAction) -> String {
        switch action {
        case .instantLockAndSleep: return "Lock and sleep"
        case .screensaver: return "Screen saver"
        }
    }

    // MARK: - Actions

    @objc private func togglePause() {
        if case .paused = coordinator.snapshot.state {
            coordinator.setPauseMode(until: nil, active: true)
        } else {
            coordinator.setPauseMode(until: nil, active: false)
        }
    }

    @objc private func pauseLengthChanged() {
        let until = pauseControl.selectedSegment == 0 ? Date().addingTimeInterval(3600) : nil
        coordinator.setPauseMode(until: until, active: false)
    }

    @objc private func toggleSettings() {
        setSettingsExpanded(!isSettingsExpanded)
    }

    @objc private func togglePhonePicker() {
        setPhonePickerOpen(!isPhonePickerOpen)
    }

    @objc private func refreshScan() {
        coordinator.refreshDeviceScan()
    }

    @objc private func forgetPhone() {
        appliedSuggestion = nil
        coordinator.selectDevice(id: nil, name: nil)
        render(snapshot: coordinator.snapshot)
    }

    private func selectPhone(_ entry: PhonePickerView.Entry) {
        appliedSuggestion = nil
        coordinator.selectDevice(id: entry.id, name: entry.name)
        setPhonePickerOpen(false)
    }

    @objc private func toggleDelaySlider() {
        isDelaySliderOpen.toggle()
        render(snapshot: coordinator.snapshot)
    }

    @objc private func delayChanged() {
        let seconds = TimeInterval(delaySlider.integerValue)
        coordinator.updateConfig { $0.setLockDelaySeconds(seconds) }
        render(snapshot: coordinator.snapshot)
    }

    @objc private func chooseWalkAwayAction() {
        let menu = NSMenu()
        for action in WalkAwayAction.allCases {
            let item = NSMenuItem(title: Self.title(for: action), action: #selector(walkAwayActionChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            item.state = coordinator.snapshot.config.walkAwayAction == action ? .on : .off
            menu.addItem(item)
        }
        showMenu(menu, leaveRow)
    }

    @objc private func walkAwayActionChosen(_ sender: NSMenuItem) {
        guard let action = (sender.representedObject as? String).flatMap(WalkAwayAction.init(rawValue:)) else { return }
        coordinator.updateConfig { $0.walkAwayAction = action }
        render(snapshot: coordinator.snapshot)
    }

    @objc private func editPassword() {
        guard coordinator.hasSavedPassword else {
            showPasswordPrompt()
            return
        }
        let menu = NSMenu()
        for (title, action) in [
            ("Change Password\u{2026}", #selector(changePassword)),
            ("Remove from Keychain", #selector(clearPassword))
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        showMenu(menu, passwordRow)
    }

    @objc private func changePassword() {
        showPasswordPrompt()
    }

    @objc private func clearPassword() {
        do {
            try coordinator.clearLoginPassword()
            render(snapshot: coordinator.snapshot)
        } catch {
            showErrorAlert("Couldn\u{2019}t Remove Password", coordinator.describeError(error))
        }
    }

    @objc private func activityGuardToggled() {
        let isOn = activityGuardSwitch.state == .on
        coordinator.updateConfig { $0.activityGuardEnabled = isOn }
    }

    @objc private func manualGuardToggled() {
        let isOn = manualGuardSwitch.state == .on
        coordinator.updateConfig { $0.manualLockGuardEnabled = isOn }
    }

    @objc private func launchAtLoginToggled() {
        do {
            try coordinator.setLaunchAtLogin(launchAtLoginSwitch.state == .on)
        } catch {
            launchAtLoginSwitch.state = coordinator.isLaunchAtLoginEnabled ? .on : .off
            showErrorAlert("Couldn\u{2019}t Change Open at Login", coordinator.describeError(error))
        }
    }

    @objc private func autoUpdateToggled() {
        coordinator.setAutoUpdate(autoUpdateSwitch.state == .on)
    }

    @objc private func updateTapped() {
        coordinator.handleUpdateAction()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func carryOut(_ action: AttentionItem.Action) {
        switch action {
        case .openBluetoothPrivacy: coordinator.openBluetoothPrivacySettings()
        case .openBluetooth: coordinator.openBluetoothSettings()
        case .openAccessibility: coordinator.openAccessibilitySettings()
        case .openLockScreen: coordinator.openLockScreenSettings()
        case .setPassword: showPasswordPrompt()
        case .retryUpdate: coordinator.handleUpdateAction()
        }
    }

    // MARK: - Dialogs and Menus

    private func runPasswordPrompt() {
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
            showErrorAlert("Keychain Save Failed", coordinator.describeError(error))
        }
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

    /// Opens a menu under the right end of its row, where the value is. The long list of times opens
    /// with the current one over the button instead.
    private static func popUp(_ menu: NSMenu, from row: NSView) {
        if row is TimeButton {
            menu.popUp(positioning: menu.items.first { $0.state == .on }, at: NSPoint(x: 0, y: row.isFlipped ? 0 : row.bounds.maxY), in: row)
            return
        }
        let x = max(0, row.bounds.maxX - menu.size.width)
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: row.isFlipped ? row.bounds.maxY : 0), in: row)
    }
}
