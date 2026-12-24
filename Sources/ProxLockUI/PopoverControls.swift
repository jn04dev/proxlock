import AppKit

/// Base for the popover's own buttons. They stay real NSButtons, so clicks, the space bar and VoiceOver
/// keep working, and only the drawing is replaced.
class DrawnButton: NSButton {
    private(set) var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    init(title: String = "") {
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.required, for: .vertical)
        setAccessibilityLabel(title)
        // A menu bar app is usually not the active one, not even while its popover is open.
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func viewDidHide() {
        super.viewDidHide()
        isHovered = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        isHovered = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        focusShape.fill()
    }

    /// The outline of the keyboard focus ring.
    var focusShape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6) }

    static func drawSymbol(_ name: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, centeredAt center: NSPoint) {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        image.draw(
            in: NSRect(
                x: center.x - image.size.width / 2, y: center.y - image.size.height / 2,
                width: image.size.width, height: image.size.height
            ),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
        )
    }

    static func attributed(
        _ text: String,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = alignment
        return NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph
        ])
    }
}

/// A filled button for the one thing a message asks for.
final class FilledButton: DrawnButton {
    var fillColor: NSColor = .black
    var textColor: NSColor = .white

    func update(title: String) {
        self.title = title
        setAccessibilityLabel(title)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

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

/// A square button with a symbol, 30 points wide in the header.
final class HeaderIconButton: DrawnButton {
    var symbolName: String {
        didSet { needsDisplay = true }
    }

    /// Filled while what it controls is on: paused, or Settings open.
    var isOn = false {
        didSet { needsDisplay = true }
    }

    /// A small dot for something new behind this button.
    var showsBadge = false {
        didSet { needsDisplay = true }
    }

    private let symbolSize: CGFloat

    init(symbolName: String, label: String, size: CGFloat = 30, symbolSize: CGFloat = 13.5) {
        self.symbolName = symbolName
        self.symbolSize = symbolSize
        super.init()
        setLabel(label)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size)
        ])
    }

    func setLabel(_ label: String) {
        toolTip = label
        setAccessibilityLabel(label)
    }

    override var focusShape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8) }

    override func draw(_ dirtyRect: NSRect) {
        let fill: NSColor? = isHighlighted
            ? PopoverColor.controlPressed
            : (isOn ? PopoverColor.controlOn : (isHovered && isEnabled ? PopoverColor.controlHover : nil))
        if let fill {
            fill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        Self.drawSymbol(
            symbolName, size: symbolSize, weight: .medium,
            color: isEnabled ? PopoverColor.primaryText : .tertiaryLabelColor,
            centeredAt: NSPoint(x: bounds.midX, y: bounds.midY)
        )
        if showsBadge {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.maxX - 9, y: isFlipped ? 3 : bounds.maxY - 9, width: 6, height: 6)).fill()
        }
    }
}

/// A full-width Settings row: what it is on the left, its value and an arrow on the right.
final class SettingsValueRow: DrawnButton {
    static let height: CGFloat = 34

    var value = "" {
        didSet {
            guard value != oldValue else { return }
            setAccessibilityValue(value)
            needsDisplay = true
        }
    }

    /// Set for rows that open in place. Their arrow then points down while they are open.
    var isExpanded: Bool? {
        didSet {
            if let isExpanded { setAccessibilityExpanded(isExpanded) }
            needsDisplay = true
        }
    }

    override init(title: String) {
        super.init(title: title)
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
    }

    /// Both texts never overlap: the title gets the room it needs, and the value the rest.
    var titleRect: NSRect {
        let size = titleText.size()
        return NSRect(x: 0, y: bounds.midY - size.height / 2, width: ceil(size.width), height: ceil(size.height))
    }

    var valueRect: NSRect {
        let size = valueText.size()
        let arrowSpace: CGFloat = 15
        let left = titleRect.maxX + 16
        return NSRect(
            x: left, y: bounds.midY - size.height / 2,
            width: max(0, bounds.maxX - arrowSpace - left), height: ceil(size.height)
        )
    }

