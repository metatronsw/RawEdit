import AppKit
import RawEditSession
import Testing

@testable import RawEditMac

@MainActor
private func makeController(_ name: String, _ text: String) throws -> (DocumentWindowController, URL) {
	_ = NSApplication.shared
	let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-notice-\(UUID().uuidString)")
	try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
	let file = folder.appendingPathComponent(name)
	try Data(text.utf8).write(to: file)
	let controller = DocumentWindowController(session: try LaunchOptions().makeSession(path: file.path), fontSize: 13)
	controller.refresh()
	return (controller, folder)
}

@MainActor
@Test func problemsAreInTheMiddleOfTheStatusBar() throws {
	let (controller, folder) = try makeController("a.txt", "one\ntwo\n")
	defer { controller.window.close(); try? FileManager.default.removeItem(at: folder) }
	let notice = controller.statusBar.notice
	#expect(notice.text == "debug" && notice.kind == .build)
	controller.session.report(problem: "It went wrong")
	controller.refresh()
	#expect(notice.text == "It went wrong" && notice.kind == .problem && !notice.isHidden)
	// A newer one takes its place; news is not one.
	_ = controller.session.perform(.undo)
	controller.refresh()
	#expect(!controller.session.isProblem && notice.text == "debug")
	controller.statusBar.warning = ("Careful", "why")
	#expect(notice.text == "Careful" && notice.kind == .warning && notice.toolTip == "why")
	controller.session.report(problem: String(repeating: "A very long problem. ", count: 30))
	controller.refresh()
	#expect(notice.kind == .problem)
	let bar = controller.statusBar
	bar.layoutSubtreeIfNeeded()
	#expect(notice.frame.minX > 0 && notice.frame.maxX <= bar.convert(bar.line.bounds, from: bar.line).minX)
	_ = snapshot(try #require(controller.window.contentView), "30-problem")
}

@MainActor
@Test func theButtonAtTheTopOpensThePage() async throws {
	let (plain, one) = try makeController("a.txt", "text")
	let (page, two) = try makeController("a.html", "<h1>Title</h1><p id=by>none</p><script>document.getElementById('by').textContent = 'ran'</script>")
	defer { for each in [plain, page] { each.window.close() }; for each in [one, two] { try? FileManager.default.removeItem(at: each) } }
	func item(_ controller: DocumentWindowController) throws -> NSToolbarItem {
		try #require(controller.window.toolbar?.items.first { $0.itemIdentifier == DocumentWindowController.pageItem })
	}
	let plainItem = try item(plain), pageItem = try item(page)
	#expect(plain.window.toolbarStyle == .unifiedCompact && page.window.toolbar?.items.last === pageItem)
	#expect(!plain.validateToolbarItem(plainItem) && page.validateToolbarItem(pageItem))
	plain.togglePage(nil)
	#expect(plain.split.mode == .source)

	var chosen: [String] = []
	page.onPageMode = { chosen.append("\($0) \($1)") }
	#expect(page.statusBar.warning == nil)
	page.togglePage(nil)
	#expect(page.split.mode == .both)
	for _ in 0..<500 where page.statusBar.warning == nil { try await pause(20) }
	#expect(page.statusBar.notice.kind == .warning && page.statusBar.notice.text.contains("JavaScript"))
	_ = snapshot(try #require(page.window.standardWindowButton(.closeButton)?.superview?.superview?.superview), "31-toolbar")
	page.toggleScripts(nil)
	#expect(page.statusBar.warning == nil)
	page.toggleScripts(nil)
	#expect(page.statusBar.warning != nil)
	page.togglePage(nil)
	#expect(page.split.mode == .source && page.statusBar.warning == nil && chosen == ["html both", "html source"])
}
