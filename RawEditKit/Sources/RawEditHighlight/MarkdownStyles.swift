/// RawEdit: bold and italic in Markdown, by the rules of CommonMark and GitHub (the same as cmark-gfm's, which the
/// tests compare it with). The signs themselves have no style.
///
/// First the lines are put together to paragraphs, headings and table cells, then the signs in each of them are
/// paired. Everything is done in time that grows only with the length of the text.
///
/// Not known here, as it would need the whole file: whether `[text]` and `[text][name]` have an address somewhere.
/// The second is taken for a link, the first is not. Raw HTML blocks are told by their first line.
///
/// The same walk over the lines finds the places where a scan can begin (`MarkdownPart`, `MarkdownBlocks`).
struct MarkdownStyles {
	private let bytes: [UInt8]
	private var result = CodeTextStyles()

	/// Off: only the blocks are wanted.
	var findsStyles = true
	/// How far from each other the `places` are at least; none are kept if this is nil.
	var spacing: Int?
	private(set) var places: [MarkdownPlace] = []
	private(set) var marks: [MarkdownMark] = []
	/// The walk ends at the first of these where the state is the same as there.
	var expected: [MarkdownPlace] = []
	private(set) var met: Int?
	private var code: MarkdownState.Code?
	private let codeScanner: CodeScanner

	/// The lines of the paragraph that is being collected, without their indents.
	private var paragraph: [Range<Int>] = []
	private var paragraphStart = 0
	/// Where the content of each open list item begins, in columns.
	private var items: [Int] = []
	/// Lists inside each other beyond this are text, so that a line of nothing but markers is not slow.
	private static let deepest = 100
	/// The last line had nothing after the sign of the last item.
	private var isItemEmpty = false
	private var quotes = 0
	private var isInTable = false
	/// The paragraph had a line like the one under a table's head, but no head for it: it gets no table any more.
	private var isNoTable = false
	private var fence: MarkdownState.Fence?
	private var html: MarkdownState.HTMLEnd?
	/// Where the line ends that is being read. What it is, is told by the first `longestLine` bytes of it.
	private var lineEnd = 0
	/// The column where its content begins, after the quote signs. The items count from there.
	private var origin = 0
	private static let longestLine = MarkdownBlocks.longestLine

	private typealias Byte = MarkdownBytes

	init(_ bytes: [UInt8], from state: MarkdownState = MarkdownState()) {
		self.bytes = bytes
		codeScanner = CodeScanner(bytes: bytes)
		code = state.code
		fence = state.fence
		html = state.html
		isInTable = state.isInTable
		isItemEmpty = state.isItemEmpty
		quotes = Int(state.quotes)
		items = state.items
	}

