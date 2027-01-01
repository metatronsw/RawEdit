import AppKit
import RawEditCore
import RawEditSession

/// RawEdit > Settings: what counts for every window and is remembered. The same choices are in the Options menu.
@MainActor
final class SettingsWindow: NSObject, NSTextFieldDelegate {
	typealias Memory = Document.Options.Memory

	let window: NSWindow
	/// Called when something was chosen here.
	var onMemory: ((Memory, Int) -> Void)?

	private(set) var choices: [NSButton] = []
	let sizeField = NSTextField(string: "")
	private static let kinds: [Memory] = [.automatic, .always, .never]
	private var limit = Document.defaultMemoryLimit

	override init() {
		window = NSWindow(
			contentRect: NSRect(x: 0, y: 0, width: 440, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
		super.init()
		window.title = "Settings"
		window.isReleasedWhenClosed = false

		for (index, title) in ["Files up to", "Every file, whatever its size", "No file"].enumerated() {
			let choice = NSButton(radioButtonWithTitle: title, target: self, action: #selector(chosen(_:)))
			choice.tag = index
			choices.append(choice)
		}
		sizeField.alignment = .right
		sizeField.delegate = self
		sizeField.target = self
		sizeField.action = #selector(sizeEntered(_:))
		sizeField.setAccessibilityLabel("Largest file read into memory, in megabytes")
		sizeField.widthAnchor.constraint(equalToConstant: 64).isActive = true
		let upTo = NSStackView(views: [choices[0], sizeField, NSTextField(labelWithString: "MB")])
		upTo.spacing = 6

		let note = NSTextField(wrappingLabelWithString:
			"A file in memory no longer depends on the disk: undo goes on after saving, and when another program changes the "
				+ "file, the cursor stays with its text. Bigger files are read from the disk as they are needed. "
				+ "It counts from the next file that is opened or reloaded.")
		note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
		note.textColor = .secondaryLabelColor
		note.preferredMaxLayoutWidth = 400
		let title = NSTextField(labelWithString: "Read into memory:")
		title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
		let stack = NSStackView(views: [title, upTo, choices[1], choices[2], note])
		stack.orientation = .vertical
		stack.alignment = .leading
		stack.spacing = 8
		stack.setCustomSpacing(14, after: choices[2])
		stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
		stack.widthAnchor.constraint(equalToConstant: 440).isActive = true
		window.contentView = stack
		window.setContentSize(stack.fittingSize)
		window.center()
	}

	func show(memory: Memory, limit: Int) {
		update(memory: memory, limit: limit)
		window.makeKeyAndOrderFront(nil)
	}

	func update(memory: Memory, limit: Int) {
		self.limit = limit
		for (choice, kind) in zip(choices, SettingsWindow.kinds) { choice.state = kind == memory ? .on : .off }
		sizeField.stringValue = SettingsWindow.megabytes(limit)
	}

	static func megabytes(_ bytes: Int) -> String {
		String(format: "%.10g", Double(bytes) / Double(1 << 20))
	}

	/// What is typed is in MB, or has a unit of its own (512K, 2G). Nil if it is no size, or none at all.
	static func bytes(_ text: String) -> Int? {
		let text = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
		guard let last = text.last else { return nil }
		guard let size = LaunchOptions.byteSize(last.isNumber ? text + "M" : text), size > 0 else { return nil }
		return size
	}

	@objc func chosen(_ sender: NSButton) {
		onMemory?(SettingsWindow.kinds[sender.tag], limit)
		if sender.tag == 0 { window.makeFirstResponder(sizeField) }
	}

	@objc func sizeEntered(_ sender: Any?) {
		guard let size = SettingsWindow.bytes(sizeField.stringValue) else {
			NSSound.beep()
			sizeField.stringValue = SettingsWindow.megabytes(limit)
			return
		}
		sizeField.stringValue = SettingsWindow.megabytes(size)
		if size != limit { onMemory?(.automatic, size) }
	}

	func controlTextDidEndEditing(_ notification: Notification) { sizeEntered(nil) }
}
