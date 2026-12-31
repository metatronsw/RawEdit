import Foundation
import Testing
@testable import RawEditCore
@testable import RawEditText
@testable import RawEditEditor
@testable import RawEditSession

private func lines(_ n: Int) -> String { (1...n).map { "line \($0)" }.joined(separator: "\n") }

@Test func theLastRowStopsInTheMiddle() throws {
	let editor = Editor(document: Document(bytes: Array(lines(100).utf8)), columns: 60, rows: 20)
	try editor.scroll(rows: 1000)
	#expect(editor.topLine == 90)
	var frame = try editor.render()
	#expect(frame.text(row: 10).contains("line 100") && frame.text(row: 11).hasPrefix("~"))
	try editor.scroll(rows: 1)
	#expect(editor.topLine == 90)
	try editor.scroll(rows: -1)
	#expect(editor.topLine == 89)
	try editor.scroll(toFraction: 1)
	#expect(editor.topLine == 90)
	#expect(try editor.scroll(toLine: 98))
	#expect(editor.topLine == 90)
	// A higher window, and content that goes away, move the view too.
	editor.resize(columns: 60, rows: 40)
	_ = try editor.render()
	#expect(editor.topLine == 80)
	try editor.goTo(line: 50)
	editor.showEndMarks = false
	try editor.scroll(rows: 1000)
	frame = try editor.render()
	#expect(frame.text(row: 25).allSatisfy { $0 == " " })

	try editor.setMode(.hex)
	try editor.scroll(rows: 100_000)
	let last = editor.document.count / editor.hexBytesPerRow
	#expect(editor.topOffset / editor.hexBytesPerRow == last - 20)

	// What fits does not scroll.
	let small = Editor(document: Document(bytes: Array(lines(20).utf8)), columns: 60, rows: 20)
	try small.scroll(rows: 5)
	#expect(small.topOffset == 0)
	#expect(try small.scrollExtent() == .init(lastTop: 0, visible: small.document.count))
}

@Test func theScrollBarDoesNotShrinkAtTheEnd() throws {
	for (wrap, mode) in [(WrapMode.word, Editor.Mode.text), (.none, .text), (.word, .hex)] {
		let text = (1...300).map { _ in "0123456789 abcdefghi" }.joined(separator: "\n")
		let editor = Editor(document: Document(bytes: Array(text.utf8)), columns: 80, rows: 20)
		editor.wrap = wrap
		try editor.setMode(mode)
		_ = try editor.render()
		let start = try editor.scrollExtent()
		var top = -1
		while editor.topOffset > top {
			top = editor.topOffset
			let extent = try editor.scrollExtent()
			#expect(abs(extent.visible - start.visible) <= 21 && extent.lastTop == start.lastTop)
			try editor.scroll(rows: 1)
			_ = try editor.render()
		}
		#expect(top == start.lastTop, "the end that was told in advance")
	}
}

/// What is remembered about the last rows is what a fresh editor finds, whatever is edited.
@Test func scrollExtentFuzz() throws {
	var seed: UInt64 = 5
	func random(_ n: Int) -> Int {
		seed = seed &* 6364136223846793005 &+ 1442695040888963407
		return Int((seed >> 33) % UInt64(n))
	}
	for round in 0..<30 {
		let text = (0..<random(120) + 1).map { _ in String(repeating: "word ", count: random(8)) }.joined(separator: "\n")
		let editor = Editor(document: Document(bytes: Array(text.utf8)), columns: 40, rows: 4 + random(12))
		editor.wrap = WrapMode.allCases[random(3)]
		for step in 0..<40 {
			switch random(6) {
			case 0: try editor.goTo(offset: random(editor.document.count + 1))
			case 1: try editor.insert(text: ["x", "\n", "ab cd\n"][random(3)])
			case 2: try editor.deleteBackward()
			case 3: try editor.undo()
			case 4: try editor.scroll(rows: random(60) - 30)
			default: try editor.scroll(toFraction: Double(random(100)) / 99)
			}
			_ = try editor.render()
			let extent = try editor.scrollExtent()
			let fresh = Editor(
				document: Document(bytes: try editor.document.bytes(in: 0..<editor.document.count)), columns: 40, rows: editor.height)
			fresh.wrap = editor.wrap
			_ = try fresh.status()
			_ = try editor.status()
			try fresh.scroll(toFraction: 1)
			_ = try fresh.render()
			#expect(editor.topOffset <= fresh.topOffset, "round \(round) step \(step)")
			// Rows of one wrapped paragraph may break elsewhere after an edit before them.
			if editor.wrap == .none { #expect(extent.lastTop == fresh.topOffset, "round \(round) step \(step)") }
		}
	}
}

@Test func countingMatches() throws {
	let host = Host("one two One two\nONE óne ÓNE\n")
	let session = host.session
	func count(_ text: String) -> Session.CountResult? {
		var result: Session.CountResult?
		session.count(text) { result = $0 }
		host.wait { result != nil }
		return result
	}
	#expect(count("one") == .counted(1) && count("two") == .counted(2) && count("") == .counted(0))
	#expect(count("none") == .counted(0))
	session.ignoresCase = true
	#expect(count("one") == .counted(3) && count("óne") == .counted(2))
	#expect(host.changes == 0 && session.message.isEmpty && host.editor.selection == nil)

	// Beside a search, and overtaken by another count.
	var first: Session.CountResult?, second: Session.CountResult?, found: Session.FindResult?
	session.count("one") { first = $0 }
	session.find("two") { found = $0 }
	session.count("two") { second = $0 }
	#expect(first == .cancelled)
	host.wait { second != nil && found != nil }
	#expect(second == .counted(2) && found == .found(4..<7))
	session.count("one") { first = $0 }
	session.cancelCount()
	#expect(first == .cancelled)

	#expect(session.countsUnasked)
	session.document.setMemory(.automatic, limit: 5)
	#expect(!session.countsUnasked)
}

@Test func aRefusedReplacementSaysSo() throws {
	let host = Host("one two")
	host.session.perform(.toggleHex)
	host.editor.hexPane = .ascii
	#expect(host.find("one") == .found(0..<3))
	#expect(try !host.session.replaceFound(with: "longer"))
	#expect(host.session.messageTexts.first?.code == .editOverwriteKeepsLength && host.text == "one two")
	#expect(try host.session.replaceFound(with: "ONE"))
	#expect(host.text == "ONE two")
}

@Test func tildesCanBeSwitchedOff() throws {
	guard case .run(let options) = LaunchOptions.parse(["--no-tildes"]) else { return #expect(Bool(false)) }
	#expect(try !options.makeSession(path: nil).editor.showEndMarks)
	let host = Host("a")
	host.session.perform(.toggleEndMarks)
	#expect(!host.editor.showEndMarks && host.session.messageTexts.first?.code == .endMarksOff)
}
