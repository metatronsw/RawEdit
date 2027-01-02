import AppKit
import RawEditCore
import RawEditEditor
import RawEditSession
import RawEditViews

/// What helps with code, for every window.
struct CodeAids: Equatable {
	var folding = FoldingStyle.ribbon
	/// How many of the lines that the top of the view is part of stay there.
	var pinnedLines = Editor.usualPinnedLines
	var cursorLine = true
	var sameWords = true
	/// In milliseconds.
	var sameWordsDelay = 500
	var closingBrackets = true
	/// Return indents the new line like the one before it.
	var keepIndentation = true
	/// Where the content of a dropped file goes; with Option to the other place.
	var droppedFiles = DropPlace.cursor
	/// What folds when it is switched on again.
	var usedFolding = FoldingStyle.ribbon

	init() {}
	init(_ settings: Settings) {
		if let value = settings.folding { folding = value }
		if folding != .off { usedFolding = folding }
		if let value = settings.enclosingLines { pinnedLines = value }
		if let value = settings.cursorLine { cursorLine = value }
		if let value = settings.sameWords { sameWords = value }
		if let value = settings.sameWordsDelay { sameWordsDelay = value }
		if let value = settings.closingBrackets { closingBrackets = value }
		if let value = settings.keepIndentation { keepIndentation = value }
		if let value = settings.droppedFiles { droppedFiles = value }
	}

	/// Switches what the command does. False if it is none of these.
	mutating func toggle(_ command: Command) -> Bool {
		switch command {
		case .toggleFolding: folding = folding == .off ? usedFolding : .off
		case .togglePinnedLines: pinnedLines = pinnedLines > 0 ? 0 : Editor.usualPinnedLines
		case .toggleCursorLine: cursorLine.toggle()
		case .toggleSameWords: sameWords.toggle()
		case .toggleClosingBrackets: closingBrackets.toggle()
		case .toggleKeepingIndentation: keepIndentation.toggle()
		default: return false
		}
		return true
	}
}

/// The choices that count for every window. They are remembered in the file that the terminal version reads too (see
/// `Settings`); an option of the command line counts for its run only and is not written down.
extension AppDelegate {
	/// What is remembered, and on top of it what the command line says. At launch.
	func readSettings(arguments: [String]) {
		do {
			settings = try Settings(contentsOf: settingsPath)
		} catch {
			launchProblem = TextTable.english.string(CodedText(
				.settingsUnreadable, ["path": .plain(settingsPath), "error": .plain(error.localizedDescription)]))
		}
		switch LaunchOptions.parse(Array(arguments.dropFirst()), lenient: true, settings: settings) {
		case .run(let parsed): options = parsed
		case .help: print(LaunchOptions.usage)
		case .failure(let text): launchProblem = text
		}
		lineNumbers = options.lineNumbers
		endMarks = options.tildes
		aids = CodeAids(settings)
	}

	/// Earlier versions kept these in the system's own place.
	func takeOverOldChoices(_ defaults: UserDefaults = .standard) {
		guard !FileManager.default.fileExists(atPath: settingsPath) else { return }
		let memory: [String: Document.Options.Memory] = ["automatic": .automatic, "always": .always, "never": .never]
		let old = (
			defaults.object(forKey: "LineNumbers") as? Bool, defaults.object(forKey: "EndMarks") as? Bool,
			defaults.string(forKey: "Memory").flatMap { memory[$0] }, defaults.integer(forKey: "MemoryLimit")
		)
		guard old.0 != nil || old.1 != nil || old.2 != nil || old.3 > 0 else { return }
		_ = try? Settings.update(settingsPath) {
			$0.lineNumbers = old.0
			$0.tildes = old.1
			$0.memory = old.2
			if old.3 > 0 { $0.memoryLimit = old.3 }
		}
	}

	/// Remembers something, and shows it in the Settings window.
	func remember(_ change: (inout Settings) -> Void) {
		do {
			settings = try Settings.update(settingsPath, change)
		} catch {
			change(&settings)
			for controller in controllers.prefix(1) {
				controller.session.report(problem: "The settings cannot be written: \(error.localizedDescription)")
				controller.refresh()
			}
		}
		settingsChanged()
	}

