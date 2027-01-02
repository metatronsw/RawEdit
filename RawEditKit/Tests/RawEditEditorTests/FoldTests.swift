import Foundation
import RawEditCore
import Testing

@testable import RawEditEditor

private let code = """
	import A

	struct One {
		var a = 1

		func b(
			x: Int
		) {
			if x {
				c()
			}
		}
	}

	func last() {
		d()
	}

	"""

private func codeEditor(_ text: String = code, columns: Int = 40, rows: Int = 30) -> Editor {
	let editor = makeEditor(text, columns: columns, rows: rows)
	editor.chooseLanguage(forPath: "x.swift")
	editor.showLineNumbers = false
	editor.showEndMarks = false
	return editor
}

private func offset(of text: String, in editor: Editor) -> Int {
	let all = content(editor)
	return all.utf8.distance(from: all.startIndex, to: all.range(of: text)!.lowerBound)
}

@Test func aBlockFoldsUnderItsFirstLine() throws {
	let editor = codeEditor()
	#expect(try editor.toggleFold(at: offset(of: "struct", in: editor)))
	#expect(try screen(editor).prefix(9).map { $0 } == ["import A", "", "struct One { ⋯", "}", "", "func last() {", "    d()", "}", ""])
	try checkRender(editor, "folded")

	// The cursor steps over it, and what is typed at its edge leaves it alone.
	try editor.goTo(offset: offset(of: "struct One {", in: editor) + 12)
	_ = try editor.perform(.move(.right))
	#expect(editor.cursor == offset(of: "\n}\n\nfunc last", in: editor) + 1 && editor.foldCount == 1)
	_ = try editor.perform(.move(.left))
	#expect(editor.cursor == offset(of: "struct One {", in: editor) + 12)
	_ = try editor.perform(.insert(text: " // x"))
	#expect(editor.foldCount == 1)
	#expect(try screen(editor)[2] == "struct One { // x ⋯")
	_ = try editor.perform(.undo)
	#expect(try editor.foldCount == 1 && screen(editor)[2] == "struct One { ⋯")

	// Going there opens it, and so does an edit inside.
	try editor.goTo(offset: offset(of: "c()", in: editor))
	#expect(try editor.foldCount == 0 && screen(editor)[3] == "    var a = 1")

	// From inside, the nearest block around the cursor.
	_ = try editor.perform(.toggleFold)
	#expect(editor.foldCount == 1)
	#expect(try screen(editor).contains("        if x { ⋯"))
	#expect(editor.cursor == offset(of: "if x {", in: editor) + 6)
	_ = try editor.perform(.toggleFold)
	#expect(editor.foldCount == 0)
}

@Test func everythingFoldsAndUnfolds() throws {
	let editor = codeEditor()
	_ = try editor.perform(.foldAll)
	#expect(try screen(editor).prefix(7).map { $0 } == ["import A", "", "struct One { ⋯", "}", "", "func last() { ⋯", "}"])
	// What is inside keeps its own folds.
	_ = try editor.toggleFold(at: offset(of: "struct", in: editor))
	#expect(try screen(editor)[5] == "    func b(" && screen(editor)[7] == "    ) { ⋯")
	_ = try editor.perform(.unfoldAll)
	#expect(try screen(editor).prefix(18).joined(separator: "\n") == code.replacingOccurrences(of: "\t", with: "    ").trimmingCharacters(in: .newlines) + "\n")

	// The lines folded away go with their first line.
	_ = try editor.toggleFold(at: offset(of: "func last", in: editor))
	try editor.goTo(offset: offset(of: "func last", in: editor))
	_ = try editor.perform(.duplicateLines)
	#expect(content(editor).hasSuffix("func last() {\n\td()\nfunc last() {\n\td()\n}\n"))

	// Plain text has nothing to fold.
	let plain = makeEditor("a\n\tb\n")
	plain.chooseLanguage(forPath: "x.txt")
	#expect(try !plain.toggleFold(at: 0) && plain.notice?.code == .nothingToFold)
}