	/// What is open now, besides a paragraph.
	var state: MarkdownState {
		var state = MarkdownState()
		state.code = code
		state.fence = fence
		state.html = html
		state.isInTable = isInTable
		state.isItemEmpty = isItemEmpty
		state.quotes = Int32(clamping: quotes)
		state.items = items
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
				if expected[nextExpected].offset == start, paragraph.isEmpty, expected[nextExpected].state == state {
					met = start
					return result
				}
				nextExpected += 1
			}
			if start >= nextPlace, paragraph.isEmpty, !findsStyles || code?.language == nil {
				places.append(MarkdownPlace(offset: start, state: state))
				nextPlace = start + (spacing ?? 0)
			}
			var stop = start
			while stop < bytes.count, bytes[stop] != Byte.newline { stop += 1 }
			let next = min(stop + 1, bytes.count)
			if spacing != nil { followCode(start, stop) }
			if stop > start, bytes[stop - 1] == Byte.cr { stop -= 1 }
			line(start, stop)
			start = next
		}
		result.settled = paragraph.isEmpty ? lastLine : paragraphStart
		flush()
		return result
	}

	private mutating func followCode(_ start: Int, _ stop: Int) {
		// Nearly every line is told by its first letter.
		var at = start
		while at < stop, at - start < 3, bytes[at] == Byte.space { at += 1 }
		guard at < stop, code.map({ $0.unit == bytes[at] }) ?? (bytes[at] == Byte.backtick || bytes[at] == Byte.tilde) else { return }
		MarkdownLanguage.follow(&code, codeScanner, start, min(stop, start + Self.longestLine))
	}

	/// The start of a last line that may not be whole; the end if there is none.
	var lastLine: Int { bytes.lastIndex(of: Byte.newline).map { $0 + 1 } ?? 0 }

	// MARK: Lines

	private func isBlank(_ from: Int, _ stop: Int) -> Bool {
		var index = from
		while index < stop, bytes[index] == Byte.space || bytes[index] == Byte.tab { index += 1 }
		return index >= stop
	}

	/// Goes over white space; `column` goes along, with tabs of four.
	private func skip(_ index: inout Int, _ column: inout Int, _ stop: Int) {
		while index < stop {
			if bytes[index] == Byte.space { column += 1 } else if bytes[index] == Byte.tab { column += 4 - column % 4 } else { return }
			index += 1
		}
	}

	private func run(_ index: Int, _ stop: Int, of byte: UInt8) -> Int {
		var end = index
		while end < stop, bytes[end] == byte { end += 1 }
		return end - index
	}

	private mutating func line(_ start: Int, _ end: Int) {
		lineEnd = end
		let stop = min(end, start + Self.longestLine)
		var index = start, column = 0
		var depth = 0
		origin = 0
		while true {
			var next = index, at = column
			skip(&next, &at, stop)
			// Inside a list the sign may be indented as far as the item's content.
			guard next < stop, bytes[next] == Byte.greater, at - (depth == 0 ? base(at) : column) < 4 else { break }
			depth += 1
			index = next + 1
			column = at + 1
			origin = column
			if index < stop, bytes[index] == Byte.space { index += 1; column += 1 }
			// (One column of a tab belongs to the sign as well; what is left of it is skipped with the rest.)
			if index < stop, bytes[index] == Byte.space || bytes[index] == Byte.tab || column > origin { origin += 1 }
		}

		if let open = fence {
			if depth >= Int(open.quotes) {
				var at = index, indent = column
				skip(&at, &indent, stop)
				let length = run(at, stop, of: open.byte)
				if length >= Int(open.length), isBlank(at + length, stop) { fence = nil }
				return
			}
			fence = nil
		}
		// It ends with the quote that it is in. (`quotes` is as it was where it began.)
		if html != nil, depth < quotes { html = nil }
		if let end = html {
			switch end {
			// (The sign of one more quote is part of it.)
			case .blankLine: if depth == quotes, isBlank(index, stop) { html = nil }
			case .comment: if find("-->", index, stop) { html = nil }
			case .rawTag: if closesRawTag(index, stop) { html = nil }
			}
			return
		}
		if isBlank(index, stop) {
			flush()
			isInTable = false
			if depth > quotes { items = [] }
			// An item may begin with one blank line, not with two.
			if isItemEmpty, !items.isEmpty { items.removeLast() }
			isItemEmpty = false
			quotes = depth
			return
		}
		isItemEmpty = false
		if depth > quotes || (depth < quotes && paragraph.isEmpty) {
			flush()
			isInTable = false
			quotes = depth
			if depth > 0 { items = [] }
		}
		block(index, column, stop, start, isOutside: depth < quotes)
		if paragraph.isEmpty || paragraphStart == start { quotes = depth }
		// (It may have ended a paragraph in more quotes than it is in itself.)
		if let open = fence { fence = MarkdownState.Fence(byte: open.byte, length: open.length, quotes: Int32(clamping: depth)) }
	}

	/// The content column of the innermost list item that something at `column` can belong to.
	private func base(_ column: Int) -> Int { items.last { $0 <= column } ?? 0 }

	/// What begins or goes on at `from`, after the quote signs. `isOutside`: there are fewer of those than the open
	/// paragraph has, so the line can only go on with it if it begins nothing new.
	private mutating func block(_ from: Int, _ fromColumn: Int, _ stop: Int, _ lineStart: Int, isOutside: Bool) {
		var index = from, column = fromColumn
		// Each round takes one list marker off.
		while true {
			skip(&index, &column, stop)
			guard index < stop else { return }
			let inside = column - origin
			let matched = items.reduce(0) { $1 <= inside ? $0 + 1 : $0 }
			let isDeep = inside - (matched > 0 ? items[matched - 1] : 0) >= 4
			let byte = bytes[index]
			let isInside = !paragraph.isEmpty && matched == items.count && !isOutside

			if !isDeep {
				if byte == Byte.backtick || byte == Byte.tilde, let length = fenceLength(index, stop, byte) {
					leave(to: matched)
					fence = MarkdownState.Fence(byte: byte, length: Int32(clamping: length), quotes: 0)
					return
				}
				if byte == Byte.hash {
					let level = run(index, stop, of: Byte.hash)
					if level <= 6, isBlank(index + level, min(index + level + 1, stop)) {
						leave(to: matched)
						mark(lineStart, UInt8(level))
						inline([index + level..<lineEnd])
						return
					}
				}
				if isInside, byte == Byte.equals || byte == Byte.minus,
					isBlank(index + run(index, stop, of: byte), stop)
				{
					mark(paragraphStart, byte == Byte.equals ? 1 : 2)
					flush()
					return
				}
				if isRule(index, stop) { return leave(to: matched) }
				if isInside, !isNoTable, isTableDelimiter(index, stop) {
					if beginTable(cells(index, stop).count) { return }
					isNoTable = true
				}
				if byte == Byte.less, let end = htmlEnd(index, stop) {
					leave(to: matched)
					html = end
					switch end {
					case .blankLine: break
					case .comment: if find("-->", index, stop) { html = nil }
					case .rawTag: if closesRawTag(index, stop) { html = nil }
					}
					return
				}
				if items.count < Self.deepest, let after = marker(index, stop, interrupts: isInside) {
					leave(to: matched)
					var content = after, at = column + after - index
					let markerEnd = at
					skip(&content, &at, stop)
					// Five spaces or more are one, and the rest begins indented code.
					items.append((content >= stop || at - markerEnd > 4 ? markerEnd + 1 : at) - origin)
					if at - markerEnd > 4 { return }
					index = content
					column = at
					isItemEmpty = content >= stop
					continue
				}
			} else if paragraph.isEmpty {
				return leave(to: matched)  // indented code
			}
			break
		}

		if isInTable {
			let row = cells(index, stop)
			for cell in row { inline([cell]) }
			if !row.isEmpty { return }
			isInTable = false
		}
		if paragraph.isEmpty {
			items.removeSubrange((items.lastIndex { $0 <= column - origin }.map { $0 + 1 } ?? 0)...)
			if isDefinition(index, stop) { return mark(index, 0) }
			paragraphStart = lineStart
		}
		paragraph.append(index..<lineEnd)
		if lineEnd - paragraphStart >= Self.longestLine { flush() }
	}

	private mutating func mark(_ offset: Int, _ level: UInt8) {
		if !findsStyles { marks.append(MarkdownMark(offset: offset, level: level)) }
	}

	/// Something new begins, in the first `count` of the open list items.
	private mutating func leave(to count: Int) {
		flush()
		isInTable = false
		if count < items.count { items.removeSubrange(count...) }
	}

	private mutating func flush() {
		guard !paragraph.isEmpty else { return }
		inline(paragraph)
		isNoTable = false
		paragraph.removeAll(keepingCapacity: true)
	}

	private func fenceLength(_ index: Int, _ stop: Int, _ byte: UInt8) -> Int? {
		let length = run(index, stop, of: byte)
		guard length >= 3 else { return nil }
		if byte == Byte.backtick, bytes[index + length..<stop].contains(Byte.backtick) { return nil }
		return length
	}

	private func isRule(_ index: Int, _ stop: Int) -> Bool {
		let byte = bytes[index]
		guard byte == Byte.star || byte == Byte.minus || byte == Byte.underscore else { return false }
		var count = 0
		for at in index..<stop {
			if bytes[at] == byte { count += 1 } else if bytes[at] != Byte.space, bytes[at] != Byte.tab { return false }
		}
		return count >= 3
	}

	/// Where a list marker ends.
	private func marker(_ index: Int, _ stop: Int, interrupts: Bool) -> Int? {
		var end = index + 1
		let byte = bytes[index]
		if byte.isDigit {
			while end < stop, end - index < 9, bytes[end].isDigit { end += 1 }
			guard end < stop, bytes[end] == Byte.dot || bytes[end] == Byte.closing else { return nil }
			if interrupts, end - index != 1 || byte != UInt8(ascii: "1") { return nil }
			end += 1
		} else if byte != Byte.minus, byte != Byte.star, byte != Byte.plus {
			return nil
		}
		if end < stop, bytes[end] != Byte.space, bytes[end] != Byte.tab { return nil }
		return interrupts && isBlank(end, stop) ? nil : end
	}

	/// `[name]: address`. A footnote (`[^name]: text`) is text.
	private func isDefinition(_ index: Int, _ stop: Int) -> Bool {
		guard bytes[index] == Byte.open, index + 1 < stop, bytes[index + 1] != Byte.caret else { return false }
		var at = index + 1
		while at < stop, bytes[at] != Byte.close {
			if bytes[at] == Byte.open { return false }
			at += bytes[at] == Byte.backslash ? 2 : 1
		}
		return at + 1 < stop && at > index + 1 && bytes[at + 1] == Byte.colon && !isBlank(at + 2, stop)
	}

	// MARK: Tables

	private func isTableDelimiter(_ index: Int, _ stop: Int) -> Bool {
		guard bytes[index] == Byte.pipe || bytes[index] == Byte.minus || bytes[index] == Byte.colon else { return false }
		let parts = cells(index, stop)
		return !parts.isEmpty && parts.allSatisfy { part in
			var at = part.lowerBound, end = part.upperBound
			while at < end, bytes[at] == Byte.space || bytes[at] == Byte.tab { at += 1 }
			while end > at, bytes[end - 1] == Byte.space || bytes[end - 1] == Byte.tab { end -= 1 }
			if at < end, bytes[at] == Byte.colon { at += 1 }
			if end > at, bytes[end - 1] == Byte.colon { end -= 1 }
			return end > at && run(at, end, of: Byte.minus) == end - at
		}
	}

	/// The last line was the head of a table, if it has as many cells as the line under it.
	private mutating func beginTable(_ count: Int) -> Bool {
		guard let head = paragraph.last else { return false }
		let parts = cells(head.lowerBound, min(head.upperBound, head.lowerBound + Self.longestLine))
		guard parts.count == count else { return false }
		paragraph.removeLast()
		flush()
		isInTable = true
		for part in parts { inline([part]) }
		return true
	}

	private func cells(_ from: Int, _ stop: Int) -> [Range<Int>] {
		var cells: [Range<Int>] = []
		var start = from, index = from
		if index < stop, bytes[index] == Byte.pipe { index += 1; start = index }
		while index < stop {
			if bytes[index] == Byte.backslash { index += 2; continue }
			if bytes[index] == Byte.pipe {
				cells.append(start..<index)
				start = index + 1
			}
			index += 1
		}
		if start < stop, !isBlank(start, stop) { cells.append(start..<stop) }
		return cells
	}

	// MARK: HTML blocks

	/// The tags that begin a block wherever they stand.
	private static let blockTags: WordSet = [
		"address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col", "colgroup",
		"dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame",
		"frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link",
		"main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup", "option", "p", "param", "section", "source",
		"summary", "table", "tbody", "td", "tfoot", "th", "thead", "title", "tr", "track", "ul",
	]
	private static let rawTags: WordSet = ["script", "pre", "style", "textarea"]

	private func find(_ text: StaticString, _ from: Int, _ stop: Int) -> Bool {
		let length = text.utf8CodeUnitCount
		guard stop - from >= length else { return false }
		return text.withUTF8Buffer { wanted in
			(from...stop - length).contains { start in
				(0..<length).allSatisfy { bytes[start + $0] == wanted[$0] }
			}
		}
	}

	private func closesRawTag(_ from: Int, _ stop: Int) -> Bool {
		var index = from
		while index + 2 < stop {
			if bytes[index] == Byte.less, bytes[index + 1] == Byte.slash, Self.rawTags.contains(name(index + 2, stop)[...]) { return true }
			index += 1
		}
		return false
	}

	private func name(_ from: Int, _ stop: Int) -> [UInt8] {
		var end = from
		while end < stop, end - from < 12, bytes[end].isLetter || bytes[end].isDigit { end += 1 }
		return asciiLowercased(bytes[from..<end])
	}

	private func htmlEnd(_ index: Int, _ stop: Int) -> MarkdownState.HTMLEnd? {
		guard index + 1 < stop else { return nil }
		if index + 3 < stop, bytes[index + 1] == Byte.bang, bytes[index + 2] == Byte.minus, bytes[index + 3] == Byte.minus { return .comment }
		let isClosing = bytes[index + 1] == Byte.slash
		let nameStart = index + (isClosing ? 2 : 1)
		let tag = name(nameStart, stop)
		guard !tag.isEmpty else { return nil }
		let after = nameStart + tag.count
		let endsHere = after >= stop || [Byte.space, Byte.tab, Byte.greater].contains(bytes[after])
		if !isClosing, endsHere, Self.rawTags.contains(tag[...]) { return .rawTag }
		if endsHere || (bytes[after] == Byte.slash && after + 1 < stop && bytes[after + 1] == Byte.greater),
			Self.blockTags.contains(tag[...])
		{
			return .blankLine
		}
		// Any other tag, if it is alone in its line and no paragraph is open.
		guard paragraph.isEmpty else { return nil }
		let line = Array(bytes[index..<stop])
		var read = 0
		if let end = MarkdownInlines.tagEnd(line, 0, &read), (end..<line.count).allSatisfy({ line[$0] == Byte.space || line[$0] == Byte.tab }) {
			return .blankLine
		}
		return nil
	}

	// MARK: Text

	/// Finds the styles in lines that belong together.
	private mutating func inline(_ lines: [Range<Int>]) {
		guard findsStyles, lines.contains(where: { bytes[$0].contains { $0 == Byte.star || $0 == Byte.underscore } }) else { return }
		var text: [UInt8] = []
		text.reserveCapacity(lines.reduce(0) { $0 + $1.count + 1 })
		/// Where each line begins in `text`.
		var starts: [Int] = []
		for (index, line) in lines.enumerated() {
			if index > 0 { text.append(Byte.newline) }
			starts.append(text.count)
			text += bytes[line]
		}
		while let last = text.last, last == Byte.space || last == Byte.tab { text.removeLast() }
		var parser = MarkdownInlines(text)
		var line = 0
		for found in parser.run() {
			var from = found.range.lowerBound
			while from < found.range.upperBound {
				while line + 1 < starts.count, starts[line + 1] <= from { line += 1 }
				let end = min(found.range.upperBound, line + 1 < starts.count ? starts[line + 1] - 1 : text.count)
				let shift = lines[line].lowerBound - starts[line]
				if end > from { result.ranges.append(CodeStyledRange(style: found.style, range: from + shift..<end + shift)) }
				from = max(end, from) + (line + 1 < starts.count ? 1 : 0)
				if line + 1 >= starts.count { break }
			}
		}
	}
}

