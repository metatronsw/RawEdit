import AppKit
import RawEditCore
import RawEditEditor
import RawEditSession
import RawEditViews
import Testing

@testable import RawEditMac

/// A settings file that is not the user's.
func settingsPath() -> String {
	FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-settings-\(UUID().uuidString)/config.json").path
}

@MainActor
@Test func theMemoryLimitIsSetInSettingsAndRemembered() throws {
	_ = NSApplication.shared
	let path = settingsPath()
	let delegate = AppDelegate(settingsPath: path)
	delegate.readSettings(arguments: [])
	#expect(delegate.memoryOptions == (.automatic, 10 << 20))
	let window = delegate.settingsWindow, settings = window.files
	settings.update()
	#expect(settings.sizeField.stringValue == "10" && settings.choices.map(\.state) == [.on, .off, .off])
	settings.sizeField.stringValue = "64"
	settings.sizeEntered(nil)
	#expect(delegate.memoryOptions == (.automatic, 64 << 20))
	settings.sizeField.stringValue = "nonsense"
	settings.sizeEntered(nil)
	#expect(settings.sizeField.stringValue == "64" && delegate.memoryOptions == (.automatic, 64 << 20))
	settings.chosen(settings.choices[2])
	#expect(delegate.memoryOptions == (.never, 64 << 20) && settings.choices.map(\.state) == [.off, .off, .on])

	// The next run; what the command line says counts for that run only.
	let next = AppDelegate(settingsPath: path)
	next.readSettings(arguments: ["RawEdit", "--memory"])
	#expect(next.memoryOptions == (.always, 64 << 20))
	next.readSettings(arguments: ["RawEdit"])
	#expect(next.memoryOptions == (.never, 64 << 20))

	#expect(FileSettings.bytes("1,5") == 3 << 19 && FileSettings.bytes("2G") == 2 << 30 && FileSettings.bytes("512K") == 512 << 10)
	#expect(FileSettings.bytes("") == nil && FileSettings.bytes("0") == nil && FileSettings.bytes("-3") == nil)
	#expect(FileSettings.megabytes(512 << 10) == "0.5")
}

@MainActor
private func makeApp(_ path: String) -> AppDelegate {
	_ = NSApplication.shared
	let app = AppDelegate(settingsPath: path)
	app.frameName = "RawEditSettingsTests"
	app.recentFiles = { [] }
	app.addRecentFile = { _ in }
	app.readSettings(arguments: [])
	_ = app.makeMenus()
	return app
}

@MainActor
@Test func choicesCountForEveryWindowAndTheNextRun() throws {
	let path = settingsPath(), app = makeApp(path)
	defer { NSWindow.removeFrame(usingName: app.frameName) }
	app.newDocument(nil)
	let first = try #require(app.controllers.first)
	let now = first.session.editor
	#expect(now.foldingStyle == .ribbon && now.pinnedLines == 5 && now.marksCursorLine && now.marksWords && now.closesBrackets && now.keepsIndentation)
	#expect(first.panel.wordDelay == 0.5)
	let editor = app.settingsWindow.editor
	editor.update()
	#expect(editor.tabWidth.value == 4 && editor.indents.map(\.state) == [.on, .off] && editor.folding.selectedSegment == 2)
	editor.tabWidth.field.stringValue = "2"
	editor.tabWidth.entered(nil)
	editor.indents[0].state = .off
	editor.indents[1].state = .on
	editor.indentChosen(editor.indents[1])
	editor.folding.selectedSegment = 1
	editor.lookChosen(nil)
	#expect(now.foldingStyle == .triangle && app.settings.folding == .triangle && app.settings.cursorLine == nil, "only what was changed is written down")
	editor.folding.selectedSegment = 0
	editor.pinned.state = .off
	editor.cursorLine.state = .off
	editor.wordDelay.value = 1200
	editor.brackets.state = .off
	editor.lookChosen(nil)
	#expect(first.panel.dropPlace == .cursor && editor.drops.map(\.state) == [.on, .off] && app.settings.droppedFiles == nil)
	editor.dropChosen(editor.drops[1])
	#expect(first.panel.dropPlace == .mouse && editor.drops.map(\.state) == [.off, .on] && app.settings.droppedFiles == .mouse)
	app.toggleLineNumbers()
	#expect(editor.lineNumbers.state == .off, "the window follows the menu")
	#expect(first.panel.wordDelay == 1.2)
	first.perform(.toggleSameWords)
	#expect(editor.sameWords.state == .off && !editor.wordDelay.isEnabled && !now.marksWords)
	first.perform(.toggleFolding)
	#expect(now.foldingStyle == .triangle && editor.folding.selectedSegment == 1, "back to what it was")
	first.perform(.toggleFolding)
	app.newDocument(nil)
	#expect(app.controllers.count == 2)
	for controller in app.controllers {
		let editor = controller.session.editor
		#expect(editor.tabWidth == 2 && editor.indentText == "  " && !editor.showsFolding && editor.pinnedLines == 0 && !editor.showLineNumbers)
		#expect(!editor.marksCursorLine && !editor.marksWords && !editor.closesBrackets)
	}
	let files = app.settingsWindow.files
	files.update()
	files.autosave.selectItem(at: 1)
	files.seconds.value = 7
	files.autosaveChosen(nil)
	#expect(app.controllers.allSatisfy { $0.session.autosave == .init(.pause, seconds: 7) })
	let next = makeApp(path)
	next.aids.usedFolding = app.aids.usedFolding	// (Only the style itself is written down.)
	#expect(next.autosave == .init(.pause, seconds: 7) && next.indentation == (2, true) && next.aids == app.aids && !next.lineNumbers)
	for controller in app.controllers { controller.window.orderOut(nil) }
}

