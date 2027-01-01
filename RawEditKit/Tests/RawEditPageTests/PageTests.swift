import Foundation
import RawEditEditor
import RawEditHighlight
import Testing
@testable import RawEditPage

/// Every letter is half as wide as it is high; bold ones a little wider.
func plainFonts() -> PageFonts {
	PageFonts { face, size in
		let letter = Float(size) * (face.contains(.bold) ? 0.55 : 0.5)
		return PageFont(face: face, size: size, ascent: size, descent: size * 0.25) { first in
			// Up to U+24FF, but for what is shaped, wide or a mark.
			(0..<256).map { first < 0x2500 && Unicode.Scalar(first + $0) != nil ? letter : -1 }
		} measure: { Double($0.count) * size * 0.6 }
	}
}

func layout(_ text: String, width: Double = 400, size: Double = 14) -> PageLayout {
	PageLayout(PageContent(Array(text.utf8)), style: PageStyle(size: size), width: width, fonts: plainFonts())
}

func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
	var view = String.UnicodeScalarView()
	view.append(contentsOf: scalars)
	return String(view)
}

/// The lines of a plain text of 16 points, which has 8 points for each letter.
func lines(_ text: String, columns: Int) -> [String] {
	let one = PageText()
	one.scalars = Array(text.unicodeScalars)
	var run = PageRun(from: 0, face: [], size: 16)
	run.range = 0..<one.scalars.count
	one.runs = [run]
	one.breakLines(Double(columns) * 8, PageText.Measures(fonts: plainFonts(), size: 16, lineHeight: 1.5))
	return one.lines.map { string(one.scalars[$0.range]) }
}

struct SplitMix: RandomNumberGenerator {
	var state: UInt64
	mutating func next() -> UInt64 {
		state &+= 0x9E37_79B9_7F4A_7C15
		var z = state
		z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
		z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
		return z ^ (z >> 31)
	}
}

@Suite struct BreakingTests {
	@Test func linesBreakAtSpacesAndSomeSigns() {
		#expect(lines("one two three", columns: 7) == ["one two ", "three"])
		// The space may hang over the edge.
		#expect(lines("one two   three", columns: 7) == ["one two   ", "three"])
		#expect(lines("abcdefghij", columns: 4) == ["abcd", "efgh", "ij"])
		#expect(lines("a abcdefghij", columns: 4) == ["a ", "abcd", "efgh", "ij"])
		#expect(lines("one\ntwo", columns: 9) == ["one\n", "two"])
		#expect(lines("one two-three", columns: 9) == ["one two-", "three"])
		#expect(lines("one -5 a-1", columns: 5) == ["one ", "-5 ", "a-1"])
		#expect(lines("see a/bcdef", columns: 7) == ["see a/", "bcdef"])
		#expect(lines("", columns: 5) == [""])
		#expect(lines("a\u{A0}b c", columns: 3) == ["a\u{A0}b ", "c"])
	}

	@Test func otherScripts() {
		// Two columns each; no line begins with a full stop.
		#expect(lines("日本語日本", columns: 7) == ["日本語", "日本"])
		#expect(lines("日本語。日本", columns: 6) == ["日本", "語。日", "本"])
		// A mark, and what makes one emoji of several, go with the letter before them.
		#expect(lines("abe\u{301}cd", columns: 3) == ["abe\u{301}", "cd"])
		#expect(lines("👩‍👩‍👧👍🏽🇭🇺❤️", columns: 4) == ["👩‍👩‍👧👍🏽", "🇭🇺❤️"])
		// Without spaces: as many letters as fit.
		let thai = String(repeating: "ก", count: 20)
		#expect(lines(thai, columns: 10).map(\.unicodeScalars.count) == [8, 8, 4])
		// Words from right to left change places, and keep their own order in the text.
		let one = PageText()
		one.scalars = Array("ab שלום עולם cd".unicodeScalars)
		var run = PageRun(from: 0, face: [], size: 10)
		run.range = 0..<one.scalars.count
		one.runs = [run]
		one.breakLines(1000, PageText.Measures(fonts: plainFonts(), size: 10, lineHeight: 1.5))
		#expect(one.words.count == 2 && one.places[3] > one.places[8] && one.places[13] > one.places[3])
		#expect(one.places[8] == one.places[2] + one.widths[2])
	}

