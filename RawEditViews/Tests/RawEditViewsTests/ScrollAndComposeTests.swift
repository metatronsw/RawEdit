import AppKit
import Testing
import RawEditCore
import RawEditEditor
import RawEditSession
@testable import RawEditViews

/// The events of a trackpad, in points (and whole ones only, as the system makes them here).
private func trackpad(_ y: Int32, _ x: Int32 = 0) -> NSEvent {
	NSEvent(cgEvent: CGEvent(
		scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0)!)!
}
private let nowhere = NSRange(location: NSNotFound, length: 0)

/// The pixels of a picture, row by row.
@MainActor
private func rows(_ painter: GridPainter, _ frame: Frame, scale: CGFloat, height: Int) -> [[UInt32]] {
	let width = 300
	let context = CGContext(
		data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
		space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
	context.translateBy(x: 0, y: CGFloat(height))
	context.scaleBy(x: scale, y: -scale)
	painter.draw(
		frame, in: context, dirty: CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale),
		palette: EditorPalette(paper: CGColor(gray: 1, alpha: 1), ink: CGColor(gray: 0, alpha: 1)),
		state: .init(isCursorVisible: false))
	let pixels = UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt32.self), count: width * height)
	return (0..<height).map { Array(pixels[$0 * width..<($0 + 1) * width]) }
}

@Suite(.serialized) @MainActor
struct ScrollAndComposeTests {
	/// A picture scrolled by a part of a row is the same picture, so many pixels higher.
	@Test(arguments: [1, 2, 3] as [CGFloat])
	func scrollingMovesThePictureByWholePixels(_ scale: CGFloat) throws {
		let text = (1...40).map { "line \($0) gjpqÁŰ [\($0 * 7)]" }.joined(separator: "\n")
		let editor = Editor(document: Document(bytes: Array(text.utf8)), columns: 30, rows: 10)
		let painter = GridPainter(font: NSFont(name: "Menlo", size: 13)!)
		try editor.scroll(rows: 5)
		let height = Int(painter.cellSize.height * scale) * 10
		let rest = rows(painter, try editor.render(extraRows: 2), scale: scale, height: height)
		for part in [0.1, 0.5, 0.77] {
			try editor.scroll(byRows: part)
			let moved = rows(painter, try editor.render(extraRows: 2), scale: scale, height: height)
			let pixels = Int((CGFloat(part) * painter.cellSize.height * scale).rounded())
			#expect(pixels > 0 && moved[0..<height - pixels].elementsEqual(rest[pixels...]))
			// Nothing is missing at the bottom.
			#expect(moved[(height - Int(scale * painter.cellSize.height))...].contains { $0.contains { $0 & 0xFF < 0x40 } })
			try editor.scroll(toOffset: 0)
			try editor.scroll(rows: 5)
		}
	}

