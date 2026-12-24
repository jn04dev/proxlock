import AppKit
import ProxLockCore

/// Changing limits: dragging and nudging them, choosing which pair to show, and suggestions.
extension PopoverViewController {
    /// A drag keeps changing the limits it began with, even if the other ones start to apply meanwhile.
    struct ThresholdDrag {
        let window: LimitsWindow
        let start: ProxLockConfig
        var preview: ProxLockConfig
    }

    /// Suggested limits that were used, and what they replaced.
    struct AppliedSuggestion {
        let suggestion: RangeSuggestion
        let window: LimitsWindow
        let previous: ProxLockLimits
    }

    /// The limits the range bar shows and changes. Without a choice these are the ones that apply now.
    var shownWindow: LimitsWindow {
        if let thresholdDrag { return thresholdDrag.window }
        let config = coordinator.snapshot.config
        guard config.scheduleEnabled else { return .normal }
        // The list of iPhones hides the control that says which limits these are.
        let chosen = isPhonePickerOpen ? nil : chosenWindow
        return chosen ?? config.activeWindow(at: now())
    }

    // MARK: Dragging

    func beginThresholdDrag() {
        let config = coordinator.snapshot.config
        thresholdDrag = ThresholdDrag(window: shownWindow, start: config, preview: config)
        coordinator.setThresholdDragActive(true)
    }

    /// Always worked out from the limits the drag began with, so dragging one limit past the other and
    /// back leaves the other where it was.
    func previewThresholdDrag(_ part: ProximityRangeBarView.Part, by delta: Int) {
        guard let drag = thresholdDrag else { return }
        var preview = drag.start
        Self.move(part, by: delta, in: &preview, window: drag.window)
        thresholdDrag?.preview = preview
        renderRange(coordinator.snapshot)
    }

    /// Saves the previewed limits first, so locking resumes on the new ones.
    func finishThresholdDrag() {
        rangeBar.cancelDrag()
        if let drag = thresholdDrag {
            thresholdDrag = nil
            let limits = drag.preview.limits(in: drag.window)
            if limits != drag.start.limits(in: drag.window) {
                coordinator.updateConfig { $0.setLimits(limits, in: drag.window) }
            }
        }
        coordinator.setThresholdDragActive(false)
        render(snapshot: coordinator.snapshot)
    }

    /// Arrow keys and VoiceOver change a limit directly.
    func nudge(_ part: ProximityRangeBarView.Part, by step: Int) {
        guard thresholdDrag == nil else { return }
        let window = shownWindow
        coordinator.updateConfig { Self.move(part, by: step, in: &$0, window: window) }
        render(snapshot: coordinator.snapshot)
    }

    private static func move(
        _ part: ProximityRangeBarView.Part, by delta: Int, in config: inout ProxLockConfig, window: LimitsWindow
    ) {
        var limits = config.limits(in: window)
        switch part {
        case .lock: limits.setLock(limits.lock + delta)
        case .unlock: limits.setUnlock(limits.unlock + delta)
        case .gap: limits.shift(by: delta)
        }
        config.setLimits(limits, in: window)
    }

    // MARK: Schedule

    func wireLimits() {
        rangeBar.onDragBegan = { [weak self] in self?.beginThresholdDrag() }
        rangeBar.onDragMoved = { [weak self] part, delta in self?.previewThresholdDrag(part, by: delta) }
        rangeBar.onDragEnded = { [weak self] in self?.finishThresholdDrag() }
        rangeBar.onNudge = { [weak self] part, step in self?.nudge(part, by: step) }

        scheduleSwitch.target = self
        scheduleSwitch.action = #selector(scheduleToggled)
        scheduleControls.onSelectWindow = { [weak self] window in
            guard let self else { return }
            chosenWindow = window
            render(snapshot: coordinator.snapshot)
        }
        scheduleControls.onDayChanged = { [weak self] day, included in
            self?.changeConfig { $0.setScheduleDay(day, included: included) }
        }
        for button in [scheduleControls.startButton, scheduleControls.endButton] {
            button.target = self
            button.action = #selector(chooseTime(_:))
        }

        suggestionBar.onUse = { [weak self] in self?.use($0) }
        suggestionBar.onUndo = { [weak self] in self?.undoSuggestion() }
        suggestionBar.onDismiss = { [weak self] suggestion in
            guard let self else { return }
            coordinator.dismissSuggestion(suggestion)
            render(snapshot: coordinator.snapshot)
        }
        learnedRow.target = self
        learnedRow.action = #selector(showLearnedMenu)
    }

