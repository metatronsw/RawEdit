import Foundation
import Testing
@testable import RawEditMarkdownEngine

// The parser of RawEdit against cmark: the page has to be the same, byte for byte.

private struct Dice: RandomNumberGenerator {
	var state: UInt64
	mutating func next() -> UInt64 {
		state &+= 0x9E37_79B9_7F4A_7C15
		var z = state
		z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
		z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
		return z ^ (z >> 31)
	}
}

private func pages(_ text: [UInt8], places: Bool) -> (own: [UInt8], cmark: [UInt8]) {
	(MarkdownHTML.write(utf8: text, places: places), text.withUnsafeBufferPointer { MarkdownHTML.render(utf8: $0, places: places) })
}

private func shown(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self).debugDescription }

/// A shorter text that still gives two pages, for whoever has to find out why.
private func shortened(_ text: [UInt8], places: Bool) -> [UInt8] {
	func differs(_ text: [UInt8]) -> Bool { let (own, cmark) = pages(text, places: places); return own != cmark }
	var text = text, size = max(1, text.count / 2)
	while size > 0 {
		var from = 0
		while from < text.count {
			var less = text
			less.removeSubrange(from..<min(from + size, text.count))
			if !less.isEmpty, differs(less) { text = less } else { from += size }
		}
		size /= 2
	}
	return text
}

private func withoutPlaces(_ page: [UInt8]) -> [UInt8] {
	let text = String(decoding: page, as: UTF8.self)
	return Array(text.replacingOccurrences(of: " data-sourcepos=\"[0-9:-]*\"", with: "", options: .regularExpression).utf8)
}

/// How many of the texts give another page than cmark; the first ones are reported.
private func compare(_ texts: [[UInt8]], reported: Int = 6) {
	var wrong = 0, cut = 0
	for text in texts {
		for places in [false, true] {
			let (own, cmark) = pages(text, places: places)
			guard own != cmark else { continue }
			// cmark reads on after the end of the name in `[^[]]`, and its page stops at what it finds there.
			if let last = cmark.last, last != 10 { cut += 1; break }
			// The name of a note with a line end in code or HTML in it depends on whether cmark was asked for places.
			if places, withoutPlaces(cmark) != pages(text, places: false).cmark { cut += 1; break }
			wrong += 1
			if wrong <= reported {
				let text = shortened(text, places: places), (own, cmark) = pages(text, places: places)
				Issue.record("\(shown(text))\n  own   \(shown(own))\n  cmark \(shown(cmark))")
			}
			break
		}
	}
	#expect(wrong == 0, "\(wrong) of \(texts.count)")
}

private func compareRandom(_ pieces: [String], length: ClosedRange<Int>, rounds: Int, seed: UInt64) {
	let more = ProcessInfo.processInfo.environment["RAWEDIT_MARKDOWN_ROUNDS"].flatMap(Int.init) ?? 1
	var dice = Dice(state: seed &+ UInt64(more) &* 1000)
	let pieces = pieces.map { Array($0.utf8) }
	for _ in 0..<more {
		compare((0..<rounds).map { _ in (0..<Int.random(in: length, using: &dice)).flatMap { _ in pieces.randomElement(using: &dice)! } })
	}
}

@Test func theOwnPageOfEveryExampleIsTheSame() throws {
	let texts = try ["spec.txt", "extensions.txt"].flatMap { try examples($0) }.map { Array($0.markdown.utf8) }
	compare(texts)
	// Without a line end at the end; in a quote; in an item; cut in two.
	compare(texts.map { Array($0.dropLast()) })
	compare(texts.map { text in Array("> ".utf8) + text.flatMap { $0 == 10 ? Array("\n> ".utf8) : [$0] } })
	compare(texts.map { text in Array("1. a\n\n   ".utf8) + text.flatMap { $0 == 10 ? Array("\n   ".utf8) : [$0] } })
	compare(texts.map { text in text.flatMap { $0 == 10 ? [13, 10] : [$0] } })
	compare(texts.map { Array($0.prefix($0.count * 2 / 3)) })
	compare([Array(texts.joined(separator: [10]))])
}

