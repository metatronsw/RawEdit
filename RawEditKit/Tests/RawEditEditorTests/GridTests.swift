import Foundation
import RawEditCore
import Testing

@testable import RawEditEditor

/// The samples that ThinkNodes' layout is tested with too.
private struct GridSamples: Decodable {
	struct Sample: Decodable {
		var name: String
		var text: String
		var columns: Int
		var starts: [Int]
	}
	var cases: [Sample]
}

private func starts(_ text: String, _ columns: Int, _ rules: GridRules) throws -> [Int] {
	try rules.rowStarts(
		in: Document(bytes: Array(text.utf8)).snapshot(), columns: columns, wrap: columns == 0 ? .none : .word)
}

@Test func browserRulesGiveTheRowsOfThinkNodes() throws {
	let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/grid-rows.json")
	let samples = try JSONDecoder().decode(GridSamples.self, from: Data(contentsOf: url))
	#expect(samples.cases.count >= 46)
	for sample in samples.cases {
		#expect(try starts(sample.text, sample.columns, .browser) == sample.starts, "\(sample.name)")
	}
}

/// The same rules written down once more, in the plainest way: for a line without marks.
private func referenceEnd(_ line: [Unicode.Scalar], from: Int, columns: Int) -> Int {
	func width(_ at: Int, _ column: Int) -> Int {
		if line[at] == "\t" { return 4 - column % 4 }
		let own = gridWidth(of: line[at])
		if own == 0, at == from { return 1 }
		return own == 1 && ["❤", "©"].contains(line[at]) && at + 1 < line.count && line[at + 1] == "\u{FE0F}" ? 2 : own
	}
	func breaks(_ at: Int) -> Bool {
		guard at + 1 < line.count else { return false }
		let next = line[at + 1]
		if [" ", "\t", "\u{A0}", "-", "?", ",", "."].contains(next) { return false }
		if ["!", "\"", "'", ")", "/", ":", ";", "]", "}"].contains(next) { return line[at] == "-" }
		return line[at] == "?" || next.value < 0x80
	}
	var at = from, used = 0, space = -1, mark = -1
	while at < line.count {
		let wide = width(at, used)
		if line[at] == " " || line[at] == "\t", at > from, line[at - 1] != " " || space >= 0 { space = at }
		if used + wide > columns, at > from, wide > 0 { break }
		if line[at] == "-" || line[at] == "?", breaks(at) { mark = at }
		used += wide
		at += 1
	}
	if at >= line.count { return at }
	if mark > space {
		at = mark + 1
	} else if space >= 0 {
		at = space + 1
		while at < line.count, line[at] == " " { at += 1 }
	}
	while at < line.count, gridWidth(of: line[at]) == 0 { at += 1 }
	return at
}

@Test func randomTextBreaksByTheBrowserRules() throws {
	var rng = SplitMix(77)
	let signs = ["a", "b", "c", "é", " ", " ", " ", "\t", "-", "?", "!", ")", ".", "日", "✅", "❤", "❤\u{FE0F}", "©\u{FE0F}", "e\u{301}", "\u{200B}", "\u{A0}"]
	for round in 0..<4000 {
		let columns = Int.random(in: 1...12, using: &rng)
		let lines = (0..<3).map { _ in (0..<Int.random(in: 0...40, using: &rng)).map { _ in signs.randomElement(using: &rng)! }.joined() }
		let ending = round % 3 == 0 ? "\r\n" : "\n"
		var expected: [Int] = []
		var base = 0
		for line in lines {
			let scalars = Array(line.unicodeScalars)
			var from = 0
			repeat {
				expected.append(base + scalars[0..<from].reduce(0) { $0 + String($1).utf8.count })
				from = scalars.isEmpty ? 0 : referenceEnd(scalars, from: from, columns: columns)
			} while from < scalars.count
			base += line.utf8.count + ending.utf8.count
		}
		let text = lines.joined(separator: ending)
		let found = try starts(text, columns, .browser)
		if found != expected { Issue.record("\(columns) columns, \(lines): \(found), not \(expected)"); return }
	}
}

@Test func widthsAreThoseOfTheStandard() throws {
	func width(_ text: String) throws -> Int {
		try TextLayout.rows(
			Document(bytes: Array(text.utf8)).snapshot(),
			LayoutParams(encoding: .utf8, width: 100, wrap: .word, tabWidth: 4), from: 0, startsLine: true, maxRows: 1)[0].cells.count
	}
	for text in ["✅", "❌", "⭐", "⚡", "🟢", "日", "😀", "❤\u{FE0F}", "⚠\u{FE0F}", "🌶\u{FE0F}", "©\u{FE0F}", "✅\u{FE0F}"] {
		#expect(try width(text) == 2, "\(text)")
	}
	for text in ["❤", "⚠", "🌶", "→", "✓", "𝑥", "©", "a\u{FE0F}", "1\u{FE0F}", "e\u{301}", "ő"] {
		#expect(try width(text) == 1, "\(text)")
	}
	#expect(try width("👨\u{200D}👩") == 4)
	// U+FE0F widens only what is right before it.
	#expect(try width("❤\u{301}\u{FE0F}") == 1)
	// The standard library knows an older version of the standard: where it knows a mark, it is one.
	// (U+1171E was made a spacing mark since.)
	for value in 0x300..<0x3_0000 as Range<UInt32> where value != 0x1171E {
		guard let scalar = Unicode.Scalar(value) else { continue }
		switch scalar.properties.generalCategory {
		case .nonspacingMark, .enclosingMark, .format: if gridWidth(of: scalar) != 0 { Issue.record("U+\(String(value, radix: 16))") }
		default: break
		}
	}
	let editor = makeEditor("a❤\u{FE0F}b❤c")
	editor.showLineNumbers = false
	let frame = try editor.render()
	#expect(frame[1, 0].isEmojiForm(before: frame[2, 0]))
	#expect(!frame[4, 0].isEmojiForm(before: frame[5, 0]))
	#expect(frame[3, 0].scalar == "b")
}

