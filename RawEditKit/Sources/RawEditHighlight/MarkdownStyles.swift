/// RawEdit: bold and italic in Markdown, by the rules of CommonMark and GitHub (the same as cmark-gfm's, which the
/// tests compare it with). The signs themselves have no style.
///
/// The work is done by the parser of the blocks (`MarkdownBlockParser`) and that of the text in them
/// (`MarkdownInlineParser`); this one goes from line to line through a part of a file, and also finds the places where
/// a scan can begin (`MarkdownPart`, `MarkdownBlocks`).
///
/// Not known here, as it would need the whole file: whether `[text]` and `[text][name]` have an address somewhere.
/// The second is taken for a link, the first is not.
struct MarkdownStyles {
	private let bytes: [UInt8]
	private var parser: MarkdownBlockParser
	private var result = CodeTextStyles()

	/// Off: only the blocks are wanted.
	var findsStyles = true { didSet { parser.listsCells = findsStyles } }
	/// How far from each other the `places` are at least; none are kept if this is nil.
	var spacing: Int?
	private(set) var places: [MarkdownPlace] = []
	private(set) var marks: [MarkdownMark] = []
	/// The walk ends at the first of these where the state is the same as there.
	var expected: [MarkdownPlace] = []
	private(set) var met: Int?
	/// What is open where the walk ended.
	private(set) var end = MarkdownState()
	private var code: MarkdownState.Code?
	private let codeScanner: CodeScanner

	private typealias Byte = MarkdownBytes

	init(_ bytes: [UInt8], from state: MarkdownState = MarkdownState()) {
		self.bytes = bytes
		codeScanner = CodeScanner(bytes: bytes)
		code = state.code
		parser = MarkdownBlockParser(bytes, from: state)
		parser.longestLine = MarkdownBlocks.longestLine
	}

	/// What is open now, besides a paragraph.
	private var state: MarkdownState {
		var state = MarkdownState()
		state.code = code
		state.open = parser.state
		return state
	}

	mutating func run() -> CodeTextStyles {
		// Without these there is nothing to find.
		guard spacing != nil || bytes.contains(where: { $0 == Byte.star || $0 == Byte.underscore }) else {
			result.settled = lastLine
			return result
		}
		var start = 0, nextPlace = spacing ?? .max, nextExpected = 0
		while start < bytes.count {
			while nextExpected < expected.count, expected[nextExpected].offset <= start {
				if expected[nextExpected].offset == start, !parser.isParagraphOpen, expected[nextExpected].state == state {
					met = start
					findMarks()
					return result
				}
				nextExpected += 1
			}
			if start >= nextPlace, !parser.isParagraphOpen, !findsStyles || code?.language == nil {
				places.append(MarkdownPlace(offset: start, state: state))
				nextPlace = start + (spacing ?? 0)
			}
			let next = parser.readLine(start)
			if spacing != nil { followCode(start, next) }
			start = next
		}
		result.settled = parser.isParagraphOpen ? lineStart(parser.blocks[parser.current].offset) : lastLine
		findMarks()
		if findsStyles { findStyles() }
		return result
	}

	private mutating func followCode(_ start: Int, _ next: Int) {
		var stop = next
		if stop > start, bytes[stop - 1] == Byte.newline { stop -= 1 }
		// Nearly every line is told by its first letter.
		var at = start
		while at < stop, at - start < 3, bytes[at] == Byte.space { at += 1 }
		guard at < stop, code.map({ $0.unit == bytes[at] }) ?? (bytes[at] == Byte.backtick || bytes[at] == Byte.tilde) else { return }
		MarkdownLanguage.follow(&code, codeScanner, start, min(stop, start + MarkdownBlocks.longestLine))
	}

	/// The start of a last line that may not be whole; the end if there is none.
	var lastLine: Int { bytes.isEmpty ? 0 : bytes[bytes.count - 1] == Byte.newline ? bytes.count : lineStart(bytes.count - 1) }

	private func lineStart(_ offset: Int) -> Int {
		var start = offset
		while start > 0, bytes[start - 1] != Byte.newline, bytes[start - 1] != Byte.cr { start -= 1 }
		return start
	}

	/// Closes the last blocks, and lists the headings and the addresses.
	private mutating func findMarks() {
		end = state
		parser.finish(names: false)
		guard !findsStyles else { return }
		for block in parser.blocks where block.kind == .heading {
			marks.append(MarkdownMark(offset: lineStart(block.offset), level: UInt8(block.level)))
		}
		let count = marks.count
		for address in parser.names.addresses where !address.isAttributes { marks.append(MarkdownMark(offset: address.offset, level: 0)) }
		if count > 0, marks.count > count { marks.sort { $0.offset < $1.offset } }
	}

	private mutating func findStyles() {
		for block in parser.blocks where block.kind.hasInlines && block.lineCount > 0 {
			let lines = parser.lines[block.lines]
			guard lines.contains(where: { bytes[$0.range].contains { $0 == Byte.star || $0 == Byte.underscore } }) else { continue }
			var text = MarkdownText.join(bytes, lines)
			if block.hasPipeEscapes { MarkdownText.dropPipeEscapes(&text) }
			var inlines = MarkdownInlineParser(text, names: nil, budget: 0)
			inlines.run()
			var places = MarkdownPlaces(bytes, lines, hasPipeEscapes: block.hasPipeEscapes)
			for found in inlines.styles() {
				places.visit(found.range) { result.ranges.append(CodeStyledRange(style: found.style, range: $0)) }
			}
		}
	}
}

extension MarkdownInlineParser {
	/// Where the text is bold or italic, without the signs.
	func styles() -> [CodeStyledRange] {
		/// Where something begins (+1) or ends (-1): bold, italic, or a sign.
		struct Edge { let position: Int, kind: Int, step: Int }
		var edges: [Edge] = []
		for part in parts where part.kind == .strong || part.kind == .emphasis {
			let kind = part.kind == .strong ? 0 : 1, content = part.content, whole = part.whole
			edges.append(Edge(position: content.lowerBound, kind: kind, step: 1))
			edges.append(Edge(position: content.upperBound, kind: kind, step: -1))
			for sign in [whole.lowerBound..<content.lowerBound, content.upperBound..<whole.upperBound] {
				edges.append(Edge(position: sign.lowerBound, kind: 2, step: 1))
				edges.append(Edge(position: sign.upperBound, kind: 2, step: -1))
			}
		}
		edges.sort { $0.position < $1.position }
		var result: [CodeStyledRange] = [], depths = (0, 0, 0), from = 0
		for edge in edges {
			if edge.position > from {
				let style: CodeTextStyle = depths.2 > 0 ? [] : [depths.0 > 0 ? .bold : [], depths.1 > 0 ? .italic : []]
				if !style.isEmpty {
					if let last = result.last, last.style == style, last.range.upperBound == from {
						result[result.count - 1].range = last.range.lowerBound..<edge.position
					} else {
						result.append(CodeStyledRange(style: style, range: from..<edge.position))
					}
				}
				from = edge.position
			}
			switch edge.kind {
			case 0: depths.0 += edge.step
			case 1: depths.1 += edge.step
			default: depths.2 += edge.step
			}
		}
		return result
	}
}
