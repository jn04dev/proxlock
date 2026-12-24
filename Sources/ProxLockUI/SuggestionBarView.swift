import AppKit
import ProxLockCore

/// The line below the range bar that offers suggested limits, and offers to undo them once used.
final class SuggestionBarView: NSView {
    enum Content: Equatable {
        case suggestion(RangeSuggestion)
        case undo(ProxLockLimits)
    }

    private static let height: CGFloat = 36

    let titleLabel = NSTextField(labelWithString: "")
    let subtitleLabel = NSTextField(labelWithString: "Based on your signal while at this Mac")
    let actionButton = FilledButton()
    let dismissButton = HeaderIconButton(symbolName: "xmark", label: "Dismiss suggestion", size: 20, symbolSize: 9)

    var onUse: ((RangeSuggestion) -> Void)?
    var onDismiss: ((RangeSuggestion) -> Void)?
    var onUndo: (() -> Void)?

    var content: Content? {
        didSet { if content != oldValue { render() } }
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = PopoverColor.primaryText
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = PopoverColor.secondaryText
        actionButton.fillColor = .controlAccentColor
        actionButton.textColor = .alternateSelectedControlTextColor
        for button in [actionButton, dismissButton] as [NSButton] {
            button.target = self
        }
        actionButton.action = #selector(act)
        dismissButton.action = #selector(dismiss)

        let texts = NSStackView(views: [titleLabel, subtitleLabel])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        let buttons = NSStackView(views: [actionButton, dismissButton])
        buttons.spacing = 4
        for view in [texts, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            texts.leadingAnchor.constraint(equalTo: leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor),
            texts.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -6)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Suggested limits")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func render() {
        switch content {
        case let .suggestion(suggestion):
            titleLabel.stringValue = "Try \(SignalText.dbm(suggestion.suggestedLock)) and \(SignalText.dbm(suggestion.suggestedUnlock))"
            actionButton.update(title: "Use")
            actionButton.setAccessibilityLabel(
                "Use suggested limits: lock below \(SignalText.dbm(suggestion.suggestedLock)), unlock above \(SignalText.dbm(suggestion.suggestedUnlock))"
            )
        case let .undo(limits):
            titleLabel.stringValue = "Limits updated to \(SignalText.number(limits.lock)) and \(SignalText.dbm(limits.unlock))"
            actionButton.update(title: "Undo")
            actionButton.setAccessibilityLabel("Undo, go back to the limits from before")
        case nil:
            return
        }
        let isSuggestion: Bool
        if case .suggestion = content { isSuggestion = true } else { isSuggestion = false }
        subtitleLabel.isHidden = !isSuggestion
        dismissButton.isHidden = !isSuggestion
    }

    @objc private func act() {
        switch content {
        case let .suggestion(suggestion): onUse?(suggestion)
        case .undo: onUndo?()
        case nil: break
        }
    }

    @objc private func dismiss() {
        if case let .suggestion(suggestion) = content { onDismiss?(suggestion) }
    }
}
