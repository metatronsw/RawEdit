import AppKit
import RawEditEditor
import RawEditSession
import RawEditViews
import Testing
@testable import RawEditMac

/// A piece of code like the one in the picture of Xcode that the look was made after.
private let code = """
	private struct Spec {
		let bodies: [Body]
		var decodes: Bool { bodies.contains { $0.isResponse } }

		/// Every body that is read, in order.
		func eachResponse(_ work: (Int, Body) throws -> Void) rethrows {
			for (index, body) in bodies.enumerated() where body.isResponse {
				guard let response = body.response else { continue }

				switch response.kind {
				case .whole:
					try work(index, response)
				case .part:
					if response.isEmpty {
						try work(index, body)
					}
				}
			}
		}

		// The rest is what was not asked for.
		func first() -> Body? { bodies.first { $0.isResponse } }

		mutating func add(_ body: Body, response: Body? = nil, after index: Int, with options: [String: Int] = [:]) {
			bodies.insert(body, at: index + 1)
		}
	}

	"""

@MainActor
private func open(_ text: String, _ app: AppDelegate, size: NSSize = NSSize(width: 760, height: 560)) throws -> DocumentWindowController {
	let file = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-\(UUID().uuidString).swift")
	try text.write(to: file, atomically: true, encoding: .utf8)
	app.open(path: file.path)
	let controller = try #require(app.controllers.last)
	controller.window.setContentSize(size)
	controller.window.contentView?.layoutSubtreeIfNeeded()
	return controller
}

@MainActor
private func makeApp() -> AppDelegate {
	_ = NSApplication.shared
	let app = AppDelegate(settingsPath: settingsPath())
	app.frameName = "RawEditAidTests"
	app.recentFiles = { [] }
	app.addRecentFile = { _ in }
	app.readSettings(arguments: [])
	_ = app.makeMenus()
	return app
}

@MainActor
@Test func aidsAreDrawn() async throws {
	let app = makeApp()
	defer { NSWindow.removeFrame(usingName: app.frameName) }
	let controller = try open(code, app), panel = controller.panel, editor = controller.session.editor
	let place = code.utf8.distance(from: code.startIndex, to: code.range(of: "response.isEmpty")!.lowerBound)
	panel.wordDelay = 0.05
	for (name, look) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
		controller.window.appearance = NSAppearance(named: look)
		try editor.goTo(offset: 0)
		controller.refresh()
		try editor.goTo(offset: place)
		controller.refresh()
		#expect(try editor.render().words.isEmpty)
		// The word lights up by itself when the cursor has been still.
		for _ in 0..<40 where try editor.render().words.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
		#expect(try editor.render().words.count > 4)
		_ = snapshot(panel, "50-aids-\(name)")
		panel.renderer.hoveredBlock = try editor.render().block(at: 7)?.start
		_ = snapshot(panel, "51-hover-\(name)")
		panel.renderer.hoveredBlock = nil
		_ = try editor.toggleFold(at: code.utf8.distance(from: code.startIndex, to: code.range(of: "switch")!.lowerBound))
		controller.refresh()
		_ = snapshot(panel, "52-folded-\(name)")
		try editor.foldAll(false)
	}
	// Each of them can be switched off, by itself and for every window.
	for command in [Command.toggleCursorLine, .toggleSameWords, .toggleFolding] { controller.perform(command) }
	let frame = try editor.render()
	#expect(frame.cursorLine == nil && frame.words.isEmpty && frame.blocks.isEmpty && !app.aids.cursorLine && !app.aids.sameWords && app.aids.folding == .off)
	_ = snapshot(panel, "53-off")
	for controller in app.controllers { controller.window.orderOut(nil) }
}

@MainActor
@Test func theMouseFoldsAtTheRibbon() throws {
	let app = makeApp()
	defer { NSWindow.removeFrame(usingName: app.frameName) }
	let controller = try open(code, app), grid = controller.panel.gridView, editor = controller.session.editor
	func event(_ type: NSEvent.EventType, column: Double, row: Double) throws -> NSEvent {
		let cell = controller.panel.renderer.cellSize
		let point = grid.convert(NSPoint(x: column * cell.width, y: row * cell.height), to: nil)
		return try #require(NSEvent.mouseEvent(
			with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: controller.window.windowNumber, context: nil, eventNumber: 0,
			clickCount: type == .leftMouseDown ? 1 : 0, pressure: 1))
	}
	let bar = Double(editor.gutterWidth) - 1.9
	grid.mouseMoved(with: try event(.mouseMoved, column: bar, row: 7.5))
	let block = try #require(try editor.render().block(at: 7))
	#expect(controller.panel.renderer.hoveredBlock == block.start && block.level == 2)
	grid.mouseMoved(with: try event(.mouseMoved, column: bar + 8, row: 7.5))
	#expect(controller.panel.renderer.hoveredBlock == nil)
	grid.mouseDown(with: try event(.leftMouseDown, column: bar, row: 7.5))
	#expect(editor.foldCount == 1)
	grid.mouseDown(with: try event(.leftMouseDown, column: bar, row: 6.5))
	#expect(editor.foldCount == 0 && editor.selection == nil)
	controller.window.orderOut(nil)
}

@MainActor
@Test func bracketsAndIndentationWorkInTheWindow() throws {
	let app = makeApp()
	defer { NSWindow.removeFrame(usingName: app.frameName) }
	let controller = try open("", app), editor = controller.session.editor
	for text in ["f", "(", ")", " ", "{"] { controller.panel.gridView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
	controller.panel.gridView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
	#expect(try editor.document.bytes(in: 0..<editor.document.count) == Array("f() {\n\t\n}".utf8) && editor.cursor == 7)
	controller.perform(.insert(text: "x"))
	controller.perform(.outdent)
	#expect(try editor.document.bytes(in: 0..<editor.document.count) == Array("f() {\nx\n}".utf8))
	controller.perform(.autoIndent)
	#expect(try editor.document.bytes(in: 0..<editor.document.count) == Array("f() {\n\tx\n}".utf8))
	controller.perform(.indent)
	#expect(try editor.document.bytes(in: 0..<editor.document.count) == Array("f() {\n\t\tx\n}".utf8))
	// ⌃I, which is what a terminal calls Tab.
	controller.perform(.outdent)
	controller.perform(.outdent)
	controller.panel.gridView.keyDown(with: try #require(NSEvent.keyEvent(
		with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0, windowNumber: controller.window.windowNumber, context: nil,
		characters: "\t", charactersIgnoringModifiers: "i", isARepeat: false, keyCode: 34)))
	#expect(try editor.document.bytes(in: 0..<editor.document.count) == Array("f() {\n\tx\n}".utf8))
	// All three have a key that can be changed.
	let ids = Set(app.shortcutTable.actions.map(\.id))
	#expect(ids.isSuperset(of: ["autoIndent", "indent", "outdent", "cursorLine", "sameWords", "closingBrackets"]))
	controller.window.orderOut(nil)
}
