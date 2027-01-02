import Foundation
import Testing

@testable import RawEditEditor
@testable import RawEditText

/// The text with a `|` at each cursor and `[ ]` around what is selected.
private func shown(_ editor: Editor) throws -> String {
	var bytes = try editor.document.bytes(in: 0..<editor.document.count)
	for caret in (editor.otherCarets + [editor.caret]).sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
		if let selection = caret.selection {
			bytes.insert(UInt8(ascii: "]"), at: selection.upperBound)
			bytes.insert(UInt8(ascii: "["), at: selection.lowerBound)
		} else {
			bytes.insert(UInt8(ascii: "|"), at: caret.cursor)
		}
	}
	return String(decoding: bytes, as: UTF8.self)
}

private func caretEditor(_ text: String, columns: Int = 40, rows: Int = 12) throws -> Editor {
	let editor = Editor(document: TextBuffer(bytes: Array(text.utf8)), columns: columns, rows: rows)
	editor.allowsSeveralCarets = true
	editor.showLineNumbers = false
	_ = try editor.render()
	return editor
}

/// A drag from one cell to another.
private func drag(_ editor: Editor, from: (Int, Int), to: (Int, Int), selects: Bool = false) throws {
	let gutter = editor.gutterWidth
	try editor.perform(.selectColumns(column: from.0 + gutter, row: from.1, selects: selects))
	try editor.perform(.selectColumns(column: to.0 + gutter, row: to.1, selects: selects, extend: true))
}

@Test func draggingPutsCursorsInLinesWithText() throws {
	let editor = try caretEditor("abcd\n\n  \t\nab\nabcdef\nx\n")
	try drag(editor, from: (3, 0), to: (3, 4))
	#expect(try shown(editor) == "abc|d\n\n  \t\nab|\nabc|def\nx\n")
	try editor.perform(.insert(text: "é"))
	try editor.perform(.insert(text: "1"))
	#expect(try shown(editor) == "abcé1|d\n\n  \t\nabé1|\nabcé1|def\nx\n")
	try editor.perform(.deleteBackward)
	#expect(try shown(editor) == "abcé|d\n\n  \t\nabé|\nabcé|def\nx\n")
	try editor.perform(.move(.lineStart))
	try editor.perform(.move(.right, extend: true))
	#expect(try shown(editor) == "[a]bcéd\n\n  \t\n[a]bé\n[a]bcédef\nx\n")
	try editor.perform(.undo)
	#expect(try shown(editor) == "abcé1|d\n\n  \t\nabé1|\nabcé1|def\nx\n")
	try editor.perform(.undo)
	#expect(try shown(editor) == "abc|d\n\n  \t\nab|\nabc|def\nx\n")
	try editor.perform(.redo)
	#expect(try shown(editor) == "abcé1|d\n\n  \t\nabé1|\nabcé1|def\nx\n")
	try editor.perform(.escape)
	#expect(try shown(editor) == "abcé1d\n\n  \t\nabé1\nabcé1|def\nx\n")
	// Upwards; and columns.
	try drag(editor, from: (1, 4), to: (3, 0), selects: true)
	#expect(try shown(editor) == "a[bc]é1d\n\n  \t\na[bé]1\na[bc]é1def\nx\n" && editor.cursor == 3)
}

