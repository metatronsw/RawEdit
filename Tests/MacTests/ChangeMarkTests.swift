import AppKit
import RawEditSession
import Testing

@testable import RawEditMac

private func isNear(_ date: Date?, _ fromNow: TimeInterval) -> Bool {
	date.map { abs($0.timeIntervalSinceNow - fromNow) < 60 } ?? false
}

@MainActor
@Test func aStarShowsThatSomethingIsNotSaved() throws {
	_ = NSApplication.shared
	let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
	try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
	defer { try? FileManager.default.removeItem(at: folder) }
	let file = folder.appendingPathComponent("star.txt")
	try Data("a\n".utf8).write(to: file)
	try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86400)], ofItemAtPath: file.path)

	let controller = DocumentWindowController(session: try LaunchOptions().makeSession(path: file.path), fontSize: 13)
	defer { controller.window.close() }
	let mark = controller.statusBar.mark
	#expect(mark.isHidden && mark.image != nil && controller.window.title == "star.txt")
	let opened = controller.session.statusInfo()
	#expect(opened.lastModified == nil && isNear(opened.lastSaved, -86400))

	controller.perform(.insert(text: "b"))
	#expect(!mark.isHidden)
	let status = controller.session.statusInfo()
	#expect(status.lastSaved == opened.lastSaved && isNear(status.lastModified, 0))
	let lines = try #require(mark.toolTip).split(separator: "\n")
	#expect(lines.count == 2 && lines[0].hasPrefix("Last saved: 20") && lines[1].hasPrefix("Last modified: 20"))

	// In the title bar it is a plain character.
	let bar = try #require(controller.window.standardWindowButton(.closeButton)?.superview)
	let title = try #require(bar.subviews.compactMap { $0 as? NSTextField }.first)
	#expect(controller.window.title == "* star.txt" && title.stringValue.hasPrefix("* star.txt"))
	#expect(title.toolTip == mark.toolTip)
	_ = snapshot(try #require(bar.superview?.superview), "21-star")

	// Back at what is saved, or saved: no star.
	controller.perform(.undo)
	#expect(mark.isHidden && controller.window.title == "star.txt" && title.toolTip == nil)
	controller.perform(.redo)
	controller.perform(.save)
	#expect(mark.isHidden && controller.window.title == "star.txt" && title.toolTip == nil)
	#expect(isNear(controller.session.statusInfo().lastSaved, 0))

	let new = DocumentWindowController(session: try LaunchOptions().makeSession(path: nil), fontSize: 13)
	defer { new.window.close() }
	new.perform(.insert(text: "b"))
	#expect(new.statusBar.mark.toolTip?.hasPrefix("Last saved: never\nLast modified: ") == true)
}

@MainActor
@Test func iconsOfTheStatusBarShowAndChangeTheState() throws {
	_ = NSApplication.shared
	let controller = DocumentWindowController(session: try LaunchOptions().makeSession(path: nil), fontSize: 13)
	defer { controller.window.close() }
	let bar = controller.statusBar, frame = try #require(controller.window.contentView)
	func icon(_ field: StatusBarView.Field) throws -> HoverButton { try #require(bar.icons[field]) }
	for field in StatusBarView.Field.allCases.dropFirst(4) {
		let button = try icon(field)
		#expect(button.isHidden == (field == .selecting), "\(field)")
		if !button.isHidden { #expect(button.image != nil && button.toolTip?.isEmpty == false, "\(field)") }
	}
	func info() -> Session.StatusInfo { controller.session.statusInfo() }
	_ = snapshot(frame, "22-icons")

	let text = try icon(.mode).toolTip
	try icon(.mode).performClick(nil)
	#expect(try info().mode == .hex && icon(.mode).toolTip != text && icon(.wrap).isHidden)
	try icon(.mode).performClick(nil)
	try icon(.overwrite).performClick(nil)
	#expect(info().mode == .text && info().overwrite)
	let journals = info().isJournaling
	try icon(.journal).performClick(nil)
	#expect(info().isJournaling == !journals)
	controller.perform(.toggleSelecting)
	#expect(try !icon(.selecting).isHidden)
	_ = snapshot(frame, "22-icons-changed")
	try icon(.selecting).performClick(nil)
	#expect(try !info().isSelecting && icon(.selecting).isHidden)

	// The menus: the same choices as in the menu bar, with the present one checked.
	let encodings = controller.menu(for: .encoding), wraps = controller.menu(for: .wrap)
	#expect(encodings.items.filter { controller.validateMenuItem($0) && $0.state == .on }.map(\.title) == [info().encoding.displayName])
	encodings.performActionForItem(at: 2)
	#expect(try info().encoding == .latin2 && icon(.encoding).toolTip?.contains(info().encoding.displayName) == true)
	wraps.performActionForItem(at: wraps.indexOfItem(withTitle: "Off"))
	#expect(info().wrap == .none)

	// No room for all: the window can still be as narrow as before, with the position in view.
	controller.window.setContentSize(NSSize(width: 360, height: 200))
	frame.layoutSubtreeIfNeeded()
	#expect(controller.window.frame.width == 360 && bar.offset.frame.maxX <= bar.bounds.maxX && bar.offset.window != nil)
	_ = snapshot(frame, "22-icons-narrow")
}