	/// Nothing is lost, no line is too long, and each has all that fits.
	@Test func randomTextsFillTheirLines() {
		let seed = UInt64.random(in: 0...UInt64.max)
		var rng = SplitMix(state: seed)
		let parts = ["a", "word", "ő", " ", " ", "  ", "\n", "-", "/", "日", "本", "。", "é", "e\u{301}", "👍🏽", "longerword", "(", ")", "שלום", "x-y", "กขค"]
		for _ in 0..<400 {
			let text = (0..<Int.random(in: 0...80, using: &rng)).map { _ in parts.randomElement(using: &rng)! }.joined()
			let one = PageText()
			one.scalars = Array(text.unicodeScalars)
			// Several runs, bold ones and code.
			var at = 0
			while at < one.scalars.count {
				let to = min(at + Int.random(in: 1...20, using: &rng), one.scalars.count)
				var run = PageRun(from: at, face: Bool.random(using: &rng) ? .bold : [], size: 10)
				run.range = at..<to
				if Int.random(in: 0..<4, using: &rng) == 0 { run.flags = [.code, .opens, .closes] }
				one.runs.append(run)
				at = to
			}
			let width = Double(Int.random(in: 3...40, using: &rng)) * 5
			one.breakLines(width, PageText.Measures(fonts: plainFonts(), size: 10, lineHeight: 1.5))
			#expect(one.lines.first?.range.lowerBound == 0 && one.lines.last?.range.upperBound == one.scalars.count, "seed \(seed)")
			for (line, next) in zip(one.lines, one.lines.dropFirst()) {
				#expect(line.range.upperBound == next.range.lowerBound && !line.range.isEmpty, "seed \(seed)")
				#expect(line.top + line.height == next.top)
			}
			for line in one.lines where line.width > width + 0.1 {
				// Only what cannot be divided is wider.
				let units = line.range.filter { one.widths[$0] >= 0 && one.scalars[$0] != " " && one.scalars[$0] != "\n" }
				#expect(units.count <= 1, "seed \(seed): \(string(one.scalars[line.range]))")
			}
			// A click on a letter finds it.
			for line in one.lines {
				for index in line.range where one.widths[index] > 0 && one.scalars[index] != "\n" && one.word(startingAt: index) == nil {
					let found = one.offset(x: Double(one.places[index] + one.widths[index] / 4), y: line.top + 1)
					#expect(found.offset == index && found.isOn == index, "seed \(seed): \(index) \(found) \(one.scalars[line.range].map { String($0.value, radix: 16) }) from \(line.range.lowerBound) \(one.places[line.range]) \(one.widths[line.range])")
				}
			}
		}
	}
}

private extension PageText {
	func word(startingAt index: Int) -> Range<Int>? { words.first { $0.lowerBound == index } }
}

@Suite struct PageItemTests {
	private func kinds(_ text: String) -> [PageItem.Kind] { PageContent(Array(text.utf8)).items.map(\.kind) }

	@Test func blocksBecomeItems() {
		#expect(kinds("# a\n\ntext\n\n---\n\n| a | b |\n|---|---|\n| c | d |\n\n```swift\nlet a = 1\n```\n") == [.heading, .text, .rule, .row, .row, .code])
		#expect(kinds("").isEmpty && kinds("<div>\n").isEmpty)
		let code = PageContent(Array(("```\n" + String(repeating: "x\n", count: 200) + "```\n").utf8))
		#expect(code.items.map(\.count) == [64, 64, 64, 8] && code.items.map(\.isFirst) == [true, false, false, false])
		#expect(code.items.map(\.line) == [1, 66, 130, 194] && code.items.last?.endLine == 203)
	}

	@Test func roomsBetweenBlocksCollapse() {
		func gaps(_ text: String) -> [Float] { PageContent(Array(text.utf8)).items.map { ($0.gap * 14).rounded() } }
		#expect(gaps("a\n\nb\n\n# c\n\nd") == [0, 16, 24, 16])
		// Close lists; the items of a loose one are paragraphs.
		#expect(gaps("a\n\n- b\n- c\n  - d\n- e\n\nf") == [0, 16, 4, 0, 4, 16])
		#expect(gaps("- b\n\n- c\n") == [0, 16])
		#expect(gaps("> a\n>\n> b\n\nc") == [0, 16, 16])
	}

	@Test func listsHaveTheirSigns() {
		let page = layout("3. a\n4. - b\n   - [x] c\n5.\n- d\n  > - e\n")
		func signs(_ index: Int) -> [PageSign.Kind] { page.box(index).signs.map(\.kind) }
		#expect(signs(0) == [.number(["3", "."])])
		#expect(signs(1) == [.bullet(depth: 2), .number(["4", "."])])
		#expect(signs(2) == [.box(isChecked: true)])
		#expect(signs(3) == [.number(["5", "."])] && page.box(3).texts[0].scalars.isEmpty)
		#expect(signs(4) == [.bullet(depth: 1)])
		#expect(signs(5) == [.bullet(depth: 2)] && page.box(5).bars.count == 1 && page.box(5).isQuiet)
		// What is further in stands further right.
		#expect(page.box(1).left == page.box(0).left + 28 && page.box(5).left == page.box(4).left + 28 + 17.5)
	}