@Test func cursorsAreAddedAndTakenAway() throws {
	let editor = try caretEditor("abc\nabc\na\nabc\n")
	let gutter = editor.gutterWidth
	try editor.perform(.click(column: gutter + 2, row: 0))
	try editor.perform(.addCaret(column: gutter + 1, row: 1))
	#expect(try shown(editor) == "ab|c\na|bc\na\nabc\n" && editor.cursor == 5)
	try editor.perform(.addCaret(column: gutter + 2, row: 0))
	#expect(try shown(editor) == "abc\na|bc\na\nabc\n")
	try editor.perform(.addCaret(column: gutter + 1, row: 1))
	#expect(try shown(editor) == "abc\na|bc\na\nabc\n")
	try editor.perform(.move(.right))
	try editor.perform(.addCaretBelow)
	try editor.perform(.addCaretBelow)
	#expect(try shown(editor) == "abc\nab|c\na|\nab|c\n")
	try editor.perform(.addCaretAbove)
	#expect(try shown(editor) == "abc\nab|c\na|\nabc\n")
	try editor.perform(.addCaretAbove)
	try editor.perform(.addCaretAbove)
	#expect(try shown(editor) == "ab|c\nab|c\na\nabc\n")
	try editor.perform(.click(column: gutter, row: 0))
	#expect(try shown(editor) == "|abc\nabc\na\nabc\n")
	try editor.select(1..<8)
	try editor.perform(.splitSelection)
	#expect(try shown(editor) == "a[bc]\n[abc]\na\nabc\n")
	try editor.perform(.copy)
	#expect(editor.clipboard == Array("bc\nabc".utf8))
	try editor.perform(.move(.lineEnd))
	try editor.perform(.pasteClipboard)
	#expect(try shown(editor) == "abcbc|\nabcabc|\na\nabc\n")
	editor.clipboard = Array("-".utf8)
	try editor.perform(.pasteClipboard)
	#expect(try shown(editor) == "abcbc-|\nabcabc-|\na\nabc\n")
	try editor.perform(.newline)
	#expect(try shown(editor) == "abcbc-\n|\nabcabc-\n|\na\nabc\n")
	try editor.perform(.deleteBackward)
	try editor.perform(.indent)
	#expect(try shown(editor) == "\tabcbc-|\n\tabcabc-|\na\nabc\n")
	try editor.perform(.duplicateLines)
	#expect(try shown(editor) == "\tabcbc-\n\tabcbc-|\n\tabcabc-\n\tabcabc-|\na\nabc\n")
	try editor.perform(.undo)
	#expect(try shown(editor) == "\tabcbc-|\n\tabcabc-|\na\nabc\n")
	// Meeting at the start of the text.
	try editor.perform(.move(.documentStart))
	#expect(editor.caretCount == 1)
}

/// Against typing at each place by itself, and everything undone again.
@Test func cursorsDoWhatEachWouldDo() throws {
	var rng = SplitMix(3)
	for round in 0..<150 {
		let text = String((0..<120).map { _ in ["a", "b", " ", "\n", "(", ")", "é", "\t", "{", "}"].randomElement(using: &rng)! }.map { Character($0) })
		let editor = try caretEditor(text, rows: 6)
		editor.closesBrackets = round % 2 == 0
		let gutter = editor.gutterWidth
		for _ in 0..<4 { try editor.perform(.addCaret(column: gutter + Int.random(in: 0..<20, using: &rng), row: Int.random(in: 0..<6, using: &rng))) }
		var depth = 0
		for _ in 0..<30 {
			let command: Command = [.insert(text: "x"), .insert(text: "("), .insert(text: ")"), .deleteBackward, .deleteForward, .newline, .tab, .move(.left), .move(.wordRight, extend: true),
				.move(.down), .paste(bytes: [0x31, 0x0A, 0x32]), .delete(to: .wordLeft), .toggleComment, .indent, .outdent].randomElement(using: &rng)!
			_ = try editor.perform(command)
			_ = try editor.render()
			let all = editor.otherCarets + [editor.caret]
			#expect(all.allSatisfy { $0.range.upperBound <= editor.document.count }, "\(round) \(command)")
			let ranges = all.map { $0.range }.sorted { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }
			#expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound && $0 != $1 }, "\(round) \(command)")
			let other = Editor(document: TextBuffer(bytes: try editor.document.bytes(in: 0..<editor.document.count)), columns: 40, rows: 6)
			other.showLineNumbers = false
			other.topOffset = editor.topOffset
			#expect(try other.render().text(row: 2) == editor.render().text(row: 2), "\(round) \(command)")
			depth += 1
		}
		while try editor.undo() {}
		#expect(try editor.document.bytes(in: 0..<editor.document.count) == Array(text.utf8), "\(round)")
	}
}

