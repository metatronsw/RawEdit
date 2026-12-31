import Foundation
import Testing
import RawEditCore
@testable import RawEditHighlight
@testable import RawEditEditor

/// Random Markdown of about `size` bytes. `fences`: how many of 100 blocks begin one that may stay open.
func sampleMarkdown(_ size: Int, _ rng: inout SplitMix, fences: Int = 6) -> String {
	let words = ["alma", "**bold**", "*it*", "`code`", "[link](http://a.b/c)", "[name][ref]", "é", "_x_", "a*b", "<b>t</b>", "https://x.y/z", "**two", "words**"]
	func line(_ rng: inout SplitMix) -> String {
		(0..<Int.random(in: 1...12, using: &rng)).map { _ in words.randomElement(using: &rng)! }.joined(separator: " ")
	}
	var out = "", bytes = 0
	while bytes < size {
		var block = ""
		if Int.random(in: 0..<100, using: &rng) < fences {
			let mark = ["```", "~~~", "````"].randomElement(using: &rng)!
			block = mark + ["", "swift", "json", "text", "html"].randomElement(using: &rng)! + "\n"
			for _ in 0..<Int.random(in: 0...12, using: &rng) {
				block += ["let a = \"x\" // no", "{\"k\": [1, true]}", "", "# not a heading", "<p class=\"a\">*b*</p>", "/* a", "b */"].randomElement(using: &rng)! + "\n"
			}
			if Int.random(in: 0..<8, using: &rng) > 0 { block += mark + "\n" }
		} else {
			switch Int.random(in: 0..<12, using: &rng) {
			case 0: block = String(repeating: "#", count: Int.random(in: 1...6, using: &rng)) + " " + line(&rng) + "\n"
			case 1: block = line(&rng) + "\n" + ["===", "---"].randomElement(using: &rng)! + "\n"
			case 2: for n in 1...Int.random(in: 1...5, using: &rng) { block += "\(n). " + line(&rng) + "\n   - " + line(&rng) + "\n" }
			case 3: for _ in 0...2 { block += "> " + line(&rng) + "\n" }
			case 4: block = "| a | b |\n|---|:-:|\n| " + line(&rng) + " | *x* |\n"
			case 5: block = "[ref]: http://example.com/a \"title\"\n"
			case 6: block = "<div>\n" + line(&rng) + "\n</div>\n"
			case 7: block = "- " + line(&rng) + "\n\n  ```\n  *a*\n" + (Bool.random(using: &rng) ? "  ```\n" : "")
			case 8: block = "<!-- " + line(&rng) + "\n" + line(&rng) + " -->\n"
			case 9: block = "    " + line(&rng) + "\n"
			default: for _ in 0...Int.random(in: 0...4, using: &rng) { block += line(&rng) + (Bool.random(using: &rng) ? "\r\n" : "\n") }
			}
		}
		if Int.random(in: 0..<5, using: &rng) > 0 { block += "\n" }
		out += block
		bytes += block.utf8.count
	}
	return out
}

private func bytes(_ document: Document) throws -> [UInt8] { try document.bytes(in: 0..<document.count) }

/// What is open at every line where that can be told, from one walk over all of it.
private func truth(_ bytes: [UInt8]) -> [Int: MarkdownState] {
	var all = [0: MarkdownState()]
	for place in MarkdownBlocks(bytes, from: MarkdownState(), spacing: 1).places { all[place.offset] = place.state }
	return all
}

/// Everything that the index says holds, against that walk.
private func check(_ index: BlockIndex, _ document: Document, _ note: String) throws {
	let bytes = try bytes(document), truth = truth(bytes)
	let places = index.places(before: bytes.count, reach: bytes.count)
	#expect(places.first?.offset == 0 && zip(places, places.dropFirst()).allSatisfy { $0.offset < $1.offset }, "\(note)")
	var wrong = 0
	for place in places where place.offset < bytes.count && truth[place.offset] != place.state { wrong += 1 }
	#expect(wrong == 0, "\(note): \(wrong) of \(places.count)")
	guard index.isWhole else { return }
	#expect(index.marks == MarkdownBlocks(bytes, from: MarkdownState(), spacing: 1).marks, "\(note): marks")
	#expect(places.count >= min(bytes.count / 4000, 4), "\(note): \(places.count) places")
}