	@Test func textsHaveTheirLooks() throws {
		let page = layout("a **b *c* `d`** ~~e~~ [f](http://x.y) ![g](h.png)\\\ni &amp; <b>j</b> [k](javascript:l)")
		let text = page.box(0).texts[0]
		#expect(string(text.scalars) == "a b c d e f g\ni & j k")
		func run(_ letter: Unicode.Scalar) throws -> PageRun {
			let index = try #require(text.scalars.firstIndex(of: letter))
			return try #require(text.run(at: index))
		}
		#expect(try run("a").face == [] && run("b").face == .bold && run("c").face == [.bold, .italic])
		#expect(try run("d").face == .mono && run("d").flags.contains(.code) && run("d").size < 14)
		#expect(try run("e").flags == .strike && run("i").link == -1 && run("k").link == -1)
		#expect(try text.links[Int(run("f").link)] == Array("http://x.y".utf8))
		#expect(text.images.count == 1 && text.images[0].address == Array("h.png".utf8))
		let f = try #require(text.scalars.firstIndex(of: "f"))
		#expect(page.box(0).link(at: f)?.range == f..<f + 1)
		#expect(text.lines.count == 2)
	}

	@Test func picturesTakeTheirRoom() {
		let page = PageLayout(
			PageContent(Array("a ![x](one.png) b\n\n![y](wide.png)".utf8)), style: PageStyle(), width: 400, fonts: plainFonts(),
			imageSize: { $0 == Array("one.png".utf8) ? (50, 100) : (3000, 1500) })
		let first = page.box(0), wide = page.box(1)
		#expect(string(first.texts[0].scalars) == "a \u{FFFC} b" && first.height > 100 && first.height < 115)
		#expect(wide.texts[0].images[0].width == 352 && wide.texts[0].images[0].height == 176)
	}

	@Test func codeHasColoursAndTabs() throws {
		let page = layout("```swift\nlet a = 1 // é\n\tb\n```\n")
		let text = page.box(0).texts[0]
		#expect(string(text.scalars) == "let a = 1 // é\n\tb")
		#expect(text.run(at: 0)?.token == .keyword && text.run(at: 8)?.token == .number && text.run(at: 13)?.token == .comment)
		#expect(abs(text.places[16] - 8 * 14 * 0.85 * 0.5) < 0.01)
		// Colours go on from one item to the next.
		let long = layout("```js\n/*\n" + String(repeating: "x\n", count: 100) + "*/ let y\n```\n")
		#expect(long.box(1).texts[0].run(at: 0)?.token == .comment)
		let last = long.box(1).texts[0]
		#expect(last.run(at: last.scalars.count - 4)?.token == .keyword)
		// Without a fence, and with nothing in it.
		#expect(string(layout("a\n\n    b\n      c\n").box(1).texts[0].scalars) == "b\n  c")
		#expect(layout("```\n```\n").box(0).height == 32)
	}

	@Test func tablesShareTheRoom() {
		let page = layout("| a | b |\n|:-:|--:|\n| c | " + String(repeating: "word ", count: 40) + "|\n| d | e | f |\n")
		let rows = (0..<3).map { page.box($0) }
		#expect(rows.allSatisfy { $0.edges == rows[0].edges && $0.texts.count == 2 })
		#expect(rows[1].width <= rows[1].room + 0.1 && rows[1].height > rows[0].height && !rows[0].movesSideways)
		#expect(rows.map(\.isStriped) == [false, false, true])
		#expect(rows[0].texts[0].run(at: 0)?.face == .bold)
		// The places of the second cell come after those of the first.
		#expect(rows[0].texts[1].start == 2 && rows[0].length == 3)
		#expect(string(rows[0].characters(0..<3)) == "a\tb")
		// Too many columns: moved sideways.
		let wide = layout("|" + String(repeating: " column |", count: 30) + "\n|" + String(repeating: "---|", count: 30) + "\n")
		#expect(wide.box(0).movesSideways)
	}

