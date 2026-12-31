import Testing
@testable import RawEditHighlight

// What the page looks like is compared with cmark in RawEditMarkdownEngine; here: where the parts are.

private func string(_ bytes: ArraySlice<UInt8>) -> String { String(decoding: bytes, as: UTF8.self) }

/// Every part with its kind and the bytes of the document that it takes.
private func parts(_ text: String, _ block: Int) -> [String] {
	let document = MarkdownDocument(Array(text.utf8))
	var budget = document.nameBudget, found: [String] = []
	let inlines = document.inlines(of: block, budget: &budget)
	func add(_ index: Int?) {
		var index = index
		while let one = index {
			let part = inlines.parts[one], places = document.ranges(of: part.whole, in: block)
			found.append("\(part.kind) " + places.map { string(document.bytes[$0]) }.joined(separator: "/"))
			add(part.firstChild)
			index = part.next
		}
	}
	add(inlines.first)
	return found
}

@Test func partsKnowTheirBytes() {
	#expect(parts("> a **b\n> c** [d](e)", 2) == ["text a ", "strong **b/c**", "text b", "softBreak ", "text c", "text  ", "link [d](e)", "text d"])
	#expect(parts("- *a* `b` &amp; \\* <x@y.z>\n", 3) == [
		"emphasis *a*", "text a", "text  ", "code `b`", "text  ", "text &amp;", "text  ", "text \\*", "text  ", "link <x@y.z>", "text x@y.z",
	])
	#expect(parts("[a] ~~b~~ see www.c.hu.\n\n[a]: d", 1) == [
		"link [a]", "text a", "text  ", "strike ~~b~~", "text b", "text  see ", "link www.c.hu", "text www.c.hu", "text .",
	])
	// The backslash before a pipe belongs to the table.
	#expect(parts("|a|\n|-|\n|x \\| **y**|", 5) == ["text x /| ", "strong **y**", "text y"])
}

@Test func blocksKnowTheirBytes() {
	let text = "# Title #\n\n> q\n\n- [x] one\n  two\n\n```swift\nlet a\n```\n\n[^n]: note\n"
	let document = MarkdownDocument(Array(text.utf8))
	let shown = document.blocks.map { block in "\(block.kind) " + document.lines[block.lines].map { string(document.bytes[$0.range]) }.joined(separator: "/") }
	#expect(shown == [
		"document ", "heading Title", "quote ", "paragraph q", "list ", "item ", "paragraph one/two", "code swift/let a", "footnote n", "paragraph note",
	])
	#expect(document.blocks[1].level == 1 && document.blocks[1].offset == 0)
	#expect(document.blocks[5].flags.contains([.task, .checked]) && document.blocks[4].flags.contains(.tight))
	#expect(document.blocks[6].parent == 5 && document.blocks[2].next == 4)
}

/// However deep things are in each other, no step calls itself for what is inside.
@Test func depthIsNoTrouble() {
	for shape in [">", "- ", "*a **b ", "[", "![", "^["] {
		let document = MarkdownDocument(Array(String(repeating: shape, count: 20_000).utf8) + Array("x".utf8))
		var budget = document.nameBudget
		for block in document.blocks.indices where document.blocks[block].kind.hasInlines { _ = document.inlines(of: block, budget: &budget) }
	}
}

/// The index of a file leaves out what it does not need (cells, blank lines); what is open must still be the same.
@Test func theIndexSeesTheSameBlocks() {
	struct Dice: RandomNumberGenerator {
		var state: UInt64
		mutating func next() -> UInt64 {
			state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
			return (state ^ (state >> 29)) &* 0xBF58_476D_1CE4_E5B9
		}
	}
	let pieces = [
		"a", "|", "|", "\n", "\n", "\n\n", "|a|b|\n|-|-|\n", "- ", "1. ", "> ", "    ", "  ", "```\n", "~~~x\n", "# ", "---\n", "[^n]: ", "[ ] ", "[a]: b\n", "\\|", "<div>\n", "<!-- ", "-->", "\t", "\r\n",
	].map { Array($0.utf8) }
	var dice = Dice(state: 5), places = 0
	for _ in 0..<20_000 {
		let text = (0..<Int.random(in: 3...16, using: &dice)).flatMap { _ in pieces.randomElement(using: &dice)! } + Array("\nx".utf8)
		let index = MarkdownBlocks(text, from: MarkdownState(), spacing: 1), whole = MarkdownPart(text, from: MarkdownState(), spacing: 1)
		places += index.places.count
		#expect(index.places == whole.restarts, "\(string(text[...]).debugDescription)")
	}
	#expect(places > 20_000)
}
