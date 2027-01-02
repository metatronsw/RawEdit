import Foundation
import RawEditCore
import Testing

@testable import RawEditEditor

// What helps with code: the blocks beside the text, the line of the cursor, the same words, brackets, indentation.

private let code = """
	import A

	struct One {
		var a = 1

		func b(
			x: Int
		) {
			if x {
				c()
			} else {
				d()
			}
		}
	}

	func last() {
		d()
	}

	"""

private func codeEditor(_ text: String = code, path: String = "x.swift", columns: Int = 60, rows: Int = 30) -> Editor {
	let editor = makeEditor(text, columns: columns, rows: rows)
	editor.chooseLanguage(forPath: path)
	return editor
}

private func offset(of text: String, in editor: Editor) -> Int {
	let all = content(editor)
	return all.utf8.distance(from: all.startIndex, to: all.range(of: text)!.lowerBound)
}

/// Each block as `first-last` row and level, `^` and `v` where it goes on, `>` if it is folded.
private func blocks(_ editor: Editor) throws -> [String] {
	try editor.render().blocks.map {
		"\($0.beginsAbove ? "^" : "")\($0.rows.lowerBound)-\($0.rows.upperBound - 1)\($0.endsBelow ? "v" : "") \($0.level)\($0.isFolded ? ">" : "")"
	}
}

@Test func blocksAreInsideOfEachOther() throws {
	let editor = codeEditor()
	#expect(try blocks(editor).isEmpty)
	editor.foldingStyle = .ribbon
	#expect(editor.showsFolding && editor.gutterWidth == 7)
	// (Parameters are no block; `if` and `else`.)
	#expect(try blocks(editor) == ["2-14 0", "16-18 0", "7-13 1", "8-9 2", "10-12 2"])
	#expect(try editor.render().blockColumns == 4..<7)
	editor.resize(columns: 60, rows: 6)
	try editor.scroll(toOffset: offset(of: "\t) {", in: editor))
	#expect(try blocks(editor) == ["^0-5v 0", "0-5v 1", "1-2 2", "3-5 2"])
	try editor.scroll(toOffset: offset(of: "\t\t\td()", in: editor))
	#expect(try blocks(editor) == ["^0-3 0", "5-5v 0", "^0-2 1", "^0-1 2"])

	// A click on the innermost one folds it, the next one unfolds it, and the view stays.
	let top = editor.topOffset
	try editor.click(column: 5, row: 1)
	#expect(editor.foldCount == 1 && editor.selection == nil)
	editor.resize(columns: 60, rows: 30)
	try editor.scroll(toOffset: 0)
	#expect(try blocks(editor).contains("10-11 2>"))
	try editor.click(column: 5, row: 10)
	#expect(editor.foldCount == 0 && top > 0)
	// Beside the blocks and in the text it is a click like any other.
	try editor.click(column: 6, row: 0)
	#expect(editor.foldCount == 0 && editor.cursor == 0)

	editor.showLineNumbers = false
	#expect(try editor.gutterWidth == 3 && editor.render().blockColumns == 0..<3)
	_ = try editor.perform(.toggleFolding)
	#expect(try editor.foldingStyle == .off && editor.gutterWidth == 0 && blocks(editor).isEmpty)
	_ = try editor.perform(.toggleFolding)
	#expect(editor.foldingStyle == .ribbon)
}

/// As another program does it, that has a text and no file.
@Test func aLanguageThatIsGivenIsEnough() throws {
	let editor = makeEditor(code, columns: 60, rows: 30)
	editor.foldingStyle = .ribbon
	#expect(try blocks(editor).isEmpty && !editor.canAutoIndent)
	editor.fixedLanguage = .swift
	#expect(try blocks(editor).count == 5 && editor.canAutoIndent)
	editor.fixedLanguage = nil
	#expect(try blocks(editor).isEmpty)
}

@Test func foldingFromFarAwayLeavesTheViewThere() throws {
	let editor = codeEditor((0..<100).map { "func f\($0)() {\n\tcall()\n\tcall()\n}\n" }.joined(), rows: 12)
	for style in [FoldingStyle.triangle, .ribbon] {
		editor.foldingStyle = style
		try editor.goTo(offset: 0)
		try editor.scroll(toOffset: offset(of: "func f50()", in: editor))
		_ = try editor.render()
		let top = editor.topOffset
		try editor.click(column: editor.gutterWidth - 2, row: 4)
		_ = try editor.render()
		#expect(editor.topOffset == top && editor.foldCount == 1, "\(style)")
		try editor.foldAll(false)
	}
	// From a line in the middle of it, with its beginning above the view.
	try editor.goTo(offset: 0)
	try editor.scroll(toOffset: offset(of: "func f50()", in: editor) + 20)
	_ = try editor.render()
	try editor.click(column: editor.gutterWidth - 2, row: 0)
	#expect(try screen(editor)[0].contains("func f50() { ⋯"))
}

@Test func headingsHaveBlocksToo() throws {
	let editor = codeEditor("# A\n\ntext\n\n## B\ntext\n## C\ntext\n### D\ntext\n# E\n# F\n", path: "a.md")
	while let job = editor.blockJob() { _ = editor.apply(try job.run()) }
	editor.foldingStyle = .ribbon
	#expect(try blocks(editor) == ["0-9 0", "11-12 0", "4-5 1", "6-9 1", "8-9 2"])
	editor.resize(columns: 60, rows: 3)
	try editor.scroll(toOffset: offset(of: "text\n### D", in: editor))
	#expect(try blocks(editor) == ["^0-2 0", "^0-2 1", "1-2 2"])
}

/// What a view shows of the blocks is what all of them are, cut to the view: whatever is folded, wrapped and scrolled.
@Test func blocksInViewArePartsOfTheWhole() throws {
	var rng = SplitMix(11)
	for round in 0..<60 {
		var text = "", ends: [String] = []
		var depth: Int { ends.count }
		for _ in 0..<80 {
			switch Int.random(in: 0..<10, using: &rng) {
			case 0...2 where depth < 6:
				let line = ["if x {", "call(", "a long line that is wrapped because it is so long {"].randomElement(using: &rng)!
				text += String(repeating: "\t", count: depth) + line + "\n"
				ends.append(line.hasSuffix("(") ? ")" : "}")
			case 3...4 where depth > 0:
				let end = ends.removeLast()
				text += String(repeating: "\t", count: depth) + end
				if end == "}", Bool.random(using: &rng) {
					text += " else {"
					ends.append(end)
				}
				text += "\n"
			case 5: text += ["\n", "\t\n", "#if X\n"].randomElement(using: &rng)!
			default: text += String(repeating: "\t", count: depth) + "value\n"
			}
		}
		while let end = ends.popLast() { text += String(repeating: "\t", count: depth) + end + "\n" }
		if Bool.random(using: &rng) { text.removeLast() }
		let whole = codeEditor(text, columns: 40, rows: 400), part = codeEditor(text, columns: 40, rows: Int.random(in: 1...20, using: &rng))
		for editor in [whole, part] {
			editor.foldingStyle = .ribbon
			editor.wrap = round % 3 == 0 ? .none : .word
		}
		for _ in 0..<Int.random(in: 0..<4, using: &rng) {
			let place = Int.random(in: 0..<text.utf8.count, using: &rng)
			_ = try whole.toggleFold(at: place)
			_ = try part.toggleFold(at: place)
		}
		try whole.goTo(offset: 0)
		try part.goTo(offset: 0)
		let all = try whole.render().blocks
		let rows = whole.cache
		for top in stride(from: 0, to: rows.count, by: 3) {
			try part.scroll(toOffset: rows[top].start)
			let shown = try part.render().blocks
			guard let first = rows.firstIndex(where: { $0.start == part.topOffset }) else { continue }
			let view = first..<min(first + part.height, rows.count)
			let expected = all.filter { $0.rows.overlaps(view) }.map { block -> Frame.Block in
				var block = block
				block.beginsAbove = block.rows.lowerBound < view.lowerBound
				block.endsBelow = block.rows.upperBound > view.upperBound
				let rows = block.rows.clamped(to: view)
				block.rows = rows.lowerBound - first..<rows.upperBound - first
				return block
			}
			#expect(shown == expected, "round \(round), row \(first)\n\(shown)\n\(expected)\n")
			if shown != expected { return }
		}
	}
}

