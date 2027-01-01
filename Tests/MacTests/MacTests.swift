import AppKit
import Foundation
import Testing
import RawEditCore
import RawEditEditor
import RawEditSession
@testable import RawEditMac

/// Draws a view off screen. With RAWEDIT_SNAPSHOT_DIR set, the picture is also
/// written there as a PNG, to look at what the window shows.
@MainActor
func snapshot(_ view: NSView, _ name: String) -> NSBitmapImageRep? {
    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: image)
    if let folder = ProcessInfo.processInfo.environment["RAWEDIT_SNAPSHOT_DIR"],
        let data = image.representation(using: .png, properties: [:])
    {
        try? data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
    return image
}

/// How many different colours the picture has (a blank one has a single colour).
@MainActor
func colourCount(_ image: NSBitmapImageRep) -> Int {
    var seen = Set<UInt32>()
    for y in stride(from: 0, to: image.pixelsHigh, by: 3) {
        for x in stride(from: 0, to: image.pixelsWide, by: 3) {
            guard let colour = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            let r = UInt32(colour.redComponent * 255), g = UInt32(colour.greenComponent * 255)
            seen.insert(r << 16 | g << 8 | UInt32(colour.blueComponent * 255))
        }
    }
    return seen.count
}

@MainActor
func makeWindow(_ text: String, options: LaunchOptions = LaunchOptions()) throws -> DocumentWindowController {
    _ = NSApplication.shared
    let session = try options.makeSession(path: nil)
    session.editor.clipboard = Array(text.utf8)
    session.perform(.pasteClipboard)
    session.perform(.move(.documentStart))
    let controller = DocumentWindowController(session: session, fontSize: 13)
    controller.window.setContentSize(NSSize(width: 900, height: 420))
    controller.window.layoutIfNeeded()
    controller.refresh()
    return controller
}

@MainActor
func documentText(_ controller: DocumentWindowController) -> String {
    let document = controller.session.document
    return String(decoding: try! document.bytes(in: 0..<document.count), as: UTF8.self)
}

let sample = """
    Árvíztűrő tükörfúrógép: ÁRVÍZTŰRŐ TÜKÖRFÚRÓGÉP
    \ttab\tstops\there, and a wide one: 日本語 and an emoji 🙂
    The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog.
    last line
    """

@MainActor
@Test func windowDrawsTextAndHexViews() throws {
    let controller = try makeWindow(sample)
    let size = controller.gridView.gridSize
    #expect(size.columns > 80 && size.rows > 15)
    let text = try #require(snapshot(controller.window.contentView!, "1-text"))
    #expect(colourCount(text) > 8)

    // A selection, and a search hit in it.
    controller.perform(.move(.wordRight, extend: true))
    controller.perform(.move(.wordRight, extend: true))
    #expect(controller.session.editor.selection != nil)
    _ = snapshot(controller.window.contentView!, "2-selection")

    controller.perform(.toggleHex)
    #expect(controller.session.statusInfo().mode == .hex)
    let hex = try #require(snapshot(controller.window.contentView!, "3-hex"))
    #expect(colourCount(hex) > 8)

    controller.perform(.toggleHex)
    controller.perform(.setWrap(.none))
    controller.perform(.move(.documentEnd))
    _ = snapshot(controller.window.contentView!, "4-nowrap-end")

    controller.setFontSize(20)
    #expect(controller.gridView.gridSize.columns < size.columns)
    _ = snapshot(controller.window.contentView!, "5-bigger")
}

