import AppKit
import Testing
import RawEditCore
import RawEditEditor
import RawEditHighlight
import RawEditSession
@testable import RawEditViews

/// The width that ThinkNodes gives its cells on every client.
private let exact = CellShape(width: 1266.0 / 2048)

private let sample = """
// Árvíztűrő tükörfúrógép: ÁRVÍZTŰRŐ TÜKÖRFÚRÓGÉP
func greet(_ name: String) -> String {
	let text = "Hello, \\(name)!" // 0x1F
	return text + "日本語 テスト" + "e\u{301}a\u{308}ű"
}
emoji ✅ ⭐ 🟢 🌶 👩‍👩‍👧 ❤️ ❤ gÅjpqy|ÂÇ_{}[] Ő̋ Ű̋ ẤỆ ▓█░─┼

""" + (0..<6).map { "\tlet value\($0) = [\($0), \($0 * 7919)] // words that make the line longer than the grid\n" }.joined()

@MainActor
private func makeEditor(_ text: String = sample, columns: Int = 60, rows: Int = 18) -> Editor {
	let editor = Editor(document: Document(bytes: Array(text.utf8)), columns: columns, rows: rows)
	editor.fixedLanguage = .swift
	editor.showLineNumbers = false
	editor.showEndMarks = false
	return editor
}

private func makePalette(clear: Bool) -> EditorPalette {
	var palette = EditorPalette(
		paper: CGColor(gray: 1, alpha: clear ? 0 : 1), ink: CGColor(srgbRed: 0.1, green: 0.1, blue: 0.15, alpha: 1))
	palette[.keyword] = CGColor(srgbRed: 0.8, green: 0.2, blue: 0.4, alpha: 1)
	palette[.comment] = CGColor(gray: 0.4, alpha: 0.8)
	return palette
}

/// A picture that is not ours, zoomed and moved as a canvas would do it.
private final class Canvas {
	let context: CGContext
	init(_ width: Int, _ height: Int, zoom: CGFloat = 1, shift: CGPoint = .zero) {
		context = CGContext(
			data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
			space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
		context.translateBy(x: shift.x, y: CGFloat(height) - shift.y)
		context.scaleBy(x: zoom, y: -zoom)
	}
	var pixels: UnsafeBufferPointer<UInt32> {
		UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt32.self), count: context.width * context.height)
	}
	func differences(from other: Canvas) -> Int { zip(pixels, other.pixels).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) } }
	/// Without the last digits: where a round end is half on a pixel, they are not always the same.
	func visibleDifferences(from other: Canvas) -> Int {
		zip(pixels, other.pixels).reduce(0) { sum, pair in
			sum + ([0, 8, 16, 24].contains { abs(Int(pair.0 >> $0 & 0xFF) - Int(pair.1 >> $0 & 0xFF)) > 2 } ? 1 : 0)
		}
	}
	var inked: Int { pixels.reduce(0) { $0 + ($1 >> 24 > 0x80 && $1 & 0xFF < 0x80 ? 1 : 0) } }
}