    private var titleText: NSAttributedString {
        Self.attributed(title, font: .systemFont(ofSize: 13), color: PopoverColor.primaryText)
    }

    private var valueText: NSAttributedString {
        let isActive = isHovered || isHighlighted
        return Self.attributed(
            value, font: .monospacedDigitSystemFont(ofSize: 13, weight: .regular),
            color: isActive ? PopoverColor.primaryText : PopoverColor.secondaryText, alignment: .right
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        titleText.draw(in: titleRect)
        valueText.draw(in: valueRect)
        Self.drawSymbol(
            isExpanded == true ? "chevron.down" : "chevron.right", size: 9, weight: .semibold,
            color: PopoverColor.secondaryText,
            centeredAt: NSPoint(x: bounds.maxX - 5, y: bounds.midY)
        )
    }
}

/// A quiet text button for the footer, the phone picker and the banner's pager. Filled green when it installs an update.
final class QuietTextButton: DrawnButton {
    var isProminent = false {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    var textColor: NSColor = PopoverColor.secondaryText {
        didSet { needsDisplay = true }
    }

    private let textSize: CGFloat

    init(title: String, textSize: CGFloat = 12) {
        self.textSize = textSize
        super.init(title: title)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    func update(title: String) {
        guard title != self.title else { return }
        self.title = title
        setAccessibilityLabel(title)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private var text: NSAttributedString {
        let color: NSColor
        if !isEnabled {
            color = .tertiaryLabelColor
        } else if isProminent {
            color = RangeZone.green.pillTextColor
        } else {
            color = isHovered ? PopoverColor.primaryText : textColor
        }
        return Self.attributed(
            title, font: .monospacedDigitSystemFont(ofSize: textSize, weight: isProminent ? .semibold : .regular), color: color
        )
    }

    private var padding: CGFloat { isProminent ? 9 : 0 }

    override var intrinsicContentSize: NSSize {
        let size = text.size()
        return NSSize(width: ceil(size.width) + padding * 2, height: max(20, ceil(size.height) + 4))
    }

    override func draw(_ dirtyRect: NSRect) {
        if isProminent {
            let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
            RangeZone.green.pillFillColor.setFill()
            shape.fill()
            RangeZone.green.pillRingColor.setStroke()
            shape.stroke()
        }
        let text = text
        let size = text.size()
        text.draw(in: NSRect(
            x: padding, y: bounds.midY - size.height / 2,
            width: bounds.width - padding * 2, height: ceil(size.height)
        ))
        if isHighlighted {
            PopoverColor.controlHover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
    }
}

/// The 9 point status dot and the soft ring around it.
final class StatusDotView: NSView {
    static let diameter: CGFloat = 9
    static let haloWidth: CGFloat = 3

    var zone: RangeZone = .neutral {
        didSet { if zone != oldValue { needsDisplay = true } }
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let size = Self.diameter + Self.haloWidth * 2
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size)
        ])
        setAccessibilityElement(false)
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
        zone.haloColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        zone.dotColor.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: Self.haloWidth, dy: Self.haloWidth)).fill()
    }
}

/// The popover's background: clear, with a hint of the current range colour along the top edge.
final class RangeWashView: NSView {
    private static let washHeight: CGFloat = 104

    var zone: RangeZone = .neutral {
        didSet { if zone != oldValue { needsDisplay = true } }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard zone != .neutral else { return }
        let area = NSRect(x: 0, y: bounds.maxY - Self.washHeight, width: bounds.width, height: Self.washHeight)
        // Resolved here, because a gradient doesn't follow Light and Dark Mode by itself.
        guard let color = zone.washColor.usingColorSpace(.sRGB) else { return }
        NSGradient(starting: color, ending: color.withAlphaComponent(0))?.draw(in: area, angle: -90)
    }
}

/// A one point line between sections.
final class HairlineView: NSView {
    init() {
        super.init(frame: .zero)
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
        PopoverColor.hairline.setFill()
        bounds.fill()
    }
}
