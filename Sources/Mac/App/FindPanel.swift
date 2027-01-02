import AppKit
import RawEditEditor
import RawEditSession
import RawEditViews

/// The small window for finding and for replacing. It floats over its document, which
/// stays visible and usable, and stays open while going from one hit to the next.
@MainActor
final class FindPanel: NSObject, NSWindowDelegate, NSTextFieldDelegate {
	enum Kind { case find, replace }

	let window: NSPanel
	private(set) var kind = Kind.find
	private let session: Session
	private weak var parent: NSWindow?
	/// Has the document drawn anew after something was done to the session.
	private let refreshDocument: () -> Void

	let findField = NSTextField()
	let replaceField = NSTextField()
	let ignoreCase = NSButton()
	let regex = NSButton()
	/// How many hits there are, and what the last button did.
	let info = NSTextField(labelWithString: "")
	/// Only there for a document too big to be counted unasked.
	let countButton = NSButton()
	private let replaceButton = NSButton()

	/// What a count or a hit belongs to: with anything here different it is out of date.
	private struct Subject: Equatable {
		var text: String
		var ignoresCase: Bool
		var isRegex: Bool
		var encoding: TextEncoding
		var isHex: Bool
	}
	private struct Counted: Equatable {
		var subject: Subject
		var version: Int
	}
	private enum CountState { case none, counting, counted(Int), failed(String) }
	private var counted: Counted?
	private var countState = CountState.none
	/// The delayed start of a count: not at every key while typing.
	private var countTimer: Timer?
	/// What the hit that is selected was found with.
	private var found: Subject?
	private var note = ""
	private var isSearching = false