@MainActor
@Test func typingAndEditingKeysReachTheDocument() throws {
    let controller = try makeWindow("")
    let view = controller.gridView
    view.insertText("alma körte", replacementRange: NSRange(location: NSNotFound, length: 0))
    view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    view.insertText(NSAttributedString(string: "szilva"), replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(documentText(controller) == "alma körte\nszilva")

    view.doCommand(by: #selector(NSResponder.moveToBeginningOfDocument(_:)))
    view.doCommand(by: #selector(NSResponder.moveWordRightAndModifySelection(_:)))
    #expect(controller.session.editor.selection == 0..<5)
    view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    #expect(documentText(controller) == "körte\nszilva")
    view.doCommand(by: #selector(NSResponder.moveToEndOfLine(_:)))
    view.doCommand(by: #selector(NSResponder.deleteWordBackward(_:)))
    #expect(documentText(controller) == "\nszilva")
    controller.undo(nil)
    controller.undo(nil)
    #expect(documentText(controller) == "alma körte\nszilva")
    #expect(controller.window.isDocumentEdited)

    // Copy puts the text and the exact bytes on the pasteboard; paste takes them back.
    controller.selectAll(nil)
    controller.copy(nil)
    #expect(NSPasteboard.general.string(forType: .string) == "alma körte\nszilva")
    view.doCommand(by: #selector(NSResponder.moveToEndOfDocument(_:)))
    controller.paste(nil)
    #expect(documentText(controller) == "alma körte\nszilvaalma körte\nszilva")
    // Text from another program is put in the document's encoding.
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString("ő", forType: .string)
    controller.perform(.setEncoding(.latin2))
    controller.paste(nil)
    let document = controller.session.document
    #expect(try document.bytes(in: document.count - 1..<document.count) == [0xF5])
}

@MainActor
@Test func mouseAndScrollBarMoveTheView() throws {
    let text = (1...2000).map { "line number \($0)\n" }.joined()
    let controller = try makeWindow(text)
    let view = controller.gridView
    let cell = view.renderer.cellSize
    let editor = controller.session.editor

    // A click on the third row, tenth text column.
    func click(column: Int, row: Int, type: NSEvent.EventType = .leftMouseDown, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        let inView = NSPoint(x: (CGFloat(column) + 0.5) * cell.width, y: (CGFloat(row) + 0.5) * cell.height)
        return NSEvent.mouseEvent(
            with: type, location: view.convert(inView, to: nil), modifierFlags: flags, timestamp: 0,
            windowNumber: controller.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    let gutter = editor.gutterWidth
    view.mouseDown(with: click(column: gutter + 10, row: 2))
    #expect(editor.cursor == "line number 1\nline number 2\n".utf8.count + 10)
    view.mouseDragged(with: click(column: gutter + 3, row: 4, type: .leftMouseDragged))
    #expect(editor.selection?.count == "r 3\nline number 4\nlin".utf8.count)
    view.mouseDown(with: click(column: gutter, row: 0, flags: .shift))
    #expect(editor.selection?.lowerBound == 0)

	// Double click: a word, and dragging on goes by words. Triple click: a line.
	func clicks(_ count: Int, column: Int, row: Int, type: NSEvent.EventType = .leftMouseDown) -> NSEvent {
		let one = click(column: column, row: row)
		return NSEvent.mouseEvent(
			with: type, location: one.locationInWindow, modifierFlags: [], timestamp: 0,
			windowNumber: one.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
	}
	view.mouseDown(with: clicks(1, column: gutter + 6, row: 0))
	view.mouseDown(with: clicks(2, column: gutter + 6, row: 0))
	#expect(editor.selection == 5..<11)
	view.mouseDragged(with: clicks(2, column: gutter + 1, row: 1, type: .leftMouseDragged))
	#expect(editor.selection == 5..<18)
	view.mouseDown(with: clicks(3, column: gutter + 6, row: 1))
	#expect(editor.selection == 14..<28)
	view.mouseDown(with: click(column: gutter, row: 0))
	view.mouseDragged(with: click(column: gutter + 3, row: 0, type: .leftMouseDragged))
	#expect(editor.selection == 0..<3, "by characters again")

    // The scroll bar is in bytes: the middle of it is the middle of the file.
    #expect(editor.topOffset == 0)
    controller.perform(.scrollTo(offset: text.utf8.count / 2))
    let top = editor.topOffset
    #expect(abs(top - text.utf8.count / 2) < 40)
    controller.perform(.scrollRows(3))
    #expect(editor.topOffset > top)
    #expect(editor.visibleEnd > editor.topOffset)
    _ = snapshot(controller.window.contentView!, "6-scrolled")

    #expect(DocumentWindowController.titleAndDetail("Find: ").title == "Find")
    let goTo = DocumentWindowController.titleAndDetail("Go to (line, 0xOFFSET, @offset, 50%, $ = end): ")
    #expect(goTo.title == "Go to" && goTo.detail == "line, 0xOFFSET, @offset, 50%, $ = end")
}

@MainActor
@Test func everyMenuCommandHasAReceiverAndItsOwnKey() throws {
    _ = NSApplication.shared
    let delegate = AppDelegate(settingsPath: settingsPath())
    let bar = delegate.makeMenus()
    #expect(bar.items.map { $0.title } == ["RawEdit", "File", "Edit", "Options", "View", "Go", "Window", "Help"])

    // The rule: whatever a command-line option of the terminal version sets is in
    // the Options menu, or in View if it is about looks. Each item there names the option it stands for.
    var words = LaunchOptions.usage.components(separatedBy: CharacterSet(charactersIn: " \n[]"))
    words = words.filter { $0.hasPrefix("--") }
    let switches = Set(words).subtracting(["--help"])
	let menus = bar.items.filter { ["Options", "View"].contains($0.title) }.compactMap(\.submenu)
	let offered = Set(menus.flatMap(\.items).compactMap { $0.representedObject as? String })
    #expect(switches.count >= 9)
    #expect(offered == switches, "command-line options and the menus differ")

    var keys: [String: String] = [:]
    var count = 0
	var titles: Set<String> = []
    func walk(_ menu: NSMenu) {
        for item in menu.items {
			titles.insert(item.title)
            if let submenu = item.submenu {
                walk(submenu)
                continue
            }
            guard let action = item.action else { continue }
            count += 1
            let handled = delegate.responds(to: action) || DocumentWindowController.instancesRespond(to: action)
                || NSApplication.shared.responds(to: action) || NSWindow.instancesRespond(to: action)
            if !handled { Issue.record("nobody handles \(item.title) (\(action))") }
            guard !item.keyEquivalent.isEmpty else { continue }
            let key = "\(item.keyEquivalentModifierMask.rawValue) \(item.keyEquivalent)"
            #expect(keys[key] == nil, "\(item.title) has the same key as \(keys[key] ?? "")")
            keys[key] = item.title
        }
    }
    walk(bar)
    #expect(count > 40)
	// Other programs build their menus from the list; here it has to say the same.
	for listed in Command.list where listed.group != .keys { #expect(titles.contains(listed.title.english), "\(listed.id) is not in the menus") }
}

/// Gives the main thread back for a while, so that sheets come up and the results
/// of background work arrive.
@MainActor
func pause(_ milliseconds: Int = 400) async throws {
    try await Task.sleep(for: .milliseconds(milliseconds))
}

@MainActor
func textField(in view: NSView?) -> NSTextField? {
    guard let view else { return nil }
    if let field = view as? NSTextField, field.isEditable { return field }
    for subview in view.subviews {
        if let found = textField(in: subview) { return found }
    }
    return nil
}

@MainActor
func findButton(_ title: String, in view: NSView?) -> NSButton? {
    guard let view else { return nil }
    if let button = view as? NSButton, button.title == title { return button }
    for subview in view.subviews {
        if let found = findButton(title, in: subview) { return found }
    }
    return nil
}

/// Puts real sheets on the screen for a moment, so it only runs when asked for:
/// RAWEDIT_UI_TESTS=1 swift test
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_UI_TESTS"] != nil))
func questionsAreAskedInSheets() async throws {
    let controller = try makeWindow("alpha beta alpha gamma alpha\n")
    let window = controller.window
    window.makeKeyAndOrderFront(nil)
    try await pause()

    /// Presses a button of the sheet that is up, as a click would.
    func press(_ title: String, picture: String? = nil) async throws {
        let sheet = try #require(window.attachedSheet)
        if let picture { _ = snapshot(sheet.contentView!, picture) }
        let button = try #require(findButton(title, in: sheet.contentView), "no button \(title)")
        button.performClick(nil)
        try await pause()
    }
    /// Types into the sheet that is up and presses OK.
    func answer(_ text: String, picture: String? = nil) async throws {
        let sheet = try #require(window.attachedSheet)
        let field = try #require(textField(in: sheet.contentView))
        field.stringValue = text
        try await press("OK", picture: picture)
    }

    // Real key events: through the system's text input and key bindings.
    func key(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: code)!
        controller.gridView.keyDown(with: event)
    }
    let leftArrow = String(Character(Unicode.Scalar(UInt16(NSLeftArrowFunctionKey))!))
    let home = String(Character(Unicode.Scalar(UInt16(NSHomeFunctionKey))!))
    key("Z", code: 6, .shift)
    key("é", code: 41)
    #expect(documentText(controller).hasPrefix("Zéalpha"))
    key(leftArrow, code: 123, [.function, .numericPad])
    #expect(controller.session.editor.cursor == 1)
    key("\u{7F}", code: 51)  // the delete (backspace) key
    #expect(documentText(controller).hasPrefix("éalpha"))
    key(home, code: 115, .function)
    key("\u{F728}", code: 117, .function)  // forward delete
    #expect(documentText(controller) == "alpha beta alpha gamma alpha\n")

	// Finding has a panel of its own, not a sheet: OK finds and closes.
	controller.findText(nil)
	try await pause()
	#expect(window.attachedSheet == nil && controller.findPanel.isVisible)
	controller.findPanel.findField.stringValue = "beta"
	controller.findPanel.update()
	try #require(findButton("OK", in: controller.findPanel.window.contentView)).performClick(nil)
	try await pause()
	#expect(controller.session.editor.selection == 6..<10 && !controller.findPanel.isVisible)

    controller.goToAnything(nil)
    try await pause()
    try await answer("0x4")
    #expect(controller.session.editor.cursor == 4)

    // Closing with changes asks; the second answer is "delete".
    var closed = false
    controller.onClose = { _ in closed = true }
    window.performClose(nil)
    try await pause()
    try await press("Cancel", picture: "9-close-sheet")
    #expect(!closed && window.isVisible)
    window.performClose(nil)
    try await pause()
    try await press("Delete")
    #expect(closed && !window.isVisible)
}

@MainActor
@Test func theTerminalsKeysWorkInTheWindow() throws {
    let text = (1...400).map { "word\($0) and more words in line \($0)\n" }.joined()
    let controller = try makeWindow(text)
    let view = controller.gridView
    let editor = controller.session.editor

    func key(_ characters: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags) {
        view.keyDown(with: NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: controller.window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }
    func special(_ key: Int) -> String { String(Character(Unicode.Scalar(UInt16(key))!)) }
    let up = special(NSUpArrowFunctionKey), down = special(NSDownArrowFunctionKey)
    let left = special(NSLeftArrowFunctionKey), right = special(NSRightArrowFunctionKey)

    // Ctrl-Right/Left by word, Ctrl-Down/Up 1%, Ctrl-Page Down 10%, Ctrl-End/Home.
    key(right, [.control, .function])
    #expect(editor.cursor == 6)
    key(right, [.control, .shift, .function])
    #expect(editor.selection == 6..<10)
    key(left, [.control, .function])
    #expect(editor.cursor == 6 && editor.selection == nil)
    key(down, [.control, .function])
    let onePercent = editor.cursor
    // (To the start of the line that is 1% further on.)
    #expect(onePercent > text.utf8.count / 200 && onePercent < text.utf8.count / 50)
    key(special(NSPageDownFunctionKey), [.control, .function])
    #expect(editor.cursor > text.utf8.count / 10)
    key(up, [.control, .function])
    key(special(NSEndFunctionKey), [.control, .function])
    #expect(editor.cursor == text.utf8.count)
    key(special(NSHomeFunctionKey), [.control, .function])
    #expect(editor.cursor == 0)

    // Alt-Down scrolls and leaves the cursor where it is.
    key(down, [.option, .function])
    #expect(editor.topOffset > 0 && editor.cursor == 0)
    key(up, [.option, .function])
    #expect(editor.topOffset == 0)

    // Ctrl with a letter.
    key("a", .control)
    #expect(editor.selection == 0..<text.utf8.count)
    view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    #expect(editor.selection == nil)
    view.doCommand(by: #selector(NSResponder.moveToBeginningOfDocument(_:)))
    key(" ", .control)
    #expect(controller.session.isSelecting)
    // A plain arrow goes through the Mac's own bindings and selects now.
    view.doCommand(by: #selector(NSResponder.moveRight(_:)))
    #expect(editor.selection == 0..<1)
    key("c", .control)
    #expect(NSPasteboard.general.string(forType: .string) == "w")
    key(" ", .control)
    key("v", .control)
    #expect(documentText(controller).hasPrefix("wword1 "))
    key("z", .control)
    #expect(documentText(controller) == text)
    key("y", .control)
    #expect(documentText(controller).hasPrefix("wword1 "))
    key("z", .control)

    key("h", .control)
    #expect(editor.mode == .hex && editor.overwrite)
    key("H", [.control, .shift])
    #expect(editor.mode == .text)
    key(special(NSHelpFunctionKey), .function)  // the Insert key of a PC keyboard
    #expect(editor.overwrite)
    key("o", .control)
    #expect(!editor.overwrite)
    key("w", .control)
    #expect(editor.wrap == .character)
    key("e", .control)
    #expect(editor.encoding == .latin1)
    key("k", .control)
    #expect(!editor.showInvisibles)
    key("t", .control)
    #expect(!editor.showLineNumbers && editor.gutterWidth == 0)
    // From the menu the app switches every window; a window does as it is told.
    var asked = 0
    controller.onToggleLineNumbers = { asked += 1 }
    controller.toggleLineNumbers(nil)
    #expect(asked == 1 && !editor.showLineNumbers)
    controller.setLineNumbers(true)
    #expect(editor.showLineNumbers)
    controller.onToggleLineNumbers = nil

    // Questions open as they do from the menu (the sheet itself is not waited for here).
    key("g", .control)
    guard case .prompt(let prompt) = controller.session.interaction else {
        Issue.record("Ctrl-G did not ask")
        return
    }
    #expect(prompt.label.hasPrefix("Go to"))
    controller.session.answer(prompt: nil)

    // Ctrl-Q closes the document; this one has changes, so it asks first.
    var closed = false
    controller.onClose = { _ in closed = true }
    key("q", .control)
    guard case .choice(let choice) = controller.session.interaction else {
        Issue.record("Ctrl-Q did not ask about the changes")
        return
    }
    #expect(choice.options.map { $0.key } == ["s", "d", "c"] && !closed)
    controller.session.answer(choice: "d")
    controller.refresh()
    #expect(closed)
}

@MainActor
@Test func statusBarButtonsLightUpUnderTheMouse() throws {
    let controller = try makeWindow(sample)
    let bar = controller.statusBar
    let button = bar.line
    #expect(!button.isHidden && button.title == "Ln 1/4")
    let before = try #require(snapshot(bar, "10-status-plain"))

    func mouse(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.enterExitEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: controller.window.windowNumber,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
    }
    button.mouseEntered(with: mouse(.mouseEntered))
    #expect(button.isHovering)
    let lit = try #require(snapshot(bar, "11-status-hover"))
    // Something is drawn behind the button that was not there before.
    let spot = NSPoint(x: button.frame.minX + 3, y: bar.bounds.midY)
    func colour(_ image: NSBitmapImageRep) -> NSColor? {
        let scale = CGFloat(image.pixelsWide) / bar.bounds.width
        return image.colorAt(x: Int(spot.x * scale), y: Int(spot.y * scale))
    }
    #expect(colour(before) != colour(lit))
    button.mouseExited(with: mouse(.mouseExited))
    #expect(!button.isHovering)
}

/// Works on the panel without showing its document's window.
@MainActor
@Test func findAndReplacePanels() async throws {
	let controller = try makeWindow("alpha beta alpha gamma ALPHA\n")
	let panel = controller.findPanel
	panel.window.appearance = NSAppearance(named: .aqua)
	let session = controller.session
	func press(_ title: String) async throws {
		try #require(findButton(title, in: panel.window.contentView), "no button \(title)").performClick(nil)
		try await settle()
	}
	/// The panel is not waiting for a search or a count any more.
	func settle() async throws {
		for _ in 0..<50 {
			try await pause(200)
			if !panel.isWaiting { return }
		}
	}
	func type(_ text: String) async throws {
		panel.findField.stringValue = text
		panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
		try await settle()
	}

	controller.findText(nil)
	#expect(panel.isVisible && panel.kind == .find)
	#expect(findButton("Replace", in: panel.window.contentView) == nil)
	try await type("alpha")
	#expect(panel.info.stringValue == "2 matches" && panel.countButton.isHidden, "counted by itself")
	_ = snapshot(panel.window.contentView!, "12-find-panel")
	try await press("Next")
	#expect(session.editor.selection == 0..<5 && panel.isVisible)
	try await press("Next")
	#expect(session.editor.selection == 11..<16)
	controller.findNext(nil)
	try await settle()
	#expect(session.editor.selection == 0..<5, "around the end, from the menu")
	try await press("Prev")
	#expect(session.editor.selection == 11..<16)
	// OK keeps the hit that is there.
	try await press("OK")
	#expect(session.editor.selection == 11..<16 && !panel.isVisible)

	controller.replaceText(nil)
	#expect(panel.isVisible && panel.kind == .replace && panel.findField.stringValue == "alpha")
	#expect(findButton("OK", in: panel.window.contentView) == nil)
	let replace = try #require(findButton("Replace", in: panel.window.contentView))
	#expect(!replace.isEnabled, "nothing found yet")
	panel.replaceField.stringValue = "A"
	try await press("Prev")
	#expect(session.editor.selection == 0..<5 && replace.isEnabled)
	_ = snapshot(panel.window.contentView!, "13-replace-panel")
	try await press("Replace")
	#expect(documentText(controller) == "A beta alpha gamma ALPHA\n" && !panel.isVisible)

	controller.replaceText(nil)
	panel.ignoreCase.performClick(nil)
	try await settle()
	#expect(session.ignoresCase && panel.info.stringValue == "2 matches")
	try await press("Replace All")
	#expect(documentText(controller) == "A beta A gamma A\n" && panel.isVisible)
	#expect(panel.info.stringValue == "2 replaced · 0 matches")
	controller.undo(nil)
	try await settle()
	#expect(documentText(controller) == "A beta alpha gamma ALPHA\n", "one step")
	#expect(panel.info.stringValue.hasSuffix("2 matches"), "counted again")
	try await type("nowhere")
	try await press("Next")
	#expect(panel.info.stringValue == "Not found · 0 matches")

	// Bigger than what is read into memory: only when asked.
	session.document.setMemory(.automatic, limit: 10)
	try await type("alpha")
	#expect(panel.info.stringValue.isEmpty && !panel.countButton.isHidden)
	_ = snapshot(panel.window.contentView!, "14-count-button")
	try await press("Count")
	#expect(panel.info.stringValue == "2 matches")

	try await press("Cancel")
	#expect(!panel.isVisible)
}

@MainActor
@Test func theReplacePanelTakesRegularExpressions() async throws {
	let controller = try makeWindow("a=1\nbb=22\nccc\n")
	let panel = controller.findPanel
	panel.window.appearance = NSAppearance(named: .aqua)
	func settle() async throws {
		for _ in 0..<50 {
			try await pause(200)
			if !panel.isWaiting { return }
		}
	}
	func press(_ title: String) async throws {
		try #require(findButton(title, in: panel.window.contentView), "no button \(title)").performClick(nil)
		try await settle()
	}
	func type(_ text: String) async throws {
		panel.findField.stringValue = text
		panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
		try await settle()
	}
	controller.replaceText(nil)
	try await type("(\\w+)=(\\d+)")
	#expect(panel.info.stringValue == "0 matches")
	panel.regex.performClick(nil)
	try await settle()
	#expect(controller.session.searchSyntax == .regularExpression && panel.info.stringValue == "2 matches")
	_ = snapshot(panel.window.contentView!, "17-regex-panel")
	panel.replaceField.stringValue = "$2:$3"
	try await press("Replace All")
	#expect(panel.info.stringValue.contains("no group $3") && documentText(controller).hasPrefix("a=1"))
	panel.replaceField.stringValue = "$2:$1"
	try await press("Replace All")
	#expect(documentText(controller) == "1:a\n22:bb\nccc\n")
	// Matches of nothing: the start of each line.
	try await type("^")
	panel.replaceField.stringValue = "> "
	try await press("Next")
	#expect(try #require(findButton("Replace", in: panel.window.contentView)).isEnabled)
	try await press("Replace")
	#expect(!panel.isVisible && documentText(controller).components(separatedBy: "> ").count == 2)
	controller.replaceText(nil)
	try await type("(")
	#expect(panel.info.stringValue.contains("is not closed"))
	controller.toggleRegex(nil)
	try await settle()
	#expect(panel.regex.state == .off && panel.info.stringValue == "0 matches")
}

@MainActor
@Test func theScrollBarStopsWithTheLastLineInTheMiddle() throws {
	let controller = try makeWindow((1...300).map { "line \($0)" }.joined(separator: "\n"))
	func scroller(in view: NSView) -> NSScroller? {
		(view as? NSScroller) ?? view.subviews.lazy.compactMap { scroller(in: $0) }.first
	}
	let bar = try #require(scroller(in: controller.window.contentView!))
	let knob = bar.knobProportion
	controller.perform(.scrollRows(10_000))
	let rows = controller.gridView.gridSize.rows
	#expect(controller.session.editor.topLine == 300 - rows / 2)
	#expect(bar.doubleValue == 1 && abs(bar.knobProportion - knob) < 0.02)
	_ = snapshot(controller.window.contentView!, "15-end")

	// The tildes are the app's choice for every window.
	var asked = 0
	controller.onToggleEndMarks = { asked += 1 }
	controller.toggleEndMarks(nil)
	#expect(asked == 1 && controller.session.editor.showEndMarks)
	controller.setEndMarks(false)
	#expect(!controller.session.editor.showEndMarks)
	_ = snapshot(controller.window.contentView!, "16-end-without-tildes")
}