/// The signs of Markdown.
enum MarkdownBytes {
	static let newline = UInt8(ascii: "\n"), cr = UInt8(ascii: "\r"), space = UInt8(ascii: " "), tab = UInt8(ascii: "\t")
	static let star = UInt8(ascii: "*"), underscore = UInt8(ascii: "_"), tilde = UInt8(ascii: "~"), backtick = UInt8(ascii: "`")
	static let hash = UInt8(ascii: "#"), equals = UInt8(ascii: "="), minus = UInt8(ascii: "-"), plus = UInt8(ascii: "+")
	static let less = UInt8(ascii: "<"), greater = UInt8(ascii: ">"), slash = UInt8(ascii: "/"), backslash = UInt8(ascii: "\\")
	static let open = UInt8(ascii: "["), close = UInt8(ascii: "]"), opening = UInt8(ascii: "("), closing = UInt8(ascii: ")")
	static let bang = UInt8(ascii: "!"), pipe = UInt8(ascii: "|"), colon = UInt8(ascii: ":"), dot = UInt8(ascii: ".")
	static let caret = UInt8(ascii: "^"), quote = UInt8(ascii: "\""), apostrophe = UInt8(ascii: "'")

	static func isPunctuation(_ byte: UInt8) -> Bool {
		(33...47).contains(byte) || (58...64).contains(byte) || (91...96).contains(byte) || (123...126).contains(byte)
	}
	static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
}