@Test func theOwnPageOfThinkNodesSamplesIsTheSame() throws {
	struct Sample: Decodable { let text, plain, placed: String }
	let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/thinknodes.json")
	let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: file))
	#expect(samples.count > 700)
	for sample in samples {
		let text = Array(sample.text.utf8)
		#expect(MarkdownHTML.write(utf8: text, places: false, options: thinkNodes) == Array(sample.plain.utf8), "\(sample.text)")
		#expect(MarkdownHTML.write(utf8: text, options: thinkNodes) == Array(sample.placed.utf8), "\(sample.text)")
	}
	compare(samples.flatMap { [Array($0.text.utf8), Array($0.placed.utf8)] })
}

/// Also when the code is over the limits, and the footnotes with code in them come last.
@Test func theLimitsOfColouredCodeAreTheSame() {
	let block = "```js\nvar a = 1\nvar b\n```\n\n"
	let text = Array(("[^1]: note\n\n    ```js\n    var c\n    ```\n\n" + block + "a[^1]\n\n" + block + "- " + block).utf8)
	for limit in [0, 5, 8, 20, 30, 40, 60, 1_000] {
		for blockLimit in [0, 3, 10, 1_000] {
			var options = MarkdownHTML.Options()
			options.colouredLimit = limit
			options.colouredBlockLimit = blockLimit
			let cmark = text.withUnsafeBufferPointer { MarkdownHTML.render(utf8: $0, options: options) }
			#expect(MarkdownHTML.write(utf8: text, options: options) == cmark, "\(limit), \(blockLimit)")
		}
	}
}

/// Four times the length may take about four times the time, whatever the text is.
@Test func theOwnPageTakesTimeInProportion() {
	func now() -> Double {
		var time = timespec()
		clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
		return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
	}
	let shapes = [
		"[", "*a ", "a**b_c_", "[a](", "![a[", ">", "- ", "   - >", "<a b=c ", "<!-- a", "<!A ", "<?", "`a``", "a@b.c@", "www.a((", "|a", "[^a] ", "[a]: b\n", "[a][", "~a ~~b", "&amp;&", "^[a](",
		"[a](b \"", "http://a_", "a|b\n-|-\n", "1. a\n\n   b\n", "[a\n", "a_*b_*", "```\na\n", "![[]()",
	]
	for shape in shapes {
		func seconds(_ count: Int) -> Double {
			let text = Array(String(repeating: shape, count: count).utf8), start = now()
			_ = MarkdownHTML.write(utf8: text)
			return now() - start
		}
		let short = seconds(1_000), long = seconds(4_000)
		#expect(long < max(0.02, short) * 10, "\(shape): \(short) s, \(long) s")
	}
}

@Test func randomBlocksGiveTheSamePage() {
	compareRandom(
		["- ", "* ", "1. ", "2) ", "12. ", "> ", ">", "  ", "    ", " ", "\t", "\n", "\n", "\n", "\n\n", "a", "b c", "# ", "## x ##", "===", "---", "***",
		"```", "```js\n", "~~~", "`", "[ ] ", "[x] ", "-", "+ ", "\r\n", "=", "#", "* * *", "\\"],
		length: 2...16, rounds: 8_000, seed: 1)
}

@Test func randomTablesGiveTheSamePage() {
	compareRandom(
		["|", "|", "|", "a", "b", " ", "\n", "\n", "|---|", "|-|-|\n", "| a | b |\n", ":-:", "--:", "-", "\\|", "\\", "`", "*", "> ", "- ", "    ", "\t", "[^1]", "[a]",
		"\n[a]: /b", "\u{B}", "é", "a@b.cd", "~", "|a|b|\n|-|-|\n"],
		length: 3...16, rounds: 8_000, seed: 2)
}

