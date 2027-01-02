import AppKit
import RawEditEditor
import RawEditViews
import Testing
@testable import RawEditMac

/// The mouse with the keys that put several cursors. (That the system sends a drag with Ctrl to a view like an ordinary
/// one, as long as the view has no menu, was tried in a program of its own: no test can be in front.)
@MainActor
@Test func theMousePutsSeveralCursors() throws {
	_ = NSApplication.shared
	let app = AppDelegate(settingsPath: settingsPath())
	app.frameName = "RawEditCaretTests"
	app.recentFiles = { [] }
	app.addRecentFile = { _ in }
	app.readSettings(arguments: [])
	_ = app.makeMenus()
	let file = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-\(UUID().uuidString).swift")
	try "let one = 1\n\nlet three = 3\n  \nlet = 5\nlet sixteen = 16\n\nend\n".write(to: file, atomically: true, encoding: .utf8)
	app.open(path: file.path)
	let controller = try #require(app.controllers.last), window = controller.window, grid = controller.panel.gridView, editor = controller.session.editor
	window.setContentSize(NSSize(width: 760, height: 300))
	window.contentView?.layoutSubtreeIfNeeded()
	controller.panel.refresh()
	let cell = grid.renderer.cellSize
	func send(_ kind: NSEvent.EventType, _ column: Int, _ row: Int, _ flags: NSEvent.ModifierFlags) throws {
		let place = NSPoint(x: (CGFloat(column + editor.gutterWidth) + 0.5) * cell.width, y: (CGFloat(row) + 0.5) * cell.height)
		let event = try #require(NSEvent.mouseEvent(
			with: kind, location: grid.convert(place, to: nil), modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
			eventNumber: 0, clickCount: 1, pressure: 1))
		switch kind {
		case .leftMouseDown: grid.mouseDown(with: event)
		case .leftMouseDragged: grid.mouseDragged(with: event)
		default: grid.mouseUp(with: event)
		}
	}
	func text() throws -> String { String(decoding: try editor.document.bytes(in: 0..<editor.document.count), as: UTF8.self) }

	try send(.leftMouseDown, 4, 0, .control)
	try send(.leftMouseDragged, 4, 3, .control)
	try send(.leftMouseDragged, 4, 7, .control)
	try send(.leftMouseUp, 4, 7, .control)
	#expect(editor.caretCount == 5)
	controller.panel.perform(.insert(text: "my_"))
	#expect(try text() == "let my_one = 1\n\nlet my_three = 3\n  \nlet my_= 5\nlet my_sixteen = 16\n\nendmy_\n")
	_ = snapshot(window.contentView!, "20-cursors")
	try send(.leftMouseDown, 1, 0, [.control, .shift])
	try send(.leftMouseUp, 1, 0, [.control, .shift])
	#expect(editor.caretCount == 6)
	try send(.leftMouseDown, 4, 0, .option)
	try send(.leftMouseDragged, 7, 5, .option)
	_ = snapshot(window.contentView!, "21-columns")
	#expect(editor.caretCount == 4 && editor.otherCarets.allSatisfy { $0.selection?.count == 3 })
	try send(.leftMouseUp, 7, 5, .option)
	controller.panel.perform(.deleteBackward)
	#expect(try text() == "let one = 1\n\nlet three = 3\n  \nlet = 5\nlet sixteen = 16\n\nendmy_\n")
	try send(.leftMouseDown, 4, 0, [])
	#expect(editor.caretCount == 1)
	controller.panel.perform(.undo)
	controller.panel.perform(.undo)
}
