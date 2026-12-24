import AppKit
import ProxLockCore

/// Chooses which limits the range bar shows, and on which days and hours the work hours apply.
final class ScheduleControlsView: NSStackView {
    private static let windows: [LimitsWindow] = [.scheduled, .normal]
    private static let dayNames = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    let windowControl = NSSegmentedControl(
        labels: ["Work hours", "Other times"], trackingMode: .selectOne, target: nil, action: nil
    )
    /// Monday first.
    let dayButtons = ScheduleControlsView.dayNames.map { DayButton(day: $0) }
    let startButton = TimeButton(label: "Work hours start")
    let endButton = TimeButton(label: "Work hours end")

    var onSelectWindow: ((LimitsWindow) -> Void)?
    /// An ISO weekday, and whether it now belongs to the work hours.
    var onDayChanged: ((Int, Bool) -> Void)?

    init(width: CGFloat) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 9
        translatesAutoresizingMaskIntoConstraints = false

        windowControl.translatesAutoresizingMaskIntoConstraints = false
        windowControl.segmentDistribution = .fillEqually
        windowControl.setAccessibilityLabel("Limits to show")
        windowControl.target = self
        windowControl.action = #selector(windowChanged)

        let days = NSStackView(views: dayButtons)
        days.spacing = 2
        for button in dayButtons {
            button.target = self
            button.action = #selector(dayTapped(_:))
        }
        let to = NSTextField(labelWithString: "to")
        to.font = .systemFont(ofSize: 12)
        to.textColor = PopoverColor.secondaryText
        let times = NSStackView(views: [startButton, to, endButton])
        times.spacing = 3

        let row = NSStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addView(days, in: .leading)
        row.addView(times, in: .trailing)

        for view in [windowControl, row] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(config: ProxLockConfig, shown: LimitsWindow, active: LimitsWindow) {
        for (segment, window) in Self.windows.enumerated() {
            windowControl.setToolTip(
                window == active ? "These limits apply now" : "These limits don\u{2019}t apply right now", forSegment: segment
            )
            if window == shown { windowControl.selectedSegment = segment }
        }
        for (index, button) in dayButtons.enumerated() {
            button.isOn = config.scheduleDays.contains(index + 1)
        }
        startButton.minutes = config.scheduleStartMinutes
        endButton.minutes = config.scheduleEndMinutes
    }

    @objc private func windowChanged() {
        guard Self.windows.indices.contains(windowControl.selectedSegment) else { return }
        onSelectWindow?(Self.windows[windowControl.selectedSegment])
    }

    @objc private func dayTapped(_ sender: DayButton) {
        guard let index = dayButtons.firstIndex(of: sender) else { return }
        onDayChanged?(index + 1, !sender.isOn)
    }
}

/// One day of the week, filled while it belongs to the work hours.
final class DayButton: DrawnButton {
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            setAccessibilityValue(NSNumber(value: isOn))
            needsDisplay = true
        }
    }

    fileprivate init(day: String) {
        super.init(title: String(day.prefix(1)))
        toolTip = day
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(day)
        setAccessibilityValue(NSNumber(value: false))
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 20),
            heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        let fill: NSColor? = isOn ? .controlAccentColor : (isHovered ? PopoverColor.controlHover : nil)
        if let fill {
            fill.setFill()
            focusShape.fill()
        }
        if isHighlighted {
            PopoverColor.controlPressed.setFill()
            focusShape.fill()
        }
        let text = Self.attributed(
            title, font: .systemFont(ofSize: 11, weight: .semibold),
            color: isOn ? .alternateSelectedControlTextColor : PopoverColor.secondaryText, alignment: .center
        )
        let height = ceil(text.size().height)
        text.draw(in: NSRect(x: 0, y: bounds.midY - height / 2, width: bounds.width, height: height))
    }
}

/// A time of day that opens a menu of times.
final class TimeButton: DrawnButton {
    private static let step = 15

    var minutes = 0 {
        didSet {
            guard minutes != oldValue || title.isEmpty else { return }
            title = Self.text(minutes)
            setAccessibilityValue(title)
            needsDisplay = true
        }
    }

    fileprivate init(label: String) {
        super.init()
        toolTip = label
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(label)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 46),
            heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    static func text(_ minutes: Int) -> String {
        "\(minutes / 60):" + String(format: "%02d", minutes % 60)
    }

    /// Every quarter of an hour, plus the current time if it is not one of those.
    var choices: [Int] {
        Set(stride(from: 0, to: 24 * 60, by: Self.step)).union([minutes]).sorted()
    }

    override func draw(_ dirtyRect: NSRect) {
        (isHighlighted ? PopoverColor.controlPressed : (isHovered ? PopoverColor.controlOn : PopoverColor.controlHover)).setFill()
        focusShape.fill()
        let text = Self.attributed(
            title, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular),
            color: PopoverColor.primaryText, alignment: .center
        )
        let height = ceil(text.size().height)
        text.draw(in: NSRect(x: 0, y: bounds.midY - height / 2, width: bounds.width, height: height))
    }
}