/// Bold and italic in the text of one paragraph.
struct MarkdownInlines {
	private typealias Byte = MarkdownBytes

	private let text: [UInt8]
	/// How many bytes may still be read in vain (a tag or an address that turns out not to be one).
	private var steps: Int

	/// A run of `*`, `_` or `~` that may open or close something. The ones still open are linked.
	private struct Sign {
		let byte: UInt8
		let position: Int
		/// As it was in the text, and what is left of it: `start ..< start + left`.
		let length: Int
		var start: Int
		var left: Int
		let canOpen: Bool
		let canClose: Bool
		var previous: Int
		var next = -1
	}
	private var signs: [Sign] = []
	private var last = -1

	private struct Bracket { let position: Int, isImage: Bool; var isActive = true }
	private var brackets: [Bracket] = []

	/// Where something begins (+1) or ends (-1): bold, italic, or a sign that was used up.
	private struct Edge { let position: Int, kind: Int, step: Int }
	private var edges: [Edge] = []

	/// The last place where a run of so many backticks was seen.
	private var backticks = [Int](repeating: -1, count: 81)
	private var hasSeenBackticks = false

	init(_ text: [UInt8]) {
		self.text = text
		steps = 1000 + text.count * 4
	}

	mutating func run() -> [CodeStyledRange] {
		var index = 0
		while index < text.count {
			switch text[index] {
			case Byte.backslash:
				index += index + 1 < text.count && Byte.isPunctuation(text[index + 1]) ? 2 : 1
			case Byte.backtick: index = codeEnd(index)
			case Byte.less:
				var end: Int?
				if steps > 0 {
					var read = index
					end = Self.tagEnd(text, index, &read)
					if end == nil {
						steps -= read - index
						end = Self.addressEnd(text, index, &read)
						if end == nil { steps -= read - index }
					}
				}
				index = end ?? index + 1
			case Byte.star, Byte.underscore, Byte.tilde: index = sign(index)
			case Byte.bang where index + 1 < text.count && text[index + 1] == Byte.open:
				index += 2
				brackets.append(Bracket(position: index, isImage: true))
			case Byte.open:
				index += 1
				brackets.append(Bracket(position: index, isImage: false))
			case Byte.close: index = closeBracket(index)
			case Byte.colon: index = webAddressEnd(index)
			default: index += 1
			}
		}
		pair(from: 0)
		return ranges()
	}