/// Each part that can be folded, as its first line and the one that closes it, counted from 1.
private func folds(_ text: String, _ path: String) throws -> [String] {
	let editor = codeEditor(text, path: path), rules = try #require(editor.blockRules)
	let bytes = Array(text.utf8)
	func line(_ offset: Int) -> Int { bytes[..<offset].reduce(1) { $0 + ($1 == 0x0A ? 1 : 0) } }
	return try editor.allFoldableBlocks(rules).map { "\(line($0.lowerBound) - 1)-\(line($0.upperBound))" }
}

@Test func onlyWhatIsBetweenBracketsFolds() throws {
	// Parameters, a chain of calls and `case` are indented and are no blocks.
	#expect(try folds("""
		func a(
			x: Int
		) {
			let b = c
				.d()
				.e()
			switch x {
			case 1:
				f()
			default: break
			}
		}
		""", "a.swift") == ["3-12", "7-11"])
	// Blocks that are not indented, or not as they should be, and brackets in lines of their own.
	#expect(try folds("""
		int main()
		{
		if (a) {
		b();
		}
		   else {
		c();
		 }
		}
		""", "a.c") == ["2-9", "3-5", "6-8"])
	// In strings and comments they do not count.
	#expect(try folds("""
		let a = "{"
		// {
		/* {
		   { */
		let b = \"\"\"
			{
			\"\"\"
		func c() { /* } */
			d("}")
		}
		let e = { 1 }
		struct F {
		}
		""", "a.swift") == ["8-10"])
	// Both parts of an `#if` begin the same block.
	#expect(try folds("""
		#if A
		void a() {
		#else
		void b() {
		#endif
			c();
		}
		void d() {
			e();
		}
		""", "a.c") == ["4-7", "8-10"])
	#expect(try folds("{\n\"a\": [\n1,\n2\n],\n\"b\": [{\n\"c\": 1\n}, {\n\"d\": \"]\"\n}]\n}", "a.json") == ["1-11", "2-5", "6-10", "8-10"])
	#expect(try folds("a {\n  b: c;\n}\n@media x {\na {\nb: c\n}\n}\n", "a.css") == ["1-3", "4-8", "5-7"])
	#expect(try folds("<div>\n<p>\na\n<br>\n</p>\n<ul>\n<li>a\nb\n<li>c\n</ul>\n<style>\na {\nb: c\n}\n</style>\n</div>\n", "a.html") == [
		"1-16", "2-5", "6-10", "7-9", "11-15", "12-14",
	])
	// Where the indentation is the sign, it still is.
	let python = codeEditor("def a():\n\tb()\n\tc()\n\nd()\n", path: "a.py")
	python.foldingStyle = .ribbon
	#expect(try blocks(python) == ["0-2 0"])
	let wide = codeEditor("func a() {\nb()\nc()\n}\n")
	wide.foldingStyle = .triangle
	#expect(try screen(wide).prefix(3).map { $0.contains("\u{25BE}") } == [true, false, false])
}

/// Against going through the whole text, in the middle of a large one, and while it is edited.
@Test func blocksStayRightWhileTheTextChanges() throws {
	var rng = SplitMix(5)
	let pieces = ["if a {\n", "}\n", "} else {\n", "b(\n", ")\n", "c\n", "\n", "\t\td { e }\n", "// {\n", "\"}\"\n", "{ {\n", "} }\n", "/*\n", "*/\n", "#if A\n", "#else\n", "#endif\n"]
	for round in 0..<12 {
		let text = (0..<(round % 3 == 0 ? 20_000 : 60)).map { _ in pieces.randomElement(using: &rng)! }.joined()
		let editor = codeEditor(text, rows: 20)
		editor.foldingStyle = .ribbon
		for _ in 0..<15 {
			let place = Int.random(in: 0...editor.document.count, using: &rng)
			if Bool.random(using: &rng) { try editor.scroll(toOffset: place) } else { try editor.goTo(offset: place) }
			_ = try editor.render()
			_ = try editor.perform([.insert(text: "{"), .insert(text: "}"), .deleteBackward, .newline, .insert(text: "/*"), .undo, .deleteLines].randomElement(using: &rng)!)
			let shown = try editor.render().blocks
			let fresh = codeEditor(content(editor), rows: 20)
			fresh.foldingStyle = .ribbon
			try fresh.scroll(toOffset: editor.topOffset)
			#expect(try fresh.topOffset != editor.topOffset || fresh.render().blocks == shown, "round \(round)")
			if let block = shown.first(where: { !$0.beginsAbove && !$0.endsBelow }) {
				let rules = try #require(editor.blockRules)
				#expect(try editor.foldableBlock(at: block.start, rules) != nil, "round \(round)")
			}
		}
	}
}

/// On the code of this project, which is indented right: a line that ends in `{` and has its `}` below, at the same
/// column, is a block, and nothing else is.
@Test func blocksOfThisProjectAreFound() throws {
	let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
	var count = 0, others: [String] = []
	for folder in ["RawEditKit/Sources", "RawEditViews/Sources", "Sources"] {
		let files = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
		while let file = files?.nextObject() as? URL {
			guard file.pathExtension == "swift", let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
			let editor = codeEditor(text)
			let found = try editor.allFoldableBlocks(try #require(editor.blockRules))
			var expected: [Range<Int>] = []
			var open: [(indent: Int, next: Int)] = []
			var at = 0
			for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
				let blank = line.prefix { $0 == " " || $0 == "\t" }, next = at + line.utf8.count + 1
				// (Some lines are indented by spaces, those around them by tabs.)
				let indent = blank.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
				let code = line.dropFirst(blank.count).replacingOccurrences(of: " +// .*$", with: "", options: .regularExpression)
				if code.hasPrefix("}"), let index = open.lastIndex(where: { $0.indent == indent }) {
					if open[index].next < at { expected.append(open[index].next..<at) }
					open.removeLast(open.count - index)
				}
				if code.hasSuffix("{") || code.range(of: "\\{ [^{}]*\\bin$", options: .regularExpression) != nil, !code.hasPrefix("//") { open.append((indent, next)) }
				at = next
			}
			expected.sort { $0.lowerBound < $1.lowerBound }
			let wrong = Set(found).symmetricDifference(expected).map { text.utf8.prefix($0.lowerBound).split(separator: 10, omittingEmptySubsequences: false).count - 1 }.sorted()
			count += found.count
			for line in wrong { others.append("\(file.lastPathComponent):\(line)") }
		}
	}
	// (Code in a string, and a few conditions whose `{` is in a line that is not indented like its `}`.)
	#expect(count > 1000 && others.count < 15, "\(count), \(others)")
}

@Test func theLineOfTheCursorIsKnownWithAllItsRows() throws {
	let editor = makeEditor("one\ntwo " + String(repeating: "words ", count: 20) + "\nthree\n", columns: 30, rows: 10)
	editor.showLineNumbers = false
	#expect(try editor.render().cursorLine == nil)
	editor.marksCursorLine = true
	#expect(try editor.render().cursorLine == 0..<1)
	_ = try editor.perform(.move(.down))
	let rows = try #require(try editor.render().cursorLine)
	#expect(rows.lowerBound == 1 && rows.count > 3)
	_ = try editor.perform(.move(.lineEnd))
	_ = try editor.perform(.move(.lineEnd))
	#expect(try editor.render().cursorLine == rows)
	// What is selected in it does not matter, several lines do.
	_ = try editor.perform(.move(.left, extend: true))
	#expect(try editor.render().cursorLine == rows)
	editor.selectAll()
	#expect(try editor.render().cursorLine == nil)
	// Partly in view, and not at all.
	try editor.goTo(offset: 5)
	editor.resize(columns: 30, rows: 2)
	try editor.scroll(toOffset: editor.cache[2].start)
	#expect(try editor.render().cursorLine == 0..<2)
	editor.resize(columns: 30, rows: 10)
	try editor.setMode(.hex)
	#expect(try editor.render().cursorLine?.count == 1)
}

private func words(_ editor: Editor) throws -> [String] {
	let frame = try editor.render()
	return frame.words.map { span in
		let text = frame.text(row: span.row)
		return "\(span.row):\(span.columns.lowerBound) " + String(text.unicodeScalars.dropFirst(span.columns.lowerBound).prefix(span.columns.count).map(Character.init))
	}
}

@Test func theSameWordsLightUp() throws {
	let editor = makeEditor("szó és „szó” szóval\nárszó szó2 szó_ szó\n12 12\nalone\n", columns: 40, rows: 10)
	editor.showLineNumbers = false
	#expect(try words(editor).isEmpty)
	#expect(try editor.markWord())
	#expect(try words(editor) == ["0:0 szó", "0:8 szó", "1:16 szó"])
	#expect(try !editor.markWord(), "nothing new")
	// As long as the cursor is at the word, also behind it.
	try editor.goTo(offset: 4)
	#expect(try words(editor).count == 3)
	_ = try editor.perform(.move(.right))
	#expect(try words(editor).isEmpty)
	try editor.goTo(offset: 4)
	#expect(try editor.markWord() && words(editor).count == 3)
	_ = try editor.perform(.insert(text: "k"))
	#expect(try words(editor).isEmpty && editor.markWord() && words(editor).isEmpty, "it is alone")
	_ = try editor.perform(.undo)
	// A selected word counts, a part of one does not; nor do numbers, and a word that is alone is not lit up.
	try editor.select(0..<4)
	#expect(try editor.markWord() && words(editor).count == 3)
	try editor.select(0..<2)
	#expect(try editor.markWord() && words(editor).isEmpty)
	for text in ["12 12", "alone", " és"] {
		try editor.goTo(offset: offset(of: text, in: editor))
		_ = try editor.markWord()
		#expect(try words(editor).isEmpty || text == " és", "\(text)")
	}
	#expect(editor.unmarkWord() && !editor.unmarkWord())
}

@Test func wordsLightUpInEveryKindOfRow() throws {
	// Wrapped in the middle of the word.
	let editor = makeEditor("name " + String(repeating: "x", count: 13) + " name\n" + "name\n", columns: 20, rows: 10)
	editor.showLineNumbers = false
	editor.wrap = .character
	_ = try editor.markWord()
	#expect(try words(editor) == ["0:0 name", "0:19 n", "1:0 ame", "2:0 name"])
	// Folded, and in a very long line, also where it is cut off.
	let code = codeEditor("func name() {\n\tname()\n}\nname()\n" + String(repeating: "abc name ", count: 2000), columns: 40, rows: 12)
	code.showLineNumbers = false
	code.wrap = .none
	try code.goTo(offset: 5)
	_ = try code.markWord()
	#expect(try words(code) == ["0:5 name", "1:4 name", "3:0 name", "4:4 name", "4:13 name", "4:22 name", "4:31 name"])
	_ = try code.toggleFold(at: 0)
	try code.goTo(offset: 5)
	_ = try code.markWord()
	#expect(try words(code).prefix(3) == ["0:5 name", "2:0 name", "3:4 name"])
	for column in [6, 900, 5001] {
		code.scroll(columns: column - code.horizontalScroll)
		let frame = try code.render()
		for span in frame.words where span.row == 3 && span.columns.lowerBound > 0 && span.columns.upperBound < 40 { #expect(span.columns.count == 4) }
		#expect(frame.words.filter { $0.row == 3 }.count >= 4, "\(column)")
	}
}

private func type(_ text: String, _ editor: Editor) throws {
	for character in text {
		switch character {
		case "\n": _ = try editor.perform(.newline)
		case "<": _ = try editor.perform(.deleteBackward)
		case "←": _ = try editor.perform(.move(.left))
		case "→": _ = try editor.perform(.move(.right))
		default: _ = try editor.perform(.insert(text: String(character)))
		}
	}
}

@Test func bracketsComeInPairs() throws {
	/// What becomes of keys typed at the `|` of a text.
	func typed(_ keys: String, in text: String = "|", on: Bool = true) throws -> String {
		let parts = text.components(separatedBy: "|")
		let editor = makeEditor(parts.joined())
		editor.closesBrackets = on
		try editor.goTo(offset: parts[0].utf8.count)
		try type(keys, editor)
		var all = Array(content(editor).utf8)
		all.insert(0x7C, at: editor.cursor)
		return String(decoding: all, as: UTF8.self)
	}
	#expect(try typed("(", on: false) == "(|")
	#expect(try typed("(") == "(|)" && typed("f(a)b") == "f(a)b|" && typed("([{") == "([{|}])" && typed("([{}])") == "([{}])|")
	// Typed twice where only one came along; and one that was there before.
	#expect(try typed("())") == "())|" && typed(")", in: "(|)") == "()|)")
	#expect(try typed("(<") == "|" && typed("((<<") == "|" && typed("(a<<") == "|" && typed("<", in: "(|)") == "|)")
	// In front of a word, and where the closing one waits already.
	#expect(try typed("(", in: "|word") == "(|word" && typed("(", in: "a|)") == "a(|)" && typed("(", in: "f(|)") == "f((|))")
	#expect(try typed("(", in: "| word") == "(|) word")
	#expect(try typed("{\n") == "{\n\t|\n}" && typed("{\nx", in: "\t  a |\n") == "\t  a {\n\t  \tx|\n\t  }\n")
	#expect(try typed("{\n}") == "{\n\t}|\n}", "the closing one is on another line")
	#expect(try typed("(←→)") == "()|")
	#expect(try typed("(é)") == "(é)|")
}

@Test func aBracketAndWhatIsTypedInItAreOneStep() throws {
	let editor = makeEditor("")
	editor.closesBrackets = true
	try type("f(ab)c", editor)
	#expect(content(editor) == "f(ab)c")
	_ = try editor.perform(.undo)
	#expect(content(editor).isEmpty && editor.broughtBrackets.isEmpty)
	_ = try editor.perform(.redo)
	#expect(content(editor) == "f(ab)c")
	// Not in the hex view, over a selection or while overwriting; pasted text is as it is.
	editor.selectAll()
	try type("(", editor)
	#expect(content(editor) == "(")
	_ = try editor.perform(.paste(bytes: Array("{".utf8)))
	#expect(content(editor) == "({")
	editor.overwrite = true
	try type("[", editor)
	#expect(content(editor) == "({[")
}

@Test func bracketsAreNotLostInRandomEdits() throws {
	var rng = SplitMix(5)
	for _ in 0..<40 {
		let editor = makeEditor("a (b) {c}\n", columns: 20, rows: 5)
		editor.closesBrackets = true
		for _ in 0..<60 {
			let commands: [Command] = [
				.insert(text: "("), .insert(text: ")"), .insert(text: "{"), .insert(text: "}"), .insert(text: "x"), .newline, .deleteBackward,
				.deleteForward, .move(.left), .move(.right), .move(.up), .move(.left, extend: true), .undo, .redo, .toggleHex, .toggleHex,
			]
			_ = try editor.perform(commands.randomElement(using: &rng)!)
			let bytes = try editor.document.bytes(in: 0..<editor.document.count)
			for pair in editor.broughtBrackets {
				#expect(bytes.indices.contains(pair.close) && [0x28, 0x5B, 0x7B].contains(bytes[pair.open]) && [0x29, 0x5D, 0x7D].contains(bytes[pair.close]))
			}
			_ = try editor.render()
		}
	}
}

@Test func whatIsInsideOfBracesIsSelected() throws {
	/// What is selected after each of so many times, with the cursor at the `|`.
	func selected(_ text: String, _ times: Int = 1, path: String? = "a.swift") throws -> [String] {
		let parts = text.components(separatedBy: "|"), editor = makeEditor(parts.joined())
		editor.chooseLanguage(forPath: path)
		try editor.goTo(offset: parts[0].utf8.count)
		return try (0..<times).map { _ in
			guard try editor.selectBlock() else { return editor.notice?.code == .noBlock ? "-" : "?" }
			return String(decoding: try editor.copy() ?? [], as: UTF8.self)
		}
	}
	#expect(try selected("a { b { c| } d }", 3) == [" c ", " b { c } d ", "-"])
	#expect(try selected("a { b { c } |d }", 2) == [" b { c } d ", "-"])
	#expect(try selected("|a { b }") == ["-"] && selected("a { b } |c") == ["-"] && selected("") == ["-"])
	// Right beside a bracket, on either side of it; nothing is in an empty pair.
	for text in ["a { b |{ c } }", "a { b {| c } }", "a { b { c |} }", "a { b { c }| }"] { #expect(try selected(text) == [" c "], "\(text)") }
	#expect(try selected("a { b {|} }") == [" b {} "])
	// Over lines, with other brackets, and what only looks like one.
	#expect(try selected("f {\n\tif x {\n\t\ty([|1])\n\t}\n}\n", 2) == ["\n\t\ty([1])\n\t", "\n\tif x {\n\t\ty([1])\n\t}\n"])
	#expect(try selected("{ \"}\" /* } */ |a // }\n \"{\" }") == [" \"}\" /* } */ a // }\n \"{\" "])
	#expect(try selected("a {\r\n\té|\r\n}\r\n") == ["\r\n\té\r\n"])
	#expect(try selected("<p>{</p><style>a { b|: c }</style>", path: "a.html") == [" b: c "])
	// Text of no known kind: every bracket counts.
	#expect(try selected("it's { a // |b } \"", path: nil) == [" a // b "] && selected("f() { it's |\n}", path: "a.sh") == [" it's \n"])
	#expect(try selected("} } |a { b }") == ["-"] && selected("{ { |a }") == [" a "])
	// A selection in it, one that reaches out of it, and the view.
	let editor = codeEditor(rows: 6)
	try editor.select(offset(of: "c()", in: editor)..<offset(of: "} else", in: editor) + 3)
	try editor.scroll(toOffset: offset(of: "\t) {", in: editor))
	_ = try editor.render()
	let top = editor.topOffset
	_ = try editor.perform(.selectBlock)
	_ = try editor.render()
	#expect(editor.topOffset == top && editor.selection?.lowerBound == offset(of: "\n\t\tif x", in: editor))
	try editor.setMode(.hex)
	#expect(try !editor.selectBlock() && !editor.state(of: .selectBlock).isAvailable)
}

/// The same as counting brackets by hand, wherever the cursor is; in parts that are read one after the other too.
@Test func bracesAreFoundInTextsOfAnySize() throws {
	var rng = SplitMix(7)
	var text: [UInt8] = []
	while text.count < 3000 { text += Array(["{", "}", "{", "}", "a", "\n", " b"].randomElement(using: &rng)!.utf8) }
	let editor = makeEditor(String(decoding: text, as: UTF8.self))
	for _ in 0..<300 {
		let place = Int.random(in: 0...text.count, using: &rng)
		// (Beside a bracket another rule holds.)
		if place > 0, text[place - 1] == 0x7D || (place < text.count && text[place] == 0x7B) { continue }
		func end(_ places: [Int], opens: UInt8, closes: UInt8) -> Int? {
			var depth = 0
			for at in places {
				if text[at] == opens { depth += 1 }
				if text[at] == closes { if depth == 0 { return at } else { depth -= 1 } }
			}
			return nil
		}
		let open = end(Array((0..<place).reversed()), opens: 0x7D, closes: 0x7B), close = end(Array(place..<text.count), opens: 0x7B, closes: 0x7D)
		guard let open, let close, close > open + 1 else { continue }
		#expect(try editor.part(around: place..<place, isUnit: false) == open + 1..<close, "\(place)")
	}
	// Megabytes before and after it, in lines and in a single one.
	let lines = makeEditor("{\n" + String(repeating: "\t{ \"a\": \"}\" }\n", count: 200_000) + "}\n")
	lines.chooseLanguage(forPath: "a.json")
	let line = makeEditor("[" + String(repeating: "{\"a\":{\"b\":\"{\"}},", count: 200_000) + "0]")
	line.chooseLanguage(forPath: "a.json")
	for (editor, head, size, inside) in [(lines, 2, 14, 2..<12), (line, 1, 16, 6..<13)] {
		for part in [0, 100_000, 199_999] {
			let start = head + part * size, place = start + inside.lowerBound + 3
			#expect(try editor.part(around: place..<place, isUnit: false) == start + inside.lowerBound..<start + inside.upperBound, "\(size), \(part)")
		}
	}
}

/// What is selected after each of so many times, with the cursor at the `|`.
private func units(_ text: String, _ path: String, _ times: Int = 1) throws -> [String] {
	let parts = text.components(separatedBy: "|"), editor = makeEditor(parts.joined())
	editor.chooseLanguage(forPath: path)
	while let job = editor.blockJob() { editor.apply(try job.run()) }
	try editor.goTo(offset: parts[0].utf8.count)
	return try (0..<times).map { _ in
		guard try editor.selectUnit() else { return editor.notice?.code == .noUnit ? "-" : "?" }
		return String(decoding: try editor.copy() ?? [], as: UTF8.self)
	}
}

@Test func unitsOfSwiftAreSelected() throws {
	let inner = "\t/// Does it.\n\t/// Twice.\n\t@discardableResult\n\tpublic func b<T>(_ x: T = [1]) throws -> [Int]\n\twhere T: P {\n\t\tif x { y.map { $0 } }\n\t}\n"
	let outer = "// Not of it.\n\n/** A\n * thing. */\n@MainActor\nfinal class A: B {\n\tlet z = 1\n\n" + inner + "}\n"
	let whole = String(outer.dropFirst("// Not of it.\n\n".count))
	func at(_ place: String, _ text: String) -> String { text.replacingOccurrences(of: place, with: "|" + place) }
	// From inside of other brackets, from the header, from the comment.
	for place in ["$0", "y.map", "where", "Twice", "@disc"] { #expect(try units(at(place, outer), "a.swift", 3) == [inner, whole, "-"], "\(place)") }
	for place in ["let z", "thing", "final"] { #expect(try units(at(place, outer), "a.swift", 2) == [whole, "-"], "\(place)") }
	#expect(try units(at("Not", outer), "a.swift") == ["-"] && units("", "a.swift") == ["-"])

	func one(_ text: String, line: Int = #line) throws {
		let clean = text.replacingOccurrences(of: "|", with: "")
		#expect(try units("import X\n\n" + text + "\nlet last = 1\n", "a.swift") == [clean], "line \(line)")
	}
	try one("init?(a: Int) { | }\n")
	try one("struct S { var |x = 1 } // one line\n")
	try one("private(set) var a: Int {\n\tget { |1 }\n}\n")
	try one("var a = 1 {\n\tdidSet { |b() }\n}\n")
	try one("extension A where B == C {\n|}\n")
	try one("static func == (a: A, b: A) -> Bool { |true }\n")
	try one("indirect enum E {\n\tcase a(|Int)\n}\n")
	try one("#if os(macOS)\nactor A {|}\n#endif\n".replacingOccurrences(of: "#if os(macOS)\n", with: "").replacingOccurrences(of: "#endif\n", with: ""))
	try one("func f() {\n\tlet s = \"}\" // }\n\t|g()\n}\n")
	// None of these is a unit.
	for text in ["let a = b.map { |1 }\n", "if a { |b }\n", "a.forEach { |b }\n", "let x = { |1 }()\n", "for a in b { |c }\n", "switch a { case 1: |b }\n", "do { |a } catch { b }\n"] {
		#expect(try units(text, "a.swift") == ["-"], "\(text)")
	}
	// Two in one line: only itself.
	#expect(try units("func a() { |1 } ; func b() {}\n", "a.swift") == ["func a() { 1 } ;"])
	// No end of line at the end; CRLF.
	#expect(try units("class A {\n}|", "a.swift") == ["class A {\n}"])
	#expect(try units("/// x\r\nclass A {\r\n|}\r\nb\r\n", "a.swift") == ["/// x\r\nclass A {\r\n}\r\n"])
}

@Test func unitsOfOtherLanguagesAreSelected() throws {
	func one(_ text: String, _ path: String, before: String = "", after: String = "", line: Int = #line) throws {
		let clean = text.replacingOccurrences(of: "|", with: "")
		#expect(try units(before + text + after, path) == [clean], "line \(line)")
	}
	// JavaScript and TypeScript
	try one("/** Does it. */\nexport async function a(b) {\n  if (b) { |c() }\n}\n", "a.js", before: "x()\n", after: "y()\n")
	try one("  async b(c, d = {}) {\n    |e\n  }\n", "a.js", before: "class A {\n", after: "}\n")
	try one("  get b() { |return 1 }\n", "a.js", before: "class A {\n", after: "}\n")
	try one("const a = async (b) => {\n  |c\n};\n", "a.js", before: "x()\n", after: "y()\n")
	try one("const a = function () {\n  |c\n}\n", "a.js", before: "x()\n", after: "y()\n")
	try one("  b: function () { |c },\n", "a.js", before: "const o = {\n", after: "  d: 1\n}\n")
	try one("export interface A<T> extends B {\n  |c: T\n}\n", "a.ts", before: "x()\n", after: "y()\n")
	try one("type A = {\n  |c: 1\n}\n", "a.ts", before: "x()\n", after: "y()\n")
	try one("@Component({ a: 1 })\nexport class A {\n  |c = 1\n}\n", "a.ts", before: "x()\n", after: "y()\n")
	for text in ["if (a) { |b }\n", "a.map((b) => { |c })\n", "const a = { b: |1 }\n", "while (a) { |b }\n", "try { |a } catch (e) { b }\n"] {
		#expect(try units(text, "a.js") == ["-"], "\(text)")
	}
	// C and its relatives
	try one("/** Adds. */\nstatic int add(int a, int b)\n{\n\tfor (;;) { |a++; }\n\treturn a;\n}\n", "a.c", before: "int x;\n\n", after: "\nint y;\n")
	try one("typedef struct point {\n\tint |x;\n} point_t;\n", "a.c", before: "int x;\n", after: "int y;\n")
	try one("struct A : B {\n|};\n", "a.cpp", before: "int x;\n", after: "int y;\n")
	try one("void A::b() const {\n\t|c();\n}\n", "a.cpp", before: "int x;\n", after: "int y;\n")
	try one("\tint b() { |return 1; }\n", "a.cpp", before: "class A {\npublic:\n", after: "};\n")
	try one("- (void)run:(int)a {\n\t|c();\n}\n", "a.m", before: "@implementation A\n", after: "@end\n")
	try one("    @Override\n    public void b() throws C {\n        |d();\n    }\n", "a.java", before: "class A {\n", after: "}\n")
	try one("func (a *A) B() error {\n\t|c()\n}\n", "a.go", before: "var x = 1\n", after: "var y = 1\n")
	try one("// B does it.\nfunc B() {\n\t|c()\n}\n", "a.go", before: "var x = 1\n\n", after: "var y = 1\n")
	try one("#[derive(Debug)]\npub struct A {\n    |b: i32,\n}\n", "a.rs", before: "use x;\n", after: "use y;\n")
	for text in ["if (a) { |b; }\n", "int a[] = { |1 };\n", "for (;;) { |b; }\n", "else { |b; }\n"] { #expect(try units(text, "a.c") == ["-"], "\(text)") }
	// CSS
	#expect(try units("b { c: d }\n@media (x) {\n  a:hover, p {\n    |c: d;\n  }\n}\n", "a.css", 3)
		== ["  a:hover, p {\n    c: d;\n  }\n", "@media (x) {\n  a:hover, p {\n    c: d;\n  }\n}\n", "-"])
	// HTML: elements, one that has no end, one in a line with others; rules and functions in it
	#expect(try units("<ul>\n  <li>a <b>|c</b> d</li>\n  <li>e\n</ul>\n", "a.html", 4)
		== ["<b>c</b>", "  <li>a <b>c</b> d</li>\n", "<ul>\n  <li>a <b>c</b> d</li>\n  <li>e\n</ul>\n", "-"])
	#expect(try units("<p>\n<img sr|c=\"a>b\">\n</p>\n", "a.html") == ["<img src=\"a>b\">\n"])
	#expect(try units("<style>\na { |b: c }\n</style>\n", "a.html", 2) == ["a { b: c }\n", "<style>\na { b: c }\n</style>\n"])
	#expect(try units("<script>\nfunction a() { |b }\n</script>\n", "a.html", 2) == ["function a() { b }\n", "<script>\nfunction a() { b }\n</script>\n"])
	#expect(try units("<a>\n  <b c=\"|d\"/>\n</a>\n", "a.xml", 2) == ["  <b c=\"d\"/>\n", "<a>\n  <b c=\"d\"/>\n</a>\n"])
	// Markdown
	#expect(try units("# A\n\n## B\n\n|text\n\n### C\n\n## D\n", "a.md", 3) == ["## B\n\ntext\n\n### C\n\n", "# A\n\n## B\n\ntext\n\n### C\n\n## D\n", "-"])
	#expect(try units("|text\n\n# A\n", "a.md") == ["-"])
	// Where there is none, and where it is not offered.
	for path in ["a.json", "a.txt", "a.py", "a.conf"] {
		let editor = makeEditor("a { b }")
		editor.chooseLanguage(forPath: path)
		#expect(try !editor.selectUnit() && !editor.state(of: .selectUnit).isAvailable, "\(path)")
	}
}

/// In this project's own code: what begins with such a word goes on to the next `}` that is indented as far.
@Test func unitsOfThisProjectAreFound() throws {
	let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
	let words = ["func ", "struct ", "class ", "enum ", "extension ", "init(", "protocol "]
	var count = 0, wrong: [String] = []
	for folder in ["RawEditEditor", "RawEditSession", "RawEditText", "RawEditCore"] {
		for file in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Sources/" + folder), includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
			let text = try String(contentsOf: file, encoding: .utf8), editor = makeEditor(text)
			guard text.utf8.count < 120_000, !text.contains("\"\"\"") else { continue }
			editor.chooseLanguage(forPath: file.path)
			let lines = text.components(separatedBy: "\n")
			var starts = [0]
			for line in lines { starts.append(starts.last! + line.utf8.count + 1) }
			for (index, line) in lines.enumerated() where index % 3 == 0 || lines.count < 400 {
				let blanks = line.prefix { $0 == " " || $0 == "\t" }, rest = line.dropFirst(blanks.count)
				var bare = Substring(rest)
				for word in ["public ", "private ", "package ", "static ", "final ", "mutating ", "fileprivate "] where bare.hasPrefix(word) { bare = bare.dropFirst(word.count) }
				guard words.contains(where: { bare.hasPrefix($0) }), line.hasSuffix("{") else { continue }
				// (Some are indented by tabs in one line and by spaces in the other.)
				func wide(_ text: Substring) -> String { text.replacingOccurrences(of: "\t", with: "    ") }
				guard let end = lines[(index + 1)...].firstIndex(where: { $0.hasSuffix("}") && wide($0[...]) == wide(blanks) + "}" }) else { continue }
				count += 1
				let place = starts[index] + line.utf8.count
				let unit = try editor.part(around: place..<place, isUnit: true)
				// (It begins earlier with its comment.)
				if unit?.upperBound != starts[end + 1] || (unit?.lowerBound ?? .max) > starts[index] { wrong.append("\(file.lastPathComponent):\(index + 1)") }
			}
		}
	}
	print("\(count) units, wrong: \(wrong)")
	#expect(count > 300 && wrong.isEmpty)
}

// MARK: Automatic indentation

private func indented(_ text: String, path: String = "a.swift", tab: Int = 4, spaces: Bool = false) throws -> String {
	let editor = codeEditor(text, path: path)
	editor.setIndentation(width: tab, spaces: spaces)
	editor.selectAll()
	try editor.autoIndentLines()
	return content(editor)
}
private func flat(_ text: String) -> String {
	text.components(separatedBy: "\n").map { String($0.drop { $0 == "\t" || $0 == " " }) }.joined(separator: "\n")
}
/// That this is what becomes of the text when its indentation is lost.
private func check(_ text: String, _ path: String, line: Int = #line) throws {
	let new = try indented(flat(text), path: path)
	#expect(new == text, "line \(line), \(path):\n\(new)")
	#expect(try indented(text, path: path) == text, "line \(line), \(path)")
}

@Test func linesAreIndentedByTheirBrackets() throws {
	try check("""
		@main
		struct A: View {
			let text = "} not an end {" // nor here }
			/* nor } */
			var body: some View {
				List(items) { item in
					Text("\\(item.name["x"]) {")
						.font(.body)
						.onTap {
							print(item)
						}
				}
			}

			func long(
				a: Int,
				b: [Int] = [
					1,
					2,
				]
			) -> Int {
				guard let a = b,
					let c = d
				else { return 1 }
				let sum = a
					+ b
				let other =
					a * 2
				switch a {
				case 1, 2: return 3
				case .some(let x)
					where x > 1:
					call()
					if x { y() }
				@unknown default:
					break
				}
				if a < b && c > d {
					go()
				} else if b {
					stop()
				}
				foo(a, { b in
					c()
				})
				return /[(]/.match(x)
			}
			enum E {
				case a
				case b(Int)
			}
		#if DEBUG
			var debug = [".a", ".b"].map { $0 }
		#endif
		}

		""", "a.swift")
	try check("""
		int main(int argc, char **argv)
		{
			char c = '{';
			if (argc > 1)
				return 1;
			else
				x();
			for (;;) {
				switch (c) {
				case '}':
					break;
				default:
					c = a ||
						b;
				}
			}
		}

		""", "a.c")
	try check("""
		const a = {
			b: 1,
			c: [
				`text } \\` {`,
			],
			d: x => {
				switch (x) {
					case 1:
						return fetch(x)
							.then(y => {
								z(y)
							})
					default:
						return /\\{[/]/
				}
			},
		}

		""", "a.js")
	try check("""
		function A() {
			const n = a < b ? 1 : 2
			return (
				<div
					className="a"
					onClick={() => {
						go()
					}}
				>
					<p>It's {n}</p>
					{list.map(x => (
						<Item key={x} />
					))}
					<>
						text
					</>
				</div>
			)
		}

		""", "a.jsx")
	try check("""
		a,
		b > c {
			color: red;
			background: url(a//b);
			font: a,
				b;
		}
		@media (x) {
			a {
				b: c;
			}
		}

		""".replacingOccurrences(of: "\t\tb;", with: "\tb;"), "a.css")
	try check("""
		{
			"a": [
				1,
				{
					"b": "]"
				}
			]
		}

		""", "a.json")
	try check("""
		<!DOCTYPE html>
		<div class="a">
			<br>
			<img src="a>b">
			<ul>
				<li>one
				<li>two
					<b>x</b>
				</li>
			</ul>
			<!-- <div> -->
			<script>
				if (a < b) {
					c("</div>")
				}
			</script>
			<p>a { b</p>
		</div>

		""", "a.html")
	try check("<a>\n\t<b c=\"1\"/>\n\t<d:e>\n\t\tx\n\t</d:e>\n</a>\n", "a.xml")
}

@Test func textInStringsAndCommentsKeepsItsSpaces() throws {
	let wrong = "func a() {\nlet b = \"\"\"\n  one\n    two\n  \"\"\"\n/*\n * c\n   d }\n */\nx()\n}\n"
	#expect(try indented(wrong) == "func a() {\n\tlet b = \"\"\"\n\t  one\n\t    two\n\t  \"\"\"\n\t/*\n\t * c\n\t   d }\n\t */\n\tx()\n}\n")
	#expect(try indented("a(`\n  x\n`,\nb)\n", path: "a.js") == "a(`\n  x\n`,\n\tb)\n")
	#expect(try indented("<div>\n<pre>\n  x\n</pre>\n</div>\n", path: "a.html") == "<div>\n\t<pre>\n  x\n</pre>\n</div>\n")
}

@Test func linesGoWithTheTextBeforeThem() throws {
	// Two spaces, whatever is set; the cursor stays in its text.
	let editor = codeEditor("a {\n  b {\n    c\n  }\n}\nd {\n      e\n f\n}\n")
	try editor.goTo(offset: offset(of: "e\n f", in: editor))
	#expect(try editor.autoIndentLines())
	#expect(content(editor).hasSuffix("d {\n  e\n f\n}\n"))
	#expect(editor.cursor == offset(of: "e\n f", in: editor) && editor.selection == nil)
	_ = try editor.perform(.move(.down))
	_ = try editor.perform(.move(.lineStart))
	_ = try editor.perform(.autoIndent)
	#expect(content(editor).hasSuffix("d {\n  e\n  f\n}\n") && editor.cursor == offset(of: "f\n}", in: editor))
	#expect(try !editor.autoIndentLines())
	_ = try editor.perform(.undo)
	_ = try editor.perform(.undo)
	#expect(content(editor).hasSuffix("d {\n      e\n f\n}\n"))
	// An empty line by itself, but not among others.
	let empty = codeEditor("a {\n\n}\n")
	try empty.goTo(offset: 4)
	#expect(try empty.autoIndentLines() && content(empty) == "a {\n\t\n}\n" && empty.cursor == 5)
	#expect(try indented("a {\n\nb\n}\n") == "a {\n\n\tb\n}\n")
	// A selection stays on its text; CR LF and the end without a line feed are no trouble.
	let other = codeEditor("a {\r\nb\r\n  c")
	try other.select(5..<11)
	#expect(try other.autoIndentLines() && content(other) == "a {\r\n\tb\r\n\tc")
	#expect(try other.copy().map { String(decoding: $0, as: UTF8.self) } == "\tb\r\n\tc" || other.selection == 5..<12)
}

@Test func whatHasNoBracketsIsLeftAlone() throws {
	for (path, text) in [("a.py", "if a:\n    b\nc\n"), ("a.md", "- a\n  - b\n"), ("a.txt", "one (\n   two\n"), ("a.yaml", "a:\n  b: 1\n"), ("a.sh", "if a; then\n  b\nfi\n")] {
		let editor = codeEditor(text, path: path)
		editor.selectAll()
		#expect(try !editor.autoIndentLines() && content(editor) == text && editor.notice?.code == .noAutoIndent, "\(path)")
		#expect(!editor.state(of: .autoIndent).isAvailable)
	}
	#expect(codeEditor().state(of: .autoIndent).isAvailable)
	_ = try indented("}}})\n]\n{{{", path: "a.swift")
	_ = try indented("</a></b><c", path: "a.html")
	for text in ["", "\n", "\"", "/*", "'", "`", "<", "\\", "#", "/", "\"\"\"\\"] {
		for path in ["a.swift", "a.js", "a.jsx", "a.html", "a.css"] { _ = try indented("  " + text, path: path) }
	}
}

/// On the code of this project, which is indented as it should be: with RAWEDIT_INDENT it says where it differs.
@Test func thisProjectIsIndentedRight() throws {
	let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
	var lines = 0, kept = 0, rebuilt = 0
	for folder in ["Sources/RawEditEditor", "Sources/RawEditSession", "Sources/RawEditText"] {
		for file in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
			let text = try String(contentsOf: file, encoding: .utf8)
			// (Some are indented by spaces still, or by both.)
			guard !text.contains("\n    ") else { continue }
			let old = text.components(separatedBy: "\n")
			let new = try indented(text).components(separatedBy: "\n"), again = try indented(flat(text)).components(separatedBy: "\n")
			#expect(old.count == new.count && old.count == again.count)
			lines += old.count
			for index in old.indices {
				if old[index] == new[index] { kept += 1 } else if ProcessInfo.processInfo.environment["RAWEDIT_INDENT"] != nil {
					print("moved \(file.lastPathComponent):\(index + 1)\n  \(old[index])\n  \(new[index])")
				}
				if old[index] == again[index] { rebuilt += 1 } else if ProcessInfo.processInfo.environment["RAWEDIT_INDENT"] != nil {
					print("other \(file.lastPathComponent):\(index + 1)\n  \(old[index])\n  \(again[index])")
				}
			}
		}
	}
	print("\(lines) lines, \(lines - kept) moved, \(lines - rebuilt) not found again")
	#expect(lines > 3000 && Double(kept) > Double(lines) * 0.99 && Double(rebuilt) > Double(lines) * 0.98)
}

/// RAWEDIT_MEASURE=4 (megabytes): what each of these costs in a view of 160 × 50, one after the other in turns.
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_MEASURE"] != nil))
func measureAids() throws {
	let size = (Int(ProcessInfo.processInfo.environment["RAWEDIT_MEASURE"] ?? "") ?? 4) << 20
	let part = "class A {\n" + (0..<20).map { "\tfunc f\($0)() {\n\t\tif name {\n" + String(repeating: "\t\t\tcall(name, 1)\n", count: 40) + "\t\t}\n\t}\n" }.joined() + "}\n"
	let bytes = Array(String(repeating: part, count: size / part.utf8.count).utf8)
	let kinds: [(String, (Editor) -> Void)] = [
		("off", { _ in }), ("triangles", { $0.foldingStyle = .triangle }), ("ribbon", { $0.foldingStyle = .ribbon }),
		("cursor's line", { $0.marksCursorLine = true }), ("same words", { $0.marksWords = true }), ("brackets", { $0.closesBrackets = true }),
		("all", { $0.foldingStyle = .ribbon; $0.marksCursorLine = true; $0.marksWords = true; $0.closesBrackets = true; $0.pinnedLines = 5 }),
	]
	let editors = kinds.map { kind in
		let editor = Editor(document: Document(bytes: bytes), columns: 160, rows: 50)
		editor.chooseLanguage(forPath: "a.swift")
		kind.1(editor)
		return editor
	}
	var times = [[String: [Double]]](repeating: [:], count: kinds.count)
	for round in 0..<60 {
		for (index, editor) in editors.enumerated() {
			func time(_ name: String, _ count: Int, _ body: () throws -> Void) rethrows {
				let start = DispatchTime.now().uptimeNanoseconds
				for _ in 0..<count { try body() }
				times[index][name, default: []].append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 / Double(count))
			}
			try time("4 jump", 1) { try editor.goTo(fraction: Double(round * 37 % 60) / 60); _ = try editor.render() }
			_ = try editor.perform(.move(.wordRight))
			_ = try editor.markWord()
			try time("1 scroll", 10) { try editor.scroll(rows: 1); _ = try editor.render() }
			try time("2 step", 10) { _ = try editor.perform(.move(.down)); _ = try editor.render() }
			try time("3 letter", 10) { _ = try editor.perform(.insert(text: "x")); _ = try editor.render() }
			if editor.marksWords { try time("5 mark", 1) { _ = try editor.markWord(); _ = try editor.render() } }
		}
	}
	for (index, kind) in kinds.enumerated() {
		let all = times[index].sorted { $0.key < $1.key }.map { String(format: "%@ %.3f", $0.key, $0.value.sorted()[$0.value.count / 2]) }
		print("\(kind.0): \(all.joined(separator: ", ")) ms")
	}
	// Blocks: a short one and the longest, in lines and in one line.
	let line = Array(("[" + String(repeating: "{\"a\":{\"b\":\"{\"}},", count: size / 16) + "0]").utf8)
	for (name, path, bytes) in [("lines", "a.swift", bytes), ("one line", "a.json", line)] {
		let editor = Editor(document: Document(bytes: bytes), columns: 160, rows: 50)
		editor.chooseLanguage(forPath: path)
		try editor.goTo(offset: size / 4 * 3)
		for what in ["inner", "next", "next"] {
			let start = DispatchTime.now().uptimeNanoseconds
			let found = try editor.selectBlock()
			print(String(format: "block, %@, %@: %@, %.1f ms", name, what, "\(found)", Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6))
		}
		guard editor.canSelectUnit else { continue }
		try editor.goTo(offset: size / 4 * 3)
		for what in ["inner", "next", "next"] {
			let start = DispatchTime.now().uptimeNanoseconds
			let found = try editor.selectUnit()
			print(String(format: "unit, %@, %@: %@, %.1f ms", name, what, "\(found)", Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6))
		}
	}
	for (name, text) in [("swift", part), ("html", "<ul>\n" + String(repeating: "<li>\n<b>a</b>\n</li>\n", count: 200) + "</ul>\n")] {
		let editor = codeEditor(flat(String(repeating: text, count: size / 4 / text.utf8.count)), path: "a.\(name)")
		editor.selectAll()
		let start = DispatchTime.now().uptimeNanoseconds
		try editor.autoIndentLines()
		print(String(format: "auto indent, %@, %d KB: %.0f ms", name, editor.document.count >> 10, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6))
		try editor.goTo(fraction: 0.9)
		let line = DispatchTime.now().uptimeNanoseconds
		try editor.autoIndentLines()
		print(String(format: "  one line: %.1f ms", Double(DispatchTime.now().uptimeNanoseconds - line) / 1e6))
	}
}

@Test func returnKeepsTheIndentation() throws {
	let cases: [(String, Int, Command, Bool, String)] = [
		("\t  a\n", 4, .newline, true, "\t  a\n\t  |\n"), ("\t  a\n", 4, .newline, false, "\t  a\n|\n"),
		("\t  a\n", 4, .plainNewline, true, "\t  a\n|\n"), ("\t  a\n", 4, .indentedNewline, false, "\t  a\n\t  |\n"),
		// In the middle of the text and of the blanks; at the very start nothing moves.
		("\tab", 2, .newline, true, "\ta\n\t|b"), ("\t\ta", 1, .newline, true, "\t\n\t|\ta"), ("\ta", 0, .newline, true, "\n|\ta"),
		// Between brackets.
		("\t{}", 2, .newline, true, "\t{\n\t\t|\n\t}"), ("\t{}", 2, .plainNewline, true, "\t{\n|}"),
	]
	for (text, place, command, keeps, expected) in cases {
		let editor = codeEditor(text)
		editor.keepsIndentation = keeps
		editor.closesBrackets = true
		try editor.goTo(offset: place)
		_ = try editor.perform(command)
		var shown = Array(content(editor).utf8)
		shown.insert(UInt8(ascii: "|"), at: editor.cursor)
		#expect(String(decoding: shown, as: UTF8.self) == expected)
		_ = try editor.undo()
		#expect(content(editor) == text)
	}
	// What is overwritten or selected, and several cursors.
	let editor = codeEditor("\tabc\n  def\n")
	editor.keepsIndentation = true
	editor.overwrite = true
	try editor.goTo(offset: 2)
	_ = try editor.perform(.newline)
	#expect(content(editor) == "\ta\n\tbc\n  def\n")
	_ = try editor.undo()
	editor.overwrite = false
	try editor.select(2..<3)
	_ = try editor.perform(.newline)
	#expect(content(editor) == "\ta\n\tc\n  def\n")
	_ = try editor.undo()
	editor.allowsSeveralCarets = true
	try editor.select(0..<11)
	_ = try editor.perform(.splitSelection)
	_ = try editor.perform(.move(.lineEnd))
	_ = try editor.perform(.newline)
	_ = try editor.perform(.insert(text: "x"))
	#expect(content(editor) == "\tabc\n\tx\n  def\n  x\n")
}

@Test func aHeadOfSeveralLinesFoldsItsOwnBlock() throws {
	let text = "class A {\n\tfunc b(\n\t\tc: D\n\t) {\n\t\te()\n\t}\n}\n"
	for place in ["func b", "c: D"] {
		let editor = codeEditor(text)
		_ = try editor.toggleFold(at: offset(of: place, in: editor))
		#expect(editor.folds.all == [offset(of: "\t\te()", in: editor)..<offset(of: "\t}\n", in: editor)])
	}
	let c = codeEditor("void a()\n{\n\tb();\n\td();\n}\n", path: "a.c")
	_ = try c.toggleFold(at: 0)
	#expect(c.folds.all == [11..<23])
	// A statement before a block is not its head.
	let before = codeEditor("class A {\n\tx()\n\tif y {\n\t\tz()\n\t}\n}\n")
	_ = try before.toggleFold(at: offset(of: "x()", in: before))
	#expect(before.folds.all.first?.lowerBound == 10)
}
