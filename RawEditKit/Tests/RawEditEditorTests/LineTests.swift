import Foundation
import RawEditCore
import Testing

@testable import RawEditEditor

func content(_ editor: Editor) -> String {
	String(decoding: try! editor.document.bytes(in: 0..<editor.document.count), as: UTF8.self)
}

/// A text with `|` at the cursor, and `[` or `]` at the other end of the selection.
private func editor(_ marked: String, path: String? = nil) throws -> Editor {
	var text = "", cursor = 0, anchor: Int?
	for character in marked {
		switch character {
		case "|": cursor = text.utf8.count
		case "[", "]": anchor = text.utf8.count
		default: text.append(character)
		}
	}
	let editor = makeEditor(text, columns: 60, rows: 20)
	editor.chooseLanguage(forPath: path)
	try editor.goTo(offset: anchor ?? cursor)
	if anchor != nil { editor.setSelection(anchor: anchor, cursor: cursor) }
	return editor
}

private func marked(_ editor: Editor) -> String {
	var bytes = try! editor.document.bytes(in: 0..<editor.document.count)
	let selection = editor.selection
	var marks = [(editor.cursor, UInt8(ascii: "|"))]
	if let selection {
		marks.append(editor.cursor == selection.lowerBound ? (selection.upperBound, UInt8(ascii: "]")) : (selection.lowerBound, UInt8(ascii: "[")))
	}
	for (at, mark) in marks.sorted(by: { $0.0 > $1.0 }) { bytes.insert(mark, at: at) }
	return String(decoding: bytes, as: UTF8.self)
}

/// Does it, compares, and takes it back in one step.
private func check(
	_ before: String, _ command: Command, _ after: String, path: String? = nil, clipboard: String? = nil,
	_ location: SourceLocation = #_sourceLocation
) throws {
	let editor = try editor(before, path: path)
	if let clipboard { editor.clipboard = Array(clipboard.utf8) }
	let original = content(editor)
	_ = try editor.perform(command)
	#expect(marked(editor) == after, "\(editor.notice?.code as Any)", sourceLocation: location)
	try checkRender(editor, "\(command)")
	guard content(editor) != original else { return }
	try editor.undo()
	#expect(content(editor) == original, "one step", sourceLocation: location)
}

@Test func linesAreRemovedCopiedAndPasted() throws {
	try check("one\ntw|o\nthree\n", .deleteLines, "one\n|three\n")
	try check("one\n[two\nth|ree\nfour", .deleteLines, "one\n|four")
	try check("one\r\ntw|o", .deleteLines, "|one")
	try check("one|", .deleteLines, "|")
	try check("one\n|", .deleteLines, "|one")
	// A selection that ends at the start of a line does not touch that line.
	try check("[one\n|two\n", .deleteLines, "|two\n")

	try check("a|b\ncd\n", .pasteLines, "ab\n|xy\ncd\n", clipboard: "xy\n")
	try check("ab\nc|d", .pasteLines, "ab\ncd\n|x\ny", clipboard: "x\ny")
	try check("a|b\r\ncd\r\n", .pasteLines, "ab\r\n|xy\r\ncd\r\n", clipboard: "xy")
	try check("a|b\ncd\n", .overwriteLines, "|xy\ncd\n", clipboard: "xy\n")
	try check("a[b\nc|d", .overwriteLines, "|xy\nz", clipboard: "xy\nz")

	let editor = try editor("one\ntw|o")
	_ = try editor.perform(.copyLines)
	#expect(editor.clipboard == Array("two\n".utf8) && marked(editor) == "one\ntw|o")
	_ = try editor.perform(.cutLines)
	#expect(marked(editor) == "|one")
}

@Test func linesAreDuplicatedAndMoved() throws {
	try check("o|ne\ntwo\n", .duplicateLines, "one\no|ne\ntwo\n")
	try check("one\nt|wo", .duplicateLines, "one\ntwo\nt|wo")
	try check("[one\nt|wo\r\nx", .duplicateLines, "one\ntwo\r\n[one\nt|wo\r\nx")
	try check("one\nt|wo\nthree", .moveLinesUp, "t|wo\none\nthree")
	try check("one\nt|wo\nthree", .moveLinesDown, "one\nthree\nt|wo")
	try check("one\ntwo\nth|ree", .moveLinesUp, "one\nth|ree\ntwo")
	try check("o[ne\nt|wo\nthree\n", .moveLinesDown, "three\no[ne\nt|wo\n")
	try check("o|ne\ntwo", .moveLinesUp, "o|ne\ntwo")
	try check("one\nt|wo", .moveLinesDown, "one\nt|wo")
}