	// MARK: What signs have no meaning in

	private mutating func codeEnd(_ start: Int) -> Int {
		var index = start
		while index < text.count, text[index] == Byte.backtick { index += 1 }
		let length = index - start, after = index
		guard length < backticks.count, !(hasSeenBackticks && backticks[length] <= start) else { return after }
		while index < text.count {
			guard text[index] == Byte.backtick else { index += 1; continue }
			let from = index
			while index < text.count, text[index] == Byte.backtick { index += 1 }
			if index - from < backticks.count { backticks[index - from] = from }
			if index - from == length { return index }
		}
		hasSeenBackticks = true
		return after
	}

	/// `<https://…>`, `<name@place>`.
	private static func addressEnd(_ text: [UInt8], _ start: Int, _ read: inout Int) -> Int? {
		var index = start + 1, isAddress = false
		defer { read = index }
		guard index < text.count, text[index].isLetter || text[index].isDigit else { return nil }
		while index < text.count, text[index] > 32, text[index] != Byte.less {
			if text[index] == Byte.greater { return isAddress ? index + 1 : nil }
			if text[index] == Byte.colon, index - start > 2 { isAddress = true }
			if text[index] == UInt8(ascii: "@") { isAddress = true }
			index += 1
		}
		return nil
	}

	/// An HTML tag or comment. `read`: how far the text was looked at.
	static func tagEnd(_ text: [UInt8], _ start: Int, _ read: inout Int) -> Int? {
		var index = start + 1
		defer { read = index }
		func skipSpace() -> Bool {
			let from = index
			while index < text.count, MarkdownBytes.isSpace(text[index]) { index += 1 }
			return index > from
		}
		guard index < text.count else { return nil }
		if text[index] == Byte.bang {
			guard index + 2 < text.count, text[index + 1] == Byte.minus, text[index + 2] == Byte.minus else { return nil }
			index += 1
			while index + 2 < text.count {
				if text[index] == Byte.minus, text[index + 1] == Byte.minus, text[index + 2] == Byte.greater { return index + 3 }
				index += 1
			}
			return nil
		}
		let isClosing = text[index] == Byte.slash
		if isClosing { index += 1 }
		guard index < text.count, text[index].isLetter else { return nil }
		while index < text.count, text[index].isLetter || text[index].isDigit || text[index] == Byte.minus { index += 1 }
		while true {
			let hasSpace = skipSpace()
			guard index < text.count else { return nil }
			if text[index] == Byte.greater { return index + 1 }
			if isClosing { return nil }
			if text[index] == Byte.slash { return index + 1 < text.count && text[index + 1] == Byte.greater ? index + 2 : nil }
			// An attribute.
			guard hasSpace, text[index].isLetter || text[index] == Byte.underscore || text[index] == Byte.colon else { return nil }
			while index < text.count, text[index].isLetter || text[index].isDigit
				|| [Byte.underscore, Byte.colon, Byte.dot, Byte.minus].contains(text[index]) { index += 1 }
			let nameEnd = index
			_ = skipSpace()
			guard index < text.count, text[index] == Byte.equals else { index = nameEnd; continue }
			index += 1
			_ = skipSpace()
			guard index < text.count else { return nil }
			let quote = text[index]
			if quote == Byte.quote || quote == Byte.apostrophe {
				index += 1
				while index < text.count, text[index] != quote { index += 1 }
				guard index < text.count else { return nil }
				index += 1
			} else {
				let from = index
				while index < text.count, !MarkdownBytes.isSpace(text[index]),
					![Byte.quote, Byte.apostrophe, Byte.equals, Byte.less, Byte.greater, Byte.backtick].contains(text[index]) { index += 1 }
				guard index > from else { return nil }
			}
		}
	}

