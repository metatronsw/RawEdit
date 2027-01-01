import AppKit
import Testing
import RawEditCore
import RawEditEditor
import RawEditSession
@testable import RawEditViews

@MainActor
final class Recorder: EditorPanelDelegate {
	var refreshes = 0, edits = 0, scrolls = 0, helps = 0
	var interactions: [Int?] = []
	var dropped: [String] = []
	func editorPanel(_ panel: EditorPanel, didRefresh status: Session.StatusInfo, text: String) { refreshes += 1 }
	func editorPanel(_ panel: EditorPanel, interactionChanged interaction: Session.Interaction) {
		interactions.append(interaction.id)
	}
	func editorPanelDidEdit(_ panel: EditorPanel) { edits += 1 }
	func editorPanelDidScroll(_ panel: EditorPanel) { scrolls += 1 }
	func editorPanel(_ panel: EditorPanel, droppedFiles paths: [String]) { dropped = paths }
	func editorPanelShowHelp(_ panel: EditorPanel) { helps += 1 }
}

/// A panel as another program would make one: from bytes, no app delegate, no
/// launch options, not even a window.
@MainActor
func makePanel(_ text: String, size: NSSize = NSSize(width: 700, height: 320)) -> (EditorPanel, Recorder) {
	let document = Document(bytes: Array(text.utf8))
	let session = Session(document: document, editor: Editor(document: document))
	let panel = EditorPanel(session: session)
	let recorder = Recorder()
	panel.delegate = recorder
	panel.frame = NSRect(origin: .zero, size: size)
	panel.layoutSubtreeIfNeeded()
	panel.refresh()
	return (panel, recorder)
}

@MainActor
func content(_ panel: EditorPanel) -> String { String(decoding: try! panel.session.content().bytes, as: UTF8.self) }

@MainActor
func picture(_ view: NSView) -> NSBitmapImageRep {
	let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
	view.cacheDisplay(in: view.bounds, to: image)
	return image
}

/// Whether a pixel of about this colour is anywhere in the picture.
@MainActor
func has(_ image: NSBitmapImageRep, red: CGFloat, green: CGFloat, blue: CGFloat) -> Bool {
	for y in stride(from: 0, to: image.pixelsHigh, by: 2) {
		for x in 0..<image.pixelsWide {
			guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
			if abs(c.redComponent - red) + abs(c.greenComponent - green) + abs(c.blueComponent - blue) < 0.15 { return true }
		}
	}
	return false
}