@Test func linesAreInsertedJoinedAndSplit() throws {
	try check("\tfo|o\nbar\n", .insertLineBelow, "\tfoo\n\t|\nbar\n")
	try check("\tfo|o", .insertLineBelow, "\tfoo\n\t|")
	try check("x\n  fo|o\n", .insertLineAbove, "x\n  |\n  foo\n")

	try check("o|ne  \n\t two\nx", .joinLines, "one| two\nx")
	try check("[one\n\n two\nth|ree\nx", .joinLines, "[one two three|\nx")
	try check("last|", .joinLines, "last|")

	let editor = try editor("\ta, b,c|\nrest\n")
	#expect(try editor.splitLines(at: ","))
	#expect(content(editor) == "\ta\n\tb\n\tc\nrest\n")
	try editor.undo()
	#expect(content(editor) == "\ta, b,c\nrest\n")
	#expect(try editor.splitLines(at: "") && content(editor) == "\ta,\n\tb,c\nrest\n")
	#expect(try !editor.splitLines(at: "#") && editor.notice?.code == .notFound)
}

@Test func emptyLinesAreRemovedAndFound() throws {
	try check("a\n\n \t\nb|\n\n", .removeAllEmptyLines, "a\nb|\n")
	try check("\n[a\n\nb\n|\nc\n\n", .removeEmptyLines, "\n[a\nb\n|\nc\n\n")
	try check("a\r\n\r\nb|", .removeAllEmptyLines, "a\r\nb|")
	try check("|a\nb\n\nc\n\n", .nextEmptyLine, "a\nb\n|\nc\n\n")
	try check("a\n|\nb\n  \nc", .nextEmptyLine, "a\n\nb\n|  \nc")
	try check("a\n\nb\nc|", .previousEmptyLine, "a\n|\nb\nc")
	try check("a|\nb\n", .nextEmptyLine, "a\nb\n|")
	try check("a\nb|", .previousEmptyLine, "a\nb|")

	// Much text in between.
	let long = String(repeating: "some line of text\n", count: 20_000)
	let editor = makeEditor("x\n\n" + long + "\n" + long)
	#expect(try editor.goToEmptyLine(forward: true) && editor.cursor == 2)
	#expect(try editor.goToEmptyLine(forward: true) && editor.cursor == 3 + long.utf8.count)
	#expect(try editor.goToEmptyLine(forward: false) && editor.cursor == 2)
}

@Test func linesAreSorted() throws {
	try check("[b\nA\nc\na|\nx", .sortLines(descending: false), "[A\na\nb\nc\n|x")
	try check("[b\nA\nc|", .sortLines(descending: true), "[c\nb\nA|")
	try check("b\n|a\n", .sortLines(descending: false), "b\n|a\n")
}

@Test func commentsGoOnAndOff() throws {
	try check("\tlet a|\n", .toggleComment, "\t// let a|\n", path: "x.swift")
	try check("\t// let a|\n", .toggleComment, "\tlet a|\n", path: "x.swift")
	try check("[if x {\n\n\ty()\n}|\n", .toggleComment, "[// if x {\n\n// \ty()\n// }|\n", path: "x.swift")
	// A comment among code gets another mark, and has its own again afterwards.
	try check("[a\n// b|\n", .toggleComment, "[// a\n// // b|\n", path: "x.c")
	try check("[// a\n// // b|\n", .toggleComment, "[a\n// b|\n", path: "x.c")
	try check("/// a|\n", .toggleComment, "a|\n", path: "x.swift")
	try check("//a|\n", .toggleComment, "a|\n", path: "x.swift")
	try check("  a|: 1\n", .toggleComment, "  # a|: 1\n", path: "x.yaml")
	try check("a|\n", .toggleComment, "# a|\n", path: "/some/Makefile")
	try check("a|\n", .toggleComment, "-- a|\n", path: "x.sql")
	try check("  <b>|\n", .toggleComment, "  <!-- <b> -->|\n", path: "x.html")
	try check("  <!-- <b> -->|\n", .toggleComment, "  <b>|\n", path: "x.html")
	try check("a { /* x */ }|\n", .toggleComment, "a { /* x */ }|\n", path: "x.css")
	// The name does not tell; the text does.
	try check("# one\n# two\nthree|\n", .toggleComment, "# one\n# two\n# three|\n")
	try check("x|\n", .toggleComment, "// x|\n")

	try check("func a|()\n", .toggleDocumentation, "/// func a|()\n", path: "x.swift")
	try check("// what it does|\n", .toggleDocumentation, "/// what it does|\n", path: "x.swift")
	try check("/// what it does|\n", .toggleDocumentation, "what it does|\n", path: "x.swift")
	try check("a|\n", .toggleDocumentation, "a|\n", path: "x.sh")
	// Tabs and spaces that reach as far.
	try check("[\ta\n    b|\n", .toggleComment, "[\t// a\n    // b|\n", path: "x.swift")
}