	/// A bare `https://…` that has its colon at `colon`.
	private func webAddressEnd(_ colon: Int) -> Int {
		guard colon + 3 < text.count, text[colon + 1] == Byte.slash, text[colon + 2] == Byte.slash else { return colon + 1 }
		var start = colon
		while start > 0, colon - start < 6, text[start - 1].isLetter { start -= 1 }
		let scheme = asciiLowercased(text[start..<colon])
		guard scheme.equals("http") || scheme.equals("https") || scheme.equals("ftp") else { return colon + 1 }
		let first = colon + 3
		guard text[first].isLetter || text[first].isDigit || text[first] >= 0x80 else { return colon + 1 }
		var end = first
		while end < text.count, !Byte.isSpace(text[end]), text[end] != Byte.less { end += 1 }
		var balance = 0
		for index in first..<end { balance += text[index] == Byte.opening ? 1 : text[index] == Byte.closing ? -1 : 0 }
		while end > first {
			switch text[end - 1] {
			case UInt8(ascii: "?"), Byte.bang, Byte.dot, UInt8(ascii: ","), Byte.colon, Byte.star, Byte.underscore, Byte.tilde,
				Byte.apostrophe, Byte.quote:
				end -= 1
				continue
			case Byte.closing where balance < 0:
				balance += 1
				end -= 1
				continue
			default: break
			}
			break
		}
		return max(end, first)
	}