    private func changeConfig(_ transform: (inout ProxLockConfig) -> Void) {
        coordinator.updateConfig(transform)
        render(snapshot: coordinator.snapshot)
    }

    @objc private func scheduleToggled() {
        let isOn = scheduleSwitch.state == .on
        chosenWindow = nil
        changeConfig { $0.setScheduleEnabled(isOn) }
    }

    @objc private func chooseTime(_ sender: TimeButton) {
        let menu = NSMenu()
        for minutes in sender.choices {
            let action = sender === scheduleControls.startButton ? #selector(startChosen(_:)) : #selector(endChosen(_:))
            let item = NSMenuItem(title: TimeButton.text(minutes), action: action, keyEquivalent: "")
            item.target = self
            item.tag = minutes
            item.state = minutes == sender.minutes ? .on : .off
            menu.addItem(item)
        }
        showMenu(menu, sender)
    }

    @objc private func startChosen(_ sender: NSMenuItem) {
        changeConfig { $0.setScheduleStartMinutes(sender.tag) }
    }

    @objc private func endChosen(_ sender: NSMenuItem) {
        changeConfig { $0.setScheduleEndMinutes(sender.tag) }
    }

    // MARK: Suggestions

    /// Doesn't change during a drag, so nothing moves under the pointer.
    func renderSuggestion(_ snapshot: ProxLockSnapshot) {
        guard thresholdDrag == nil else { return }
        let content = suggestionContent(for: snapshot)
        suggestionBar.content = content
        suggestionBar.isHidden = content == nil
        if case let .suggestion(suggestion) = content {
            rangeBar.showSuggestion(suggestion, counts: coordinator.learnedSignal.counts)
        } else {
            rangeBar.showSuggestion(nil, counts: [:])
        }
    }

    private func suggestionContent(for snapshot: ProxLockSnapshot) -> SuggestionBarView.Content? {
        guard !isPhonePickerOpen, snapshot.config.selectedDeviceID != nil else { return nil }
        let window = shownWindow
        let limits = snapshot.config.limits(in: window)
        if let applied = appliedSuggestion, applied.window == window {
            if limits == applied.suggestion.limits { return .undo(limits) }
            appliedSuggestion = nil // changed by hand since, so there is nothing to go back to
        }
        if case .paused = snapshot.state { return nil }
        let learned = coordinator.learnedSignal
        return RangeSuggestionEstimator.suggest(
            histogram: learned.counts,
            totalActiveSeconds: learned.activeSeconds,
            currentLock: limits.lock,
            currentUnlock: limits.unlock,
            dismissed: coordinator.dismissedSuggestion
        ).map { .suggestion($0) }
    }

    private func use(_ suggestion: RangeSuggestion) {
        let window = shownWindow
        let previous = coordinator.snapshot.config.limits(in: window)
        appliedSuggestion = AppliedSuggestion(suggestion: suggestion, window: window, previous: previous)
        changeConfig { $0.setLimits(suggestion.limits, in: window) }
    }

    /// Going back also turns the suggestion down, or it would be offered again at once.
    private func undoSuggestion() {
        guard let applied = appliedSuggestion else { return }
        appliedSuggestion = nil
        coordinator.dismissSuggestion(applied.suggestion)
        changeConfig { $0.setLimits(applied.previous, in: applied.window) }
    }

    @objc private func showLearnedMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let item = NSMenuItem(title: "Reset Learned Signal", action: #selector(resetLearnedSignal), keyEquivalent: "")
        item.target = self
        item.isEnabled = coordinator.learnedSignal != LearnedSignal()
        menu.addItem(item)
        showMenu(menu, learnedRow)
    }

    @objc private func resetLearnedSignal() {
        appliedSuggestion = nil // its Undo would save a dismissal again
        coordinator.resetLearnedSignal()
        render(snapshot: coordinator.snapshot)
    }
}
