#if canImport(AppKit)
import AppKit

/// A line above the page to look for something on it.
final class FindBar: NSView, NSSearchFieldDelegate {
	static let height: CGFloat = 34
	let field = NSSearchField()
	private let count = NSTextField(labelWithString: "")
	private weak var view: MarkdownView?

	init(_ view: MarkdownView) {
		self.view = view
		super.init(frame: NSRect(x: 0, y: 0, width: 400, height: FindBar.height))
		field.placeholderString = "Find on the page"
		field.delegate = self
		field.sendsSearchStringImmediately = true
		field.target = self
		field.action = #selector(typed)
		count.textColor = .secondaryLabelColor
		count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
		count.setContentCompressionResistancePriority(.required, for: .horizontal)
		let steps = NSSegmentedControl(
			images: [
				NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous")!,
				NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next")!,
			], trackingMode: .momentary, target: self, action: #selector(step(_:)))
		let done = NSButton(title: "Done", target: self, action: #selector(close))
		done.bezelStyle = .rounded
		let line = NSStackView(views: [field, count, steps, done])
		line.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
		line.frame = bounds
		line.autoresizingMask = [.width, .height]
		addSubview(line)
	}
	required init?(coder: NSCoder) { fatalError("not used") }

	func update() {
		let found = view?.found ?? (count: 0, current: nil)
		count.stringValue = field.stringValue.isEmpty ? "" : found.current.map { "\($0) of \(found.count)" } ?? "Not found"
	}

	@objc private func typed() {
		guard view?.page.searched ?? "" != field.stringValue else { return }
		view?.find(field.stringValue)
	}
	@objc private func step(_ sender: NSSegmentedControl) { view?.findNext(backward: sender.selectedSegment == 0) }
	@objc private func close() { view?.hideFind() }

	func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
		switch selector {
		case #selector(NSResponder.insertNewline(_:)):
			typed()
			view?.findNext(backward: NSEvent.modifierFlags.contains(.shift))
		case #selector(NSResponder.cancelOperation(_:)): close()
		default: return false
		}
		return true
	}

	override func draw(_ dirtyRect: NSRect) {
		NSColor.windowBackgroundColor.setFill()
		bounds.fill()
		NSColor.separatorColor.setFill()
		NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
	}
}
#endif
