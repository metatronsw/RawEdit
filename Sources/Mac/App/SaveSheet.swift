import AppKit
import RawEditEditor
import RawEditViews
import UniformTypeIdentifiers

/// Where and how to save a document, in one sheet: name, tags, folder and encoding. For a document that is being
/// closed also the question whether to save it, laid out as in TextEdit. The system's own save panel has no public way
/// to a third button. Its browser for folders is behind the arrow.
@MainActor
final class SaveSheet: NSObject, NSTextFieldDelegate {
	struct Choice: Equatable {
		var file: URL
		var encoding: TextEncoding
		var tags: [String]
	}
	enum Answer: Equatable { case save(Choice), discard, cancel }
	/// What the sheet is for. In the last two it can also be answered with giving the changes up.
	enum Purpose { case save, closeNew, closeChanged }

	static let encodingNames: [TextEncoding: String] = [
		.utf8: "Unicode (UTF-8)", .latin1: "Western (ISO Latin 1)", .latin2: "Central European (ISO Latin 2)",
		.windows1250: "Central European (Windows 1250)", .windows1252: "Western (Windows 1252)",
	]
	private static let addsExtensionKey = "AddsTxtExtension"
	private static let folderKey = "SaveFolder"

	let window: NSWindow
	let nameField = NSTextField()
	let tagField = NSTokenField()
	let folderButton = NSPopUpButton()
	let encodingButton = NSPopUpButton()
	let extensionBox = NSButton(checkboxWithTitle: "If no extension is provided, use “.txt”.", target: nil, action: nil)
	private let saveButton = NSButton(title: "Save", target: nil, action: nil)
	private(set) var folder: URL
	private let recentFolders: [URL]
	private let purpose: Purpose
	/// The file as it is: its name stays as it is, whatever names should look like.
	private let file: URL?
	private var done: ((Answer) -> Void)?
	private weak var parent: NSWindow?

	init(file: URL?, encoding: TextEncoding, purpose: Purpose, recentFolders: [URL] = []) {
		let defaults = UserDefaults.standard
		folder = file?.deletingLastPathComponent()
			?? defaults.string(forKey: SaveSheet.folderKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
			?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
		self.purpose = purpose
		self.file = file
		self.recentFolders = recentFolders
		window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 457, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
		super.init()
		window.isReleasedWhenClosed = false
		nameField.stringValue = file.map(SaveSheet.shownName) ?? "Untitled.txt"
		nameField.delegate = self
		nameField.usesSingleLineMode = true
		nameField.cell?.isScrollable = true
		tagField.usesSingleLineMode = true
		for field in [nameField, tagField] { field.bezelStyle = .roundedBezel }
		if let file, let tags = try? file.resourceValues(forKeys: [.tagNamesKey]).tagNames { tagField.objectValue = tags }
		for one in TextEncoding.allCases { encodingButton.addItem(withTitle: SaveSheet.encodingNames[one] ?? one.displayName) }
		encodingButton.selectItem(at: TextEncoding.allCases.firstIndex(of: encoding) ?? 0)
		extensionBox.state = defaults.object(forKey: SaveSheet.addsExtensionKey) as? Bool ?? true ? .on : .off
		folderButton.target = self
		folderButton.action = #selector(folderChosen(_:))
		fillFolders()
		window.contentView = makeContent()
		window.setContentSize(window.contentView!.fittingSize)
		nameChanged()
	}

	var encoding: TextEncoding { TextEncoding.allCases[max(encodingButton.indexOfSelectedItem, 0)] }
	private var tags: [String] { (tagField.objectValue as? [String] ?? []).filter { !$0.isEmpty } }

	static func shownName(_ file: URL) -> String { file.lastPathComponent.replacingOccurrences(of: ":", with: "/") }

	/// The name to save under.
	private var chosenName: String {
		if let file, nameField.stringValue == SaveSheet.shownName(file) { return file.lastPathComponent }
		return SaveSheet.fileName(nameField.stringValue, addsExtension: extensionBox.state == .on)
	}

	/// A name as it is typed: a slash is shown by the Finder where the disk has a colon. A name that begins with a dot has
	/// all it needs.
	static func fileName(_ typed: String, addsExtension: Bool) -> String {
		let name = typed.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: ":")
		guard addsExtension, !name.isEmpty, !name.hasPrefix("."), (name as NSString).pathExtension.isEmpty else { return name }
		return name.hasSuffix(".") ? name + "txt" : name + ".txt"
	}

	// MARK: Layout

