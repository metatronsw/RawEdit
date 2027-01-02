import AppKit
import Testing
import RawEditCore
import RawEditEditor
import RawEditSession
@testable import RawEditViews

/// Files over a view, as the system tells of them.
@MainActor
final class Drag: NSObject, NSDraggingInfo {
	var draggingLocation = NSPoint.zero
	let draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("rawedit-drop-\(UUID().uuidString)"))
	init(_ paths: [String]) {
		draggingPasteboard.clearContents()
		draggingPasteboard.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
	}
	var draggingDestinationWindow: NSWindow? { nil }
	var draggingSourceOperationMask: NSDragOperation { .copy }
	var draggedImageLocation: NSPoint { draggingLocation }
	nonisolated var draggedImage: NSImage? { nil }
	var draggingSource: Any? { nil }
	var draggingSequenceNumber: Int { 1 }
	var draggingFormation = NSDraggingFormation.default
	var animatesToDestination = false
	var numberOfValidItemsForDrop = 1
	var springLoadingHighlight: NSSpringLoadingHighlight { .none }
	func slideDraggedImage(to screenPoint: NSPoint) {}
	func enumerateDraggingItems(
		options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
		searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
	func resetSpringLoading() {}
}

@MainActor
private final class Inserter: EditorPanelDelegate {
	var places: [Int?] = []
	func editorPanel(_ panel: EditorPanel, droppedFiles paths: [String], at offset: Int?) {
		places.append(offset)
		_ = try? panel.controller.insertFiles(paths, at: offset)
	}
}

@Suite(.serialized) @MainActor
struct DropTests {
	private func file(_ bytes: [UInt8]) throws -> String {
		let path = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-drop-\(UUID().uuidString).txt").path
		try Data(bytes).write(to: URL(fileURLWithPath: path))
		return path
	}

	private func move(_ drag: Drag, to column: Int, _ row: Int, in panel: EditorPanel) {
		let grid = panel.gridView, cell = grid.renderer.cellSize
		let gutter = panel.session.editor.mode == .text ? panel.session.editor.gutterWidth : 0
		drag.draggingLocation = grid.convert(
			NSPoint(x: (CGFloat(column + gutter) + 0.5) * cell.width, y: (CGFloat(row) + 0.5) * cell.height), to: nil)
	}

	@Test func aProgramThatSaysNoPlaceGetsTheFiles() throws {
		let (panel, recorder) = makePanel("one\n")
		defer { panel.stop() }
		let drag = Drag(["/a", "/b"])
		move(drag, to: 1, 0, in: panel)
		#expect(panel.gridView.draggingEntered(drag) == .copy && panel.gridView.dropMark.superview == nil)
		#expect(panel.gridView.performDragOperation(drag) && recorder.dropped == ["/a", "/b"])
		#expect(content(panel) == "one\n")
	}

	@Test func aDroppedFileGoesToTheCursorOrTheMouse() throws {
		let (panel, _) = makePanel("first\nsecond\nthird\n"), inserter = Inserter()
		defer { panel.stop() }
		panel.delegate = inserter
		panel.dropPlace = .cursor
		let grid = panel.gridView, editor = panel.session.editor, path = try file(Array("X\nY".utf8))
		defer { try? FileManager.default.removeItem(atPath: path) }
		var keys: NSEvent.ModifierFlags = []
		grid.dragKeys = { keys }
		try editor.goTo(offset: 2)
		panel.refresh()
		let drag = Drag([path]), cell = grid.renderer.cellSize
		func markCell() -> [Int] {
			[Int((grid.dropMark.frame.minX + 1) / cell.width + 0.01) - editor.gutterWidth, Int(grid.dropMark.frame.minY / cell.height + 0.01)]
		}

		// The mark follows the keys; the cursor stays where it is.
		move(drag, to: 3, 1, in: panel)
		#expect(grid.draggingEntered(drag) == .copy && !grid.dropMark.isHidden && markCell() == [2, 0])
		keys = .option
		#expect(grid.draggingUpdated(drag) == .copy && markCell() == [3, 1])
		move(drag, to: 50, 2, in: panel)
		#expect(grid.draggingUpdated(drag) == .copy && markCell() == [5, 2], "the end of the line")
		#expect(editor.cursor == 2 && content(panel) == "first\nsecond\nthird\n")
		grid.draggingExited(drag)
		#expect(grid.dropMark.isHidden)

		move(drag, to: 3, 1, in: panel)
		#expect(grid.performDragOperation(drag) && content(panel) == "first\nsecX\nYond\nthird\n" && editor.cursor == 12)
		panel.perform(.undo)
		#expect(content(panel) == "first\nsecond\nthird\n")
		keys = []
		// What is selected is replaced at the cursor, and only there.
		try editor.select(0..<5)
		#expect(grid.performDragOperation(drag) && content(panel) == "X\nY\nsecond\nthird\n")
		panel.perform(.undo)
		panel.dropPlace = .mouse
		try editor.select(0..<5)
		#expect(grid.performDragOperation(drag) && content(panel) == "first\nsecX\nYond\nthird\n")
		#expect(inserter.places == [9, nil, 9])

		panel.session.isReadOnly = true
		#expect(grid.draggingUpdated(drag) == [] && !grid.performDragOperation(drag) && inserter.places.count == 3)
	}