@Test func markdownCanBeTakenUpAtEveryRestart() throws {
	var rng = SplitMix(41)
	var seen = 0
	for round in 0..<60 {
		let bytes = Array(sampleMarkdown(1500, &rng, fences: 12).utf8)
		let whole = MarkdownPart(bytes, from: MarkdownState(), spacing: 1)
		// As the shared scanner and the styles without any restarts have it.
		var scanner = CodeScanner(bytes: bytes)
		CodeLanguageKind.markdown.scan(&scanner)
		#expect(whole.tokens == scanner.tokens && whole.styles == CodeLanguageKind.markdown.textStyles(in: bytes))
		for place in whole.restarts {
			let part = MarkdownPart(Array(bytes[place.offset...]), from: place.state, spacing: 1)
			seen += 1
			let tokens = part.tokens.map { CodeToken(kind: $0.kind, range: $0.range.lowerBound + place.offset..<$0.range.upperBound + place.offset) }
			var expected = whole.tokens.filter { $0.range.upperBound > place.offset }
			if let first = expected.first, first.range.lowerBound < place.offset { expected[0].range = place.offset..<first.range.upperBound }
			#expect(tokens == expected, "round \(round) from \(place.offset)")
			let styles = part.styles.ranges.map { CodeStyledRange(style: $0.style, range: $0.range.lowerBound + place.offset..<$0.range.upperBound + place.offset) }
			#expect(styles == whole.styles.ranges.filter { $0.range.lowerBound >= place.offset }, "round \(round) from \(place.offset)")
			#expect(part.restarts.map(\.state) == whole.restarts.filter { $0.offset > place.offset }.map(\.state))
		}
	}
	#expect(seen > 1000, "\(seen)")
}