func key(_ characters: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
	NSEvent.keyEvent(
		with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
		characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
}
func functionKey(_ value: Int) -> NSEvent { key(String(Character(Unicode.Scalar(UInt16(value))!)), .function) }

@Suite(.serialized) @MainActor
struct PanelTests {
	@Test func aPanelStandsOnItsOwn() throws {
		let (panel, recorder) = makePanel((1...500).map { "line \($0)\n" }.joined())
		defer { panel.stop() }
		#expect(panel.gridView.gridSize.columns > 50 && panel.gridView.gridSize.rows > 10)
		#expect(panel.topLine == 1 && !panel.isAtEnd && recorder.refreshes > 0)

		panel.gridView.insertText("typed ", replacementRange: NSRange(location: NSNotFound, length: 0))
		#expect(content(panel).hasPrefix("typed line 1\n") && recorder.edits == 1)
		panel.undo(nil)
		#expect(content(panel).hasPrefix("line 1\n") && recorder.edits == 2)
		panel.redo(nil)
		#expect(recorder.edits == 3)
		#expect(try panel.session.replaceContent(with: Array("other\n".utf8)))
		#expect(recorder.edits == 4)
		panel.undo(nil)

		#expect(try panel.session.scrollTo(line: 200) == .done)
		panel.refresh()
		#expect(panel.topLine == 200 && recorder.scrolls >= 1)
		panel.perform(.move(.documentEnd))
		#expect(panel.isAtEnd)

		// A question goes to the program, once, and so does its end.
		recorder.interactions = []
		panel.perform(.goToLine)
		panel.refresh()
		#expect(recorder.interactions.count == 1 && recorder.interactions[0] != nil)
		panel.session.answer(prompt: "7")
		panel.refresh()
		#expect(recorder.interactions.count == 2 && recorder.interactions[1] == nil)
		#expect(try panel.session.editor.status().line == 7)

		let count = recorder.refreshes
		panel.stop()
		panel.refresh()
		#expect(recorder.refreshes == count, "a stopped panel is quiet")
	}

	@Test func aPanelLetsGoOfItself() async throws {
		weak var gone: EditorPanel?
		do {
			let (panel, _) = makePanel("text")
			gone = panel
			panel.stop()
		}
		try await Task.sleep(for: .milliseconds(100))
		#expect(gone == nil)
	}

	@Test func theSystemsKeysOnly() throws {
		let (panel, recorder) = makePanel("alpha beta\n")
		defer { panel.stop() }
		let editor = panel.session.editor
		let view = panel.gridView
		view.keys = .system
		for value in [NSHelpFunctionKey, NSInsertFunctionKey, NSF1FunctionKey, NSF3FunctionKey, NSF4FunctionKey] {
			view.keyDown(with: functionKey(value))
		}
		for letter in ["h", "g", "o", "e", "w", "t", "k", "q", "s", "r"] { view.keyDown(with: key(letter, .control)) }
		#expect(!editor.overwrite && editor.mode == .text && editor.encoding == .utf8 && editor.showLineNumbers)
		#expect(editor.wrap == .word && recorder.helps == 0 && recorder.interactions.isEmpty && !panel.session.isFinished)
		#expect(!content(panel).unicodeScalars.contains { (0xF700...0xF8FF).contains($0.value) })
		// With the terminal's keys the same ones do something.
		view.keys = .terminal
		view.keyDown(with: functionKey(NSHelpFunctionKey))
		view.keyDown(with: functionKey(NSF1FunctionKey))
		#expect(editor.overwrite && recorder.helps == 1)
	}

	@Test func selectingAndDeletingThroughTheMenus() throws {
		let (panel, recorder) = makePanel("one\ntwo\nthree\n")
		defer { panel.stop() }
		let item = NSMenuItem(title: "", action: #selector(EditorPanel.delete(_:)), keyEquivalent: "")
		#expect(!panel.validateMenuItem(item))
		panel.perform(.move(.down))
		panel.selectLine(nil)
		#expect(panel.session.editor.selection == 4..<8 && panel.validateMenuItem(item))
		panel.delete(nil)
		#expect(content(panel) == "one\nthree\n" && recorder.edits == 1)
		panel.delete(nil)
		#expect(recorder.edits == 1)
		// Shift-Tab puts in no tab.
		panel.gridView.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
		#expect(content(panel) == "one\nthree\n")
		panel.gridView.doCommand(by: #selector(NSResponder.insertTab(_:)))
		#expect(content(panel) == "one\n\tthree\n")
	}

	@Test func readOnlyPanels() throws {
		let (panel, recorder) = makePanel("alpha beta\n")
		defer { panel.stop() }
		panel.session.isReadOnly = true
		panel.refresh()
		let view = panel.gridView
		view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
		view.doCommand(by: #selector(NSResponder.deleteWordForward(_:)))
		view.doCommand(by: #selector(NSResponder.deleteToEndOfLine(_:)))
		#expect(content(panel) == "alpha beta\n" && recorder.edits == 0)
		#expect(panel.session.editor.selection == nil, "nothing is selected in vain")
		let item = NSMenuItem(title: "", action: #selector(EditorPanel.paste(_:)), keyEquivalent: "")
		#expect(!panel.validateMenuItem(item))
		panel.selectAll(nil)
		item.action = #selector(EditorPanel.copy(_:))
		#expect(panel.validateMenuItem(item))
	}

	@Test func whatIsExchangedWithThePasteboard() throws {
		let raw = NSPasteboard.PasteboardType("com.metatron.rawedit.bytes")
		let board = NSPasteboard.general
		let (panel, _) = makePanel("ab\n")
		defer { panel.stop() }
		// RawEdit's way: the bytes too, and line ends as they are.
		panel.selectAll(nil)
		panel.copy(nil)
		#expect(board.data(forType: raw) == Data("ab\n".utf8))
		board.clearContents()
		board.setString("x\r\ny\rz\n", forType: .string)
		panel.paste(nil)
		#expect(content(panel) == "x\r\ny\rz\n")

		// For a program that keeps valid text with LF.
		panel.exchangesRawBytes = false
		panel.pastedLineEnds = .lineFeed
		panel.selectAll(nil)
		panel.copy(nil)
		#expect(board.data(forType: raw) == nil && board.string(forType: .string) != nil)
		board.clearContents()
		board.setString("1\r\n2\r3\n", forType: .string)
		board.setData(Data([0xFF, 0xFE]), forType: raw)
		panel.paste(nil)
		#expect(content(panel) == "1\n2\n3\n")
		#expect(EditorPanel.PastedLineEnds.carriageReturnLineFeed.applied(to: "1\r\n2\r3\n\n") == "1\r\n2\r\n3\r\n\r\n")
		#expect(EditorPanel.PastedLineEnds.lineFeed.applied(to: "a\r\r\nb") == "a\n\nb")
	}

	@Test func coloursAndFontsComeFromOutside() throws {
		let (panel, _) = makePanel("{\"key\": 1}\nplain\n")
		defer { panel.stop() }
		panel.session.editor.fixedLanguage = .json
		panel.appearance = NSAppearance(named: .aqua)
		var asked: [Bool] = []
		panel.palette = { isDark in
			asked.append(isDark)
			var palette = EditorPalette(
				paper: CGColor(srgbRed: 0.2, green: 0, blue: 0.4, alpha: 1), ink: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
			palette[.name] = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
			return palette
		}
		panel.refresh()
		let image = picture(panel.gridView)
		#expect(has(image, red: 0.2, green: 0, blue: 0.4))
		#expect(has(image, red: 0, green: 1, blue: 0))
		#expect(asked.contains(false) && !asked.contains(true))
		panel.appearance = NSAppearance(named: .darkAqua)
		_ = picture(panel.gridView)
		#expect(asked.last == true)

		let cell = panel.renderer.cellSize
		panel.fontSize = 26
		#expect(panel.renderer.cellSize.height > cell.height * 1.5)
		panel.fontName = "Menlo"
		let menlo = panel.renderer.cellSize
		panel.fontName = "Courier New"
		#expect(panel.renderer.cellSize != menlo)
		panel.fontName = "no such font"
		panel.fontSize = 13
		#expect(panel.renderer.cellSize == cell)
	}

	@Test func boldAndItalicAreDrawnWithAnyFont() throws {
		let (panel, _) = makePanel("**mmmm** *mmmm* ***mmmm*** mmmm\n")
		defer { panel.stop() }
		panel.appearance = NSAppearance(named: .aqua)
		panel.session.editor.fixedLanguage = .markdown
		// One ink for everything: only the shape of the letters differs.
		panel.palette = { _ in EditorPalette(paper: CGColor(gray: 1, alpha: 1), ink: CGColor(gray: 0, alpha: 1)) }
		panel.fontSize = 20
		// Monaco has neither face, Menlo has all of them.
		for name in [nil, "Menlo", "Monaco", "Courier New"] as [String?] {
			panel.fontName = name
			let image = picture(panel.gridView), cell = panel.renderer.cellSize
			let scale = CGFloat(image.pixelsWide) / image.size.width
			let gutter = panel.session.editor.gutterWidth
			/// How dark each pixel is of the letter in a column.
			func letter(_ column: Int) -> [Int] {
				let left = Int((CGFloat(gutter + column) * cell.width * scale).rounded())
				return (0..<Int(cell.height * scale)).flatMap { y in
					(0..<Int(cell.width * scale)).map { x in
						let colour = image.colorAt(x: left + x, y: y)?.usingColorSpace(.deviceGray)
						return Int((1 - (colour?.whiteComponent ?? 1)) * 100)
					}
				}
			}
			let bold = letter(3), italic = letter(11), both = letter(20), plain = letter(28)
			func ink(_ letter: [Int]) -> Int { letter.reduce(0, +) }
			#expect(ink(plain) > 0)
			#expect(ink(bold) > ink(plain) * 105 / 100, "\(name ?? "system")")
			#expect(ink(both) > ink(plain) * 105 / 100, "\(name ?? "system")")
			#expect(Set([bold, italic, both, plain]).count == 4, "\(name ?? "system")")
		}
	}

	@Test func emojiFormsHaveTheirColours() throws {
		func redPixels(_ text: String) -> Int {
			let (panel, _) = makePanel(text)
			defer { panel.stop() }
			panel.appearance = NSAppearance(named: .aqua)
			let image = picture(panel.gridView)
			var count = 0
			for y in 0..<Int(panel.renderer.cellSize.height * 2) {
				for x in 0..<image.pixelsWide {
					guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
					if c.redComponent > 0.7, c.greenComponent < 0.4, c.blueComponent < 0.4 { count += 1 }
				}
			}
			return count
		}
		// The same character with and without U+FE0F after it.
		#expect(redPixels("a\u{2764}\u{FE0F}b\n") > 20)
		#expect(redPixels("a\u{2764}b\n") == 0)
	}

	@Test func theTerminalsMatchAndSelectionAreDrawn() throws {
		let (panel, _) = makePanel("alpha beta\n")
		defer { panel.stop() }
		panel.appearance = NSAppearance(named: .aqua)
		let plain = picture(panel.gridView).tiffRepresentation
		_ = try panel.session.editor.find(Array("beta".utf8))
		panel.refresh()
		#expect(picture(panel.gridView).tiffRepresentation != plain)
	}
}