	init(session: Session, parent: NSWindow, refreshDocument: @escaping () -> Void) {
		self.session = session
		self.parent = parent
		self.refreshDocument = refreshDocument
		window = NSPanel(
			contentRect: NSRect(x: 0, y: 0, width: 440, height: 130), styleMask: [.titled, .closable],
			backing: .buffered, defer: true)
		super.init()
		window.isReleasedWhenClosed = false
		window.hidesOnDeactivate = false
		window.delegate = self
		for field in [findField, replaceField] {
			field.delegate = self
			field.isEditable = true
			field.isBezeled = true
			field.usesSingleLineMode = true
			field.cell?.isScrollable = true
			field.cell?.wraps = false
		}
		ignoreCase.setButtonType(.switch)
		ignoreCase.title = "Ignore Case"
		set(ignoreCase, #selector(ignoreCaseChanged(_:)))
		regex.setButtonType(.switch)
		regex.title = "Regular Expression"
		set(regex, #selector(regexChanged(_:)))
		countButton.bezelStyle = .rounded
		countButton.title = "Count"
		set(countButton, #selector(countPressed(_:)))
		replaceButton.bezelStyle = .rounded
		replaceButton.title = "Replace"
		set(replaceButton, #selector(replacePressed(_:)))
		for button in [countButton, replaceButton] { button.font = .systemFont(ofSize: NSFont.systemFontSize) }
		info.textColor = .secondaryLabelColor
		info.lineBreakMode = .byTruncatingTail
		info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
	}

	var isVisible: Bool { window.isVisible }

	/// A search or a count is running, or about to.
	var isWaiting: Bool {
		if case .counting = countState { return true }
		return isSearching || countTimer?.isValid == true
	}

	private func set(_ button: NSButton, _ action: Selector) {
		button.target = self
		button.action = action
	}

	// MARK: Showing

	func show(_ kind: Kind) {
		let wasVisible = window.isVisible
		if window.contentView?.subviews.isEmpty ?? true || self.kind != kind {
			self.kind = kind
			window.title = kind == .find ? "Find" : "Replace"
			window.contentView = makeContent()
			window.setContentSize(window.contentView!.fittingSize)
		}
		if !wasVisible {
			note = ""
			found = nil
			findField.stringValue = session.lastSearchText
			if let parent {
				// In the upper right corner, where it hides the least.
				let frame = parent.frame, size = window.frame.size
				window.setFrameTopLeftPoint(NSPoint(x: max(frame.maxX - size.width - 32, frame.minX), y: frame.maxY - 40))
				parent.addChildWindow(window, ordered: .above)
			}
		}
		window.makeKeyAndOrderFront(nil)
		window.makeFirstResponder(findField)
		findField.selectText(nil)
		update()
	}

	func close() { window.close() }

	func windowWillClose(_ notification: Notification) {
		countTimer?.invalidate()
		session.cancelRequest()
		session.cancelCount()
		counted = nil
		countState = .none
		guard let parent else { return }
		parent.removeChildWindow(window)
		if parent.isVisible { parent.makeKeyAndOrderFront(nil) }
	}

	private func makeContent() -> NSView {
		func label(_ text: String) -> NSTextField {
			let label = NSTextField(labelWithString: text)
			label.alignment = .right
			return label
		}
		func button(_ title: String, _ action: Selector, key: String = "") -> NSButton {
			let button = NSButton(title: title, target: self, action: action)
			button.keyEquivalent = key
			return button
		}
		var rows: [[NSView]] = [[label("Find:"), findField]]
		if kind == .replace { rows.append([label("Replace with:"), replaceField]) }
		let choices = NSStackView(views: [ignoreCase, regex])
		choices.spacing = 16
		rows.append([NSView(), choices])
		let grid = NSGridView(views: rows)
		grid.rowSpacing = 8
		grid.columnSpacing = 8
		grid.rowAlignment = .firstBaseline
		grid.column(at: 0).xPlacement = .trailing

		let cancel = button("Cancel", #selector(cancelPressed(_:)), key: "\u{1B}")
		let previous = button("Prev", #selector(previousPressed(_:)))
		// Return: OK when finding, the next hit when replacing (which nobody does by accident).
		let next = button("Next", #selector(nextPressed(_:)), key: kind == .replace ? "\r" : "")
		let buttons: [NSView]
		switch kind {
		case .find: buttons = [cancel, previous, next, button("OK", #selector(okPressed(_:)), key: "\r")]
		case .replace:
			buttons = [cancel, button("Replace All", #selector(replaceAllPressed(_:))), previous, next, replaceButton]
		}
		let infoRow = NSStackView(views: [info, countButton])
		infoRow.distribution = .fill
		info.setContentHuggingPriority(.init(1), for: .horizontal)
		let buttonRow = NSStackView(views: buttons)

		let content = NSView()
		for view in [grid, infoRow, buttonRow] as [NSView] {
			view.translatesAutoresizingMaskIntoConstraints = false
			content.addSubview(view)
		}
		NSLayoutConstraint.activate([
			findField.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
			grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
			grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
			grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
			infoRow.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 10),
			infoRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
			infoRow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
			infoRow.heightAnchor.constraint(equalToConstant: 24),
			buttonRow.topAnchor.constraint(equalTo: infoRow.bottomAnchor, constant: 10),
			buttonRow.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 20),
			buttonRow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
			buttonRow.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
		])
		return content
	}

	// MARK: Keeping up with the document

	private var subject: Subject {
		Subject(
			text: findField.stringValue, ignoresCase: session.ignoresCase,
			isRegex: session.searchSyntax == .regularExpression, encoding: session.editor.encoding,
			isHex: session.editor.mode == .hex && session.editor.hexPane == .hex)
	}

	/// The hit found with what is typed now is still selected.
	private var hasHit: Bool {
		found == subject && session.editor.isMatchSelected
	}

	/// Called whenever the document was drawn anew, and after every change in here.
	func update() {
		guard window.isVisible else { return }
		ignoreCase.state = session.ignoresCase ? .on : .off
		regex.state = session.searchSyntax == .regularExpression ? .on : .off
		if subject.isRegex {
			findField.placeholderString = subject.isHex ? "\\xFF is a byte" : "(\\w+)=(\\d+)"
			replaceField.placeholderString = "$1 is what the first ( ) matched"
		} else {
			findField.placeholderString = subject.isHex ? "Hex bytes, or text" : ""
			replaceField.placeholderString = ""
		}
		replaceButton.isEnabled = hasHit && !session.isReadOnly

		let now = Counted(subject: subject, version: session.document.contentVersion)
		if now != counted {
			counted = now
			countTimer?.invalidate()
			session.cancelCount()
			countState = .none
			if session.countsUnasked, !now.subject.text.isEmpty {
				let timer = Timer(timeInterval: 0.15, repeats: false) { [weak self] _ in
					onMainThread { [weak self] in self?.startCount() }
				}
				RunLoop.main.add(timer, forMode: .common)
				countTimer = timer
			}
		}
		showInfo()
	}

	private func showInfo() {
		var parts = note.isEmpty ? [] : [note]
		var isCounting = false
		switch countState {
		case .none: break
		case .counting:
			isCounting = true
			parts.append("Counting…")
		case .counted(let n): parts.append(n == 1 ? "1 match" : "\(n.formatted()) matches")
		case .failed(let text): parts.append(text)
		}
		info.stringValue = parts.joined(separator: " · ")
		info.toolTip = info.stringValue
		countButton.isHidden = session.countsUnasked
		countButton.title = isCounting ? "Stop" : "Count"
		countButton.isEnabled = !findField.stringValue.isEmpty
	}

	private func startCount() {
		guard window.isVisible, let subject = counted else { return }
		countState = .counting
		session.count(findField.stringValue) { [weak self] result in
			onMainThread {
				// Overtaken: the count that took its place has its own say.
				guard let self, self.counted == subject else { return }
				switch result {
				case .counted(let n): self.countState = .counted(n)
				case .cancelled: self.countState = .none
				case .failed(let text): self.countState = .failed(text)
				}
				self.showInfo()
			}
		}
		showInfo()
	}

	func controlTextDidChange(_ notification: Notification) {
		note = ""
		update()
	}

	// MARK: Buttons

	/// Nothing is done behind the back of a question about the document.
	private var isFree: Bool {
		if case .none = session.interaction { return true }
		NSSound.beep()
		return false
	}

	func find(backward: Bool, thenClose: Bool = false) {
		guard isFree, !findField.stringValue.isEmpty else { return }
		let wanted = subject
		note = "Searching…"
		isSearching = true
		session.find(wanted.text, backward: backward) { [weak self] result in
			onMainThread {
				guard let self else { return }
				self.isSearching = false
				self.note = ""
				switch result {
				case .found:
					self.found = wanted
					if thenClose { self.close() }
				case .notFound: self.note = "Not found"
				case .cancelled: break
				case .failed(let text): self.note = text
				}
				self.update()
			}
		}
		refreshDocument()
		update()
	}

	@objc private func nextPressed(_ sender: Any?) { find(backward: false) }
	@objc private func previousPressed(_ sender: Any?) { find(backward: true) }
	/// Finds and closes; if the hit is there already, only closes.
	@objc private func okPressed(_ sender: Any?) {
		if hasHit { close() } else { find(backward: false, thenClose: true) }
	}

	/// The first Esc ends a search that is running, the next one closes the panel.
	@objc private func cancelPressed(_ sender: Any?) {
		if isSearching { session.cancelRequest() } else { close() }
	}

	@objc private func replacePressed(_ sender: Any?) {
		guard hasHit, isFree else { return }
		do {
			if try session.replaceFound(with: replaceField.stringValue) {
				close()
			} else {
				note = session.message
			}
		} catch {
			note = "\(error)"
		}
		refreshDocument()
		update()
	}

	@objc private func replaceAllPressed(_ sender: Any?) {
		guard isFree, !findField.stringValue.isEmpty else { return }
		note = "Replacing…"
		isSearching = true
		session.replaceAll(findField.stringValue, with: replaceField.stringValue) { [weak self] result in
			onMainThread {
				guard let self else { return }
				self.isSearching = false
				switch result {
				case .replaced(let n): self.note = "\(n.formatted()) replaced"
				case .notFound: self.note = "Not found"
				case .cancelled: self.note = "Cancelled"
				case .refused: self.note = "Read-only"
				case .failed(let text): self.note = text
				}
				self.update()
			}
		}
		refreshDocument()
		update()
	}

	@objc private func ignoreCaseChanged(_ sender: Any?) {
		session.ignoresCase = ignoreCase.state == .on
		note = ""
		update()
	}

	@objc private func regexChanged(_ sender: Any?) {
		session.searchSyntax = regex.state == .on ? .regularExpression : .plain
		note = ""
		update()
	}

	@objc private func countPressed(_ sender: Any?) {
		if case .counting = countState { session.cancelCount() } else { startCount() }
	}
}
