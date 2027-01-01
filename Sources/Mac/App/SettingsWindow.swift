import AppKit
import RawEditCore
import RawEditSession

/// One of the pages in RawEdit > Settings.
@MainActor
protocol SettingsPage: AnyObject {
	var title: String { get }
	/// An SF Symbol.
	var symbol: String { get }
	var view: NSView { get }
	/// Shows what holds now.
	func update()
}

/// RawEdit > Settings: what counts for every window and is remembered (see `Settings`). Much of it is in the menus too.
@MainActor
final class SettingsWindow: NSObject {
	let window: NSWindow
	let files: FileSettings
	let editor: EditorSettings
	let theme: ThemeSettings
	let shortcuts: ShortcutSettings
	let pages: [SettingsPage]
	private let tabs = Tabs()

	init(app: AppDelegate) {
		files = FileSettings(app: app)
		editor = EditorSettings(app: app)
		theme = ThemeSettings(app: app)
		shortcuts = ShortcutSettings(table: app.shortcutTable) { [weak app] in app?.setShortcuts($0) }
		pages = [files, editor, theme, shortcuts, IDESettings()]
		tabs.tabStyle = .toolbar
		for page in pages {
			let controller = NSViewController()
			controller.view = page.view
			controller.title = page.title
			let item = NSTabViewItem(viewController: controller)
			item.label = page.title
			item.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: page.title)
			tabs.addTabViewItem(item)
		}
		window = NSWindow(contentViewController: tabs)
		super.init()
		window.styleMask = [.titled, .closable]
		window.toolbarStyle = .preference
		window.title = pages[0].title
		window.isReleasedWhenClosed = false
		tabs.fit(window)
		window.center()
	}

	func show() {
		update()
		window.makeKeyAndOrderFront(nil)
	}

	func show(page index: Int) {
		tabs.selectedTabViewItemIndex = index
		show()
	}

	func update() {
		// Keys that are being changed stay as they are until they are saved or given up.
		for page in pages where !(page === shortcuts && window.isVisible) { page.update() }
	}

	/// The window is as large as the page in it.
	private final class Tabs: NSTabViewController {
		override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
			super.tabView(tabView, didSelect: item)
			guard let window = view.window else { return }
			window.title = item?.label ?? "Settings"
			fit(window)
		}

		func fit(_ window: NSWindow) {
			guard tabViewItems.indices.contains(selectedTabViewItemIndex), let page = tabViewItems[selectedTabViewItemIndex].viewController?.view
			else { return }
			page.layoutSubtreeIfNeeded()
			var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: page.fittingSize))
			frame.origin = NSPoint(x: window.frame.midX - frame.width / 2, y: window.frame.maxY - frame.height)
			window.setFrame(frame, display: true, animate: window.isVisible)
		}
	}

	// MARK: What pages are made of

	static func fill(_ view: NSView, with content: NSView, width: CGFloat) {
		content.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(content)
		NSLayoutConstraint.activate([
			view.widthAnchor.constraint(equalToConstant: width),
			content.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
			content.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
			content.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
			content.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
		])
	}

	/// Names at the left, and what is chosen beside them.
	static func form(_ rows: [(String, NSView)]) -> NSGridView {
		let grid = NSGridView(views: rows.map { [NSTextField(labelWithString: $0.0), $0.1] })
		grid.rowSpacing = 10
		grid.columnSpacing = 10
		grid.column(at: 0).xPlacement = .trailing
		grid.column(at: 0).width = 130
		grid.column(at: 1).xPlacement = .leading
		grid.rowAlignment = .firstBaseline
		return grid
	}

	static func note(_ text: String, width: CGFloat = 340) -> NSTextField {
		let note = NSTextField(wrappingLabelWithString: text)
		note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
		note.textColor = .secondaryLabelColor
		note.preferredMaxLayoutWidth = width
		note.widthAnchor.constraint(equalToConstant: width).isActive = true
		return note
	}

	static func row(_ views: [NSView]) -> NSStackView {
		let row = NSStackView(views: views)
		row.spacing = 6
		row.alignment = .firstBaseline
		// As wide as what is in it: a row in a column would be stretched otherwise, and its last view pushed away.
		row.setHuggingPriority(.required, for: .horizontal)
		return row
	}

	static func column(_ views: [NSView]) -> NSStackView {
		let column = NSStackView(views: views)
		column.orientation = .vertical
		column.alignment = .leading
		column.spacing = 6
		return column
	}
}

/// A field for a whole number with a pair of arrows.
@MainActor
final class NumberField: NSObject, NSTextFieldDelegate {
	let field = NSTextField(string: "")
	let stepper = NSStepper()
	var onChange: ((Int) -> Void)?
	private let range: ClosedRange<Int>
	var value: Int {
		didSet {
			field.stringValue = "\(value)"
			stepper.integerValue = value
		}
	}
	var isEnabled = true {
		didSet {
			field.isEnabled = isEnabled
			stepper.isEnabled = isEnabled
		}
	}
	var view: NSView { SettingsWindow.row([field, stepper]) }