	// MARK: Links

	private mutating func closeBracket(_ index: Int) -> Int {
		let after = index + 1
		guard let bracket = brackets.popLast() else { return after }
		guard bracket.isActive || bracket.isImage else { return after }
		var end: Int?
		if after < text.count, steps > 0 {
			var read = after
			end = text[after] == Byte.opening ? targetEnd(after, &read) : text[after] == Byte.open ? labelEnd(after) : nil
			if end == nil { steps -= read - after }
		}
		if end == nil, bracket.position < index, text[bracket.position] == Byte.caret, index - bracket.position > 1 { end = after }
		guard let end else { return after }
		// The signs inside a link are paired among themselves.
		pair(from: bracket.position)
		if !bracket.isImage {
			for index in brackets.indices.reversed() {
				if !brackets[index].isActive { break }
				if !brackets[index].isImage { brackets[index].isActive = false }
			}
		}
		return end
	}

	private func labelEnd(_ start: Int) -> Int? {
		var index = start + 1
		while index < text.count, index - start <= 1000 {
			if text[index] == Byte.close { return index > start + 1 ? index + 1 : nil }
			if text[index] == Byte.open { return nil }
			index += text[index] == Byte.backslash ? 2 : 1
		}
		return nil
	}

	/// `(address "title")`.
	private func targetEnd(_ start: Int, _ read: inout Int) -> Int? {
		var index = start + 1
		defer { read = index }
		func skipSpace() { while index < text.count, Byte.isSpace(text[index]) { index += 1 } }
		skipSpace()
		guard index < text.count else { return nil }
		if text[index] == Byte.less {
			index += 1
			while index < text.count, text[index] != Byte.greater {
				if text[index] == Byte.newline || text[index] == Byte.less { return nil }
				index += text[index] == Byte.backslash ? 2 : 1
			}
			index += 1
		} else {
			var depth = 0
			while index < text.count, text[index] > 32 {
				if text[index] == Byte.backslash, index + 1 < text.count, Byte.isPunctuation(text[index + 1]) { index += 2; continue }
				if text[index] == Byte.opening { depth += 1; if depth > 32 { return nil } }
				if text[index] == Byte.closing { if depth == 0 { break }; depth -= 1 }
				index += 1
			}
			// (cmark does not mind if some of them are still open.)
		}
		let addressEnd = index
		skipSpace()
		guard index < text.count else { return nil }
		if text[index] == Byte.closing { return index + 1 }
		guard index > addressEnd else { return nil }
		let quote = text[index] == Byte.opening ? Byte.closing : text[index]
		guard quote == Byte.quote || quote == Byte.apostrophe || quote == Byte.closing else { return nil }
		index += 1
		while index < text.count, text[index] != quote { index += text[index] == Byte.backslash ? 2 : 1 }
		index += 1
		skipSpace()
		return index < text.count && text[index] == Byte.closing ? index + 1 : nil
	}

	// MARK: Signs

	/// 0 = a letter or the like, 1 = white space (also the ends of the text), 2 = punctuation.
	/// For `*` and `_` cmark looks past any `~`, as if those were not there.
	private func kind(before index: Int, past isTransparent: Bool) -> Int {
		var index = index
		while isTransparent, index > 0, text[index - 1] == Byte.tilde { index -= 1 }
		guard index > 0 else { return 1 }
		var start = index - 1
		while start > 0, index - start < 4, text[start] & 0xC0 == 0x80 { start -= 1 }
		return kind(at: start)
	}

	private func kind(at index: Int) -> Int {
		guard index < text.count else { return 1 }
		let first = text[index]
		if first < 0x80 { return first == 11 ? 0 : Byte.isSpace(first) ? 1 : Byte.isPunctuation(first) ? 2 : 0 }
		func next(_ offset: Int) -> UInt32 { index + offset < text.count ? UInt32(text[index + offset] & 0x3F) : 0 }
		let value: UInt32
		if first < 0xE0 {
			value = UInt32(first & 0x1F) << 6 | next(1)
		} else if first < 0xF0 {
			value = UInt32(first & 0x0F) << 12 | next(1) << 6 | next(2)
		} else {
			return 0
		}
		switch value {
		case 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000: return 1
		// The punctuation of European and East Asian writing; cmark's list has that of rarer scripts too.
		case 0xA1, 0xA7, 0xAB, 0xB6, 0xB7, 0xBB, 0xBF, 0x37E, 0x387, 0x2010...0x2027, 0x2030...0x2043, 0x2045...0x2051,
			0x2053...0x205E, 0x2768...0x2775, 0x3001...0x3003, 0x3008...0x3011, 0x3014...0x301F, 0xFF01...0xFF03,
			0xFF05...0xFF0A, 0xFF0C...0xFF0F, 0xFF1A, 0xFF1B, 0xFF1F, 0xFF20, 0xFF3B...0xFF3D, 0xFF3F, 0xFF5B, 0xFF5D,
			0xFF5F...0xFF65:
			return 2
		default: return 0
		}
	}