	private func makeContent() -> NSView {
		let content = NSView()
		func label(_ text: String) -> NSTextField {
			let label = NSTextField(labelWithString: text)
			label.textColor = .secondaryLabelColor
			return label
		}
		func place(_ view: NSView, _ constraints: [NSLayoutConstraint]) {
			view.translatesAutoresizingMaskIntoConstraints = false
			content.addSubview(view)
			NSLayoutConstraint.activate(constraints)
		}
		func line(below view: NSView, _ gap: CGFloat) -> NSBox {
			let line = NSBox()
			line.boxType = .separator
			place(line, [
				line.topAnchor.constraint(equalTo: view.bottomAnchor, constant: gap),
				line.leadingAnchor.constraint(equalTo: content.leadingAnchor), line.trailingAnchor.constraint(equalTo: content.trailingAnchor),
			])
			return line
		}
		var top = content.topAnchor, gap: CGFloat = 20
		if purpose != .save {
			let isNew = purpose == .closeNew
			let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
			let question = NSTextField(wrappingLabelWithString: isNew
				? "Do you want to keep this new document “Untitled”?" : "Do you want to save the changes made to “\(nameField.stringValue)”?")
			question.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
			let detail = NSTextField(
				wrappingLabelWithString: isNew
					? "You can choose to save your changes or delete this document immediately. You can’t undo this action."
					: "Your changes will be lost if you don’t save them.")
			detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
			for text in [question, detail] { text.alignment = .center }
			place(icon, [
				icon.topAnchor.constraint(equalTo: top, constant: 20), icon.centerXAnchor.constraint(equalTo: content.centerXAnchor),
				icon.widthAnchor.constraint(equalToConstant: 64), icon.heightAnchor.constraint(equalToConstant: 64),
			])
			place(question, [
				question.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 10),
				question.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
				question.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
			])
			place(detail, [
				detail.topAnchor.constraint(equalTo: question.bottomAnchor, constant: 8),
				detail.leadingAnchor.constraint(equalTo: question.leadingAnchor), detail.trailingAnchor.constraint(equalTo: question.trailingAnchor),
			])
			(top, gap) = (detail.bottomAnchor, 12)
		}
		let more = NSButton(
			image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "More folders")!, target: self, action: #selector(showBrowser(_:)))
		more.bezelStyle = .rounded
		more.setAccessibilityLabel("Choose another folder")
		for (title, field, gapAbove) in [("Save As:", nameField, gap), ("Tags:", tagField, 12), ("Where:", folderButton, 18)] as [(String, NSView, CGFloat)] {
			let text = label(title)
			let isFolder = field === folderButton
			place(field, [
				field.topAnchor.constraint(equalTo: top, constant: gapAbove),
				field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 148),
				field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: isFolder ? -108 : -76),
			])
			place(text, [
				text.trailingAnchor.constraint(equalTo: content.leadingAnchor, constant: 139), text.centerYAnchor.constraint(equalTo: field.centerYAnchor),
			])
			top = field.bottomAnchor
		}
		place(more, [
			more.leadingAnchor.constraint(equalTo: folderButton.trailingAnchor, constant: 8), more.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -76),
			more.centerYAnchor.constraint(equalTo: folderButton.centerYAnchor),
		])
		let first = line(below: folderButton, 20), options = makeOptions(encodingButton, extensionBox)
		place(options, [
			options.topAnchor.constraint(equalTo: first.bottomAnchor, constant: 8),
			options.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20), options.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
		])
		let second = line(below: options, 10)

		let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed(_:)))
		cancel.keyEquivalent = "\u{1B}"
		saveButton.target = self
		saveButton.action = #selector(savePressed(_:))
		saveButton.keyEquivalent = "\r"
		var buttons = [cancel, saveButton]
		place(saveButton, [saveButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20)])
		place(cancel, [cancel.trailingAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -8)])
		if purpose != .save {
			// What is given up of a file is only the changes.
			let title = purpose == .closeNew ? "Delete" : "Don’t Save"
			let discard = NSButton(title: title, target: self, action: #selector(discardPressed(_:)))
			discard.hasDestructiveAction = true
			discard.attributedTitle = NSAttributedString(
				string: title, attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
			place(discard, [discard.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20)])
			buttons.append(discard)
		}
		for button in buttons {
			NSLayoutConstraint.activate([
				button.topAnchor.constraint(equalTo: second.bottomAnchor, constant: 20), button.widthAnchor.constraint(greaterThanOrEqualToConstant: 74),
				button.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
			])
		}
		content.widthAnchor.constraint(equalToConstant: 457).isActive = true
		return content
	}

	/// What is between the lines.
	private func makeOptions(_ encodings: NSPopUpButton, _ box: NSButton) -> NSView {
		let view = NSView(), label = NSTextField(labelWithString: "Plain Text Encoding:")
		for one in [label, encodings, box] as [NSView] {
			one.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(one)
		}
		NSLayoutConstraint.activate([
			encodings.topAnchor.constraint(equalTo: view.topAnchor), encodings.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
			encodings.trailingAnchor.constraint(equalTo: view.trailingAnchor), label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
			label.centerYAnchor.constraint(equalTo: encodings.centerYAnchor),
			box.topAnchor.constraint(equalTo: encodings.bottomAnchor, constant: 8), box.leadingAnchor.constraint(equalTo: encodings.leadingAnchor),
			box.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
		label.setContentHuggingPriority(.required, for: .horizontal)
		return view
	}

	// MARK: Folders

	private func fillFolders() {
		folderButton.removeAllItems()
		let menu = folderButton.menu!, manager = FileManager.default
		// The same picture for all: nothing waits here for a disk that does not answer.
		let icon = NSWorkspace.shared.icon(for: .folder)
		icon.size = NSSize(width: 16, height: 16)
		var seen = Set<String>()
		func add(_ folder: URL) {
			guard seen.insert(folder.standardizedFileURL.path).inserted else { return }
			let item = NSMenuItem(title: folder.lastPathComponent, action: nil, keyEquivalent: "")
			item.representedObject = folder
			item.image = icon
			item.toolTip = folder.path
			menu.addItem(item)
		}
		func heading(_ title: String) {
			menu.addItem(.separator())
			let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
			item.isEnabled = false
			menu.addItem(item)
		}
		menu.autoenablesItems = false
		add(folder)
		heading("Favourites")
		for place in [.desktopDirectory, .documentDirectory, .downloadsDirectory] as [FileManager.SearchPathDirectory] {
			if let folder = manager.urls(for: place, in: .userDomainMask).first { add(folder) }
		}
		add(manager.homeDirectoryForCurrentUser)
		let others = recentFolders.filter { !seen.contains($0.standardizedFileURL.path) }
		if !others.isEmpty {
			heading("Recent Places")
			for folder in others { add(folder) }
		}
		menu.addItem(.separator())
		menu.addItem(NSMenuItem(title: "Other…", action: nil, keyEquivalent: ""))
		folderButton.selectItem(at: 0)
	}

	@objc private func folderChosen(_ sender: Any?) {
		guard let chosen = folderButton.selectedItem?.representedObject as? URL else {
			folderButton.selectItem(at: 0)
			return showBrowser(sender)
		}
		folder = chosen
	}

	// MARK: Showing and answering

	func begin(on parent: NSWindow, done: @escaping (Answer) -> Void) {
		self.parent = parent
		self.done = done
		show()
	}

	private func show() {
		parent?.beginSheet(window)
		window.makeFirstResponder(nameField)
		// The name without its extension is what is typed over.
		nameField.currentEditor()?.selectedRange = NSRange(
			location: 0, length: ((nameField.stringValue as NSString).deletingPathExtension as NSString).length)
	}

	private func end(_ answer: Answer) {
		UserDefaults.standard.set(extensionBox.state == .on, forKey: SaveSheet.addsExtensionKey)
		if case .save(let choice) = answer {
			UserDefaults.standard.set(choice.file.deletingLastPathComponent().path, forKey: SaveSheet.folderKey)
		}
		if window.sheetParent != nil { window.sheetParent?.endSheet(window) }
		window.orderOut(nil)
		let done = done
		self.done = nil
		done?(answer)
	}

	func controlTextDidChange(_ notification: Notification) { nameChanged() }
	private func nameChanged() { saveButton.isEnabled = !SaveSheet.fileName(nameField.stringValue, addsExtension: false).isEmpty }

	@objc func cancelPressed(_ sender: Any?) { end(.cancel) }
	@objc func discardPressed(_ sender: Any?) { end(.discard) }

	@objc func savePressed(_ sender: Any?) {
		// Takes over a tag that is still being typed.
		window.makeFirstResponder(nil)
		let name = chosenName
		guard !name.isEmpty else { return NSSound.beep() }
		let choice = Choice(file: folder.appendingPathComponent(name), encoding: encoding, tags: tags)
		// Its own file is not replaced but saved.
		if purpose == .closeChanged, choice.file.path == file?.path { return end(.save(choice)) }
		var isFolder: ObjCBool = false
		guard FileManager.default.fileExists(atPath: choice.file.path, isDirectory: &isFolder) else { return end(.save(choice)) }
		let alert = NSAlert()
		alert.alertStyle = .warning
		let shown = name.replacingOccurrences(of: ":", with: "/")
		if isFolder.boolValue {
			alert.messageText = "“\(shown)” is a folder."
			alert.informativeText = "Choose another name."
			alert.beginSheetModal(for: window)
			return
		}
		alert.messageText = "“\(shown)” already exists. Do you want to replace it?"
		alert.informativeText = "Replacing it will overwrite what “\(folder.lastPathComponent)” has under this name."
		alert.addButton(withTitle: "Cancel")
		alert.addButton(withTitle: "Replace").hasDestructiveAction = true
		alert.beginSheetModal(for: window) { [weak self] response in
			onMainThread { if response == .alertSecondButtonReturn { self?.end(.save(choice)) } }
		}
	}

	// MARK: Any other folder

	/// The system's browser for folders in place of this sheet, which comes back with what was chosen.
	@objc func showBrowser(_ sender: Any?) {
		guard let parent else { return }
		let typed = nameField.stringValue
		window.makeFirstResponder(nil)
		let panel = NSOpenPanel()
		panel.canChooseFiles = false
		panel.canChooseDirectories = true
		panel.canCreateDirectories = true
		panel.directoryURL = folder
		panel.prompt = "Choose"
		panel.message = "Choose a folder for “\(typed)”."
		parent.endSheet(window)
		window.orderOut(nil)
		panel.beginSheetModal(for: parent) { response in
			onMainThread {
				if response == .OK, let chosen = panel.url {
					self.folder = chosen
					self.fillFolders()
				}
				self.show()
			}
		}
	}
}