	func settingsChanged() { if hasSettings { settingsWindow.update() } }

	/// Gives a new window everything that is not in its session already.
	func apply(to controller: DocumentWindowController) {
		controller.setAids(aids)
		applyTheme(to: controller)
		controller.onKindChanged = { [weak self] in self?.applyTheme(to: $0) }
		controller.onToggleAid = { [weak self] command in
			guard let self else { return false }
			var aids = self.aids
			guard aids.toggle(command) else { return false }
			self.setAids(aids)
			return true
		}
		controller.panel.onKey = { [weak self, weak controller] chord in
			guard let self, let controller else { return false }
			return self.press(chord, in: controller)
		}
	}

	// MARK: Memory and saving

	/// The memory options are one choice for every window and for files opened later.
	func setMemory(_ memory: Document.Options.Memory, limit: Int) {
		options.memory = memory
		options.memoryLimit = limit
		for controller in controllers { controller.setMemoryOptions(memory, limit: limit) }
		remember {
			$0.memory = memory
			$0.memoryLimit = limit
		}
	}

	var memoryOptions: (Document.Options.Memory, Int) { (options.memory, options.memoryLimit) }

	var autosave: Session.Autosave { options.autosave }
	func setAutosave(_ autosave: Session.Autosave) {
		options.autosave = autosave
		for controller in controllers { controller.session.autosave = autosave }
		remember { $0.autosave = autosave }
	}

	var savesSafely: Bool { options.saveMode == .safeRewrite }
	var keepsJournal: Bool { options.journal }
	func setSaving(safely: Bool, journal: Bool) {
		options.saveMode = safely ? .safeRewrite : .inPlace
		options.journal = journal
		remember {
			$0.safeSave = safely
			$0.journal = journal
		}
	}

	// MARK: The text

	var indentation: (width: Int, spaces: Bool) { (options.tabWidth, options.indentsWithSpaces) }
	func setIndentation(width: Int, spaces: Bool) {
		options.tabWidth = width
		options.indentsWithSpaces = spaces
		for controller in controllers {
			controller.session.editor.setIndentation(width: width, spaces: spaces)
			controller.refresh()
		}
		remember {
			$0.tabWidth = width
			$0.indentWithSpaces = spaces
		}
	}

	func toggleLineNumbers() {
		lineNumbers.toggle()
		remember { $0.lineNumbers = lineNumbers }
	}

	func toggleEndMarks() {
		endMarks.toggle()
		remember { $0.tildes = endMarks }
	}

	/// Writes down only what differs from before.
	func setAids(_ new: CodeAids) {
		let old = aids
		guard new != old else { return }
		aids = new
		if new.folding != .off { aids.usedFolding = new.folding }
		for controller in controllers { controller.setAids(aids) }
		remember {
			if new.folding != old.folding { $0.folding = new.folding }
			if new.pinnedLines != old.pinnedLines { $0.enclosingLines = new.pinnedLines }
			if new.cursorLine != old.cursorLine { $0.cursorLine = new.cursorLine }
			if new.sameWords != old.sameWords { $0.sameWords = new.sameWords }
			if new.sameWordsDelay != old.sameWordsDelay { $0.sameWordsDelay = new.sameWordsDelay }
			if new.closingBrackets != old.closingBrackets { $0.closingBrackets = new.closingBrackets }
			if new.keepIndentation != old.keepIndentation { $0.keepIndentation = new.keepIndentation }
			if new.droppedFiles != old.droppedFiles { $0.droppedFiles = new.droppedFiles }
		}
	}

	// MARK: Colours

	/// For files of this kind; nil is what counts for every kind that has nothing of its own.
	func palette(of kind: FileKind?) -> (_ isDark: Bool) -> EditorPalette {
		let light = settings.colours(isDark: false, of: kind), dark = settings.colours(isDark: true, of: kind)
		return { EditorPalette.system(isDark: $0).themed($0 ? dark : light) }
	}

	/// The colours and letters for the kind of file that is in the window.
	func applyTheme(to controller: DocumentWindowController) {
		let kind = controller.fileKind
		controller.setPalette(palette(of: kind))
		controller.panel.fontName = fontName(of: kind)
		controller.panel.tokenFonts = tokenFonts(of: kind)
	}