@MainActor
@Test func aThemeIsChosenAndChanged() throws {
	let app = makeApp(settingsPath())
	defer { NSWindow.removeFrame(usingName: app.frameName) }
	app.newDocument(nil)
	let theme = app.settingsWindow.theme
	theme.look.selectedSegment = 1
	theme.update()
	#expect(theme.themes.titleOfSelectedItem == "RawEdit")
	theme.themes.selectItem(withTitle: "Solarized")
	theme.themeChosen(nil)
	let palette = try #require(app.controllers.first).panel.palette
	#expect(EditorPalette.text(of: palette(true).paper) == "#002B36" && EditorPalette.text(of: palette(false).paper) == "#FDF6E3")
	let well = try #require(theme.wells[.keyword])
	well.color = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
	theme.colourChosen(well)
	#expect(theme.themes.titleOfSelectedItem == "Your Own" && app.settings.colours(isDark: true)["keyword"] == "#FF0000")
	#expect(app.settings.colours(isDark: false) == EditorTheme.all[1].light)
	for theme in EditorTheme.all {
		for colours in [theme.light, theme.dark] { #expect(colours.allSatisfy { EditorPalette.Part(rawValue: $0) != nil && EditorPalette.colour($1) != nil }) }
	}
	for controller in app.controllers { controller.window.orderOut(nil) }
}

/// A kind of file with colours and letters of its own: its windows have them, the others do not.
@MainActor
@Test func aKindOfFileHasAThemeOfItsOwn() throws {
	let path = settingsPath(), app = makeApp(path)
	defer { NSWindow.removeFrame(usingName: app.frameName) }
	app.newDocument(nil)
	let plain = try #require(app.controllers.first), page = app.settingsWindow.theme
	page.look.selectedSegment = 0
	page.update()
	func choose(_ kind: FileKind) throws {
		page.kinds.select(try #require(page.kinds.itemArray.first { $0.representedObject as? String == kind.rawValue }))
		page.kindChosen(nil)
	}
	try choose(.html)
	#expect(!page.reset.isEnabled && page.fonts.titleOfSelectedItem == "Same as All Files")
	page.themes.selectItem(withTitle: "Solarized")
	page.themeChosen(nil)
	page.fonts.selectItem(withTitle: "Menlo")
	page.fontChosen(nil)
	#expect(page.reset.isEnabled && page.fonts.titleOfSelectedItem == "Menlo" && page.themes.titleOfSelectedItem == "Solarized")
	func paper(_ controller: DocumentWindowController) -> String { EditorPalette.text(of: controller.panel.palette(false).paper) }
	#expect(paper(plain) != "#FDF6E3" && plain.panel.fontName == app.fontName)
	// The window takes them over when its file becomes one of that kind, also in the next run.
	for app in [app, makeApp(path)] {
		if app.controllers.isEmpty { app.newDocument(nil) }
		let window = try #require(app.controllers.first)
		window.session.editor.chooseLanguage(forPath: "a.html")
		window.refresh()
		#expect(paper(window) == "#FDF6E3" && window.panel.fontName == "Menlo")
		window.window.orderOut(nil)
	}
	// The usual colours are a choice too, whatever all files have.
	app.setColours(light: EditorTheme.all[2].light, dark: EditorTheme.all[2].dark)
	page.themes.selectItem(withTitle: "RawEdit")
	page.themeChosen(nil)
	#expect(app.settings.colours(isDark: false, of: .html).isEmpty && !app.settings.colours(isDark: false, of: .css).isEmpty)
	page.resetChosen(nil)
	#expect(!app.settings.hasTheme(.html) && paper(plain) == EditorTheme.all[2].light["paper"] && plain.panel.fontName == app.fontName)
}

@MainActor
private func key(_ characters: String, _ flags: NSEvent.ModifierFlags, code: UInt16 = 0) throws -> NSEvent {
	try #require(NSEvent.keyEvent(
		with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: characters,
		charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
}

@MainActor
@Test func shortcutsAreChangedInTheTable() throws {
	let path = settingsPath(), app = makeApp(path), table = app.shortcutTable
	defer { NSWindow.removeFrame(usingName: app.frameName) }
	#expect(table.defaults.conflicts.isEmpty, "\(table.defaults.conflicts)")
	#expect(Set(table.actions.map(\.id)).count == table.actions.count, "every id once")
	// Everything that the program can do has a row.
	for listed in Command.list { #expect(table.actions.contains { $0.id == listed.id }, "\(listed.id)") }
	#expect(table.keys.keys["save"]?.map(\.description) == ["cmd+s", "ctrl+s"])

	app.newDocument(nil)
	let controller = try #require(app.controllers.first), editor = controller.session.editor
	let page = app.settingsWindow.shortcuts
	page.select("duplicateLine")
	page.recorded(try #require(KeyChord("cmd+s")), adds: false)
	#expect(!page.saveButton.isEnabled && page.problem.stringValue.contains("“Save”") && page.problem.textColor == .systemOrange)
	#expect(!page.overrideButton.isHidden)
	page.save(nil)
	#expect(app.settings.shortcuts == Shortcuts(), "nothing is saved with a conflict")
	page.view.appearance = NSAppearance(named: .aqua)
	page.view.frame.size = page.view.fittingSize
	page.view.layoutSubtreeIfNeeded()
	_ = snapshot(page.view, "25-settings-conflict")
	// The other one loses this key, and keeps what else it has.
	page.override(nil)
	#expect(page.overrideButton.isHidden && page.saveButton.isEnabled)
	#expect(page.draft.keys["duplicateLine"] == [KeyChord("cmd+s")!] && page.draft.keys["save"] == [KeyChord("ctrl+s")!])
	page.revert(nil)
	page.select("duplicateLine")
	page.recorded(try #require(KeyChord("ctrl+d")), adds: false)
	page.recorded(try #require(KeyChord("a")), adds: false)
	#expect(page.draft.keys["duplicateLine"] == [KeyChord("ctrl+d")!], "a letter alone is for typing")
	page.select("find")
	page.remove(nil)
	#expect(page.saveButton.isEnabled)
	page.save(nil)
	#expect(app.settings.shortcuts.keys == ["duplicateLine": [KeyChord("ctrl+d")!], "find": []])

	controller.perform(.insert(text: "one"))
	controller.gridView.keyDown(with: try key("d", .control))
	#expect(try editor.document.bytes(in: 0..<editor.document.count) == Array("one\none".utf8))
	// What lost its key does nothing any more: no panel comes up.
	controller.gridView.keyDown(with: try key("f", .control))
	#expect(controller.session.interaction.id == nil && !controller.findPanel.isVisible)
	controller.gridView.keyDown(with: try key("z", .control))
	#expect(editor.document.count == 3)
	let item = try #require(table.actions.first { $0.id == "duplicateLine" }?.item)
	#expect(item.keyEquivalent == "d" && item.keyEquivalentModifierMask == .control)

	// Out to a file and in again.
	let data = try page.draft.exported()
	page.resetAll(nil)
	page.save(nil)
	#expect(app.settings.shortcuts == Shortcuts() && item.keyEquivalentModifierMask == .command)
	try page.take(data)
	page.save(nil)
	#expect(makeApp(path).shortcutTable.keys.keys["duplicateLine"] == [KeyChord("ctrl+d")!])
	#expect(throws: (any Error).self) { try page.take(Data("{}".utf8)) }
	for controller in app.controllers { controller.window.orderOut(nil) }
}

@MainActor
@Test func keysAreTheSameInMenusAndEvents() throws {
	for text in ["cmd+d", "shift+cmd+d", "alt+cmd+left", "cmd+backspace", "cmd+return", "ctrl+f5", "cmd+plus", "cmd+{", "cmd+delete", "ctrl+space"] {
		let chord = try #require(KeyChord(text)), (key, flags) = chord.menuKey
		#expect(KeyChord(menuKey: key, modifiers: flags) == chord, "\(text)")
	}
	#expect(KeyChord(try key("D", [.command, .shift])) == KeyChord("shift+cmd+d"))
	#expect(KeyChord(try key("{", [.command, .shift])) == KeyChord("cmd+{"))
	#expect(KeyChord(try key("\u{F702}", [.option, .command, .function])) == KeyChord("alt+cmd+left"))
}

@MainActor
@Test func settingsPagesAreDrawn() throws {
	let app = makeApp(settingsPath()), window = app.settingsWindow
	window.update()
	for (index, page) in window.pages.enumerated() {
		page.view.appearance = NSAppearance(named: .aqua)
		page.view.frame.size = page.view.fittingSize
		page.view.layoutSubtreeIfNeeded()
		let image = try #require(snapshot(page.view, "2\(index)-settings-\(page.title)"))
		#expect(page.title == "IDE" || colourCount(image) > 1, "\(page.title)")
	}
}

@MainActor
@Test func codeIsFoldedAndItsLinesStayAtTheTop() throws {
	let app = makeApp(settingsPath())
	defer { NSWindow.removeFrame(usingName: app.frameName) }
	let file = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-\(UUID().uuidString).swift")
	let body = (0..<60).map { "\t\t\tprint(\"line \($0)\")\n" }.joined()
	try ("struct One {\n\tfunc a() {\n\t\tif true {\n" + body + "\t\t}\n\t}\n}\n\nfunc b() {\n\tprint(1)\n}\n").write(to: file, atomically: true, encoding: .utf8)
	app.open(path: file.path)
	let controller = try #require(app.controllers.first)
	controller.window.appearance = NSAppearance(named: .aqua)
	controller.perform(.scrollRows(20))
	let plain = try #require(snapshot(controller.panel, "30-pinned"))
	#expect(colourCount(plain) > 3)
	#expect(try controller.session.editor.render().pinnedRows == 3)
	// A click on the second of them.
	let grid = controller.gridView, point = grid.convert(NSPoint(x: 100, y: grid.renderer.cellSize.height * 1.5), to: nil)
	func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
		try #require(NSEvent.mouseEvent(
			with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
	}
	grid.mouseDown(with: try mouse(.leftMouseDown))
	grid.mouseDragged(with: try mouse(.leftMouseDragged))
	#expect(controller.session.editor.cursor == 13 && controller.session.editor.selection == nil)
	controller.perform(.foldAll)
	#expect(controller.session.editor.foldCount == 4)
	_ = snapshot(controller.panel, "31-folded")
	try FileManager.default.removeItem(at: file)
	for controller in app.controllers { controller.window.orderOut(nil) }
}

/// With RAWEDIT_UI_TESTS=1: a window comes up for a moment.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_UI_TESTS"] != nil))
func theSettingsWindowFitsItsPages() async throws {
	let app = makeApp(settingsPath()), settings = app.settingsWindow
	settings.show()
	// However the pages follow each other, only the lower edge moves.
	let first = settings.window.frame
	var moved: [NSRect] = []
	let observers = [NSWindow.didResizeNotification, NSWindow.didMoveNotification].map {
		NotificationCenter.default.addObserver(forName: $0, object: settings.window, queue: nil) { _ in
			MainActor.assumeIsolated { moved.append(settings.window.frame) }
		}
	}
	defer {
		for observer in observers { NotificationCenter.default.removeObserver(observer) }
		settings.window.orderOut(nil)
	}
	for (index, page) in settings.pages.enumerated() {
		settings.show(page: index)
		try await Task.sleep(nanoseconds: 400_000_000)
		let content = try #require(settings.window.contentView)
		#expect(settings.window.title == page.title && page.view.window === settings.window)
		#expect(abs(content.frame.width - page.view.fittingSize.width) < 1, "\(page.title): \(content.frame) \(page.view.fittingSize)")
		_ = snapshot(try #require(content.superview), "4\(index)-window-\(page.title)")
	}
	for index in [0, 3, 1, 4, 2, 0] { settings.show(page: index) }
	#expect(!moved.isEmpty && settings.window.frame == first)
	for frame in moved { #expect(frame.minX == first.minX && frame.width == first.width && frame.maxY == first.maxY, "\(frame) \(first)") }
	// A key is taken by the button that waits for it, before the menus.
	settings.show(page: 3)
	settings.shortcuts.select("duplicateLine")
	settings.shortcuts.recorder.start(adds: false)
	#expect(settings.window.firstResponder === settings.shortcuts.recorder)
	#expect(settings.window.performKeyEquivalent(with: try key("s", [.command, .shift, .option])))
	#expect(settings.shortcuts.draft.keys["duplicateLine"] == [KeyChord("alt+shift+cmd+s")!])
}