	init(_ range: ClosedRange<Int>, label: String, width: CGFloat = 48) {
		self.range = range
		value = range.lowerBound
		super.init()
		field.alignment = .right
		field.delegate = self
		field.target = self
		field.action = #selector(entered(_:))
		field.setAccessibilityLabel(label)
		field.widthAnchor.constraint(equalToConstant: width).isActive = true
		stepper.minValue = Double(range.lowerBound)
		stepper.maxValue = Double(range.upperBound)
		stepper.valueWraps = false
		stepper.target = self
		stepper.action = #selector(stepped(_:))
	}

	private func take(_ new: Int) {
		let old = value
		value = new
		if new != old { onChange?(new) }
	}

	@objc private func stepped(_ sender: Any?) { take(stepper.integerValue) }
	@objc func entered(_ sender: Any?) {
		guard let number = Int(field.stringValue.trimmingCharacters(in: .whitespaces)), range.contains(number) else {
			NSSound.beep()
			let old = value
			value = old
			return
		}
		take(number)
	}
	func controlTextDidEndEditing(_ notification: Notification) { entered(nil) }
}

/// Settings > Files: what is held in memory, and when it is saved.
@MainActor
final class FileSettings: NSObject, SettingsPage, NSTextFieldDelegate {
	typealias Memory = Document.Options.Memory
	let title = "Files", symbol = "internaldrive"
	let view = NSView()
	private weak var app: AppDelegate?

	private(set) var choices: [NSButton] = []
	let sizeField = NSTextField(string: "")
	let autosave = NSPopUpButton()
	let seconds = NumberField(1...3600, label: "Seconds until it is saved")
	let safeSave = NSButton(checkboxWithTitle: "Safe save: write a new copy instead of moving data in the file", target: nil, action: nil)
	let journal = NSButton(checkboxWithTitle: "Edit journal: recover unsaved edits after a crash", target: nil, action: nil)
	private static let kinds: [Memory] = [.automatic, .always, .never]
	private static let times: [(Session.Autosave.When, String)] = [
		(.off, "Never"), (.pause, "After a pause in editing"), (.interval, "Regularly while there are changes"),
	]
	private var limit = Document.defaultMemoryLimit

	init(app: AppDelegate) {
		self.app = app
		super.init()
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
		let memory = SettingsWindow.column([
			SettingsWindow.row([choices[0], sizeField, NSTextField(labelWithString: "MB")]), choices[1], choices[2],
			SettingsWindow.note(
				"A file in memory no longer depends on the disk: undo goes on after saving, and when another program changes the "
					+ "file, the cursor stays with its text. Bigger files are read from the disk as they are needed. "
					+ "It counts from the next file that is opened or reloaded."),
		])

		autosave.addItems(withTitles: FileSettings.times.map(\.1))
		autosave.target = self
		autosave.action = #selector(autosaveChosen(_:))
		seconds.onChange = { [weak self] _ in self?.autosaveChosen(nil) }
		let time = SettingsWindow.column([
			autosave, SettingsWindow.row([NSTextField(labelWithString: "After"), seconds.view, NSTextField(labelWithString: "seconds")]),
			SettingsWindow.note(
				"Only files that exist already. What would need a question is left to you: a file that another program changed, a save "
					+ "that writes much, or after which there is no undo."),
		])

		for box in [safeSave, journal] {
			box.target = self
			box.action = #selector(saveChosen(_:))
		}
		let saving = SettingsWindow.column([
			safeSave, journal, SettingsWindow.note("For files that are opened from now on; the Options menu has both for the window."),
		])
		let form = SettingsWindow.form([("Read into memory:", memory), ("Save by itself:", time), ("Saving:", saving)])
		form.rowSpacing = 18
		SettingsWindow.fill(view, with: form, width: 560)
	}

	func update() {
		guard let app else { return }
		let (memory, limit) = app.memoryOptions
		self.limit = limit
		for (choice, kind) in zip(choices, FileSettings.kinds) { choice.state = kind == memory ? .on : .off }
		sizeField.stringValue = FileSettings.megabytes(limit)
		let when = app.autosave
		autosave.selectItem(at: FileSettings.times.firstIndex { $0.0 == when.when } ?? 0)
		seconds.value = when.seconds
		seconds.isEnabled = when.when != .off
		safeSave.state = app.savesSafely ? .on : .off
		journal.state = app.keepsJournal ? .on : .off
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
		app?.setMemory(FileSettings.kinds[sender.tag], limit: limit)
		if sender.tag == 0 { view.window?.makeFirstResponder(sizeField) }
	}

	@objc func sizeEntered(_ sender: Any?) {
		guard let size = FileSettings.bytes(sizeField.stringValue) else {
			NSSound.beep()
			sizeField.stringValue = FileSettings.megabytes(limit)
			return
		}
		sizeField.stringValue = FileSettings.megabytes(size)
		if size != limit { app?.setMemory(.automatic, limit: size) }
	}