	func changeTheme(_ change: (inout Settings) -> Void) {
		remember(change)
		for controller in controllers { applyTheme(to: controller) }
	}

	func setColours(light: [String: String], dark: [String: String], of kind: FileKind? = nil) {
		changeTheme {
			$0.setColours(light, isDark: false, of: kind)
			$0.setColours(dark, isDark: true, of: kind)
		}
	}

	/// Letters of their own for some kinds of text.
	func tokenFonts(of kind: FileKind?) -> [TokenClass: LetterFont] {
		var fonts: [TokenClass: LetterFont] = [:]
		for (name, values) in settings.fonts(of: kind) {
			if let token = EditorPalette.Part(rawValue: name)?.token { fonts[token] = LetterFont(family: values["font"], face: values["style"]) }
		}
		return fonts
	}

	func setFont(_ font: LetterFont, for part: EditorPalette.Part, of kind: FileKind? = nil) {
		changeTheme {
			var fonts = $0.fonts(of: kind)
			var values: [String: String] = [:]
			values["font"] = font.family
			values["style"] = font.face
			fonts[part.rawValue] = values.isEmpty ? nil : values
			$0.setFonts(fonts, of: kind)
		}
	}

	// MARK: Keys

	/// A key that was pressed in the editor. False: it has no meaning of its own here.
	func press(_ chord: KeyChord, in controller: DocumentWindowController) -> Bool {
		guard let meaning = shortcutTable.meaning(of: chord) else { return false }
		guard let action = meaning else { return true }
		if let command = action.command {
			controller.perform(command)
		} else if let item = action.item, let selector = item.action {
			NSApp.sendAction(selector, to: item.target, from: item)
		}
		return true
	}

	/// From the Settings window: all keys there are.
	func setShortcuts(_ table: Shortcuts) {
		let own = shortcutTable.own(table, keeping: settings.shortcuts)
		shortcutTable.apply(own)
		remember { $0.shortcuts = own }
	}

	// MARK: Menus of listed commands

	/// Keys of the commands that have no menu item made by hand.
	static let listedKeys: [String: String] = [
		"deleteLine": "cmd+shift+backspace", "copyLine": "ctrl+cmd+c", "cutLine": "ctrl+cmd+x", "pasteLine": "ctrl+cmd+v",
		"overwriteLine": "ctrl+shift+cmd+v", "duplicateLine": "cmd+d", "moveLineUp": "alt+cmd+[", "moveLineDown": "alt+cmd+]",
		"insertLineAbove": "shift+cmd+return", "insertLineBelow": "cmd+return", "joinLines": "cmd+j", "splitLines": "shift+cmd+j",
		"comment": "cmd+/", "documentationComment": "alt+cmd+/", "upperCase": "ctrl+cmd+u", "lowerCase": "ctrl+shift+cmd+u",
		"nextEmptyLine": "ctrl+cmd+]", "previousEmptyLine": "ctrl+cmd+[", "fold": "alt+cmd+left", "foldAll": "alt+shift+cmd+left",
		"unfoldAll": "alt+shift+cmd+right", "autoIndent": "ctrl+i", "selectBlock": "shift+cmd+b", "selectUnit": "alt+cmd+b",
		"plainNewline": "alt+return", "indentedNewline": "ctrl+return", "addCaretAbove": "ctrl+shift+up", "addCaretBelow": "ctrl+shift+down",
	]

	/// Adds these commands of `Command.list`, with a line in front of each of `after`.
	func addListed(_ menu: NSMenu, _ commands: [ListedCommand], lineBefore: Set<String> = []) {
		for listed in commands {
			if lineBefore.contains(listed.id) { menu.addItem(.separator()) }
			let item = NSMenuItem(
				title: listed.title.english, action: #selector(DocumentWindowController.performListed(_:)), keyEquivalent: "")
			if let chord = AppDelegate.listedKeys[listed.id].flatMap({ KeyChord($0) }) {
				(item.keyEquivalent, item.keyEquivalentModifierMask) = chord.menuKey
			}
			item.representedObject = ListedItem(listed.command)
			menu.addItem(item)
		}
	}
}