/// Long lines are measured without cells, in three ways that have to agree with the cells.
@Test func emojiFormsCountTheSameInLongLines() throws {
	var rng = SplitMix(5)
	let signs = ["a", "é", "\t", "日", "❤", "❤\u{FE0F}", "©\u{FE0F}", "©", "\u{FE0F}", "e\u{301}", "✅", " "]
	for _ in 0..<60 {
		let text = "x" + (0..<400).map { _ in signs.randomElement(using: &rng)! }.joined()
		let editor = makeEditor(text, columns: 40, rows: 3)
		editor.wrap = .none
		editor.longLineLimit = 64
		editor.checkpointSpacing = 8
		for step in 0..<30 {
			let count = editor.document.count
			let bytes = try editor.document.bytes(in: 0..<count)
			var at = Int.random(in: 1...count, using: &rng)
			while at < count, bytes[at] & 0xC0 == 0x80 { at += 1 }
			try editor.goTo(offset: at)
			if step % 2 == 0 {
				try editor.insert(text: ["\u{FE0F}", "❤", "ab", "\t"].randomElement(using: &rng)!)
			} else {
				try editor.deleteBackward()
			}
			var params = editor.params
			params.longLineLimit = .max
			let row = try TextLayout.rows(editor.document.snapshot(), params, from: 0, startsLine: true, maxRows: 1)[0]
			let frame = try editor.render()
			let gutter = editor.gutterWidth, scroll = editor.horizontalScroll
			for c in 0..<editor.textWidth where c + scroll < row.cells.count {
				if c == 0, row.cells[scroll].isContinuation { continue }
				// Half of a wide character is not shown at the edge either.
				if c == editor.textWidth - 1, c + scroll + 1 < row.cells.count, row.cells[c + scroll + 1].isContinuation { continue }
				if frame[gutter + c, 0].scalar != row.cells[c + scroll].scalar {
					Issue.record("step \(step) column \(c + scroll) of \(row.cells.count), from \(scroll): \(String(String.UnicodeScalarView(row.cells[(c + scroll)...].prefix(12).map(\.scalar))).debugDescription), not \(String(String.UnicodeScalarView((c..<c + 5).map { frame[gutter + $0, 0].scalar })).debugDescription), cursor \(editor.cursor), \(row.column(of: editor.cursor))")
					return
				}
			}
			#expect(frame.cursor?.column == gutter + row.column(of: editor.cursor) - scroll)
		}
	}
}

@Test func browserRulesFuzz() throws {
	for seed in 0..<30 as Range<UInt64> {
		var rng = SplitMix(seed + 40)
		func text(_ n: Int) -> String {
			(0..<n).map { _ in ["a", "bcd", "é", " ", " ", "   ", "\t", "-", "?", ")", "\n", "\r\n", "❤", "\u{FE0F}", "日", "e\u{301}"].randomElement(using: &rng)! }.joined()
		}
		let editor = makeEditor(text(500), columns: 24, rows: 8)
		editor.gridRules = [GridRules.browser, .browser, GridRules(breaksAfterMarks: true), GridRules(hangsSpaces: true)][Int(seed % 4)]
		for step in 0..<80 {
			switch Int.random(in: 0..<6, using: &rng) {
			case 0: try editor.insert(text: text(3))
			case 1: try editor.deleteBackward()
			case 2: _ = try editor.undo()
			default: try editor.move([.down, .right, .pageDown, .up, .left, .lineEnd, .pageUp].randomElement(using: &rng)!)
			}
			try checkRender(editor, "seed \(seed) step \(step)")
		}
	}
}

@Test func hangingSpacesHaveNoCells() throws {
	let editor = makeEditor("abcde" + String(repeating: " ", count: 100_000) + "x\nend", columns: 12, rows: 4)
	editor.showLineNumbers = false
	editor.wrapColumn = 5
	editor.gridRules = .browser
	// They hang from the row, but only so far: a row never depends on how long the text is.
	#expect(try screen(editor)[0] == "abcde")
	try editor.goTo(offset: 2)
	try editor.move(.lineEnd)
	#expect(editor.cursor == 5)
	#expect(try editor.render().cursor?.column == 5)
}