@Test func severalCursorsHaveTheirLimits() throws {
	// Nothing of it unless it is asked for.
	let plain = Editor(document: TextBuffer(bytes: Array("a\nb\n".utf8)), columns: 20, rows: 5)
	_ = try plain.render()
	for command: Command in [.addCaretBelow, .addCaret(column: 5, row: 1), .selectColumns(column: 5, row: 0, selects: false), .selectColumns(column: 5, row: 1, selects: false, extend: true)] {
		_ = try plain.perform(command)
		#expect(plain.caretCount == 1)
	}
	// No more than so many.
	let many = try caretEditor(String(repeating: "a\n", count: Editor.caretLimit + 5))
	many.selectAll()
	try many.perform(.splitSelection)
	#expect(many.caretCount == Editor.caretLimit && many.notice?.code == .tooManyCarets)
	// Going somewhere and the hex view are for one.
	try many.goTo(offset: 0)
	#expect(many.caretCount == 1)
	try many.perform(.addCaretBelow)
	try many.setMode(.hex)
	#expect(many.caretCount == 1)
	try many.perform(.addCaretBelow)
	#expect(many.caretCount == 1)
	// A line that is wrapped gets one; CRLF and letters of several bytes.
	let wrapped = try caretEditor("árvíztűrő " + String(repeating: "word ", count: 20) + "\r\né\r\n", columns: 30)
	try drag(wrapped, from: (2, 0), to: (2, wrapped.cache.count - 2))
	try wrapped.perform(.insert(text: "x"))
	#expect(try shown(wrapped).hasPrefix("árx|víz") && shown(wrapped).hasSuffix("\r\néx|\r\n"))
	// A drag over nothing but empty lines, and one to outside of the text.
	let empty = try caretEditor("\n\n\na\n")
	try drag(empty, from: (3, 0), to: (3, 2))
	#expect(empty.caretCount == 1)
	try drag(empty, from: (3, 0), to: (3, 11))
	#expect(try shown(empty) == "\n\n\na|\n")
}

@Test func changesFromOutsideMoveAllCursors() throws {
	let editor = try caretEditor("one\ntwo\nthree\n")
	try drag(editor, from: (1, 0), to: (1, 2))
	// (From the end to the start.)
	try editor.apply([TextChange(offset: 4, removed: 1, inserted: []), TextChange(offset: 0, removed: 0, inserted: Array("zero\n".utf8))])
	#expect(try shown(editor) == "zero\no|ne\n|wo\nt|hree\n")
	try editor.perform(.insert(text: "-"))
	#expect(try shown(editor) == "zero\no-|ne\n-|wo\nt-|hree\n")
}

/// RAWEDIT_MEASURE=4 (megabytes): typing, moving and deleting with so many cursors.
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_MEASURE"] != nil))
func measureCarets() throws {
	let size = (Int(ProcessInfo.processInfo.environment["RAWEDIT_MEASURE"] ?? "") ?? 4) << 20
	let bytes = Array(String(repeating: "\tcall(name, 1)\n", count: size / 15).utf8)
	for count in [1, 10, 100, 1000, 10_000] {
		let editor = Editor(document: TextBuffer(bytes: bytes), columns: 160, rows: 50)
		editor.allowsSeveralCarets = true
		editor.closesBrackets = true
		editor.chooseLanguage(forPath: "a.swift")
		_ = try editor.render()
		try editor.select(size / 2 / 15 * 15..<(size / 2 / 15 + count) * 15)
		try editor.perform(.splitSelection)
		try editor.perform(.move(.lineEnd))
		#expect(editor.caretCount == count)
		var report: [String] = []
		for (name, command) in [("letter", Command.insert(text: "x")), ("move", .move(.left)), ("backspace", .deleteBackward), ("newline", .newline), ("undo", .undo)] {
			var times: [Double] = []
			for _ in 0..<(name == "undo" ? 10 : 20) {
				let start = DispatchTime.now().uptimeNanoseconds
				_ = try editor.perform(command)
				_ = try editor.render()
				times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
			}
			times.sort()
			report.append(String(format: "%@ %.2f (%.2f)", name, times[times.count / 2], times[times.count - 1]))
		}
		print("\(count) cursors: \(report.joined(separator: ", ")) ms")
	}
}