	func controlTextDidEndEditing(_ notification: Notification) { sizeEntered(nil) }

	@objc func autosaveChosen(_ sender: Any?) {
		app?.setAutosave(Session.Autosave(FileSettings.times[max(autosave.indexOfSelectedItem, 0)].0, seconds: seconds.value))
	}

	@objc func saveChosen(_ sender: Any?) { app?.setSaving(safely: safeSave.state == .on, journal: journal.state == .on) }
}

/// Settings > Editor: how text is indented and shown.
@MainActor
final class EditorSettings: NSObject, SettingsPage {
	let title = "Editor", symbol = "text.alignleft"
	let view = NSView()
	private weak var app: AppDelegate?

	let tabWidth = NumberField(1...16, label: "Width of a tab")
	private(set) var indents: [NSButton] = []
	let font = NSTextField(labelWithString: "")
	let lineNumbers = NSButton(checkboxWithTitle: "Line numbers", target: nil, action: nil)
	let endMarks = NSButton(checkboxWithTitle: "Tildes past the end", target: nil, action: nil)
	let folding = NSButton(checkboxWithTitle: "Signs beside the text that fold and unfold code", target: nil, action: nil)
	let pinned = NSButton(checkboxWithTitle: "Enclosing lines of code stay at the top, up to", target: nil, action: nil)
	let pinnedCount = NumberField(1...20, label: "Most lines kept at the top")

	init(app: AppDelegate) {
		self.app = app
		super.init()
		for (index, title) in ["Tabs", "Spaces"].enumerated() {
			let choice = NSButton(radioButtonWithTitle: title, target: self, action: #selector(indentChosen(_:)))
			choice.tag = index
			indents.append(choice)
		}
		tabWidth.onChange = { [weak self] _ in self?.indentChanged() }
		pinnedCount.onChange = { [weak self] _ in self?.lookChosen(nil) }
		for box in [lineNumbers, endMarks, folding, pinned] {
			box.target = self
			box.action = #selector(lookChosen(_:))
		}
		let choose = NSButton(title: "Change…", target: app, action: #selector(AppDelegate.showFonts(_:)))
		let form = SettingsWindow.form([
			("Tab width:", SettingsWindow.row([tabWidth.view, NSTextField(labelWithString: "columns")])),
			("Indent with:", SettingsWindow.column([
				SettingsWindow.row(indents),
				SettingsWindow.note("For the Tab key and for indenting lines. Text that is there already stays as it is."),
			])),
			("Font:", SettingsWindow.row([font, choose])),
			("Show:", SettingsWindow.column([
				lineNumbers, endMarks, folding, SettingsWindow.row([pinned, pinnedCount.view]),
				SettingsWindow.note("Code belongs to the line above it that is indented less; Markdown to its headings."),
			])),
		])
		form.rowSpacing = 16
		SettingsWindow.fill(view, with: form, width: 560)
	}

	func update() {
		guard let app else { return }
		let (width, spaces) = app.indentation
		tabWidth.value = width
		for choice in indents { choice.state = (choice.tag == 1) == spaces ? .on : .off }
		font.stringValue = "\(app.fontTitle), \(String(format: "%g", Double(app.fontSize))) pt"
		lineNumbers.state = app.lineNumbers ? .on : .off
		endMarks.state = app.endMarks ? .on : .off
		folding.state = app.folding ? .on : .off
		pinned.state = app.pinnedLines > 0 ? .on : .off
		if app.pinnedLines > 0 { pinnedCount.value = app.pinnedLines } else if pinnedCount.value < 2 { pinnedCount.value = 5 }
		pinnedCount.isEnabled = app.pinnedLines > 0
	}

	private func indentChanged() { app?.setIndentation(width: tabWidth.value, spaces: indents[1].state == .on) }
	@objc func indentChosen(_ sender: NSButton) { indentChanged() }
	@objc func lookChosen(_ sender: Any?) {
		guard let app else { return }
		let wanted = (lineNumbers.state == .on, endMarks.state == .on, folding.state == .on, pinned.state == .on ? pinnedCount.value : 0)
		if app.lineNumbers != wanted.0 { app.toggleLineNumbers() }
		if app.endMarks != wanted.1 { app.toggleEndMarks() }
		if app.folding != wanted.2 { app.setFolding(wanted.2) }
		if app.pinnedLines != wanted.3 { app.setPinnedLines(wanted.3) }
	}
}

/// Settings > IDE: nothing yet but its place.
@MainActor
final class IDESettings: SettingsPage {
	let title = "IDE", symbol = "hammer"
	let view = NSView()

	init() {
		let label = NSTextField(labelWithString: "Building with Xcode and for Android")
		label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
		let column = SettingsWindow.column([label, SettingsWindow.note("The settings for it will be here. There is nothing to set yet.", width: 400)])
		SettingsWindow.fill(view, with: column, width: 560)
		view.heightAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
		column.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor).isActive = true
	}
	func update() {}
}
