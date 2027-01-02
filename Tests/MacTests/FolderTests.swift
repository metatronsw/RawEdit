import AppKit
import RawEditSession
import RawEditViews
import Testing

@testable import RawEditMac

private func makeFolder(_ names: [String] = []) throws -> URL {
	let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("rawedit-folders-\(UUID().uuidString)")
	for name in [""] + names { try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true) }
	return folder
}

@MainActor
@Test func foldersAreRememberedAndFoundAgain() throws {
	let root = try makeFolder(["a/inner", "ab", "gone"]), file = root.appendingPathComponent("state/folders.json")
	defer { try? FileManager.default.removeItem(at: root) }
	func at(_ name: String) -> URL { root.appendingPathComponent(name, isDirectory: true) }
	func names(_ access: FolderAccess) -> [String] { access.folders.map(\.url.lastPathComponent) }

	let first = FolderAccess(file: file, isScoped: false)
	var changes = 0
	first.onChange = { changes += 1 }
	#expect(first.folders.isEmpty && !first.covers(at("a")))
	try first.add([at("a/inner"), at("gone")])
	#expect(names(first) == ["inner", "gone"] && changes == 1)
	// The outer one takes the place of what is inside of it, and nothing inside of it is added again.
	try first.add([at("a")])
	try first.add([at("a/inner"), at("a")])
	#expect(names(first) == ["a", "gone"] && changes == 2)
	#expect(first.covers(at("a")) && first.covers(at("a/inner/x.txt")) && !first.covers(at("ab")) && !first.covers(root))

	// One is renamed, one deleted before the next run.
	try FileManager.default.moveItem(at: at("a"), to: at("renamed"))
	try FileManager.default.removeItem(at: at("gone"))
	let second = FolderAccess(file: file, isScoped: false)
	#expect(Set(names(second)) == ["renamed", "gone"])
	#expect(second.folders.filter(\.isOpen).map(\.url.lastPathComponent) == ["renamed"])
	#expect(second.covers(at("renamed/inner")) && !second.covers(at("gone")))
	try second.remove(second.folders.filter { !$0.isOpen }.map(\.url))
	#expect(names(FolderAccess(file: file, isScoped: false)) == ["renamed"])

	try Data("no list".utf8).write(to: file)
	#expect(FolderAccess(file: file, isScoped: false).folders.isEmpty)
}

@MainActor
@Test func settingsHaveFoldersOnlyInTheSandbox() throws {
	_ = NSApplication.shared
	let root = try makeFolder(["one", "two"])
	defer { try? FileManager.default.removeItem(at: root) }
	let plain = AppDelegate(settingsPath: settingsPath())
	#expect(plain.settingsWindow.folders == nil && !plain.settingsWindow.pages.contains { $0.title == "Folders" })

	let app = AppDelegate(settingsPath: settingsPath())
	app.folders = FolderAccess(file: root.appendingPathComponent("folders.json"), isScoped: false)
	let settings = app.settingsWindow
	#expect(settings.pages.map(\.title).prefix(2) == ["Files", "Folders"])
	let page = try #require(settings.folders)
	page.add([root.appendingPathComponent("one"), root.appendingPathComponent("two")])
	#expect(page.table.numberOfRows == 2 && !page.removeButton.isEnabled)
	settings.show(page: 1)
	defer { settings.window.close() }
	_ = snapshot(try #require(settings.window.contentView), "settings-folders")
	page.table.selectRowIndexes([0], byExtendingSelection: false)
	#expect(page.removeButton.isEnabled)
	page.remove(nil)
	#expect(page.table.numberOfRows == 1 && app.folders?.folders.map(\.url.lastPathComponent) == ["two"])
}

@MainActor
@Test func aRefusedPageHasABarForAllowingTheFolder() throws {
	_ = NSApplication.shared
	let root = try makeFolder(["site"])
	defer { try? FileManager.default.removeItem(at: root) }
	let file = root.appendingPathComponent("site/a.md")
	try Data("# A\n\n![p](p.png)\n".utf8).write(to: file)
	let controller = DocumentWindowController(session: try LaunchOptions().makeSession(path: file.path), fontSize: 13)
	controller.refresh()
	controller.setPageMode(.both)
	// Without a sandbox nothing ever shows it.
	controller.pageRefused(path: file.path)
	#expect(controller.folderBar.isHidden)

	let access = FolderAccess(file: root.appendingPathComponent("folders.json"), isScoped: false)
	access.onChange = { controller.foldersChanged() }
	controller.folders = access
	controller.pageRefused(path: "/another.md")
	#expect(controller.folderBar.isHidden)
	controller.pageRefused(path: file.path)
	controller.window.layoutIfNeeded()
	#expect(!controller.folderBar.isHidden && controller.folderBar.frame.height == FolderBar.height)
	_ = snapshot(try #require(controller.window.contentView), "folder-bar")
	controller.setPageMode(.source)
	#expect(controller.folderBar.isHidden)
	controller.setPageMode(.page)
	#expect(!controller.folderBar.isHidden)
	try access.add([root.appendingPathComponent("site")])
	#expect(controller.folderBar.isHidden && !controller.isPageRefused)
	controller.pageRefused(path: file.path)
	controller.folderBar.closeButton.performClick(nil)
	controller.window.layoutIfNeeded()
	#expect(controller.folderBar.isHidden && controller.folderBar.frame.height == 0)

	#expect(!FolderAccess.isDenied(file) && !FolderAccess.isDenied(root.appendingPathComponent("missing")))
}
