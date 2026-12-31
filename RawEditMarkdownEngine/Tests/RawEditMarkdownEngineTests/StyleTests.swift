import CMarkGFM
import Foundation
import RawEditEditor
import RawEditHighlight
import RawEditText
import Testing

/// The editor's bold and italic (`CodeLanguageKind.textStyles`) against what cmark makes of the same text:
/// every letter of the text, in order, must have the same style in both.

private typealias Node = UnsafeMutablePointer<cmark_node>

/// The letters that the page shows, with their styles. Nil if there is something in it that is not compared.
private func cmarkLetters(_ text: String) -> [(UInt8, CodeTextStyle)]? {
	cmark_gfm_core_extensions_ensure_registered()
	guard let parser = cmark_parser_new(CMARK_OPT_FOOTNOTES) else { return nil }
	defer { cmark_parser_free(parser) }
	for name in ["table", "strikethrough", "autolink", "tasklist"] {
		cmark_parser_attach_syntax_extension(parser, cmark_find_syntax_extension(name))
	}
	cmark_parser_feed(parser, text, text.utf8.count)
	guard let document = cmark_parser_finish(parser), let iterator = cmark_iter_new(document) else { return nil }
	defer { cmark_iter_free(iterator); cmark_node_free(document) }
	var letters: [(UInt8, CodeTextStyle)] = [], bold = 0, italic = 0
	while true {
		let event = cmark_iter_next(iterator)
		if event == CMARK_EVENT_DONE { return letters }
		guard let node = cmark_iter_get_node(iterator) else { return nil }
		let step = event == CMARK_EVENT_ENTER ? 1 : -1, type = cmark_node_get_type(node)
		if type == CMARK_NODE_STRONG { bold += step }
		if type == CMARK_NODE_EMPH { italic += step }
		if type == CMARK_NODE_HTML_INLINE || type == CMARK_NODE_HTML_BLOCK || type == CMARK_NODE_FOOTNOTE_REFERENCE { return nil }
		if event == CMARK_EVENT_ENTER, type == CMARK_NODE_TEXT || type == CMARK_NODE_CODE || type == CMARK_NODE_CODE_BLOCK,
			let literal = cmark_node_get_literal(node)
		{
			let style: CodeTextStyle = [bold > 0 ? .bold : [], italic > 0 ? .italic : []]
			for byte in String(cString: literal).utf8 where byte.isLetter { letters.append((byte, style)) }
		}
	}
}

/// The same from the editor's side.
private func ownLetters(_ text: String) -> [(UInt8, CodeTextStyle)] {
	let bytes = Array(text.utf8)
	var styles = [CodeTextStyle](repeating: [], count: bytes.count), end = 0
	for one in CodeLanguageKind.markdown.textStyles(in: bytes)!.ranges {
		// In order, and none empty.
		#expect(one.range.lowerBound >= end && !one.range.isEmpty && !one.style.isEmpty)
		end = one.range.upperBound
		for index in one.range { styles[index] = one.style }
	}
	return bytes.indices.filter { bytes[$0].isLetter }.map { (bytes[$0], styles[$0]) }
}

private func shown(_ letters: [(UInt8, CodeTextStyle)]) -> String {
	letters.map { String(UnicodeScalar($0.0)) + ["", "ᵇ", "ⁱ", "ᵇⁱ"][Int($0.1.rawValue)] }.joined()
}

private struct Random: RandomNumberGenerator {
	var state: UInt64
	mutating func next() -> UInt64 {
		state &+= 0x9E37_79B9_7F4A_7C15
		var z = state
		z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
		z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
		return z ^ (z >> 31)
	}
}

