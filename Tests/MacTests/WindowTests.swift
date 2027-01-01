import AppKit
import Foundation
import Testing
@testable import RawEditMac

/// The application with a list of recent files and a remembered window place of its own.
@MainActor
private func makeApp(_ frameName: String) -> AppDelegate {
	_ = NSApplication.shared
	let app = AppDelegate(settingsPath: settingsPath())
	app.frameName = frameName
	var files: [URL] = []
	app.recentFiles = { files }
	app.addRecentFile = { file in files = [file] + files.filter { $0 != file } }
	_ = app.makeMenus()
	return app
}

private func makeFiles(_ names: [String]) throws -> [String] {
	let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
	return try names.map { name in
		let file = folder.appendingPathComponent(name)
		try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
		try Data("text".utf8).write(to: file)
		return file.standardizedFileURL.path
	}
}

@MainActor
@Test func windowsKeepTheirPlaceAndSize() throws {
	let name = "RawEditTests"
	NSWindow.removeFrame(usingName: name)
	defer { NSWindow.removeFrame(usingName: name) }
	let files = try makeFiles(["a.txt", "b.txt"])
	let app = makeApp(name)
	app.newDocument(nil)
	let blank = try #require(app.controllers.first)
	let frame = NSRect(x: 60, y: 90, width: 611, height: 433)
	blank.window.setFrame(frame, display: false)

	// A file dropped on the empty window takes its place.
	blank.onOpenFiles?([files[0]])
	#expect(app.controllers.count == 1)
	let first = try #require(app.controllers.first)
	#expect(first !== blank && first.session.document.path == files[0] && first.window.frame == frame)

	// The next one is as large, beside it.
	first.onOpenFiles?([files[1]])
	#expect(app.controllers.count == 2)
	let second = app.controllers[1].window
	#expect(second.frame.size == frame.size && second.frame.origin != frame.origin)

	// What the window used last had is there in the next run, also when it was not the first window.
	let last = NSRect(x: 80, y: 100, width: 702, height: 391)
	second.setFrame(last, display: false)
	for controller in app.controllers { controller.window.orderOut(nil) }
	let next = makeApp(name)
	next.newDocument(nil)
	#expect(next.controllers.first?.window.frame == last)
	next.controllers.first?.window.orderOut(nil)
}

@MainActor
@Test func recentFilesAreInTheMenu() throws {
	let name = "RawEditRecentTests"
	defer { NSWindow.removeFrame(usingName: name) }
	let files = try makeFiles(["one/a.txt", "two/a.txt", "b.txt"])
	let app = makeApp(name)
	app.menuNeedsUpdate(app.recentMenu)
	#expect(app.recentMenu.items.map(\.title) == ["Clear Menu"] && app.recentMenu.items[0].action == nil)
	for file in files { app.open(path: file) }
	app.menuNeedsUpdate(app.recentMenu)
	let items = app.recentMenu.items
	#expect(items.count == 5 && items[0].title == "b.txt")
	// Two files of one name are told apart by their folders.
	#expect(items[1].title.hasPrefix("a.txt — ") && items[1].title.hasSuffix("/two") && items[2].title.hasSuffix("/one"))
	#expect(items[4].title == "Clear Menu" && items[4].action != nil)

	let closed = app.controllers[0]
	closed.requestClose()
	#expect(app.controllers.count == 2)
	app.openRecent(items[2])
	#expect(app.controllers.count == 3 && app.controllers.last?.session.document.path == files[0])
	for controller in app.controllers { controller.window.orderOut(nil) }
}