@Test func lettersOfTheSelectionChange() throws {
	func changed(_ text: String, _ letters: LetterCase) -> String { letters.applied(to: text) }
	#expect(changed("árvíz Tűrő ß", .upper) == "ÁRVÍZ TŰRŐ SS" && changed("ÁRVÍZ 1a", .lower) == "árvíz 1a")
	#expect(changed("don't STOP, élő-adás 2nd", .capitalized) == "Don't Stop, Élő-Adás 2nd")
	#expect(changed("some_long name-here", .camel) == "someLongNameHere")
	#expect(changed("HTTPServer error", .snake) == "http_server_error")
	#expect(changed("\tfirst name\n\tlast name = 1", .pascal) == "\tFirstName\n\tLastName = 1")
	#expect(changed("userID, parseJSONText()", .snake) == "user_id, parse_json_text()")
	#expect(changed("a - b", .camel) == "a - b" && changed("one  ", .camel) == "one  ")
	#expect(changed("SomeThing", .camel) == "someThing" && changed("some_thing", .pascal) == "SomeThing")

	try check("x [one two| y", .changeCase(.pascal), "x [OneTwo| y")
	try check("x |one] y", .changeCase(.upper), "x |ONE] y")
	try check("x on|e y", .changeCase(.upper), "x on|e y")

	// A byte that is no character stays, and so does a letter that the encoding has in one form only.
	let broken = Editor(document: Document(bytes: [0x61, 0xFF, 0x62]), columns: 20, rows: 4)
	broken.selectAll()
	try broken.changeCase(to: .upper)
	#expect(try broken.document.bytes(in: 0..<3) == [0x41, 0xFF, 0x42])
	let latin = Editor(document: Document(bytes: [0xFF, 0xE9]), columns: 20, rows: 4)
	latin.encoding = .latin1
	latin.selectAll()
	try latin.changeCase(to: .upper)
	#expect(try latin.document.bytes(in: 0..<latin.document.count) == [0xFF, 0xC9])
}

@Test func tabsCanBeSpaces() throws {
	let editor = makeEditor("ab\n")
	editor.setIndentation(width: 4, spaces: true)
	_ = try editor.perform(.move(.lineEnd))
	_ = try editor.perform(.tab)
	#expect(content(editor) == "ab  \n")
	_ = try editor.perform(.tab)
	#expect(content(editor) == "ab      \n")
	_ = try editor.perform(.indent)
	#expect(content(editor) == "    ab      \n")
	_ = try editor.perform(.outdent)
	#expect(content(editor) == "ab      \n")
	editor.setIndentation(width: 8, spaces: false)
	_ = try editor.perform(.tab)
	#expect(content(editor) == "ab      \t\n" && editor.tabWidth == 8)
}

@Test func wordsAndLinesAreDeletedFromTheCursor() throws {
	try check("one two| three\n", .delete(to: .wordLeft), "one | three\n")
	try check("one| two\n", .delete(to: .lineEnd), "one|\n")
	try check("one |two\n", .delete(to: .lineStart), "|two\n")
	try check("[one| two\n", .delete(to: .lineEnd), "| two\n")
}

@Test func lineOperationsOfAnyKindKeepTheScreenRight() throws {
	var rng = SplitMix(77)
	let commands: [Command] = [
		.deleteLines, .copyLines, .cutLines, .pasteLines, .overwriteLines, .duplicateLines, .moveLinesUp, .moveLinesDown, .insertLineAbove,
		.insertLineBelow, .joinLines, .removeEmptyLines, .removeAllEmptyLines, .sortLines(descending: false), .toggleComment,
		.changeCase(.snake), .toggleFold, .foldAll, .unfoldAll, .nextEmptyLine, .previousEmptyLine, .undo, .redo, .newline,
		.deleteBackward, .deleteForward, .insert(text: "x"), .tab, .move(.up), .move(.down), .move(.left), .move(.right), .move(.pageDown),
		.move(.documentEnd), .move(.up, extend: true), .move(.down, extend: true), .scrollRows(3), .scrollRows(-2), .delete(to: .wordLeft),
	]
	for round in 0..<(Int(ProcessInfo.processInfo.environment["RAWEDIT_LINE_ROUNDS"] ?? "") ?? 60) {
		var text = ""
		for _ in 0..<Int.random(in: 1...40, using: &rng) {
			text += String(repeating: "\t", count: Int.random(in: 0...3, using: &rng)) + ["one two", "}", "", "long line of words that wraps around", ") {"].randomElement(using: &rng)!
			text += ["\n", "\n", "\n", "\r\n"].randomElement(using: &rng)!
		}
		if Bool.random(using: &rng) { text += "last" }
		let editor = makeEditor(text, columns: 24, rows: 8)
		editor.chooseLanguage(forPath: "x.swift")
		editor.wrap = [.word, .character, .none].randomElement(using: &rng)!
		editor.showsFolding = Bool.random(using: &rng)
		editor.pinnedLines = Bool.random(using: &rng) ? 3 : 0
		let original = content(editor)
		for step in 0..<60 {
			let command = commands.randomElement(using: &rng)!
			_ = try editor.perform(command)
			try checkRender(editor, "round \(round) step \(step) \(command)")
			#expect(editor.folds.hidden.part(holding: editor.cursor) == nil, "round \(round) step \(step) \(command)")
			#expect((0...editor.document.count).contains(editor.cursor))
		}
		while editor.document.canUndo { _ = try editor.perform(.undo) }
		#expect(content(editor) == original, "round \(round)")
	}
}
