import AppKit
import RawEditSession
import RawEditViews
import UniformTypeIdentifiers

/// Settings > Shortcuts: a table of everything that can have a key. What is changed counts when it is saved, and that
/// takes that no key belongs to two things.
@MainActor
final class ShortcutSettings: NSObject, SettingsPage, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
	let title = "Shortcuts", symbol = "keyboard"
	let view = NSView()

	private let table: ShortcutTable
	/// Saves the table.
	private let onSave: (Shortcuts) -> Void

	let list = NSTableView()
	let search = NSSearchField()
	let problem = NSTextField(labelWithString: "")
	let recorder = KeyRecorder()
	private(set) var saveButton = NSButton(), revertButton = NSButton()
	/// Only there while the chosen function has a key that belongs to another one too.
	private(set) var overrideButton = NSButton()
	private var addButton = NSButton(), removeButton = NSButton(), resetButton = NSButton()

	/// As it would be saved.
	private(set) var draft: Shortcuts
	private var conflicts: [KeyChord: [String]] = [:]
	private var rows: [ShortcutTable.Action] = []

	init(table: ShortcutTable, onSave: @escaping (Shortcuts) -> Void) {
		self.table = table
		self.onSave = onSave
		draft = table.keys
		super.init()

		search.placeholderString = "Search by name or key"
		search.delegate = self
		for (id, title, width) in [("name", "Function", 260.0), ("group", "Menu", 130), ("keys", "Keys", 230)] {
			let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
			column.title = title
			column.width = width
			list.addTableColumn(column)
		}
		list.dataSource = self
		list.delegate = self
		list.usesAlternatingRowBackgroundColors = true
		list.rowHeight = 20
		list.target = self
		list.doubleAction = #selector(change(_:))
		let scroll = NSScrollView()
		scroll.documentView = list
		scroll.hasVerticalScroller = true
		scroll.borderType = .bezelBorder

		func button(_ title: String, _ action: Selector) -> NSButton { NSButton(title: title, target: self, action: action) }
		recorder.onRecord = { [weak self] chord, adds in self?.recorded(chord, adds: adds) }
		addButton = button("Add Key", #selector(add(_:)))
		removeButton = button("No Key", #selector(remove(_:)))
		resetButton = button("Reset", #selector(reset(_:)))
		saveButton = button("Save", #selector(save(_:)))
		revertButton = button("Revert", #selector(revert(_:)))
		overrideButton = button("Override", #selector(override(_:)))
		problem.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
		problem.lineBreakMode = .byTruncatingTail
		problem.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		func row(_ views: [NSView]) -> NSStackView {
			let row = NSStackView(views: views)
			row.spacing = 8
			return row
		}
		let space = NSView(), space2 = NSView()
		for one in [space, space2] { one.setContentHuggingPriority(.init(1), for: .horizontal) }
		let edit = row([recorder, addButton, removeButton, resetButton, space])
		let end = row([
			button("Import…", #selector(importKeys(_:))), button("Export…", #selector(exportKeys(_:))), button("Reset All", #selector(resetAll(_:))),
			space2, revertButton, saveButton,
		])
		let notice = row([problem, overrideButton])
		// (As high with the button as without it, so that nothing moves.)
		notice.heightAnchor.constraint(equalToConstant: 24).isActive = true
		let stack = NSStackView(views: [search, scroll, edit, notice, end])
		stack.orientation = .vertical
		stack.alignment = .leading
		stack.spacing = 10
		SettingsWindow.fill(view, with: stack)
		for one in [search, scroll, edit, notice, end] { one.widthAnchor.constraint(equalToConstant: 640).isActive = true }
		scroll.heightAnchor.constraint(equalToConstant: 340).isActive = true
		update()
	}

	func update() {
		draft = table.keys
		show()
	}

	private func show() {
		conflicts = draft.conflicts
		let words = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
		let chosen = selected?.id
		rows = table.actions.filter { action in
			guard !words.isEmpty else { return true }
			let keys = draft.keys[action.id] ?? []
			return action.title.lowercased().contains(words) || action.group.lowercased().contains(words)
				|| keys.contains { $0.description.contains(words) || $0.symbols.lowercased().contains(words) }
		}
		// What has to be settled comes first.
		let wrong = Set(conflicts.values.joined())
		rows = rows.filter { wrong.contains($0.id) } + rows.filter { !wrong.contains($0.id) }
		list.reloadData()
		if let chosen, let index = rows.firstIndex(where: { $0.id == chosen }) {
			list.selectRowIndexes([index], byExtendingSelection: false)
			list.scrollRowToVisible(index)
		}
		selectionChanged()
	}

	private func showProblem() {
		let isChanged = draft != table.keys
		func names(_ ids: [String]) -> String { ids.map { "“\(table.title(of: $0))”" }.joined(separator: " and ") }
		let own = selected.flatMap { action in (draft.keys[action.id] ?? []).first { conflicts[$0] != nil } }
		overrideButton.isHidden = own == nil
		if let own, let action = selected {
			let others = (conflicts[own] ?? []).filter { $0 != action.id }
			problem.stringValue = "\(own.symbols) is used by \(names(others)), which loses it with Override."
			problem.textColor = .systemOrange
			overrideButton.toolTip = "Give \(own.symbols) to “\(action.title)” only"
		} else if let (chord, ids) = conflicts.min(by: { $0.key.description < $1.key.description }) {
			let more = conflicts.count > 1 ? " — and \(conflicts.count - 1) more" : ""
			problem.stringValue = "\(chord.symbols) belongs to \(names(ids))\(more). Select the one that keeps it."
			problem.textColor = .systemOrange
		} else {
			problem.stringValue = isChanged ? "Not saved yet." : "Double-click a function, then press its new key."
			problem.textColor = .secondaryLabelColor
		}
		saveButton.isEnabled = isChanged && conflicts.isEmpty
		revertButton.isEnabled = isChanged
	}

	private var selected: ShortcutTable.Action? { rows.indices.contains(list.selectedRow) ? rows[list.selectedRow] : nil }

	private func selectionChanged() {
		recorder.stop()
		let action = selected
		recorder.isEnabled = action != nil
		addButton.isEnabled = action != nil
		removeButton.isEnabled = action.map { !(draft.keys[$0.id] ?? []).isEmpty } ?? false
		resetButton.isEnabled = action.map { draft.keys[$0.id] != $0.defaults } ?? false
		showProblem()
	}

	// MARK: The table

	func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

	func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
		guard let column, rows.indices.contains(row) else { return nil }
		let action = rows[row], keys = draft.keys[action.id] ?? []
		let field = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? NSTextField ?? {
			let field = NSTextField(labelWithString: "")
			field.identifier = column.identifier
			field.lineBreakMode = .byTruncatingTail
			return field
		}()
		let wrong = keys.filter { conflicts[$0] != nil }
		field.textColor = .labelColor
		field.toolTip = nil
		switch column.identifier.rawValue {
		case "name": field.stringValue = action.title
		case "group":
			field.stringValue = action.group
			field.textColor = .secondaryLabelColor
		default:
			field.stringValue = keys.map(\.symbols).joined(separator: "   ")
			if keys != action.defaults { field.textColor = .controlAccentColor }
			if !wrong.isEmpty {
				field.textColor = .systemOrange
				field.stringValue = "⚠︎ " + field.stringValue
				let others = Set(wrong.flatMap { conflicts[$0] ?? [] }).subtracting([action.id]).map(table.title).sorted()
				field.toolTip = "Also: " + others.joined(separator: ", ")
			}
		}
		return field
	}

	func tableViewSelectionDidChange(_ notification: Notification) { selectionChanged() }
	func controlTextDidChange(_ notification: Notification) { show() }

	// MARK: Changing

	/// The row of that function; for the tests too.
	func select(_ id: String) {
		guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
		list.selectRowIndexes([index], byExtendingSelection: false)
		selectionChanged()
	}

	@objc private func change(_ sender: Any?) { if selected != nil { recorder.start(adds: false) } }
	@objc private func add(_ sender: Any?) { if selected != nil { recorder.start(adds: true) } }

	func recorded(_ chord: KeyChord, adds: Bool) {
		guard let action = selected else { return }
		guard !chord.isReserved else {
			problem.stringValue = "\(chord.symbols) is needed for typing and moving: hold ⌘, ⌃ or ⌥ with it."
			problem.textColor = .systemOrange
			return NSSound.beep()
		}
		var keys = adds ? draft.keys[action.id] ?? [] : []
		if !keys.contains(chord) { keys.append(chord) }
		draft.keys[action.id] = keys
		show()
	}

	/// The chosen function keeps its keys, and the others that have them lose them.
	@objc func override(_ sender: Any?) {
		guard let action = selected else { return }
		for chord in draft.keys[action.id] ?? [] {
			for id in conflicts[chord] ?? [] where id != action.id { draft.keys[id]?.removeAll { $0 == chord } }
		}
		show()
	}

	@objc func remove(_ sender: Any?) {
		guard let action = selected else { return }
		draft.keys[action.id] = []
		show()
	}

	@objc func reset(_ sender: Any?) {
		guard let action = selected else { return }
		draft.keys[action.id] = action.defaults
		show()
	}

	@objc func resetAll(_ sender: Any?) {
		draft = table.defaults
		show()
	}

	@objc func revert(_ sender: Any?) { update() }

	@objc func save(_ sender: Any?) {
		guard conflicts.isEmpty else { return NSSound.beep() }
		onSave(draft)
		update()
	}

	// MARK: Files

	@objc private func exportKeys(_ sender: Any?) {
		guard let window = view.window else { return }
		let panel = NSSavePanel()
		panel.allowedContentTypes = [.json]
		panel.nameFieldStringValue = "RawEdit Shortcuts.json"
		panel.beginSheetModal(for: window) { [weak self] answer in
			guard let self, answer == .OK, let url = panel.url else { return }
			do { try self.draft.exported().write(to: url, options: .atomic) } catch { self.report(error) }
		}
	}

	@objc private func importKeys(_ sender: Any?) {
		guard let window = view.window else { return }
		let panel = NSOpenPanel()
		panel.allowedContentTypes = [.json]
		panel.beginSheetModal(for: window) { [weak self] answer in
			guard let self, answer == .OK, let url = panel.url else { return }
			do { try self.take(Data(contentsOf: url)) } catch { self.report(error) }
		}
	}

	/// Shows what a file has, to be looked at and saved. What it does not name has its first keys.
	func take(_ data: Data) throws {
		let found = try Shortcuts(exported: data)
		let known = Set(table.actions.map(\.id))
		draft = table.defaults.replaced(by: Shortcuts(found.keys.filter { known.contains($0.key) }))
		show()
	}

	private func report(_ error: Error) {
		guard let window = view.window else { return }
		let alert = NSAlert()
		alert.messageText = "The shortcuts cannot be exchanged with that file."
		alert.informativeText = "\(error)"
		alert.beginSheetModal(for: window)
	}
}

/// A button that takes the next key that is pressed.
@MainActor
final class KeyRecorder: NSButton {
	var onRecord: ((KeyChord, _ adds: Bool) -> Void)?
	private(set) var isRecording = false
	private var adds = false

	init() {
		super.init(frame: .zero)
		bezelStyle = .rounded
		target = self
		action = #selector(pressed(_:))
		widthAnchor.constraint(equalToConstant: 170).isActive = true
		stop()
	}
	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("not used") }

	override var acceptsFirstResponder: Bool { true }
	@objc private func pressed(_ sender: Any?) { if isRecording { stop() } else { start(adds: false) } }

	func start(adds: Bool) {
		self.adds = adds
		isRecording = true
		title = "Press a Key…"
		window?.makeFirstResponder(self)
	}

	func stop() {
		isRecording = false
		title = "Change Key"
	}

	override func resignFirstResponder() -> Bool {
		stop()
		return super.resignFirstResponder()
	}

	private func take(_ event: NSEvent) {
		guard let chord = KeyChord(event) else { return }
		stop()
		// Esc alone leaves everything as it was.
		if chord != KeyChord("escape") { onRecord?(chord, adds) }
	}

	/// Before the menus get it.
	override func performKeyEquivalent(with event: NSEvent) -> Bool {
		guard isRecording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
		take(event)
		return true
	}
	override func keyDown(with event: NSEvent) { if isRecording { take(event) } else { super.keyDown(with: event) } }
}
