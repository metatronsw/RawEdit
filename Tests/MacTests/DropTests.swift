import AppKit
import RawEditEditor
import RawEditViews
import Testing
@testable import RawEditMac

/// A file dropped on a window goes into its document: no other window opens, and the document keeps its name.
@MainActor
@Test func aDroppedFileIsInserted() throws {
	_ = NSApplication.shared
	let app = AppDelegate(settingsPath: settingsPath())
	app.frameName = "RawEditDropTests"
	app.recentFiles = { [] }
	app.addRecentFile = { _ in }
	app.readSettings(arguments: [])
	_ = app.makeMenus()
	let file = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-\(UUID().uuidString).txt")
	try "dropped".write(to: file, atomically: true, encoding: .utf8)
	defer { try? FileManager.default.removeItem(at: file) }
	app.newDocument(nil)
	let controller = try #require(app.controllers.last), panel = controller.panel, editor = controller.session.editor
	func text() throws -> String { String(decoding: try editor.document.bytes(in: 0..<editor.document.count), as: UTF8.self) }
	panel.perform(.insert(text: "a b"))
	controller.editorPanel(panel, droppedFiles: [file.path], at: 1)
	#expect(try text() == "adropped b" && app.controllers.count == 1 && controller.session.document.isModified)
	controller.editorPanel(panel, droppedFiles: [file.path, file.path], at: nil)
	#expect(try text() == "adroppeddroppeddropped b")
	panel.perform(.undo)
	#expect(try text() == "adropped b")
	controller.editorPanel(panel, droppedFiles: [NSTemporaryDirectory()], at: nil)
	#expect(try text() == "adropped b" && controller.session.message.contains("is a folder"))
	#expect(FileManager.default.contents(atPath: file.path) == Data("dropped".utf8))
	controller.window.orderOut(nil)
}