	@Test func footnotesStandAtTheEnd() throws {
		let page = layout("a[^x] b[^y] c[^x]\n\n[^y]: second\n[^x]: first\n[^z]: never\n\nend")
		#expect(page.content.items.map(\.kind) == [.text, .text, .rule, .text, .text])
		#expect(string(page.box(0).texts[0].scalars) == "a1 b2 c1")
		#expect(string(page.box(3).texts[0].scalars).hasPrefix("first"))
		#expect(page.box(3).signs.map(\.kind) == [.number(["1", "."])])
		let there = try #require(page.box(0).link(at: 1)), back = try #require(page.box(3).link(at: 6))
		#expect(PageLayout.item(ofNote: there.address) == 3 && PageLayout.item(ofNote: back.address) == 0)
		#expect(page.content.item(atLine: 7) == 1)
	}

	@Test func headingsAreListedAndFound() {
		let content = PageContent(Array("# Első *rész*\n\n## A `b` & c!\n\n# Első rész\n".utf8))
		#expect(content.headings.map { string($0.title) } == ["Első rész", "A b & c!", "Első rész"])
		#expect(content.headings.map(\.level) == [1, 2, 1] && content.headings.map(\.line) == [1, 3, 5])
		func find(_ name: String) -> Int? { content.item(named: Array(name.unicodeScalars)) { $0.properties.lowercaseMapping.unicodeScalars.first! } }
		#expect(find("első-rész") == 0 && find("a-b--c") == 1 && find("első-rész-1") == 2 && find("x") == nil && find("") == 0)
	}
}

@Suite struct PagePositionTests {
	private func sample(_ count: Int, _ rng: inout SplitMix) -> String {
		(0..<count).map { index -> String in
			switch Int.random(in: 0..<8, using: &rng) {
			case 0: return "## Heading \(index)\n"
			case 1: return "- one\n- two\n  - three\n"
			case 2: return "```\n" + String(repeating: "code\n", count: Int.random(in: 0...150, using: &rng)) + "```\n"
			case 3: return "| a | b |\n|---|---|\n" + String(repeating: "| c | d |\n", count: Int.random(in: 0...9, using: &rng))
			default: return String(repeating: "words and words ", count: Int.random(in: 1...60, using: &rng)) + "\n"
			}
		}.joined(separator: "\n")
	}

	/// Scrolling by any steps is the same as being there at once, whatever was guessed before.
	@Test func movingAddsUp() {
		let seed = UInt64.random(in: 0...UInt64.max)
		var rng = SplitMix(state: seed)
		let text = sample(120, &rng)
		let page = layout(text), truth = layout(text)
		for index in truth.content.items.indices { _ = truth.box(index) }
		let view = 300.0
		let last = truth.height - view
		var place = PagePosition(), y = 0.0
		for step in 0..<1500 {
			let delta = Double.random(in: -900...1000, using: &rng).rounded()
			place = page.moved(place, by: delta, view: view)
			y = min(max(y + delta, 0), last)
			#expect(abs(truth.y(of: place) - y) < 0.01, "seed \(seed) step \(step)")
			if abs(truth.y(of: place) - y) > 0.01 { return }
		}
		#expect(abs(page.y(of: PagePosition(item: 0, offset: 0))) < 0.01)
		// Far away in one go: as far as the page goes, and no further.
		let end = page.moved(PagePosition(), by: 1e9, view: view)
		#expect(abs(truth.y(of: end) - last) < 0.01)
		#expect(page.moved(end, by: -1e9, view: view) == PagePosition())
		// Sums of heights agree with adding them up.
		var sum = 0.0
		for index in truth.content.items.indices {
			#expect(abs(truth.top(of: index) - sum) < 0.01)
			#expect(truth.position(at: sum + 0.5).item == index)
			sum += truth.box(index).height + truth.gap(index)
		}
	}

	@Test func whatIsInViewCoversIt() {
		var rng = SplitMix(state: 7)
		let page = layout(sample(60, &rng))
		for part in 0..<20 {
			let place = page.settled(page.position(at: page.height * Double(part) / 20), view: 250)
			let seen = page.visible(from: place, view: 250)
			#expect((seen.first?.y ?? 1) - page.gap(seen[0].box.item) <= 0)
			for (one, next) in zip(seen, seen.dropFirst()) {
				#expect(abs(one.y + one.box.height + page.gap(next.box.item) - next.y) < 0.01)
			}
		}
		// Shorter than the view: it does not move.
		#expect(layout("a\n\nb").moved(PagePosition(), by: 50, view: 500) == PagePosition())
		#expect(layout("").visible(from: PagePosition(), view: 100).isEmpty)
	}