	@Test func aTrackpadScrollsByPoints() throws {
		let (panel, recorder) = makePanel((1...500).map { "line \($0)\n" }.joined())
		defer { panel.stop() }
		let grid = panel.gridView
		let cell = panel.renderer.cellSize.height
		let event = trackpad(-5)
		try #require(event.hasPreciseScrollingDeltas)
		let step = -event.scrollingDeltaY
		try #require(step > 0)
		let before = recorder.scrolls
		grid.scrollWheel(with: event)
		#expect(abs(panel.session.editor.topShift - step / cell) < 1e-6)
		#expect(recorder.scrolls == before + 1)
		let line = try #require(panel.topLinePosition)
		#expect(line > 1 && line < 2)
		for _ in 0..<9 { grid.scrollWheel(with: event) }
		let place = Double(panel.topLine! - 1) + panel.session.editor.topShift
		#expect(abs(place - step * 10 / cell) < 1e-6)
		// A click lands on the line that is there.
		let window = NSWindow(contentRect: panel.frame, styleMask: [.titled], backing: .buffered, defer: true)
		window.contentView = panel
		panel.layoutSubtreeIfNeeded()
		panel.refresh()
		let y = cell * 2.9
		let row = Int(y / cell + panel.session.editor.topShift)
		let point = grid.convert(NSPoint(x: 200, y: y), to: nil)
		grid.mouseDown(with: NSEvent.mouseEvent(
			with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
			context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
		#expect(try panel.session.editor.status().line == panel.topLine! + row)
	}

	/// The row at the bottom that has only a part of its room is there.
	@Test func theRestOfTheRoomIsUsed() {
		let (panel, _) = makePanel((1...500).map { "line \($0)\n" }.joined())
		defer { panel.stop() }
		let cell = panel.renderer.cellSize.height
		panel.margins = GridMargins()
		panel.frame.size.height = (cell * 8.6).rounded()
		panel.layoutSubtreeIfNeeded()
		panel.refresh()
		#expect(panel.gridSize.rows == 8 && panel.rowRoom > 8.4)
		let image = picture(panel.gridView)
		let scale = CGFloat(image.pixelsHigh) / panel.gridView.bounds.height
		var inked = false
		for y in Int(cell * 8 * scale)..<image.pixelsHigh {
			for x in 0..<image.pixelsWide / 4 {
				guard let c = image.colorAt(x: x, y: y), let paper = image.colorAt(x: image.pixelsWide - 1, y: y) else { continue }
				if abs(c.redComponent - paper.redComponent) > 0.2 { inked = true }
			}
		}
		#expect(inked)
	}

	@Test func deadKeysShowWhatTheyWait() {
		let (panel, _) = makePanel("abc")
		defer { panel.stop() }
		let grid = panel.gridView
		panel.perform(.move(.documentEnd))
		grid.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
		#expect(grid.hasMarkedText() && grid.markedRange() == NSRange(location: 0, length: 1))
		#expect(grid.selectedRange() == NSRange(location: 1, length: 0))
		#expect(panel.session.editor.composed != nil && content(panel) == "abc")
		grid.insertText("é", replacementRange: nowhere)
		#expect(!grid.hasMarkedText() && panel.session.editor.composed == nil && content(panel) == "abcé")
		// Given up: nothing is left of it.
		grid.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
		grid.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: nowhere)
		#expect(!grid.hasMarkedText() && panel.session.editor.composed == nil && content(panel) == "abcé")
		// One undo step takes the letter back.
		panel.perform(.undo)
		#expect(content(panel) == "abc")
	}

	@Test func otherCommandsFinishTheText() {
		let (panel, _) = makePanel("abc")
		defer { panel.stop() }
		let grid = panel.gridView
		func compose() { grid.setMarkedText("日本", selectedRange: NSRange(location: 0, length: 2), replacementRange: nowhere) }
		compose()
		panel.perform(.scrollRows(1))
		#expect(grid.hasMarkedText())
		panel.perform(.move(.documentEnd))
		#expect(!grid.hasMarkedText() && content(panel) == "日本abc")
		compose()
		grid.unmarkText()
		#expect(content(panel) == "日本abc日本" && panel.session.editor.composed == nil)
		// Where nothing can be typed, nothing is shown.
		panel.session.isReadOnly = true
		panel.refresh()
		compose()
		#expect(!grid.hasMarkedText() && panel.session.editor.composed == nil)
	}

	@Test func theCandidatesAreAtTheText() {
		let (panel, _) = makePanel("one\ntwo three")
		defer { panel.stop() }
		let window = NSWindow(contentRect: panel.frame, styleMask: [.titled], backing: .buffered, defer: true)
		window.contentView = panel
		panel.layoutSubtreeIfNeeded()
		panel.refresh()
		panel.perform(.move(.documentEnd))
		let grid = panel.gridView
		let cell = panel.renderer.cellSize
		func place() -> NSRect {
			grid.convert(window.convertFromScreen(grid.firstRect(forCharacterRange: nowhere, actualRange: nil)), from: nil)
		}
		let cursor = place()
		#expect(abs(cursor.minY - cell.height) < 1.01 && cursor.minX > cell.width * 9)
		grid.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: nowhere)
		#expect(abs(place().minX - cursor.minX) < 1.01)
	}
}