/// Compares random texts made of `pieces`; how many could be compared.
private func compare(_ pieces: [String], length: ClosedRange<Int>, rounds: Int, seed: UInt64) -> Int {
	var random = Random(state: seed), compared = 0, wrong = 0
	for _ in 0..<rounds {
		let text = (0..<Int.random(in: length, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
		// `[text][name]` counts as a link here, whether the name leads anywhere or not.
		guard !text.contains("]["), let wanted = cmarkLetters(text) else { continue }
		let own = ownLetters(text)
		// Letters that the page does not show: the name after a fence, an address.
		guard own.map(\.0) == wanted.map(\.0) else { continue }
		compared += 1
		guard shown(own) != shown(wanted) else { continue }
		wrong += 1
		if wrong <= 6 { Issue.record("\(text.debugDescription)\n  own   \(shown(own))\n  cmark \(shown(wanted))") }
	}
	#expect(wrong == 0, "\(wrong) of \(compared)")
	return compared
}

@Test func signsArePairedAsCmarkDoes() {
	let pieces = ["a", "b", "c", " ", "*", "**", "***", "_", "__", "*", "_", "**", ".", "„", "”", "é", "–", "\u{A0}", "~~", "~", "\\", "`", "``", "(", "x"]
	#expect(compare(pieces, length: 2...14, rounds: 30_000, seed: 1) > 25_000)
	#expect(compare(pieces, length: 20...80, rounds: 3_000, seed: 2) > 2_500)
}

@Test func linksAndAddressesKeepTheirSigns() {
	let pieces = ["a", "b ", "*", "**", "_", "[", "](1)", "](<2> \"3\")", "]", "![", " ", "*", "**", "<1", ">", "\\", "`", "(", ")", "x"]
	#expect(compare(pieces, length: 2...16, rounds: 30_000, seed: 3) > 20_000)
}

@Test func paragraphsEndWhereCmarksDo() {
	let pieces = [
		"a", "b", "*", "**", "_", " ", "\n", "\n", "\n\n", "\n- ", "\n* ", "\n1. ", "\n2) ", "\n> ", "\n  ", "\n    ", "\n# ", "\n## ",
		"\n---\n", "\n***\n", "\n===\n", "\n```\n", "\n~~~\n", "\n   ", "\n>", "\n  - ", "\n     ", "\r\n", "\n\t", "\n   > ", "\n>\t",
	]
	#expect(compare(pieces, length: 3...14, rounds: 30_000, seed: 4) > 25_000)
}

@Test func tableCellsStandAlone() {
	let pieces = ["a", "*", "**", "|", " | ", "b", "_", "\\|", "\n| a | b |\n|---|:-:|\n", "\n|-|-|\n", "\n", "\n\n", "| *a | b* |\n", "`"]
	#expect(compare(pieces, length: 3...14, rounds: 20_000, seed: 5) > 15_000)
}

/// The lines and levels of the headings on the page. Nil if there is a footnote, which moves to the end of it.
private func cmarkHeadings(_ text: String) -> [[Int]]? {
	cmark_gfm_core_extensions_ensure_registered()
	guard let parser = cmark_parser_new(CMARK_OPT_FOOTNOTES) else { return nil }
	defer { cmark_parser_free(parser) }
	for name in ["table", "strikethrough", "autolink", "tasklist"] {
		cmark_parser_attach_syntax_extension(parser, cmark_find_syntax_extension(name))
	}
	cmark_parser_feed(parser, text, text.utf8.count)
	guard let document = cmark_parser_finish(parser), let iterator = cmark_iter_new(document) else { return nil }
	defer { cmark_iter_free(iterator); cmark_node_free(document) }
	var headings: [[Int]] = []
	while true {
		let event = cmark_iter_next(iterator)
		if event == CMARK_EVENT_DONE { return headings }
		guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator) else { continue }
		if cmark_node_get_type(node) == CMARK_NODE_FOOTNOTE_DEFINITION { return nil }
		if cmark_node_get_type(node) == CMARK_NODE_HEADING { headings.append([Int(cmark_node_get_start_line(node)), Int(cmark_node_get_heading_level(node))]) }
	}
}

/// The outline that the editor's index of blocks collects.
@Test func theOutlineHasTheHeadingsOfThePage() throws {
	let pieces = [
		"a", "b", " ", "\n", "\n", "\n\n", "\n- ", "\n1. ", "\n> ", "\n  ", "\n    ", "\n# ", "\n## ", "\n###### x #\n", "\n#", "\n---\n", "\n===\n",
		"\n==\n", "\n```\n", "\n~~~\n", "\n>", "\n   > ", "\n>\t", "\n  - ", "\r\n", "\n\t", "\n<div>\n", "\n<!--", "-->",
	]
	var random = Random(state: 9), texts: [String] = []
	for _ in 0..<40_000 {
		texts.append((0..<Int.random(in: 3...14, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined())
	}
	for name in ["spec.txt", "extensions.txt"] { texts += try examples(name).map(\.markdown) }
	var wrong = 0, headings = 0
	for text in texts {
		// (After an address cmark gives the line of that.)
		guard !text.contains("]:"), let wanted = cmarkHeadings(text) else { continue }
		let bytes = Array(text.utf8), editor = Editor(document: TextBuffer(bytes: bytes))
		editor.language = .markdown
		while let job = editor.blockJob() { editor.apply(try job.run()) }
		let own = editor.outline().headings.map { heading in [bytes[..<heading.offset].reduce(1) { $1 == 10 ? $0 + 1 : $0 }, heading.level] }
		headings += wanted.count
		guard own != wanted else { continue }
		wrong += 1
		if wrong <= 6 { Issue.record("\(text.debugDescription)\n  own   \(own)\n  cmark \(wanted)") }
	}
	#expect(wrong == 0 && headings > 20_000, "\(wrong) of \(texts.count), \(headings) headings")
}

/// The examples of the specification, and real documents: this package's own and the plans of RawEdit.
@Test func documentsHaveTheStylesOfTheirPages() throws {
	let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
	var texts: [String] = []
	for name in ["spec.txt", "extensions.txt"] {
		texts += try examples(name).map(\.markdown)
	}
	let root = tests.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
	for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where file.pathExtension == "md" {
		// Blank lines and lines that begin something keep one odd place from hiding the rest.
		texts += try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n\n")
	}
	var compared = 0
	for text in texts {
		guard let wanted = cmarkLetters(text) else { continue }
		let own = ownLetters(text)
		guard own.map(\.0) == wanted.map(\.0) else { continue }
		compared += 1
		#expect(shown(own) == shown(wanted), "\(text)")
	}
	#expect(compared > 600, "\(compared)")
}

@Test func theTimeForStylesGrowsWithTheText() {
	func now() -> Double {
		var time = timespec()
		clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
		return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
	}
	for piece in ["*a ", "**a ", "*a_ ", "_a* ", "[*", "*[", "](", "[a](", "`", "`a``", "<a ", "<a b=\"", "<!--", "<", "*a\n", "| *a ", "> ", "- ", "https://a", "***", "a**b", "1. ", "[a](b \"", "|-\n"] {
		func time(_ size: Int) -> Double {
			let bytes = Array(String(repeating: piece, count: size / piece.utf8.count).utf8) + Array(" *".utf8)
			let start = now()
			_ = CodeLanguageKind.markdown.textStyles(in: bytes)
			return now() - start
		}
		_ = time(1 << 11)
		let (small, large) = (time(1 << 13), time(1 << 16))
		// Eight times as much text; sixty-four times the time would be the square.
		#expect(large < max(small, 0.002) * 28, "\(piece.debugDescription): \(small) \(large)")
	}
}
