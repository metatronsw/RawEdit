import Testing
import RawEditCore
@testable import RawEditEditor

private func makeSmall(_ text: String, columns: Int = 24) -> Editor { makeEditor(text, columns: columns, rows: 7) }

private let lines = (1...60).map { "\($0) " + String(repeating: "words ", count: $0 % 9) }.joined(separator: "\n")

@Suite struct PartRowTests {
	@Test(arguments: [Editor.Mode.text, .hex])
	func scrollingByPartsGoesWhereWholeRowsGo(_ mode: Editor.Mode) throws {
		let parts = makeSmall(lines), whole = makeSmall(lines)
		try parts.setMode(mode)
		try whole.setMode(mode)
		for _ in 0..<12 { try parts.scroll(byRows: 0.25) }
		try whole.scroll(rows: 3)
		#expect(parts.topOffset == whole.topOffset && parts.topShift == 0)
		try parts.scroll(byRows: 0.5)
		#expect(parts.topOffset == whole.topOffset && parts.topShift == 0.5)
		#expect(parts.topPosition > Double(whole.topOffset))
		let frame = try parts.render(extraRows: 1)
		let plain = try whole.render()
		#expect(frame.rows == 8 && frame.topShift == 0.5 && plain.topShift == 0)
		for row in 0..<7 { #expect(frame.text(row: row) == plain.text(row: row)) }
		try whole.scroll(rows: 1)
		#expect(try frame.text(row: 7) == whole.render().text(row: 6))
		// Back over the start of a row, and a whole row that keeps the part.
		try parts.scroll(byRows: -0.75)
		#expect(parts.topShift == 0.75)
		try parts.scroll(rows: 2)
		#expect(parts.topShift == 0.75 && parts.topOffset == whole.topOffset)
	}

	@Test(arguments: [Editor.Mode.text, .hex])
	func theEndsAreWholeRows(_ mode: Editor.Mode) throws {
		let editor = makeSmall(lines), whole = makeSmall(lines)
		try editor.setMode(mode)
		try whole.setMode(mode)
		try editor.scroll(byRows: -0.3)
		#expect(editor.topOffset == 0 && editor.topShift == 0)
		try editor.scroll(byRows: 1.5)
		try editor.scroll(byRows: -9.2)
		#expect(editor.topOffset == 0 && editor.topShift == 0)
		try editor.scroll(byRows: 1e300)
		try whole.scroll(rows: 100_000)
		#expect(editor.topOffset == whole.topOffset && editor.topShift == 0)
		try editor.scroll(byRows: 0.4)
		#expect(editor.topOffset == whole.topOffset && editor.topShift == 0)
		try editor.scroll(byRows: -0.4)
		#expect(editor.topOffset < whole.topOffset && abs(editor.topShift - 0.6) < 1e-9)
		// All of it fits: nothing moves.
		let small = makeSmall("one\ntwo")
		try small.setMode(mode)
		try small.scroll(byRows: 0.5)
		#expect(small.topOffset == 0 && small.topShift == 0)
	}

	@Test func theCursorIsShownWhole() throws {
		let editor = makeSmall((1...50).map(String.init).joined(separator: "\n"))
		try editor.scroll(byRows: 10.5)
		try editor.click(column: 8, row: 0)
		#expect(editor.topShift == 0.5)
		try editor.insert(text: "x")
		#expect(editor.topShift == 0)
		#expect(try editor.render().cursor?.row == 0)
		// A row below the whole ones can be clicked if it was drawn.
		try editor.scroll(byRows: 0.5)
		_ = try editor.render(extraRows: 1)
		try editor.click(column: 8, row: 7)
		#expect(try editor.render(extraRows: 1).cursor?.row == 7)
		// Text deleted below the view may leave nothing to scroll.
		try editor.scroll(byRows: 20.5)
		try editor.goTo(offset: 5)
		editor.selectAll()
		try editor.deleteBackward()
		#expect(try editor.render(extraRows: 1).topShift == 0)
	}

	@Test func aPartOfARowOutlivesChangesFromOutside() throws {
		let document = Document(bytes: Array(lines.utf8))
		let editor = Editor(document: document, columns: 24, rows: 7)
		try editor.scroll(byRows: 20.5)
		let row = try editor.render().text(row: 2).drop { $0 != " " }
		_ = try editor.apply([TextChange(offset: 0, removed: 0, inserted: Array("new\n".utf8))])
		#expect(editor.topShift == 0.5)
		#expect(try editor.render().text(row: 2).contains(row.split(separator: " ").first ?? ""))
	}

	@Test func anySequenceStaysInLineWithWholeRows() throws {
		let seed = UInt64.random(in: 0...UInt64.max)
		var rng = SplitMix(seed)
		let editor = makeSmall(lines), whole = makeSmall(lines)
		// Where every row begins, from an editor that only goes by whole rows.
		var starts = [0]
		while true {
			try whole.scroll(rows: 1)
			if whole.topOffset == starts.last { break }
			starts.append(whole.topOffset)
		}
		var place = 0.0
		for step in 0..<3000 {
			let delta = Double(Int.random(in: -2000...2000, using: &rng)) / 500
			try editor.scroll(byRows: delta)
			place = min(max(place + delta, 0), Double(starts.count - 1))
			let row = try #require(starts.firstIndex(of: editor.topOffset))
			#expect(abs(Double(row) + editor.topShift - place) < 1e-3, "seed \(seed) step \(step)")
			if step % 5 == 0 { #expect(try editor.render(extraRows: 1).topShift == editor.topShift) }
		}
	}
}

@Suite struct ComposingTests {
	@Test func composedTextIsShownButNotInTheDocument() throws {
		let editor = makeSmall("abc def", columns: 30)
		editor.showLineNumbers = false
		try editor.goTo(offset: 3)
		try editor.compose(ComposedText("´"))
		var frame = try editor.render()
		#expect(frame.text(row: 0).hasPrefix("abc´ def "))
		#expect(frame[3, 0].style.contains(.underline) && !frame[4, 0].style.contains(.underline))
		#expect(frame.cursor?.column == 4 && frame.composed?.columns == 3..<4)
		#expect(editor.document.count == 7)
		// Two cells each, the second one selected.
		try editor.compose(ComposedText("日本", selection: 1..<2))
		frame = try editor.render()
		#expect(frame.text(row: 0).hasPrefix("abc日本 def "))
		#expect(frame.cursor?.column == 5 && frame.composed?.columns == 3..<7)
		#expect(!frame[3, 0].style.contains(.selected) && frame[5, 0].style.contains(.selected))
		try editor.compose(nil)
		frame = try editor.render()
		#expect(frame.text(row: 0).hasPrefix("abc def ") && frame.composed == nil && frame.cursor?.column == 3)
	}

	@Test func composedTextKeepsInsideTheView() throws {
		let editor = makeSmall(String(repeating: "x", count: 19), columns: 20)
		editor.showLineNumbers = false
		try editor.goTo(offset: 19)
		try editor.compose(ComposedText("日本語"))
		var frame = try editor.render()
		#expect(frame.composed?.columns == 14..<20 && frame.cursor?.column == 19)
		#expect(frame.text(row: 0) == String(repeating: "x", count: 14) + "日本語")
		// Longer than a row: the part around its cursor.
		let long = String(repeating: "あ", count: 40)
		for place in [0, 7, 20, 40] {
			try editor.compose(ComposedText(long, selection: place..<place))
			frame = try editor.render()
			#expect(frame.composed?.columns == 0..<20)
			#expect((0..<20).contains(frame.cursor?.column ?? -1))
			#expect(frame[19, 0].isContinuation || frame[19, 0].scalar == " ")
		}
	}

	@Test func composingBringsTheCursorIntoView() throws {
		let editor = makeSmall(lines)
		try editor.scroll(rows: 40)
		try editor.compose(ComposedText("a"))
		#expect(try editor.render().composed != nil)
		// In the hex view it covers what is there.
		try editor.setMode(.hex)
		let before = try { try editor.compose(nil); return try editor.render() }()
		try editor.compose(ComposedText("´"))
		let after = try editor.render()
		let cursor = try #require(before.cursor)
		#expect(after[cursor.column, cursor.row].scalar == "´")
		#expect(after[cursor.column + 3, cursor.row] == before[cursor.column + 3, cursor.row])
	}
}