/// A box on a canvas, as another program would write it: no view anywhere.
@MainActor
private final class CanvasBox: EditorSurface, EditorControllerDelegate {
	let painter = GridPainter(font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
	var box: GridBox
	var isActive = false, isCursorVisible = true
	var frame: Frame?, scroll: EditorController.Scroll?
	var clipboard: (text: String?, raw: [UInt8]?)
	var told: [String] = []

	init(size: CGSize) {
		painter.cellShape = CellShape(width: 1266.0 / 2048, height: 18)
		box = painter.box(size: size, margins: GridMargins(top: 8, left: 10, bottom: 8, right: 20))
	}
	var gridSize: (columns: Int, rows: Int) { (box.columns, box.rows) }
	func show(_ frame: Frame, cursor: CursorShape, isActive: Bool) { self.frame = frame }
	func show(scroll: EditorController.Scroll?) { self.scroll = scroll }
	func copy(text: String, raw: [UInt8]?) { clipboard = (text, raw) }
	func pasteboard() -> (text: String?, raw: [UInt8]?) { clipboard }

	func editorController(_ controller: EditorController, didRefresh status: Session.StatusInfo, text: String) { told.append("drawn") }
	func editorController(_ controller: EditorController, interactionChanged interaction: Session.Interaction) {
		told.append(interaction.id == nil ? "answered" : "asked")
	}
	func editorControllerDidEdit(_ controller: EditorController) { told.append("edited") }
	func editorControllerDidScroll(_ controller: EditorController) { told.append("scrolled") }
}

@Suite(.serialized) @MainActor
struct BoxTests {
	@Test func boxesCountTheirCells() {
		let cell = CGSize(width: 13 * 1266.0 / 2048, height: 18)
		let margins = GridMargins(top: 8, left: 10, bottom: 8, right: 20)
		// Made for exactly so many, at any count.
		for count in 1...400 {
			let size = CGSize(width: 30 + CGFloat(count) * cell.width, height: 16 + CGFloat(count) * cell.height)
			let box = GridBox(size: size, margins: margins, cellSize: cell)
			#expect(box.columns == count && box.rows == count)
			let short = GridBox(size: CGSize(width: size.width - 0.01, height: size.height - 0.01), margins: margins, cellSize: cell)
			#expect(short.columns == max(count - 1, 1) && short.rows == max(count - 1, 1))
		}
		let box = GridBox(size: CGSize(width: 300, height: 200), margins: margins, cellSize: cell)
		for (column, row) in [(0, 0), (7, 3), (20, 9)] {
			let rect = box.rect(column: column, row: row)
			let found = box.cell(at: CGPoint(x: rect.midX, y: rect.midY))
			#expect(found.column == column && found.row == row)
		}
		#expect(box.cell(at: CGPoint(x: 3, y: 3)) == (-1, -1))
		#expect(GridBox(size: .zero, margins: margins, cellSize: cell).columns == 1)
	}

	@Test func cellsAreAsWideAsTheyAreTold() {
		for name in ["Menlo", "Monaco", "Courier New"] {
			for size in [9, 11.3, 13, 40] as [CGFloat] {
				let painter = GridPainter(font: NSFont(name: name, size: size)!)
				let own = painter.cellSize
				#expect((own.width * 2).rounded() == own.width * 2)
				painter.cellShape = exact
				#expect(abs(painter.cellSize.width - size * 1266 / 2048) < 1e-9 && painter.cellSize.height == own.height)
				painter.cellShape = CellShape(height: 50, baseline: 30)
				#expect(painter.cellSize == CGSize(width: own.width, height: 50))
				painter.cellShape = CellShape()
				#expect(painter.cellSize == own)
			}
		}
	}

	/// At rest and after editing; drawn at once and in parts; zoomed and moved; with and
	/// without paper: always the same pixels.
	@Test func partsDrawnAnewLeaveNoTrace() throws {
		let editor = makeEditor()
		let rest = try editor.render()
		try editor.select(20..<330)
		let selected = try editor.render()
		var hidden = GridPainter.State()
		hidden.isCursorVisible = false
		for (fontSize, shape) in [(13, CellShape()), (13, exact), (11.3, CellShape(width: 1266.0 / 2048, height: 15))] as [(CGFloat, CellShape)] {
			let painter = GridPainter(font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular))
			painter.cellShape = shape
			let cell = painter.cellSize
			let all = CGRect(x: 0, y: 0, width: cell.width * CGFloat(rest.columns), height: cell.height * CGFloat(rest.rows))
			for clear in [false, true] {
				let palette = makePalette(clear: clear)
				for (zoom, shift) in [(1, .zero), (1.25, CGPoint(x: 10.3, y: 7.7)), (2, CGPoint(x: 0.5, y: 0.25)), (3, CGPoint(x: 3.1, y: 2.9))] as [(CGFloat, CGPoint)] {
					let width = Int(all.width * zoom) + 20, height = Int(all.height * zoom) + 20
					func canvas() -> Canvas { Canvas(width, height, zoom: zoom, shift: shift) }
					let whole = canvas()
					painter.draw(rest, in: whole.context, dirty: all, palette: palette, state: hidden)
					#expect(whole.inked > 1000)
					let parts = canvas()
					painter.draw(selected, in: parts.context, dirty: all, palette: palette, clears: true)
					#expect(parts.differences(from: whole) > 1000)
					for row in 0..<rest.rows {
						let line = CGRect(x: 0, y: CGFloat(row) * cell.height, width: all.width, height: cell.height)
						painter.draw(rest, in: parts.context, dirty: line, palette: palette, state: hidden, clears: true)
					}
					#expect(parts.differences(from: whole) == 0, "\(fontSize) \(zoom) \(clear)")
					// Areas that have nothing to do with the cells.
					for area in [CGRect(x: 33.3, y: 21.7, width: 71.9, height: 40.2), CGRect(x: 5, y: 60, width: 200, height: 3)] {
						painter.draw(rest, in: parts.context, dirty: area, palette: palette, state: hidden, clears: true)
					}
					#expect(parts.differences(from: whole) == 0, "\(fontSize) \(zoom) \(clear)")
				}
			}
		}
	}