@Test(arguments: 0..<6) func theBlockIndexFollowsEdits(_ seed: Int) throws {
	var rng = SplitMix(UInt64(100 + seed))
	let pieces = ["```\n", "\n```\n", "~~~\n", "a", " ", "\n", "\n\n", "- ", "> ", "# x\n", "<!--", "-->", "| a |\n|---|\n", "word ", "  ", "[a]: b\n", "```swift\n", "\n===\n"]
	let document = Document(bytes: Array(sampleMarkdown(12_000, &rng).utf8))
	var index = BlockIndex()
	(index.spacing, index.window, index.slice) = [(64, 256, 700), (300, 1000, 3000), (64, 5000, 5000)][seed % 3]
	var jobs = 0, whole = 0, late = 0
	for step in 0..<250 {
		// A job may finish after some more edits.
		var running = index.job(document.snapshot())
		for _ in 0..<Int.random(in: 0...2, using: &rng) {
			let count = document.count
			// Mostly around one place, as when typing.
			let at = Int.random(in: 0..<3, using: &rng) == 0 ? Int.random(in: 0...count, using: &rng) : min(count, count / 3 + Int.random(in: 0...400, using: &rng))
			let removed = min(count - at, [0, 0, 1, 5, 900].randomElement(using: &rng)!)
			let new = Array((0..<Int.random(in: 0...3, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined().utf8)
				+ (removed == 900 ? Array(sampleMarkdown(700, &rng).utf8) : [])
			document.replace(at..<at + removed, with: new)
			if Int.random(in: 0..<40, using: &rng) == 0 {
				index.edited(at: at, removed: nil, inserted: nil)
			} else {
				index.edited(at: at, removed: removed, inserted: new.count)
			}
			if running != nil { late += 1 }
		}
		try check(index, document, "seed \(seed) step \(step), edited")
		let goesOn = Int.random(in: 0..<4, using: &rng) == 0
		repeat {
			if let job = running { index.adopt(try job.run()); jobs += 1 }
			try check(index, document, "seed \(seed) step \(step), adopted")
			running = index.job(document.snapshot())
		} while running != nil && (goesOn || Int.random(in: 0..<6, using: &rng) > 0)
		index.dropJob()
		if index.isWhole { whole += 1 }
	}
	while let job = index.job(document.snapshot()) { index.adopt(try job.run()) }
	try check(index, document, "seed \(seed), at the end")
	#expect(index.isWhole && jobs > 100 && whole > 20 && late > 20, "\(jobs) \(whole) \(late)")
}

@Test func anEditIsIndexedWithLittleReading() throws {
	var rng = SplitMix(7)
	let document = Document(bytes: Array(sampleMarkdown(3_000_000, &rng, fences: 0).utf8))
	var index = BlockIndex()
	while let job = index.job(document.snapshot()) { index.adopt(try job.run()) }
	#expect(index.isWhole && index.count > 30)
	let places = index.count
	for _ in 0..<50 {
		let at = Int.random(in: 0...document.count, using: &rng)
		document.replace(at..<at, with: Array("x".utf8))
		index.edited(at: at, removed: 0, inserted: 1)
		#expect(!index.isWhole)
		let next = index.job(document.snapshot())
		let job = try #require(next)
		// One job of one window, however long the rest is.
		index.adopt(try job.run())
		#expect(index.isWhole)
	}
	#expect(abs(index.count - places) < 60)
	try check(index, document, "after typing")
}

@Test func longLinesAndParagraphsHaveAnEnd() throws {
	let line = String(repeating: "*a* word ", count: 30_000)  // 270 KB
	let text = "- x\n\n  " + line + "\n" + line + "\n# H\n" + String(repeating: "one *line*\n", count: 30_000) + "\n```" + line + "\n**no**\n```\n\n**yes**\n"
	let document = Document(bytes: Array(text.utf8))
	var index = BlockIndex()
	(index.window, index.slice) = (100_000, 150_000)
	var jobs = 0
	while let job = index.job(document.snapshot()) {
		index.adopt(try job.run())
		jobs += 1
		try #require(jobs < 200)
	}
	try check(index, document, "long lines")
	#expect(index.marks.count == 1)
	// Never further back than the longest paragraph and what is between two places, except in a line.
	let places = index.places(before: document.count, reach: document.count).map(\.offset)
	let plain = text.utf8.count - line.utf8.count - 100
	#expect(places.contains { $0 > plain - 200_000 && $0 < plain })
}

@Test func onlySoManyHeadingsAreKept() throws {
	let editor = makeEditor(String(repeating: "# a\n[b]: c\n\n", count: 500))
	editor.language = .markdown
	editor.blocks.markLimit = 300
	while let job = editor.blockJob() { editor.apply(try job.run()) }
	#expect(editor.outline().headings.count == 150 && editor.outline().addresses.count == 150 && !editor.outline().isWhole)
	#expect(editor.outline().headings[1] == Editor.Outline.Heading(offset: 12, level: 1))
}

// MARK: Colours

/// One scan of the whole document: colours, and bold and italic.
private struct Reference {
	let version: Int, classes: [TokenClass], styles: [CellStyle]
	init(_ document: TextBuffer) throws {
		version = document.contentVersion
		classes = try referenceClasses(document, .markdown)
		let bytes = try document.bytes(in: 0..<document.count)
		var styles = [CellStyle](repeating: [], count: bytes.count + 1)
		for one in CodeLanguageKind.markdown.textStyles(in: bytes)!.ranges { for index in one.range { styles[index] = CellStyle(one.style) } }
		self.styles = styles
	}
}

/// The screen against that.
private func wrongCells(_ editor: Editor, _ known: Reference? = nil) throws -> (cells: Int, wrong: Int) {
	let reference = try known ?? Reference(editor.document), styles = reference.styles
	let result = try colourCheck(editor, reference.classes)
	let frame = try editor.render()
	var wrong = result.wrong
	let rows = try TextLayout.rows(editor.document.snapshot(), editor.params, from: editor.topOffset, startsLine: true, maxRows: frame.rows)
	for (index, row) in rows.prefix(frame.rows).enumerated() {
		for column in 0..<min(editor.textWidth, row.cells.count)
		where frame[editor.gutterWidth + column, index].style.intersection([.bold, .italic]) != styles[row.start + Int(row.offsets[column])] {
			wrong += 1
		}
	}
	return (result.cells, wrong)
}

@Test func markdownOfAnySizeIsColouredAsAWhole() throws {
	var rng = SplitMix(77)
	let editor = makeEditor(sampleMarkdown(700_000, &rng), columns: 90, rows: 30)
	editor.language = .markdown
	#expect(editor.document.count > editor.colours.resumeLimit * 2)
	while let job = editor.blockJob() { editor.apply(try job.run()) }
	#expect(editor.outline().isWhole && editor.outline().headings.count > 500)
	var reference = try Reference(editor.document)
	for step in 0..<60 {
		switch step % 6 {
		case 0: try editor.goTo(fraction: Double.random(in: 0...1, using: &rng))
		case 1: try editor.scroll(rows: Int.random(in: -300...300, using: &rng))
		case 2: try prefetchAll(editor)
		case 3: try editor.insert(text: ["*", "**", "x", "\n", "```\n", "- "].randomElement(using: &rng)!)
		case 4: try editor.undo()
		default: try editor.move(.pageDown)
		}
		// Typing has not to wait for the index.
		if reference.version != editor.document.contentVersion { reference = try Reference(editor.document) }
		let result = try wrongCells(editor, reference)
		#expect(result.wrong == 0 && result.cells > 300, "step \(step) at \(editor.topOffset): \(result)")
		if step % 6 == 3 || step % 6 == 4 { while let job = editor.blockJob() { editor.apply(try job.run()) } }
	}
}

@Test func aGuessIsSetRightWhenTheIndexComes() throws {
	// A fence that is never closed, far before the view.
	let editor = makeEditor("```\n" + String(repeating: "a *b* `c`\n\n", count: 60_000), columns: 60, rows: 10)
	editor.language = .markdown
	try editor.goTo(fraction: 0.9)
	#expect(try wrongCells(editor).wrong > 0)
	var redraws = 0
	while let job = editor.blockJob() { if editor.apply(try job.run()) { redraws += 1 } }
	#expect(redraws == 1)
	#expect(try wrongCells(editor).wrong == 0)

	// Closing it changes everything after it, once the index is there again.
	let place = editor.topOffset
	try editor.goTo(offset: 4)
	try editor.insert(text: "```\n")
	#expect(try wrongCells(editor).wrong == 0)
	while let job = editor.blockJob() { editor.apply(try job.run()) }
	try editor.goTo(offset: place)
	#expect(try wrongCells(editor).wrong == 0)
}

@Test func typingInMarkdownScansOnlyWhatIsNear() throws {
	var rng = SplitMix(5)
	let editor = makeEditor(sampleMarkdown(700_000, &rng, fences: 0), columns: 80, rows: 30)
	editor.language = .markdown
	while let job = editor.blockJob() { editor.apply(try job.run()) }
	try editor.goTo(fraction: 0.6)
	_ = try editor.render()
	let before = editor.colours.scannedBytes
	for _ in 0..<40 {
		try editor.insert(text: "a")
		_ = try editor.render()
		while let job = editor.blockJob() { editor.apply(try job.run()) }
	}
	#expect((editor.colours.scannedBytes - before) / 40 < 12_000, "\((editor.colours.scannedBytes - before) / 40)")
}

@Test func aHugeLineOfMarkdownIsShownWithoutReadingIt() throws {
	let editor = makeEditor("x\n\n" + String(repeating: "word **bold** and `code` ", count: 60_000) + "\n\n# H\n", columns: 80, rows: 10)
	editor.language = .markdown
	for wrap in [WrapMode.word, .none] {
		editor.wrap = wrap
		while let job = editor.blockJob() { editor.apply(try job.run()) }
		try editor.goTo(fraction: 0.5)
		try editor.move(.right)
		var before = editor.colours.scannedBytes
		_ = try editor.render()
		#expect(editor.colours.scannedBytes - before <= 256 << 10)
		// What was guessed stays; it is not made again for every frame.
		before = editor.colours.scannedBytes
		for _ in 0..<5 { _ = try editor.render() }
		#expect(editor.colours.scannedBytes == before)
	}
	try editor.goTo(offset: editor.document.count)
	#expect(try wrongCells(editor).cells > 0)
}
