import AppKit
import Foundation
import Testing
import RawEditSession
@testable import RawEditMac

@MainActor
@Test func namesGetAnExtensionOnlyWhereTheyHaveNone() {
	for (typed, wanted) in [
		("notes", "notes.txt"), (" notes ", "notes.txt"), ("notes.md", "notes.md"), ("notes.", "notes.txt"), (".gitignore", ".gitignore"),
		("a/b", "a:b.txt"), ("  ", ""),
	] { #expect(SaveSheet.fileName(typed, addsExtension: true) == wanted) }
	#expect(SaveSheet.fileName("Makefile", addsExtension: false) == "Makefile")
}

@MainActor
@Test func theSaveSheetAsksOnlyForANewDocumentWhetherToKeepIt() throws {
	_ = NSApplication.shared
	let new = SaveSheet(file: nil, encoding: .utf8, purpose: .closeNew, recentFolders: [URL(fileURLWithPath: "/tmp/somewhere")])
	_ = snapshot(new.window.contentView!, "11-save-new")
	#expect(new.nameField.stringValue == "Untitled.txt" && findButton("Delete", in: new.window.contentView) != nil)
	#expect(new.folderButton.itemTitles.contains("somewhere"))
	let old = SaveSheet(file: URL(fileURLWithPath: "/tmp/somewhere/a.md"), encoding: .latin2, purpose: .save)
	_ = snapshot(old.window.contentView!, "12-save-as")
	#expect(old.nameField.stringValue == "a.md" && old.folder.path == "/tmp/somewhere" && old.encoding == .latin2)
	#expect(findButton("Delete", in: old.window.contentView) == nil)
	let changed = SaveSheet(file: URL(fileURLWithPath: "/tmp/somewhere/a.md"), encoding: .latin2, purpose: .closeChanged)
	#expect(findButton("Don’t Save", in: changed.window.contentView) != nil && findButton("Delete", in: changed.window.contentView) == nil)
}

/// With real sheets, so only when asked for. One after the other: the folder used last is remembered for all.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_UI_TESTS"] != nil))
struct RealSaveSheetTests {
	@Test
	func newDocumentsAreSavedFromTheSheet() async throws {
		let defaults = UserDefaults.standard, before = defaults.string(forKey: "SaveFolder")
		defer { defaults.set(before, forKey: "SaveFolder") }
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: folder) }
		defaults.set(folder.path, forKey: "SaveFolder")
		func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
		func open() async throws -> DocumentWindowController {
			let controller = try makeWindow("Árvíztűrő")
			controller.window.makeKeyAndOrderFront(nil)
			try await pause()
			return controller
		}
		func close(_ controller: DocumentWindowController) async throws -> SaveSheet {
			controller.window.performClose(nil)
			try await pause()
			let sheet = try #require(controller.saveSheet)
			#expect(controller.window.attachedSheet === sheet.window)
			return sheet
		}

		// Cancelled, given up, and kept in another encoding with a tag.
		let first = try await open()
		try await close(first).cancelPressed(nil)
		try await pause()
		#expect(first.window.isVisible && first.saveSheet == nil)
		try await close(first).discardPressed(nil)
		try await pause()
		#expect(try !first.window.isVisible && names().isEmpty)

		let second = try await open(), sheet = try await close(second)
		#expect(sheet.nameField.currentEditor()?.selectedRange == NSRange(location: 0, length: 8))
		sheet.nameField.stringValue = "flood"
		sheet.tagField.objectValue = ["Test"]
		sheet.encodingButton.selectItem(at: 2)
		sheet.savePressed(nil)
		try await pause(1000)
		#expect(try !second.window.isVisible && names() == ["flood.txt"])
		let file = folder.appendingPathComponent("flood.txt")
		#expect(try Data(contentsOf: file) == Data([0xC1, 0x72, 0x76, 0xED, 0x7A, 0x74, 0xFB, 0x72, 0xF5]))
		#expect(try file.resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Test"])

		// The same name again: asks before it replaces.
		let third = try await open()
		third.saveDocument(nil)
		try await pause()
		let again = try #require(third.saveSheet)
		#expect(findButton("Delete", in: again.window.contentView) == nil)
		again.nameField.stringValue = "flood"
		again.savePressed(nil)
		try await pause()
		let question = try #require(again.window.attachedSheet)
		try #require(findButton("Replace", in: question.contentView)).performClick(nil)
		try await pause(1000)
		#expect(try String(contentsOf: file, encoding: .utf8) == "Árvíztűrő" && third.session.document.path == file.path)
		#expect(!third.session.document.isModified && third.window.isVisible)

		// (The system's browser behind the arrow does not work without the run loop of a real application.)
		third.window.orderOut(nil)
	}

	@Test
	func changedFilesAreSavedFromTheSheetWhenClosed() async throws {
		_ = NSApplication.shared
		let defaults = UserDefaults.standard, before = defaults.string(forKey: "SaveFolder")
		defer { defaults.set(before, forKey: "SaveFolder") }
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: folder) }
		let file = folder.appendingPathComponent("Makefile")
		func edit() async throws -> (DocumentWindowController, SaveSheet) {
			let controller = DocumentWindowController(session: try LaunchOptions().makeSession(path: file.path), fontSize: 13)
			controller.window.makeKeyAndOrderFront(nil)
			controller.perform(.insert(text: "ő"))
			controller.window.performClose(nil)
			try await pause()
			return (controller, try #require(controller.saveSheet))
		}
		func number() throws -> NSNumber? { try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber }
		try Data("a".utf8).write(to: file)
		let old = try number()

		let (first, give) = try await edit()
		give.discardPressed(nil)
		try await pause()
		#expect(try !first.window.isVisible && String(contentsOf: file, encoding: .utf8) == "a")

		// As it is: the same file, in place, with no .txt and no question about replacing it.
		let (second, keep) = try await edit()
		#expect(keep.extensionBox.state == .on)
		keep.savePressed(nil)
		try await pause()
		#expect(try !second.window.isVisible && String(contentsOf: file, encoding: .utf8) == "őa" && number() == old)

		// Under another name and in another encoding: the file itself stays.
		let (third, other) = try await edit()
		other.nameField.stringValue = "other.mk"
		other.encodingButton.selectItem(at: 2)
		other.savePressed(nil)
		try await pause(1000)
		#expect(try !third.window.isVisible && Data(contentsOf: folder.appendingPathComponent("other.mk")) == Data([0xF5, 0xF5, 0x61]))
		#expect(try String(contentsOf: file, encoding: .utf8) == "őa")
	}
}
