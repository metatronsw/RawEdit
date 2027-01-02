import AppKit
import RawEditEditor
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

/// The middle of the status bar: what went wrong last, a warning, or what kind of build this is.
final class NoticeView: NSView {
	enum Kind { case build, warning, problem }
	private let label = NSTextField(labelWithString: "")
	private(set) var kind = Kind.build
	var text: String { label.stringValue }

	init() {
		super.init(frame: .zero)
		label.font = .systemFont(ofSize: 11, weight: .medium)
		label.lineBreakMode = .byTruncatingTail
		label.setContentCompressionResistancePriority(.defaultLow - 2, for: .horizontal)
		label.translatesAutoresizingMaskIntoConstraints = false
		addSubview(label)
		NSLayoutConstraint.activate([
			label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7), label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
			label.centerYAnchor.constraint(equalTo: centerYAnchor), heightAnchor.constraint(equalToConstant: 17),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("not used") }

	func show(_ text: String, _ kind: Kind, tip: String? = nil) {
		isHidden = text.isEmpty
		toolTip = tip ?? text
		guard text != label.stringValue || kind != self.kind else { return }
		label.stringValue = text
		self.kind = kind
		switch kind {
		case .build: label.textColor = .systemOrange
		// Yellow letters could not be read in the light appearance: the ground is yellow.
		case .warning: label.textColor = .black
		case .problem: label.textColor = .systemRed
		}
		needsDisplay = true
	}

	override func draw(_ dirtyRect: NSRect) {
		// A long message goes on behind it.
		(kind == .warning ? NSColor.systemYellow : .windowBackgroundColor).setFill()
		NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
	}
}

/// The strip under the text: what kind of view this is, the last message, and
/// where the cursor is. The position parts can be clicked to type a new value, the
/// icons to change what they show.
final class StatusBarView: NSView {
    enum Field: Int, CaseIterable {
		case line, column, offset, percent
		case mode, overwrite, encoding, wrap, memory, lock, journal, selecting
	}

    var onClick: ((Field) -> Void)?

    private let info = StatusBarView.label()
    private let message = StatusBarView.label()
    private let selection = StatusBarView.label()
    private let indexing = StatusBarView.label()
	/// In the middle: the newest problem, else the warning, else the word "debug" in a build for that.
	let notice = NoticeView()
	/// Holds until it is taken back; a problem is shown in its place.
	var warning: (text: String, tip: String)? { didSet { showNotice() } }
	private var problem = ""
	/// In the margin, so that nothing moves when it comes and goes.
	let mark = ChangeMark()
    let line = HoverButton()
    let column = HoverButton()
    let offset = HoverButton()
    let percent = HoverButton()
	/// At the left, each with the sign of what is the case now.
	private(set) var icons: [Field: HoverButton] = [:]
	private var shownIcons: [Field: String] = [:]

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
        info.setContentCompressionResistancePriority(.required, for: .horizontal)

        let buttons: [(NSButton, Field, String)] = [
            (line, .line, "Click to go to a line"), (column, .column, "Click to go to a column of this line"),
            (offset, .offset, "Click to go to a byte"), (percent, .percent, "Click to go to a percentage of the file"),
        ]
        for (button, field, tip) in buttons {
            button.isBordered = false
            button.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            button.contentTintColor = .labelColor
            button.toolTip = tip
            button.tag = field.rawValue
            button.target = self
            button.action = #selector(clicked(_:))
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
		let signs: [Field] = [.mode, .overwrite, .encoding, .wrap, .memory, .lock, .journal, .selecting]
		for field in signs {
			let button = HoverButton()
			button.isBordered = false
			button.imagePosition = .imageOnly
			button.tag = field.rawValue
			button.target = self
			button.action = #selector(clicked(_:))
			// All alike, so that nothing moves when a sign changes.
			button.widthAnchor.constraint(equalToConstant: 27).isActive = true
			icons[field] = button
		}
		let buttonsAtLeft = signs.map { icons[$0]! }
        let stack = NSStackView(views: [info] + buttonsAtLeft + [message, selection, line, column, offset, percent, indexing])
        stack.orientation = .horizontal
        stack.spacing = 12
        // The buttons bring their own margins.
        for button in [line, column, offset] + buttonsAtLeft.dropLast() { stack.setCustomSpacing(0, after: button) }
        stack.setCustomSpacing(4, after: selection)
		stack.setCustomSpacing(4, after: info)
		// In a narrow window the icons go, the last ones first.
		stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
		for (index, button) in buttonsAtLeft.enumerated() {
			stack.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: 900 - Float(index)), for: button)
		}
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 0, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
		mark.translatesAutoresizingMaskIntoConstraints = false
		addSubview(mark)
		notice.translatesAutoresizingMaskIntoConstraints = false
		addSubview(notice)
		let middle = notice.centerXAnchor.constraint(equalTo: centerXAnchor)
		middle.priority = .defaultLow
		NSLayoutConstraint.activate([
			middle, notice.centerYAnchor.constraint(equalTo: centerYAnchor),
			// Never over what can be clicked.
			notice.leadingAnchor.constraint(greaterThanOrEqualTo: message.leadingAnchor),
			notice.trailingAnchor.constraint(lessThanOrEqualTo: message.trailingAnchor),
		])
		showNotice()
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
		if let field = Field(rawValue: sender.tag) { onClick?(field) }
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