@Test func foldedLinesKeepTheirNumbersAndSigns() throws {
	let editor = codeEditor()
	editor.showLineNumbers = true
	editor.showsFolding = true
	#expect(try screen(editor)[2] == "   3▾ struct One {" && screen(editor)[3] == "   4      var a = 1")
	// A click on the sign, and dragging on from there.
	_ = try editor.perform(.click(column: editor.gutterWidth - 2, row: 2, extend: false))
	_ = try editor.perform(.click(column: 9, row: 3, extend: true))
	#expect(try screen(editor)[2] == "   3▸ struct One { ⋯" && screen(editor)[3] == "  13  }" && editor.selection == nil)
	// On the sign behind it.
	_ = try editor.perform(.click(column: editor.gutterWidth + 13, row: 2, extend: false))
	#expect(editor.foldCount == 0)
	// A wrapped line has one sign, at its start.
	editor.resize(columns: 16, rows: 30)
	_ = try editor.toggleFold(at: offset(of: "struct", in: editor))
	#expect(try screen(editor).filter { $0.contains("▸") }.count == 1)
	try checkRender(editor, "wrapped")
}

@Test func theLastBlockFoldsWithoutALineFeed() throws {
	let editor = codeEditor("a:\n\tb\n\tc")
	editor.chooseLanguage(forPath: "x.yaml")
	#expect(try editor.toggleFold(at: 0))
	#expect(try screen(editor).prefix(2).map { $0 } == ["a: ⋯", ""])
	_ = try editor.perform(.move(.documentEnd))
	try checkRender(editor, "end")
	#expect((0...editor.document.count).contains(editor.cursor) && editor.folds.hidden.part(holding: editor.cursor) == nil)
}

@Test func enclosingLinesStayAtTheTop() throws {
	let body = (0..<40).map { "\t\t\tline\($0)()\n" }.joined()
	let editor = codeEditor("class A {\n\tvar x = 1\n\tfunc b(\n\t\ty: Int\n\t) {\n\t\tif z {\n" + body + "\t\t}\n\t}\n}\nend\n", rows: 18)
	editor.pinnedLines = 5
	func pins() throws -> [String] {
		let frame = try editor.render()
		return (0..<frame.pinnedRows).map { row in
			var line = ""
			for cell in frame.pinned[row * frame.columns..<(row + 1) * frame.columns] { line.unicodeScalars.append(cell.scalar) }
			while line.last == " " { line.removeLast() }
			return line
		}
	}
	#expect(try pins() == [])
	_ = try editor.perform(.scrollRows(12))
	// The line with the name, not the `) {` that ends its parameters.
	#expect(try pins() == ["class A {", "    func b(", "        if z {"])
	// Going up, the cursor does not get under them.
	try editor.goTo(offset: offset(of: "line20", in: editor))
	for _ in 0..<18 { _ = try editor.perform(.move(.up)) }
	let frame = try editor.render()
	#expect(frame.cursor.map { $0.row >= frame.pinnedRows } ?? false)
	_ = try editor.perform(.clickPinned(row: 1))
	#expect(editor.cursor == offset(of: "\tfunc b(", in: editor))
	_ = try editor.perform(.move(.documentEnd))
	#expect(try pins().count <= 3)
}

@Test func markdownFoldsByItsHeadings() throws {
	let editor = makeEditor("# One\ntext\n\n## Two\nmore\n# Three\nend\n")
	editor.chooseLanguage(forPath: "x.md")
	editor.showLineNumbers = false
	while let job = editor.blockJob() { _ = editor.apply(try job.run()) }
	#expect(try editor.toggleFold(at: 0))
	#expect(try screen(editor).prefix(3).map { $0 } == ["# One ⋯", "# Three", "end"])
}