	/// The blocks, the line of the cursor and the same words: drawn in parts they are what they are at once too.
	@Test func whatHelpsWithCodeLeavesNoTrace() throws {
		let code = (0..<4).map { "func name\($0)(\n\ta: Int\n) {\n\tif name {\n\t\tcall(name) // and words that make this line longer than the grid\n\t} else {\n\t\tname()\n\t}\n}\n" }.joined()
		let text = "struct A {\n" + code.split(separator: "\n").map { "\t\($0)\n" }.joined() + "}\n"
		let editor = makeEditor(text, rows: 20)
		let plain = try editor.render()
		editor.foldingStyle = .ribbon
		editor.marksCursorLine = true
		editor.marksWords = true
		editor.pinnedLines = 3
		try editor.goTo(offset: text.utf8.distance(from: text.startIndex, to: text.range(of: "name {")!.lowerBound))
		_ = try editor.markWord()
		let top = try editor.render()
		_ = try editor.toggleFold(at: text.utf8.distance(from: text.startIndex, to: text.range(of: "func name2")!.lowerBound))
		try editor.goTo(offset: text.utf8.distance(from: text.startIndex, to: text.range(of: "call(name)", options: .backwards)!.lowerBound) + 6)
		_ = try editor.markWord()
		_ = try editor.scroll(toLine: 12)
		let scrolled = try editor.render()
		try #require(top.blocks.count > 5 && top.words.count > 3 && top.cursorLine != nil && !scrolled.pinned.isEmpty && scrolled.blocks.contains { $0.isFolded })
		let painter = GridPainter(font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)), cell = painter.cellSize
		let all = CGRect(x: 0, y: 0, width: cell.width * CGFloat(top.columns), height: cell.height * CGFloat(top.rows))
		for frame in [top, scrolled] {
			for hovered in [nil, frame.blocks[1].start] {
				var state = GridPainter.State()
				state.hoveredBlock = hovered
				for (zoom, shift) in [(1, .zero), (1.25, CGPoint(x: 10.3, y: 7.7)), (2, CGPoint(x: 0.5, y: 0.25))] as [(CGFloat, CGPoint)] {
					let width = Int(all.width * zoom) + 20, height = Int(all.height * zoom) + 20
					let palette = makePalette(clear: false)
					let whole = Canvas(width, height, zoom: zoom, shift: shift), parts = Canvas(width, height, zoom: zoom, shift: shift)
					painter.draw(frame, in: whole.context, dirty: all, palette: palette, state: state)
					painter.draw(plain, in: parts.context, dirty: all, palette: palette, clears: true)
					#expect(parts.differences(from: whole) > 1000)
					for row in 0..<frame.rows {
						let line = CGRect(x: 0, y: CGFloat(row) * cell.height, width: all.width, height: cell.height)
						painter.draw(frame, in: parts.context, dirty: line, palette: palette, state: state, clears: true)
					}
					#expect(parts.visibleDifferences(from: whole) == 0, "\(zoom), hovered \(hovered ?? -1)")
					painter.draw(frame, in: parts.context, dirty: CGRect(x: 3.3, y: 21.7, width: 71.9, height: 40.2), palette: palette, state: state, clears: true)
					#expect(parts.visibleDifferences(from: whole) == 0, "\(zoom), hovered \(hovered ?? -1)")
				}
			}
		}
	}

	/// A kind of word in letters of its own: other pixels in the same cells.
	@Test func kindsOfWordsHaveLettersOfTheirOwn() throws {
		let frame = try makeEditor().render(), main = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), painter = GridPainter(font: main)
		let cell = painter.cellSize, all = CGRect(x: 0, y: 0, width: cell.width * CGFloat(frame.columns), height: cell.height * CGFloat(frame.rows))
		func drawn() -> Canvas {
			let canvas = Canvas(Int(all.width), Int(all.height))
			painter.draw(frame, in: canvas.context, dirty: all, palette: makePalette(clear: false))
			return canvas
		}
		let plain = drawn()
		for font in [LetterFont(family: nil, face: "Bold"), LetterFont(family: "Courier New", face: "Bold Italic"), LetterFont(family: "Menlo", face: nil)] {
			painter.tokenFonts = [.comment: font.font(main: main)]
			#expect(painter.cellSize == cell && drawn().differences(from: plain) > 100, "\(font)")
		}
		painter.tokenFonts = [.comment: LetterFont(family: "No Such Font", face: "Heavy").font(main: main)]
		#expect(painter.cellSize == cell)
		painter.tokenFonts = [:]
		#expect(drawn().differences(from: plain) == 0)
	}

	@Test func aWordLightsUpWhenTheCursorRests() async throws {
		let document = Document(bytes: Array("name b name\n".utf8)), editor = Editor(document: document)
		let surface = CanvasBox(size: CGSize(width: 400, height: 300))
		let controller = EditorController(session: Session(document: document, editor: editor))
		controller.start(on: surface)
		defer { controller.stop() }
		controller.wordDelay = 0.2
		controller.refresh()
		try await Task.sleep(for: .milliseconds(400))
		#expect(surface.frame?.words.isEmpty == true, "off unless it is asked for")
		editor.marksWords = true
		controller.refresh()
		#expect(surface.frame?.words.isEmpty == true)
		for _ in 0..<40 where surface.frame?.words.isEmpty == true { try await Task.sleep(for: .milliseconds(50)) }
		#expect(surface.frame?.words.count == 2)
		controller.perform(.move(.right))
		#expect(surface.frame?.words.count == 2, "still at the same word")
		controller.perform(.insert(text: "s"))
		#expect(surface.frame?.words.isEmpty == true)
	}

	/// RAWEDIT_DRAW_BENCH=1: how long a whole view takes to draw, with and without what helps with code.
	@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_DRAW_BENCH"] != nil))
	func measureDrawing() throws {
		let part = "class A {\n" + (0..<20).map { "\tfunc f\($0)() {\n\t\tif name {\n" + String(repeating: "\t\t\tcall(name, 1) // \($0)\n", count: 8) + "\t\t}\n\t}\n" }.joined() + "}\n"
		let main = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), painter = GridPainter(font: main), cell = painter.cellSize
		let own: [TokenClass: CTFont] = [.comment: LetterFont(family: "Menlo", face: "Italic").font(main: main), .keyword: LetterFont(family: nil, face: "Bold").font(main: main)]
		let all = CGRect(x: 0, y: 0, width: cell.width * 160, height: cell.height * 50)
		let canvas = Canvas(Int(all.width * 2), Int(all.height * 2), zoom: 2), palette = makePalette(clear: false)
		var editors: [(String, Editor)] = []
		let kinds: [(String, (Editor) -> Void)] = [
			("off", { _ in }), ("triangles", { $0.foldingStyle = .triangle }), ("ribbon", { $0.foldingStyle = .ribbon }),
			("cursor's line", { $0.marksCursorLine = true }), ("same words", { $0.marksWords = true }),
			("all", { $0.foldingStyle = .ribbon; $0.marksCursorLine = true; $0.marksWords = true; $0.pinnedLines = 5 }),
		]
		for (name, change) in kinds {
			let editor = makeEditor(part, columns: 160, rows: 50)
			change(editor)
			try editor.goTo(offset: part.utf8.distance(from: part.startIndex, to: part.range(of: "name")!.lowerBound))
			if editor.marksWords { _ = try editor.markWord() }
			editors.append((name, editor))
		}
		editors.append(("letters of their own", editors[0].1))
		var times = [[Double]](repeating: [], count: editors.count)
		for _ in 0..<40 {
			for (index, entry) in editors.enumerated() {
				painter.tokenFonts = index == editors.count - 1 ? own : [:]
				let frame = try entry.1.render(), start = DispatchTime.now().uptimeNanoseconds
				painter.draw(frame, in: canvas.context, dirty: all, palette: palette)
				times[index].append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
			}
		}
		for (index, entry) in editors.enumerated() { print(String(format: "draw, %@: %.2f ms", entry.0, times[index].sorted()[20])) }
	}

	/// RAWEDIT_SCROLL_BENCH=10 (megabytes, in a release build): every way to scroll, over several kinds of text, with all
	/// that helps with code. A frame is the layout and the drawing of the whole view, 160 × 50 in double resolution.
	@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_SCROLL_BENCH"] != nil))
	func measureScrolling() throws {
		let size = (Int(ProcessInfo.processInfo.environment["RAWEDIT_SCROLL_BENCH"] ?? "") ?? 10) << 20
		func filled(_ part: String) -> [UInt8] { Array(String(repeating: part, count: size / part.utf8.count).utf8) }
		let code = "class A {\n" + (0..<20).map { "\tfunc f\($0)() {\n\t\tif name {\n" + String(repeating: "\t\t\tcall(name, 1) // \($0)\n", count: 8) + "\t\t}\n\t}\n" }.joined() + "}\n"
		let prose = String(repeating: "Árvíztűrő tükörfúrógép, és még néhány szó, hogy legyen mit tördelni. ", count: 9) + "\n\n"
		let item = "{\"id\": 12, \"name\": \"some name\", \"list\": [1, 2, {\"a\": null}]}, "
		let texts: [(String, String, [UInt8], WrapMode)] = [
			("Swift", "a.swift", filled(code), .word), ("C", "a.c", filled(code), .word), ("prose", "a.txt", filled(prose), .word),
			("Markdown", "a.md", filled("# Title\n\n" + prose + "- *one* `two`\n\n"), .word),
			("one line", "a.json", filled(item), .word), ("one line, no wrap", "a.json", filled(item), .none),
		]
		let painter = GridPainter(font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)), cell = painter.cellSize
		let all = CGRect(x: 0, y: 0, width: cell.width * 160, height: cell.height * 50)
		let canvas = Canvas(Int(all.width * 2), Int(all.height * 2), zoom: 2), palette = makePalette(clear: false)
		for (name, path, bytes, wrap) in texts {
			for hex in name == "Swift" ? [false, true] : [false] {
				let editor = Editor(document: Document(bytes: bytes), columns: 160, rows: 50)
				editor.chooseLanguage(forPath: path)
				editor.wrap = wrap
				editor.foldingStyle = .ribbon
				editor.marksCursorLine = true
				editor.marksWords = true
				editor.closesBrackets = true
				editor.pinnedLines = 5
				while let job = editor.blockJob() { _ = editor.apply(try job.run()) }
				if hex { _ = try editor.perform(.toggleHex) }
				let ways: [(String, Int, (Int) throws -> Void)] = [
					("row", 200, { _ in try editor.scroll(rows: 1) }), ("part of a row", 200, { _ in try editor.scroll(byRows: 0.3) }),
					("back", 200, { _ in try editor.scroll(rows: -3) }), ("page", 100, { _ in _ = try editor.perform(.move(.pageDown)) }),
					("jump", 60, { try editor.scroll(toFraction: Double($0 * 37 % 60) / 60) }),
				]
				for (way, count, step) in ways {
					try editor.scroll(toFraction: 0.5)
					_ = try editor.render(extraRows: 1)
					var layout: [Double] = [], whole: [Double] = []
					for index in 0..<count {
						let start = DispatchTime.now().uptimeNanoseconds
						try step(index)
						let frame = try editor.render(extraRows: 1)
						layout.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
						painter.draw(frame, in: canvas.context, dirty: all, palette: palette)
						whole.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
					}
					layout.sort()
					whole.sort()
					print("SCROLL \(name)\(hex ? ", hex" : ""), \(way): " + String(
						format: "layout %.2f ms, worst %.2f; with drawing %.2f ms, 95%% %.2f, worst %.2f", layout[count / 2], layout[count - 1],
						whole[count / 2], whole[count * 95 / 100], whole[count - 1]))
				}
			}
		}
	}

	/// Any fixed-width font: what is drawn in parts is what is drawn at once, and the rows are those of the same grid in
	/// another font, since they are counted in cells.
	@Test func noFontChangesMoreThanTheLetters() throws {
		var names = ["Menlo", "Monaco", "Courier New"]
		for name in NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? [] {
			if let family = NSFont(name: name, size: 13)?.familyName, !family.hasPrefix("."), !family.contains("Emoji"),
				!names.contains(family) { names.append(family) }
		}
		let long = String(repeating: sample + "\n", count: 40)
		let rest = try makeEditor().render(), palette = makePalette(clear: false)
		let (panel, _) = makePanel(long)
		defer { panel.stop() }
		let editor = panel.session.editor
		for hex in [false, true] {
			if hex { panel.perform(.toggleHex) }
			panel.fontName = nil
			let before = try editor.render().cells, grid = panel.gridSize
			for name in names {
				panel.fontName = name
				let size = panel.gridSize
				let fresh = Editor(document: Document(bytes: Array(long.utf8)), columns: size.columns, rows: size.rows)
				if hex { _ = try fresh.perform(.toggleHex) }
				let shown = try editor.render().cells, wanted = try fresh.render().cells
				#expect(shown == wanted, "\(name), hex \(hex)")
				panel.fontName = nil
				#expect(try panel.gridSize == grid && editor.render().cells == before, "back from \(name)")
			}
		}
		// Scrolled, the same text stays at the top, and the cursor where it is.
		panel.perform(.toggleHex)
		_ = try editor.scroll(toLine: 200)
		panel.refresh()
		let line = editor.topLine, cursor = editor.cursor
		#expect(line != nil && line != 0)
		for name in names {
			panel.fontName = name
			#expect(editor.topLine == line && editor.cursor == cursor, "\(name)")
		}
		for name in names {
			let font = try #require(NSFont(name: name, size: 13) ?? NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: 13))
			let painter = GridPainter(font: font), cell = painter.cellSize
			let all = CGRect(x: 0, y: 0, width: cell.width * CGFloat(rest.columns), height: cell.height * CGFloat(rest.rows))
			for zoom in [1, 2] as [CGFloat] {
				let whole = Canvas(Int(all.width * zoom), Int(all.height * zoom), zoom: zoom)
				let parts = Canvas(Int(all.width * zoom), Int(all.height * zoom), zoom: zoom)
				painter.draw(rest, in: whole.context, dirty: all, palette: palette)
				for row in 0..<rest.rows {
					let line = CGRect(x: 0, y: CGFloat(row) * cell.height, width: all.width, height: cell.height)
					painter.draw(rest, in: parts.context, dirty: line, palette: palette, clears: true)
				}
				#expect(whole.inked > 1000 && parts.differences(from: whole) == 0, "\(name), zoom \(zoom)")
			}
		}
	}

	@Test func aBoxLeavesItsMarginsAndWhatIsBehindItAlone() throws {
		let painter = GridPainter(font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
		painter.cellShape = exact
		let box = painter.box(size: CGSize(width: 400, height: 200), margins: GridMargins(top: 20, left: 30, bottom: 10, right: 40))
		let grid = try makeEditor(columns: box.columns, rows: box.rows).render()
		for clear in [false, true] {
			let canvas = Canvas(400, 200), blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
			canvas.context.setFillColor(blue)
			canvas.context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
			let empty = canvas.pixels[0]
			painter.draw(grid, in: canvas.context, box: box, palette: makePalette(clear: clear))
			var outside = 0, behind = 0
			for y in 0..<200 {
				for x in 0..<400 where canvas.pixels[y * 400 + x] != empty {
					if !(30..<360).contains(x) || !(20..<190).contains(y) { outside += 1 }
				}
				for x in 30..<360 where (20..<190).contains(y) && canvas.pixels[y * 400 + x] == empty { behind += 1 }
			}
			#expect(outside == 0)
			#expect(clear ? behind > 20_000 : behind == 0)
		}
	}

	/// What a program draws at rest, without a view, is what the panel shows in the same box.
	@Test func thePanelDrawsWhatABoxDoes() throws {
		let size = CGSize(width: 420, height: 260), margins = GridMargins(top: 8, left: 10, bottom: 8, right: 20)
		for clear in [false, true] {
			let palette = makePalette(clear: clear)
			let (panel, _) = makePanel(sample, size: size)
			defer { panel.stop() }
			panel.showsScroller = false
			panel.margins = margins
			panel.palette = { _ in palette }
			panel.session.editor.fixedLanguage = .swift
			panel.session.editor.showLineNumbers = false
			panel.session.editor.showEndMarks = false
			panel.cellShape = exact
			panel.layoutSubtreeIfNeeded()
			panel.refresh()
			panel.isCursorVisible = false
			#expect((panel.renderer as? NSView)?.isOpaque == !clear)

			let painter = GridPainter(font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
			painter.cellShape = exact
			let box = painter.box(size: size, margins: margins)
			#expect(panel.gridSize == (box.columns, box.rows))
			let grid = try makeEditor(columns: box.columns, rows: box.rows).render(extraRows: box.extraRows())
			for zoom in [1, 1.5, 2] as [CGFloat] {
				let rep = NSBitmapImageRep(
					bitmapDataPlanes: nil, pixelsWide: Int(size.width * zoom), pixelsHigh: Int(size.height * zoom),
					bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
					bytesPerRow: Int(size.width * zoom) * 4, bitsPerPixel: 32)!.retagging(with: .sRGB)!
				rep.size = size
				panel.cacheDisplay(in: panel.bounds, to: rep)
				let canvas = Canvas(Int(size.width * zoom), Int(size.height * zoom), zoom: zoom)
				painter.draw(grid, in: canvas.context, box: box, palette: palette, state: .init(isCursorVisible: false))
				#expect(canvas.inked > 1000)
				let shown = UnsafeRawPointer(rep.bitmapData!).assumingMemoryBound(to: UInt32.self)
				var most = 0, different = 0
				for index in canvas.pixels.indices where canvas.pixels[index] != shown[index] {
					different += 1
					for shift in stride(from: 0, to: 32, by: 8) {
						most = max(most, abs(Int(canvas.pixels[index] >> shift & 255) - Int(shown[index] >> shift & 255)))
					}
				}
				#expect(different == 0, "zoom \(zoom), clear \(clear): \(different) pixels, by \(most) at most")
			}
		}
	}

	@Test func aClickInTheMarginIsForTheGrid() {
		let (panel, _) = makePanel("one\ntwo\n")
		defer { panel.stop() }
		panel.margins = GridMargins(top: 30, left: 30, bottom: 30, right: 30)
		panel.layoutSubtreeIfNeeded()
		// (hitTest takes a point of the view around the panel; there is none.)
		#expect(panel.hitTest(NSPoint(x: 5, y: 160)) === panel.gridView)
		#expect(panel.hitTest(NSPoint(x: 300, y: 160)) === panel.gridView)
		#expect(!(panel.hitTest(NSPoint(x: 695, y: 160)) === panel.gridView))
		let columns = panel.gridSize.columns
		panel.showsScroller = false
		panel.layoutSubtreeIfNeeded()
		#expect(panel.gridSize.columns > columns)
		#expect(panel.hitTest(NSPoint(x: 695, y: 160)) === panel.gridView)
	}

	@Test func aControllerNeedsNoView() async throws {
		let document = Document(bytes: Array((1...300).map { "line \($0)\n" }.joined().utf8))
		let surface = CanvasBox(size: CGSize(width: 400, height: 300))
		let controller = EditorController(session: Session(document: document, editor: Editor(document: document)))
		controller.delegate = surface
		controller.start(on: surface)
		controller.refresh()
		#expect(surface.frame?.columns == surface.box.columns && surface.frame?.rows == 15)
		#expect(surface.scroll?.position == 0 && controller.topLine == 1 && !controller.isAtEnd)

		surface.told = []
		controller.perform(.insert(text: "typed "))
		#expect(surface.told == ["edited", "drawn"])
		surface.told = []
		controller.scroll(to: 1)
		#expect(surface.told == ["drawn", "scrolled"] && controller.isAtEnd)
		controller.perform(.move(.documentStart))
		surface.told = []
		controller.perform(.goTo)
		controller.session.answer(prompt: nil)
		controller.refresh()
		#expect(surface.told == ["drawn", "asked", "drawn", "answered"])

		// The pasteboard is the surface's; line ends and bytes are the controller's matter.
		controller.exchangesRawBytes = false
		controller.pastedLineEnds = .lineFeed
		controller.perform(.move(.lineEnd, extend: true))
		controller.perform(.copy)
		#expect(surface.clipboard.text == "typed line 1" && surface.clipboard.raw == nil)
		surface.clipboard = ("a\r\nb\r", nil)
		controller.perform(Command(id: "paste")!)
		#expect(try document.bytes(in: 0..<11) == Array("a\nb\n\nline 2".utf8))

		// Blinking stops where there is no keyboard; the timers end with `stop`.
		try await Task.sleep(for: .milliseconds(700))
		#expect(surface.isCursorVisible)
		surface.isActive = true
		var seen = false
		for _ in 0..<20 where !seen {
			try await Task.sleep(for: .milliseconds(100))
			seen = !surface.isCursorVisible
		}
		#expect(seen)
		controller.stop()
		surface.told = []
		controller.refresh()
		#expect(surface.told.isEmpty)
	}
}