@Test func randomSignsGiveTheSamePage() {
	compareRandom(["*", "**", "_", "__", "~", "~~", "***", "a", "b", " ", ".", "\n", "é", "“", "\\", "`", "(", "\u{A0}", "~~~", "[", "](x)"], length: 3...18, rounds: 8_000, seed: 3)
}

@Test func randomLinksGiveTheSamePage() {
	compareRandom(
		["[", "]", "(", ")", "![", "^[", "<", ">", "a", "b", " ", "\n", "\"", "'", "\\", "[a]", "[b]: ", "\n\n[a]: /u 't'\n", "/x", "](", "](/u \"t\")", "][", "*", "**", "_",
		"[^", "[^a]", "\n\n[^a]: ", "`", "&amp;", "&ouml;", "&#35;", "javascript:", "É", "ß", "ẞ", "[É]: é", "[é]", "^[a](b)", "\n\n^[a]: c\n", "data:image/png", "%20", "\t"],
		length: 3...16, rounds: 8_000, seed: 4)
}

@Test func randomHTMLGivesTheSamePage() {
	compareRandom(
		["<", ">", "</", "/>", "<a", "<a href=\"", "\"", "'", "=", " ", "\n", "\n\n", "<!--", "-->", "--", "-", "<!", "<!A ", "<?", "?>", "?", "<![CDATA[", "]]>", "]", "div", "<div>", "<div",
		"</div>", "script", "<pre>", "</pre>", "<script>", "</style>", "a", "b=c", "x:", "https:", "a@b.c", "*", "`", "    ", "> ", "- ", "\u{C}"],
		length: 2...14, rounds: 8_000, seed: 5)
}

@Test func randomAddressesGiveTheSamePage() {
	compareRandom(
		["www.", "http://", "https://", "ftp://", "HTTP://", "a.b", "a_b", "a", "b", ".", "_", "-", "/", "?", "&", "&amp;", ";", "(", ")", "*", "~", "<", ">", " ", "\n", "@", "a@b.cd", "x@y.z1",
		"mailto:", "xmpp:", ":", "é", "[", "]", "](", "\\", "`", "w", "'", "\"", "+", "1", "!", "![", "&lt;", "^["],
		length: 2...12, rounds: 8_000, seed: 6)
}

@Test func randomNotesGiveTheSamePage() {
	compareRandom(
		["[^a]", "[^b]", "[^A]", "[^", "]", "\n[^a]: ", "\n\n[^b]: ", "[^a]: x\n", "a", " ", "\n", "\n\n", "    ", "- ", "> ", "*", "`", "|a|\n|-|\n", "[^a][^a]", "# ", "[a]", "(", "w", "^", "\\", "&amp;",
		"[^é%]", "[^é%]: ", "```\n"],
		length: 2...14, rounds: 8_000, seed: 7)
}

@Test func oddBytesGiveTheSamePage() {
	var dice = Dice(state: 8), texts: [[UInt8]] = []
	let some: [UInt8] = [0, 9, 10, 10, 11, 12, 13, 32, 32, 35, 42, 45, 60, 62, 91, 93, 96, 97, 98, 124, 0x80, 0xBF, 0xC1, 0xC3, 0xA9, 0xE0, 0xA0, 0xE2, 0x80, 0xED, 0xF0, 0x9F, 0x98, 0x80, 0xF4, 0x90, 0xF8, 0xFF, 0xEF, 0xBB]
	for _ in 0..<8_000 { texts.append((0..<Int.random(in: 1...12, using: &dice)).map { _ in some.randomElement(using: &dice)! }) }
	texts += [[], [10], [0xEF, 0xBB, 0xBF], [0xEF, 0xBB, 0xBF, 35, 32, 97], [0xEF, 0xBB, 0xBF, 10, 97]]
	compare(texts)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_MARKDOWN_SAMPLES"] != nil))
func theOwnPageOfAFolderOfSamplesIsTheSame() throws {
	let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["RAWEDIT_MARKDOWN_SAMPLES"]!).appendingPathComponent("in")
	let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
	#expect(!files.isEmpty)
	compare(try files.map { [UInt8](try Data(contentsOf: $0)) })
}
