import AppKit

/// The message area for whatever needs fixing. It shows one item at a time, most important first, and
/// a small pager when there are more.
final class AttentionBannerView: NSView {
    private final class ActionButton: DrawnButton {
        var fillColor: NSColor = .black
        var textColor: NSColor = .white

        private var text: NSAttributedString {
            Self.attributed(title, font: .systemFont(ofSize: 12, weight: .semibold), color: textColor, alignment: .center)
        }

        override var intrinsicContentSize: NSSize {
            NSSize(width: ceil(text.size().width) + 24, height: 28)
        }

        override var focusShape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8) }

        override func draw(_ dirtyRect: NSRect) {
            fillColor.withAlphaComponent(isHighlighted ? 0.75 : (isHovered ? 0.9 : 1)).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
            let height = text.size().height
            text.draw(in: NSRect(x: 0, y: bounds.midY - height / 2, width: bounds.width, height: ceil(height)))
        }
    }

    private static let horizontalInset: CGFloat = 12
    private static let verticalInset: CGFloat = 10
    private static let pagerHeight: CGFloat = 20

    var onAction: ((AttentionItem.Action) -> Void)?
    var onHeightChanged: (() -> Void)?

    let messageLabel = NSTextField(wrappingLabelWithString: "")
    let actionButton: NSButton = ActionButton()
    let pagerButton = QuietTextButton(title: "", textSize: 11)

    private let width: CGFloat
    private var heightConstraint: NSLayoutConstraint!
    private var items: [AttentionItem] = []
    private var index = 0

    var currentItem: AttentionItem? { items.indices.contains(index) ? items[index] : nil }

    init(width: CGFloat) {
        self.width = width
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightConstraint = heightAnchor.constraint(equalToConstant: 0)
        heightConstraint.isActive = true

        messageLabel.font = .systemFont(ofSize: 12)
        messageLabel.isSelectable = false
        messageLabel.maximumNumberOfLines = 7
        messageLabel.cell?.truncatesLastVisibleLine = true
        for view in [messageLabel, actionButton, pagerButton] {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        actionButton.target = self
        actionButton.action = #selector(performAction)
        pagerButton.target = self
        pagerButton.action = #selector(showNext)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Needs attention")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    /// Keeps showing the same item while it is still there, unless something more important turned up.
    func show(_ newItems: [AttentionItem]) {
        guard newItems != items else { return }
        let shownKind = currentItem?.kind
        let topChanged = newItems.first?.kind != items.first?.kind
        items = newItems
        index = topChanged ? 0 : (newItems.firstIndex { $0.kind == shownKind } ?? 0)
        renderCurrentItem()
    }

    private func renderCurrentItem() {
        guard let item = currentItem, let button = actionButton as? ActionButton else {
            heightConstraint.constant = 0
            return
        }
        messageLabel.stringValue = item.message
        messageLabel.textColor = Self.textColor(item.tone)
        messageLabel.toolTip = item.help ?? item.message
        toolTip = messageLabel.toolTip

        button.isHidden = item.buttonTitle == nil
        button.title = item.buttonTitle ?? ""
        button.setAccessibilityLabel(item.buttonTitle)
        button.fillColor = Self.buttonFillColor(item.tone)
        button.textColor = Self.buttonTextColor(item.tone)
        button.invalidateIntrinsicContentSize()

        pagerButton.isHidden = items.count < 2
        pagerButton.update(title: "\(index + 1) of \(items.count) \u{203A}")
        pagerButton.setAccessibilityLabel("Message \(index + 1) of \(items.count). Show next.")
        pagerButton.toolTip = "Show the next message"
        pagerButton.textColor = Self.textColor(item.tone)

        arrange()
        button.needsDisplay = true
        needsDisplay = true
    }

    /// A short message sits next to its button. A longer one gets the full width, with the button below.
    private func arrange() {
        let left = Self.horizontalInset
        let top = Self.verticalInset
        let innerWidth = width - left * 2
        let buttonSize = actionButton.isHidden ? .zero : actionButton.intrinsicContentSize
        let pagerSize = pagerButton.isHidden ? .zero : NSSize(width: pagerButton.intrinsicContentSize.width, height: Self.pagerHeight)

        let besideWidth = buttonSize.width > 0 ? innerWidth - buttonSize.width - 8 : innerWidth
        let threeLines = ceil(NSLayoutManager().defaultLineHeight(for: messageLabel.font ?? .systemFont(ofSize: 12))) * 3 + 4
        let besideHeight = messageHeight(width: besideWidth)

        let height: CGFloat
        if besideHeight <= threeLines || buttonSize.width == 0 {
            messageLabel.frame = NSRect(x: left, y: top, width: besideWidth, height: besideHeight)
            var contentHeight = besideHeight
            if pagerSize.height > 0 {
                pagerButton.frame = NSRect(origin: NSPoint(x: left + 2, y: top + besideHeight + 2), size: pagerSize)
                contentHeight += pagerSize.height + 2
            }
            contentHeight = max(contentHeight, buttonSize.height)
            if contentHeight > besideHeight, pagerSize.height == 0 {
                messageLabel.frame.origin.y = top + (contentHeight - besideHeight) / 2
            }
            actionButton.frame = NSRect(
                origin: NSPoint(x: width - left - buttonSize.width, y: top + (contentHeight - buttonSize.height) / 2),
                size: buttonSize
            )
            height = contentHeight + top * 2
        } else {
            let fullHeight = messageHeight(width: innerWidth)
            messageLabel.frame = NSRect(x: left, y: top, width: innerWidth, height: fullHeight)
            let rowTop = top + fullHeight + 8
            actionButton.frame = NSRect(origin: NSPoint(x: width - left - buttonSize.width, y: rowTop), size: buttonSize)
            pagerButton.frame = NSRect(
                origin: NSPoint(x: left + 2, y: rowTop + (buttonSize.height - pagerSize.height) / 2), size: pagerSize
            )
            height = rowTop + buttonSize.height + top
        }

        if heightConstraint.constant != height {
            heightConstraint.constant = height
        }
    }

    private func messageHeight(width: CGFloat) -> CGFloat {
        let size = messageLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1_000)) ?? .zero
        return ceil(size.height)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let item = currentItem else { return }
        Self.fillColor(item.tone).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }

    @objc private func performAction() {
        if let action = currentItem?.action { onAction?(action) }
    }

    @objc private func showNext() {
        guard items.count > 1 else { return }
        index = (index + 1) % items.count
        renderCurrentItem()
        onHeightChanged?()
    }

    private static func fillColor(_ tone: AttentionItem.Tone) -> NSColor {
        tone == .warning ? .adaptive(0xFDEBC8, 0x40351A) : .adaptive(0xFEE4E2, 0x451F1E)
    }

    private static func textColor(_ tone: AttentionItem.Tone) -> NSColor {
        tone == .warning ? .adaptive(0x4A3000, 0xFFE7A8) : .adaptive(0x7A1A14, 0xFFC9C4)
    }

    private static func buttonFillColor(_ tone: AttentionItem.Tone) -> NSColor {
        tone == .warning ? .adaptive(0x4A3000, 0xFFDF80) : .adaptive(0x991B1B, 0xFF9C93)
    }

    private static func buttonTextColor(_ tone: AttentionItem.Tone) -> NSColor {
        tone == .warning ? .adaptive(0xFFFFFF, 0x33260A) : .adaptive(0xFFFFFF, 0x3A0F0C)
    }
}