@Test func outsideChangesAndTypingMoveFolds() throws {
	let editor = codeEditor()
	_ = try editor.toggleFold(at: offset(of: "func last", in: editor))
	try editor.goTo(offset: 0)
	_ = try editor.perform(.insert(text: "// new\n"))
	#expect(try editor.foldCount == 1 && screen(editor).contains("func last() { ⋯"))
	_ = try editor.perform(.deleteLines)
	try checkRender(editor, "shifted")
	// An edit inside of the folded part, from a place that is in view (replacing everywhere).
	_ = try editor.replaceContent(with: Array(content(editor).replacingOccurrences(of: "d()", with: "other()").utf8))
	#expect(editor.foldCount == 0)
	try checkRender(editor, "replaced")
}

/// Only with RAWEDIT_MEASURE=12 (megabytes), in a release build: what the signs and the lines at the top add to a frame,
/// and how long work on many lines takes.
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_MEASURE"] != nil))
func measureFoldingAndLines() throws {
	let size = (Int(ProcessInfo.processInfo.environment["RAWEDIT_MEASURE"] ?? "") ?? 12) << 20
	func time(_ count: Int, _ body: () throws -> Void) rethrows -> Double {
		var best = Double.infinity
		for _ in 0..<5 {
			let start = DispatchTime.now().uptimeNanoseconds
			for _ in 0..<max(count / 5, 1) { try body() }
			best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 / Double(max(count / 5, 1)))
			if count == 1 { break }
		}
		return best
	}
	let part = "class A {\n" + (0..<20).map { "\tfunc f\($0)() {\n\t\tif x {\n" + String(repeating: "\t\t\tcall(\($0), 1)\n", count: 40) + "\t\t}\n\t}\n" }.joined() + "}\n"
	let texts = [
		("code", String(repeating: part, count: size / part.utf8.count)),
		// (Nothing encloses these lines but the first, far away.)
		("far", "root {\n" + String(repeating: "\tname = value of something\n", count: size / 27) + "}\n"),
		("flat", String(repeating: "name = value of something\n", count: size / 26)),
	]
	for (name, text) in texts {
		for isOn in [false, true] {
			let editor = Editor(document: Document(bytes: Array(text.utf8)), columns: 160, rows: 50)
			editor.chooseLanguage(forPath: "a.conf")
			editor.showsFolding = isOn
			editor.pinnedLines = isOn ? 5 : 0
			try editor.goTo(fraction: 0.5)
			let first = try time(1) { _ = try editor.render() }
			let step = try time(500) { try editor.scroll(rows: 1); _ = try editor.render() }
			let typing = try time(200) { try editor.insert(text: "x"); _ = try editor.render() }
			var place = 0.07
			let jump = try time(50) {
				place = (place + 0.377).truncatingRemainder(dividingBy: 1)
				try editor.goTo(fraction: place)
				_ = try editor.render()
			}
			print(String(format: "\(name), folding \(isOn): first %.2f, scroll %.3f, letter %.3f, jump %.2f ms", first, step, typing, jump))
			if isOn {
				print(String(format: "  fold all: %.0f ms, %d folds", try time(1) { try editor.foldAll(true) }, editor.foldCount))
				print(String(format: "  scroll folded: %.3f ms", try time(200) { try editor.scroll(rows: 1); _ = try editor.render() }))
			}
		}
	}
	var random = SystemRandomNumberGenerator()
	let lines = (0..<(size / 24)).map { _ in "Item \(UInt32.random(in: 0..<(.max), using: &random)) árvíz\n" }.joined()
	let editor = Editor(document: Document(bytes: Array(lines.utf8)), columns: 160, rows: 50)
	editor.selectAll()
	print(String(format: "sort %d lines: %.0f ms", size / 24, try time(1) { try editor.sortLines(descending: false) }))
	editor.selectAll()
	print(String(format: "  upper case: %.0f ms", try time(1) { try editor.changeCase(to: .upper) }))
}