	/// Nil hides it. `isOn` is false for something that is switched off.
	private func set(_ field: Field, _ symbol: String?, _ tip: String = "", isOn: Bool = true, warns: Bool = false) {
		guard let button = icons[field] else { return }
		let key = "\(symbol ?? "")|\(tip)|\(isOn)|\(warns)"
		guard shownIcons[field] != key else { return }
		shownIcons[field] = key
		button.isHidden = symbol == nil
		guard let symbol else { return }
		button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
			.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))
		button.contentTintColor = warns ? .systemOrange : isOn ? .labelColor : .tertiaryLabelColor
		button.toolTip = tip
		button.setAccessibilityLabel(tip)
	}

	private func showIcons(_ status: Session.StatusInfo) {
		if status.mode == .hex {
			set(.mode, "01.square", "Hex view: click for the text")
		} else {
			set(.mode, "text.alignleft", "Text view: click for hex")
		}
		if status.overwrite {
			set(.overwrite, "character.textbox", "Typing overwrites: click to insert")
		} else {
			set(.overwrite, "character.cursor.ibeam", "Typing inserts: click to overwrite")
		}
		set(.encoding, "globe", "Encoding: \(status.encoding.displayName). Click to choose another")
		switch status.mode == .text ? status.wrap : nil {
		case .word?: set(.wrap, "arrow.turn.down.left", "Lines wrap at words: click to change")
		case .character?: set(.wrap, "text.word.spacing", "Lines wrap at any character: click to change")
		case WrapMode.none?: set(.wrap, "arrow.right.to.line", "Lines do not wrap: click to change")
		case nil: set(.wrap, nil)
		}
		if status.isInMemory {
			set(.memory, "memorychip.fill", "The file is in memory: click for the settings")
		} else {
			set(.memory, "internaldrive", "The file is read from the disk as needed: click for the settings")
		}
		if status.isLocked {
			set(.lock, "lock.fill", "The file is locked for other programs: click to unlock")
		} else {
			set(.lock, "lock.open", "The file is not locked: click to lock it while it is open", isOn: false)
		}
		if let problem = status.journalProblem {
			set(.journal, "exclamationmark.triangle.fill", "No edit journal: \(problem). Click to switch it off", warns: true)
		} else if status.isJournaling {
			set(.journal, "clock.arrow.circlepath", "Edit journal is on (recovers after a crash): click to switch it off")
		} else {
			set(.journal, "clock.arrow.circlepath", "Edit journal is off: click to switch it on", isOn: false)
		}
		set(.selecting, status.isSelecting ? "selection.pin.in.out" : nil, "Movement keys select: click to stop")
	}

	private func showNotice() {
		if !problem.isEmpty { return notice.show(problem, .problem) }
		if let warning { return notice.show(warning.text, .warning, tip: warning.tip) }
		#if DEBUG
		notice.show("debug", .build)
		#else
		notice.show("", .build)
		#endif
	}

    /// `text` is what to say: the session's message, or what it is busy with. A problem is shown in the middle.
	func update(_ status: Session.StatusInfo, text: String, isProblem: Bool = false) {
		mark.update(status)
		info.stringValue = humanSize(status.size)
		showIcons(status)
		message.stringValue = isProblem ? "" : text
		problem = isProblem ? text : ""
		showNotice()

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
		let carets = position?.caretCount ?? 1
        selection.isHidden = selected == 0 && carets == 1
		selection.stringValue = [carets > 1 ? "\(carets) cursors" : nil, selected > 0 ? "sel \(selected)" : nil].compactMap { $0 }.joined(separator: ", ")
        let fraction = position?.indexedFraction ?? 1
        indexing.isHidden = fraction >= 1
        indexing.stringValue = "indexing \(Int(fraction * 100))%"
    }
}
