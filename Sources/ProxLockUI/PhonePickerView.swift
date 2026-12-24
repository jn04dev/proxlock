import AppKit
import ProxLockCore

/// The list of nearby iPhones that opens under the Phone row, with Refresh and Forget below it.
final class PhonePickerView: NSView {
    struct Entry: Equatable {
        let id: UUID
        let name: String
        let detail: String
        let isSelected: Bool
    }

    /// One iPhone in the list. A row belongs to one device for as long as it exists, so a click can't
    /// land on another device when the list changes under the pointer.
    final class DeviceRow: DrawnButton {
        static let height: CGFloat = 30

        fileprivate(set) var entry: Entry {
            didSet {
                guard entry != oldValue else { return }
                describe()
                needsDisplay = true
            }
        }

        fileprivate init(entry: Entry) {
            self.entry = entry
            super.init()
            translatesAutoresizingMaskIntoConstraints = true
            describe()
        }

        private func describe() {
            toolTip = entry.name
            setAccessibilityLabel("\(entry.name), \(entry.detail)")
            setAccessibilityRole(.radioButton)
            setAccessibilityValue(NSNumber(value: entry.isSelected ? 1 : 0))
        }

        override func draw(_ dirtyRect: NSRect) {
            if isHovered || isHighlighted {
                (isHighlighted ? PopoverColor.controlPressed : PopoverColor.controlHover).setFill()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 6, yRadius: 6).fill()
            }
            if entry.isSelected {
                Self.drawSymbol(
                    "checkmark", size: 10, weight: .semibold, color: PopoverColor.primaryText,
                    centeredAt: NSPoint(x: 16, y: bounds.midY)
                )
            }
            let detail = Self.attributed(
                entry.detail, font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                color: PopoverColor.secondaryText, alignment: .right
            )
            let detailSize = detail.size()
            let detailWidth = min(ceil(detailSize.width), bounds.width * 0.5)
            let detailX = bounds.maxX - 12 - detailWidth
            detail.draw(in: NSRect(
                x: detailX, y: bounds.midY - detailSize.height / 2, width: detailWidth, height: ceil(detailSize.height)
            ))
            let name = Self.attributed(entry.name, font: .systemFont(ofSize: 13), color: PopoverColor.primaryText)
            let nameHeight = name.size().height
            name.draw(in: NSRect(
                x: 28, y: bounds.midY - nameHeight / 2, width: max(0, detailX - 8 - 28), height: ceil(nameHeight)
            ))
        }
    }

    private final class ListView: NSView {
        override var isFlipped: Bool { true }
    }

    private static let maxVisibleRows = 4
    private static let listInset: CGFloat = 4

    var onSelect: ((Entry) -> Void)?

    let statusLabel = NSTextField(labelWithString: "")
    let refreshButton = QuietTextButton(title: "Refresh")
    let forgetButton = QuietTextButton(title: "Forget")
    let emptyLabel = NSTextField(wrappingLabelWithString: "No iPhone found yet. Unlock your iPhone and keep it next to your Mac.")
    private(set) var rows: [DeviceRow] = []

    private let scrollView = NSScrollView()
    private let list = ListView()
    private let width: CGFloat
    private var listHeight: NSLayoutConstraint!

    init(width: CGFloat) {
        self.width = width
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = list

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = PopoverColor.secondaryText
        emptyLabel.alignment = .center
        emptyLabel.isSelectable = false
        emptyLabel.preferredMaxLayoutWidth = width - 40

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = PopoverColor.secondaryText
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        refreshButton.toolTip = "Look for nearby iPhones again and re-check Bluetooth pairing"
        forgetButton.toolTip = "Stop using the selected iPhone"

        for view in [scrollView, emptyLabel, statusLabel, refreshButton, forgetButton] {
            addSubview(view)
        }
        listHeight = scrollView.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            listHeight,
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor, constant: 2),
            emptyLabel.widthAnchor.constraint(equalToConstant: width - 40),

            forgetButton.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 4),
            forgetButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            forgetButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            refreshButton.trailingAnchor.constraint(equalTo: forgetButton.leadingAnchor, constant: -14),
            refreshButton.centerYAnchor.constraint(equalTo: forgetButton.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: refreshButton.leadingAnchor, constant: -6),
            statusLabel.centerYAnchor.constraint(equalTo: forgetButton.centerYAnchor)
        ])
        arrange()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Devices keep their place while the list is open, and new ones are added at the end. The selected
    /// one always comes first.
    func show(_ entries: [Entry]) {
        let kept = rows.compactMap { row -> DeviceRow? in
            guard let entry = entries.first(where: { $0.id == row.entry.id }) else { return nil }
            row.entry = entry
            return row
        }
        let known = Set(kept.map(\.entry.id))
        let added = entries.filter { !known.contains($0.id) }.map { entry -> DeviceRow in
            let row = DeviceRow(entry: entry)
            row.target = self
            row.action = #selector(rowChosen(_:))
            list.addSubview(row)
            return row
        }
        let all = kept + added
        for row in rows where !all.contains(where: { $0 === row }) {
            row.removeFromSuperview()
        }
        rows = all.filter(\.entry.isSelected) + all.filter { !$0.entry.isSelected }
        arrange()
    }

    private func arrange() {
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(
                x: 0, y: Self.listInset + CGFloat(index) * DeviceRow.height, width: width, height: DeviceRow.height
            )
        }
        list.frame = NSRect(x: 0, y: 0, width: width, height: CGFloat(rows.count) * DeviceRow.height + Self.listInset * 2)
        scrollView.isHidden = rows.isEmpty
        emptyLabel.isHidden = !rows.isEmpty
        // Never less than two rows, so the popover doesn't jump when the first iPhone appears.
        let visibleRows = min(max(rows.count, 2), Self.maxVisibleRows)
        // With more to scroll to, half a row shows that the list goes on.
        let peek: CGFloat = rows.count > Self.maxVisibleRows ? DeviceRow.height / 2 : 0
        listHeight.constant = CGFloat(visibleRows) * DeviceRow.height + Self.listInset * 2 + peek
    }

    @objc private func rowChosen(_ sender: DeviceRow) {
        onSelect?(sender.entry)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        PopoverColor.inset.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
    }
}
