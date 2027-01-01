#if os(macOS)
import AppKit
import RawEditEditor
import RawEditSession
import Testing

@testable import RawEditViews

@MainActor
@Suite(.serialized)
struct KeyAndThemeTests {
	@Test func theHostSeesKeysFirst() {
		let (panel, _) = makePanel("one\ntwo\n")
		var seen: [String] = []
		panel.onKey = { chord in
			seen.append(chord.description)
			return chord == KeyChord("ctrl+d")
		}
		panel.gridView.keyDown(with: key("d", code: 2, .control))
		#expect(content(panel) == "one\ntwo\n")
		panel.gridView.keyDown(with: key("x"))
		#expect(content(panel) == "xone\ntwo\n" && seen == ["ctrl+d", "x"])
	}

	@Test func linesAtTheTopAreDrawnAndClicked() throws {
		let text = "struct One {\n\tfunc a() {\n" + (0..<80).map { "\t\tline\($0)\n" }.joined() + "\t}\n}\n"
		let (panel, _) = makePanel(text)
		let editor = panel.session.editor
		editor.chooseLanguage(forPath: "one.swift")
		panel.perform(.scrollRows(30))
		let without = picture(panel)
		editor.pinnedLines = 5
		panel.refresh()
		#expect(try editor.render().pinnedRows == 2)
		#expect(picture(panel).tiffRepresentation != without.tiffRepresentation)
		// By a part of a row the text below moves, and these stay.
		let grid = panel.gridView, place = grid.convert(NSPoint(x: 90, y: grid.renderer.cellSize.height * 1.5), to: nil)
		let click = try #require(NSEvent.mouseEvent(
			with: .leftMouseDown, location: place, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
			clickCount: 1, pressure: 1))
		grid.mouseDown(with: click)
		#expect(editor.cursor == 13 && editor.selection == nil, "\(editor.cursor)")
	}

	@Test func coloursAreWrittenAndRead() {
		#expect(EditorPalette.colour("#102030").map(EditorPalette.text) == "#102030")
		for wrong in ["", "#12", "#GG0000", "#1234567"] { #expect(EditorPalette.colour(wrong) == nil, "\(wrong)") }
		let plain = EditorPalette.system(isDark: false)
		let changed = plain.themed(["paper": "#010203", "keyword": "wrong", "unknown": "#FFFFFF"])
		#expect(EditorPalette.text(of: changed[part: .paper]) == "#010203" && changed[part: .keyword] == plain[part: .keyword])
		#expect(Set(EditorTheme.all.map(\.name)).count == EditorTheme.all.count && EditorTheme.all[0].light.isEmpty)
	}
}
#endif
