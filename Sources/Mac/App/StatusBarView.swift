import AppKit
import RawEditSession

/// A piece of the status bar that can be clicked: it lights up under the mouse and
/// the pointer turns into a hand, so that it is seen to be a button.
final class HoverButton: NSButton {
    private(set) var isHovering = false {
        didSet { if isHovering != oldValue { needsDisplay = true } }
    }
    private var tracking: NSTrackingArea?

    override var intrinsicContentSize: NSSize {
        // Room on both sides for the highlight.
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 12, height: max(size.height, 18))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func viewDidHide() {
        super.viewDidHide()
        isHovering = false
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovering || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.34 : 0.2).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 0), xRadius: 4, yRadius: 4).fill()
        }
        super.draw(dirtyRect)
    }
}

/// The strip under the text: what kind of view this is, the last message, and
/// where the cursor is. The position parts can be clicked to type a new value.
final class StatusBarView: NSView {
    enum Field { case line, column, offset, percent }

    var onClick: ((Field) -> Void)?

    private let info = StatusBarView.label()
    private let message = StatusBarView.label()
    private let selection = StatusBarView.label()
    private let indexing = StatusBarView.label()
	/// In the margin, so that nothing moves when it comes and goes.
	let mark = ChangeMark()
    let line = HoverButton()
    let column = HoverButton()
    let offset = HoverButton()
    let percent = HoverButton()

    static let height: CGFloat = 24

    private static func label() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    init() {
        super.init(frame: .zero)
        message.textColor = .labelColor
        message.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        message.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let buttons: [(NSButton, Field, String)] = [
            (line, .line, "Click to go to a line"), (column, .column, "Click to go to a column of this line"),
            (offset, .offset, "Click to go to a byte"), (percent, .percent, "Click to go to a percentage of the file"),
        ]
        for (button, field, tip) in buttons {
            button.isBordered = false
            button.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            button.contentTintColor = .labelColor
            button.toolTip = tip
            button.tag = [Field.line, .column, .offset, .percent].firstIndex(of: field)!
            button.target = self
            button.action = #selector(clicked(_:))
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let stack = NSStackView(views: [info, message, selection, line, column, offset, percent, indexing])
        stack.orientation = .horizontal
        stack.spacing = 12
        // The buttons bring their own margins.
        for button in [line, column, offset] { stack.setCustomSpacing(0, after: button) }
        stack.setCustomSpacing(4, after: selection)
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 0, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
		mark.translatesAutoresizingMaskIntoConstraints = false
		addSubview(mark)
        NSLayoutConstraint.activate([
			mark.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
			mark.centerYAnchor.constraint(equalTo: centerYAnchor),
			mark.widthAnchor.constraint(equalToConstant: ChangeMark.size),
			mark.heightAnchor.constraint(equalToConstant: ChangeMark.size),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func clicked(_ sender: NSButton) {
        onClick?([Field.line, .column, .offset, .percent][sender.tag])
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }

    private static func set(_ button: NSButton, _ title: String?) {
        button.isHidden = title == nil
        if let title { button.title = title }
    }

    /// `text` is what to say: the session's message, or what it is busy with.
    func update(_ status: Session.StatusInfo, text: String) {
        var left = humanSize(status.size) + "   " + (status.mode == .hex ? "HEX" : "TEXT")
        left += " " + (status.overwrite ? "OVR" : "INS") + " " + status.encoding.displayName
        if status.mode == .text { left += " wrap:" + status.wrap.rawValue }
        if status.isInMemory { left += " MEM" }
        if status.isLocked { left += " LOCKED" }
        if status.journalProblem != nil { left += " NO-JOURNAL" }
        if status.isSelecting { left += " SELECT" }
		mark.update(status)
        info.stringValue = left
        message.stringValue = text

        let position = status.position
        var lineText: String?
        var columnText: String?
        if status.mode == .text, let position {
            if let number = position.line {
                lineText = "Ln \(number)/" + (position.lineCount.map { "\($0)" } ?? "?")
                if let column = position.column {
                    columnText = "Col " + (position.columnIsEstimate ? "~" : "") + "\(column)/"
                        + (position.columnCount.map { "\($0)" } ?? "?")
                }
            } else {
                lineText = "Ln ?"
            }
        }
        StatusBarView.set(line, lineText)
        StatusBarView.set(column, columnText)
        StatusBarView.set(offset, position.map { "0x" + String($0.offset, radix: 16, uppercase: true) })
        StatusBarView.set(percent, position.flatMap { $0.count > 0 ? "\($0.offset * 100 / $0.count)%" : nil })
        let selected = position?.selectionLength ?? 0
        selection.isHidden = selected == 0
        selection.stringValue = "sel \(selected)"
        let fraction = position?.indexedFraction ?? 1
        indexing.isHidden = fraction >= 1
        indexing.stringValue = "indexing \(Int(fraction * 100))%"
    }
}