	private mutating func sign(_ start: Int) -> Int {
		let byte = text[start]
		var end = start
		while end < text.count, text[end] == byte { end += 1 }
		var afterwards = end
		while byte != Byte.tilde, afterwards < text.count, text[afterwards] == Byte.tilde { afterwards += 1 }
		let before = kind(before: start, past: byte != Byte.tilde), after = kind(at: afterwards)
		let opens = after != 1 && (after != 2 || before != 0), closes = before != 1 && (before != 2 || after != 0)
		var canOpen = opens, canClose = closes
		if byte == Byte.underscore {
			canOpen = opens && (!closes || before == 2)
			canClose = closes && (!opens || after == 2)
		}
		if canOpen || canClose, byte != Byte.tilde || end - start <= 2 {
			signs.append(Sign(
				byte: byte, position: start, length: end - start, start: start, left: end - start, canOpen: canOpen,
				canClose: canClose, previous: last))
			if last >= 0 { signs[last].next = signs.count - 1 }
			last = signs.count - 1
		}
		return end
	}

	private mutating func remove(_ index: Int) {
		let (previous, next) = (signs[index].previous, signs[index].next)
		if previous >= 0 { signs[previous].next = next }
		if next >= 0 { signs[next].previous = previous } else { last = previous }
	}

	/// Pairs the open signs from `bottom` on, and forgets them: "process emphasis" of the specification.
	private mutating func pair(from bottom: Int) {
		var closer = -1, candidate = last
		while candidate >= 0, signs[candidate].position >= bottom {
			closer = candidate
			candidate = signs[candidate].previous
		}
		// No use in looking further back than this, by the sign and its length modulo 3.
		var floors = [Int](repeating: bottom, count: 9)
		while closer >= 0 {
			let sign = signs[closer]
			guard sign.canClose else { closer = sign.next; continue }
			let slot = (sign.byte == Byte.star ? 0 : sign.byte == Byte.underscore ? 3 : 6) + sign.length % 3
			var opener = sign.previous, isFound = false
			while opener >= 0, signs[opener].position >= floors[slot] {
				let other = signs[opener]
				if other.canOpen, other.byte == sign.byte,
					!(sign.canOpen || other.canClose) || sign.length % 3 == 0 || (other.length + sign.length) % 3 != 0
				{
					isFound = true
					break
				}
				opener = other.previous
			}
			guard isFound else {
				floors[slot] = max(floors[slot], sign.position)
				if !sign.canOpen { remove(closer) }
				closer = sign.next
				continue
			}
			var between = sign.previous
			while between != opener {
				let previous = signs[between].previous
				remove(between)
				between = previous
			}
			if sign.byte == Byte.tilde {
				// Struck out, which is not shown here.
				remove(opener)
				remove(closer)
				closer = sign.next
				continue
			}
			let used = sign.left >= 2 && signs[opener].left >= 2 ? 2 : 1
			signs[opener].left -= used
			let inner = signs[opener].start + signs[opener].left
			let kind = used == 2 ? 0 : 1
			edges.append(Edge(position: inner + used, kind: kind, step: 1))
			edges.append(Edge(position: sign.start, kind: kind, step: -1))
			for place in [inner, sign.start] {
				edges.append(Edge(position: place, kind: 2, step: 1))
				edges.append(Edge(position: place + used, kind: 2, step: -1))
			}
			signs[closer].start += used
			signs[closer].left -= used
			if signs[opener].left == 0 { remove(opener) }
			if signs[closer].left == 0 {
				let next = signs[closer].next
				remove(closer)
				closer = next
			}
		}
		while last >= 0, signs[last].position >= bottom { remove(last) }
	}

	private mutating func ranges() -> [CodeStyledRange] {
		edges.sort { $0.position < $1.position }
		var result: [CodeStyledRange] = [], depths = [0, 0, 0], from = 0
		for edge in edges {
			if edge.position > from {
				let style: CodeTextStyle = depths[2] > 0 ? [] : [depths[0] > 0 ? .bold : [], depths[1] > 0 ? .italic : []]
				if !style.isEmpty {
					if let last = result.last, last.style == style, last.range.upperBound == from {
						result[result.count - 1].range = last.range.lowerBound..<edge.position
					} else {
						result.append(CodeStyledRange(style: style, range: from..<edge.position))
					}
				}
				from = edge.position
			}
			depths[edge.kind] += edge.step
		}
		return result
	}
}