	@Test func theTextGoesOnAtTheEdge() throws {
		let (panel, _) = makePanel((1...200).map { "line \($0)\n" }.joined())
		defer { panel.stop() }
		panel.dropPlace = .mouse
		panel.gridView.dragKeys = { [] }
		let drag = Drag(["/a"])
		move(drag, to: 2, panel.gridSize.rows - 1, in: panel)
		drag.draggingLocation.y = panel.gridView.convert(NSPoint(x: 0, y: panel.gridView.bounds.height - 2), to: nil).y
		_ = panel.gridView.draggingEntered(drag)
		#expect(panel.topLine == 2 && panel.session.editor.cursor == 0)
	}

	/// What the mark shows is where a click goes, in every kind of view.
	@Test func thePlaceIsThatOfAClick() throws {
		let text = (0..<60).map { "\tárvíz \($0) 日本 " + String(repeating: "word ", count: $0 % 7 * 9) + "\n" }.joined()
		for (wrap, hex) in [(WrapMode.word, false), (.none, false), (.word, true)] {
			let (panel, _) = makePanel(text)
			defer { panel.stop() }
			let editor = panel.session.editor
			editor.wrap = wrap
			if hex { panel.perform(.toggleHex) }
			try editor.scroll(rows: 9)
			if wrap == .none { editor.scroll(columns: 4) }
			panel.refresh()
			for row in stride(from: 0, to: panel.gridSize.rows, by: 3) {
				for column in stride(from: 0, to: panel.gridSize.columns, by: 5) {
					let place = try editor.place(atColumn: column, row: row)
					try editor.click(column: column, row: row)
					guard let cursor = try editor.render().cursor else {
						// The end of a short line, past the left edge.
						#expect(wrap == .none && place.offset == editor.cursor && place.column == editor.gutterWidth && place.row == row)
						continue
					}
					#expect(place.offset == editor.cursor && place.column == cursor.column && place.row == cursor.row, "\(wrap) \(hex) \(column) \(row)")
				}
			}
		}
	}

	@Test func theContentFitsTheDocument() throws {
		let (panel, _) = makePanel("")
		defer { panel.stop() }
		let paths = [try file([0xEF, 0xBB, 0xBF] + Array("ő1".utf8)), try file(Array("日".utf8)), try file([0xF5, 0x0A])]
		defer { for path in paths { try? FileManager.default.removeItem(atPath: path) } }
		let session = panel.session
		#expect(try Session.size(ofFiles: paths) == 11)
		#expect(throws: (any Error).self) { try Session.size(ofFiles: [NSTemporaryDirectory()]) }
		#expect(try session.content(ofFiles: paths).bytes == Array("ő1日".utf8) + [0xF5, 0x0A])
		panel.perform(.setEncoding(.latin2))
		let converted = try session.content(ofFiles: paths)
		#expect(converted.bytes == [0xF5, 0x31, 0x3F, 0xF5, 0x0A] && converted.lost == 1)
		panel.perform(.toggleHex)
		#expect(try session.content(ofFiles: paths).bytes.count == 11)
	}
}