	@Test func linesOfTheTextHaveTheirPlace() {
		var rng = SplitMix(state: 11)
		let text = sample(80, &rng)
		let page = layout(text)
		var last = -1.0
		let count = text.split(separator: "\n", omittingEmptySubsequences: false).count
		for index in page.content.items.indices { _ = page.box(index) }
		for line in stride(from: 1.0, through: Double(count), by: 0.25) {
			let place = page.position(ofLine: line)
			let y = page.y(of: place)
			#expect(y >= last - 0.01, "line \(line)")
			last = y
			let item = page.content.items[place.item]
			if line >= Double(item.line), line < Double(item.endLine), line > 1 { #expect(abs(page.line(of: place) - line) < 0.01) }
		}
	}

	@Test func copyingHasTheSigns() {
		let page = layout("# T\n\n1. a\n2. b\n\n- [ ] c\n\n> d **e**\n\n```\nx\ny\n```\n")
		let last = page.content.items.count - 1
		let all = page.characters(from: (0, 0), to: (last, page.box(last).length))
		#expect(string(all) == "T\n\n1. a\n2. b\n\n- [ ] c\n\nd e\n\nx\ny")
		#expect(string(page.characters(from: (1, 0), to: (2, 1))) == "1. a\n2. b")
	}

	/// Nothing in a text may stop it, and what is laid out is finite.
	@Test func anyTextCanBeShown() {
		let seed = UInt64.random(in: 0...UInt64.max)
		var rng = SplitMix(state: seed)
		let parts = [
			"# ", "- ", "1. ", "> ", "```", "~~~", "|", "|---|\n", "\n", "\n", "\n\n", "    ", "\t", "*", "**", "`", "[", "](a)", "![", "[^a]", "[^a]: ",
			"word", "é", "日本", "\\", "<b>", "&amp;", "---\n", "===\n", "- [x] ", "👍🏽", "שלום", "\u{0}", "\u{301}", "\r\n", "https://a.b ", "\u{200D}",
		]
		for round in 0..<600 {
			let text = (0..<Int.random(in: 1...60, using: &rng)).map { _ in parts.randomElement(using: &rng)! }.joined()
			let page = layout(text, width: [30, 120, 400].randomElement(using: &rng)!)
			for index in page.content.items.indices {
				let box = page.box(index)
				#expect(box.height.isFinite && box.height >= 0 && box.width.isFinite, "seed \(seed) round \(round)")
				for text in box.texts {
					#expect(text.runs.first?.range.lowerBound ?? 0 == 0 && text.runs.last?.range.upperBound ?? 0 == text.scalars.count)
					#expect(zip(text.runs, text.runs.dropFirst()).allSatisfy { $0.range.upperBound == $1.range.lowerBound })
				}
				_ = box.rects(0..<box.length)
				_ = box.offset(x: Double.random(in: -10...400, using: &rng), y: Double.random(in: -10...50, using: &rng))
				_ = box.word(at: Int.random(in: 0...box.length, using: &rng))
			}
			_ = page.moved(PagePosition(), by: 200, view: 50)
		}
	}
}

/// Only with RAWEDIT_MEASURE=1 (in a release build): how long the parts of a page take, by the size of the text.
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_MEASURE"] != nil))
func measurePages() {
	let part = "# Title\n\nText **bold**, *slanted*, `code` and [link](https://example.com).\n\n| a | b |\n|---|--:|\n| one | 12 |\n| two | 3 |\n\n"
		+ "- [x] done\n- [ ] open\n\n```swift\nlet name = \"RawEdit\", size = 12\n```\n\n" + String(repeating: "Lorem ipsum dolor sit amet, árvíztűrő. ", count: 40) + "\n\n"
	let clock = ContinuousClock()
	func ms(_ time: Duration) -> Double { Double(time.components.attoseconds) / 1e15 + Double(time.components.seconds) * 1e3 }
	for megabytes in [1, 8, 32] {
		let bytes = Array(String(repeating: part, count: megabytes << 20 / part.utf8.count).utf8)
		var document: MarkdownDocument?, content: PageContent?, page: PageLayout?
		let parsing = clock.measure { document = MarkdownDocument(bytes) }
		let all = clock.measure { content = PageContent(bytes) }
		let laying = clock.measure { page = PageLayout(content!, style: PageStyle(), width: 600, fonts: plainFonts()) }
		var place = PagePosition(item: content!.items.count / 2)
		let screens = clock.measure { for _ in 0..<100 { place = page!.moved(place, by: 800, view: 900); _ = page!.visible(from: place, view: 900) } }
		print("PAGE \(megabytes) MB: parse \(ms(parsing)) ms, content \(ms(all)) ms (\(content!.items.count) items, \(document!.blocks.count) blocks), layout \(ms(laying)) ms, a screen \(ms(screens) / 100) ms")
	}
}
