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
	let marks = [controller.titleMark.mark, controller.statusBar.mark]
	#expect(marks.allSatisfy { $0.isHidden && $0.image != nil && $0.superview != nil })
	let opened = controller.session.statusInfo()
	#expect(opened.lastModified == nil && isNear(opened.lastSaved, -86400))

	controller.perform(.insert(text: "b"))
	#expect(marks.allSatisfy { !$0.isHidden })
	let status = controller.session.statusInfo()
	#expect(status.lastSaved == opened.lastSaved && isNear(status.lastModified, 0))
	let lines = try #require(marks[0].toolTip).split(separator: "\n")
	#expect(lines.count == 2 && lines[0].hasPrefix("Last saved: 20") && lines[1].hasPrefix("Last modified: 20"))
	#expect(marks[1].toolTip == marks[0].toolTip)

	// Before the name, and clear of the buttons, also where the title fills the bar.
	let bar = try #require(marks[0].superview), frame = try #require(bar.superview?.superview)
	for width in [900, 360] as [CGFloat] {
		controller.window.setContentSize(NSSize(width: width, height: 300))
		frame.layoutSubtreeIfNeeded()
		let title = try #require(bar.subviews.compactMap { $0 as? NSTextField }.first)
		#expect(marks[0].frame.maxX <= title.frame.minX, "\(marks[0].frame) \(title.frame)")
		#expect(marks[0].frame.minX >= controller.window.standardWindowButton(.zoomButton)!.frame.maxX)
		_ = snapshot(frame, "21-star-\(Int(width))")
	}

	// Back at what is saved, or saved: no star.
	controller.perform(.undo)
	#expect(marks.allSatisfy { $0.isHidden })
	controller.perform(.redo)
	controller.perform(.save)
	#expect(marks.allSatisfy { $0.isHidden })
	#expect(isNear(controller.session.statusInfo().lastSaved, 0))

	let new = DocumentWindowController(session: try LaunchOptions().makeSession(path: nil), fontSize: 13)
	defer { new.window.close() }
	new.perform(.insert(text: "b"))
	#expect(new.statusBar.mark.toolTip?.hasPrefix("Last saved: never\nLast modified: ") == true)
}
