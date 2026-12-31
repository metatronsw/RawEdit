/// RawEdit: what a Markdown text is made of, by the rules of CommonMark and GitHub (the same as cmark-gfm's, which
/// the tests compare it with byte by byte).
///
/// It is found in two steps. The first (`MarkdownBlockParser`) reads the lines and lists the blocks: a few numbers for
/// each, no copy of the text. The second (`MarkdownInlines`) reads the text of one block, and only when that is asked
/// for: whoever shows a part of a document needs no more. Both take time that grows only with the length of the text.

/// A paragraph, a list, a table cell…
public struct MarkdownBlock: Equatable, Sendable {
	public enum Kind: UInt8, Sendable {
		case document, quote, list, item, footnote, paragraph, heading, code, html, rule, table, row, cell

		/// Whether its lines are text with signs in it.
		public var hasInlines: Bool { self == .paragraph || self == .heading || self == .cell }
		/// Whether it can have any other blocks in it (an item only stands in a list).
		var holdsBlocks: Bool { self == .document || self == .quote || self == .item || self == .footnote }
	}

	public struct Flags: OptionSet, Sendable, Equatable {
		public let rawValue: UInt16
		public init(rawValue: UInt16) { self.rawValue = rawValue }

		/// A list without blank lines between its items: their paragraphs stand close.
		public static let tight = Flags(rawValue: 1 << 0)
		/// An item with a box, and the box is ticked.
		public static let task = Flags(rawValue: 1 << 1)
		public static let checked = Flags(rawValue: 1 << 2)
		/// The first row of a table.
		public static let head = Flags(rawValue: 1 << 3)
		/// Code between fences. Its first line is what stands after the opening one.
		public static let fenced = Flags(rawValue: 1 << 4)
		/// A paragraph just above a table, in the same lines without a blank one between them.
		static let aboveTable = Flags(rawValue: 1 << 5)
		// The rest is for the parser. The last line of it was blank; and that has been looked up.
		static let endsBlank = Flags(rawValue: 1 << 6)
		static let isLooked = Flags(rawValue: 1 << 7)
		/// A heading that has its sign in the next line.
		static let underlined = Flags(rawValue: 1 << 8)
		static let open = Flags(rawValue: 1 << 9)
		/// There was nothing in it but addresses for names.
		static let gone = Flags(rawValue: 1 << 10)
		/// It cannot become a table any more.
		static let isNoTable = Flags(rawValue: 1 << 11)
	}

	public enum Alignment: UInt8, Sendable { case none, left, center, right }

	public internal(set) var kind: Kind
	public internal(set) var flags: Flags = []
	/// 1...6 of a heading, the kind of raw HTML, the alignment of a cell, the sign of a fence.
	var detail: UInt8 = 0
	/// The sign of a list: `-`, `+`, `*`, or `.` and `)` of a numbered one.
	public internal(set) var sign: UInt8 = 0
	/// The first number of a numbered list, the columns before the text of an item, the length and the indent of a
	/// fence, the columns of a table.
	var amount: Int32 = 0
	/// Indices in `MarkdownDocument.blocks`; -1: none. The first child of a block stands right after it.
	var parentIndex: Int32
	var lastChildIndex: Int32 = -1
	var previousIndex: Int32 = -1
	var nextIndex: Int32 = -1
	/// Its lines in `MarkdownDocument.lines`.
	var firstLine: Int32 = 0
	var lineCount: Int32 = 0
	/// Where it begins, in bytes.
	var begin: Int32
	/// The places that cmark tells for it: lines from 1, columns (bytes) from 1. In some cases these are odd: a
	/// heading underlined with `===` ends in the line after that one.
	public internal(set) var startLine: Int32
	public internal(set) var startColumn: Int32
	public internal(set) var endLine: Int32
	public internal(set) var endColumn: Int32

	public var level: Int { kind == .heading ? Int(detail) : 0 }
	public var alignment: Alignment { kind == .cell ? Alignment(rawValue: detail) ?? .none : .none }
	public var isNumbered: Bool { kind == .list && (sign == MarkdownBytes.dot || sign == MarkdownBytes.closing) }
	public var firstNumber: Int { Int(amount) }
	public var parent: Int? { parentIndex < 0 ? nil : Int(parentIndex) }
	public var next: Int? { nextIndex < 0 ? nil : Int(nextIndex) }
	public var hasChildren: Bool { lastChildIndex >= 0 }
	public var offset: Int { Int(begin) }
	/// Indices in `MarkdownDocument.lines`.
	public var lines: Range<Int> { Int(firstLine)..<Int(firstLine + lineCount) }
}

/// A line of a block without what belongs to the blocks around it: quote signs, indents.
public struct MarkdownLine: Equatable, Sendable {
	var from: Int32
	var to: Int32
	/// Columns of a tab that is only partly used up by an indent; they stand before the line.
	public internal(set) var spaces: UInt8 = 0

	init(_ range: Range<Int>, spaces: Int = 0) {
		from = Int32(truncatingIfNeeded: range.lowerBound)
		to = Int32(truncatingIfNeeded: range.upperBound)
		self.spaces = UInt8(truncatingIfNeeded: spaces)
	}
	/// In bytes, without the line end.
	public var range: Range<Int> { Int(from)..<Int(to) }
}

/// The blocks of a text, each before the ones inside it. The first is the document itself.
public struct MarkdownDocument: Sendable {
	public let bytes: [UInt8]
	public let blocks: [MarkdownBlock]
	public let lines: [MarkdownLine]
	/// The addresses given by name, and the footnotes.
	public let names: MarkdownNames

	/// Up to 2 GB. What is not UTF-8 is kept as it is: a program that writes a page from it has to care for that.
	public init(_ bytes: [UInt8]) {
		var parser = MarkdownBlockParser(bytes)
		parser.run()
		self.bytes = bytes
		blocks = parser.blocks
		lines = parser.lines
		names = parser.names
	}

	/// How many bytes the addresses may take that are put in for names, at least: a long address that is used very
	/// many times would make the page much longer than the text.
	public var nameBudget: Int { max(100_000, bytes.count) }

	/// The text of a block and what is in it. `budget`: the same for all the blocks, `nameBudget` at first.
	public func inlines(of block: Int, budget: inout Int) -> MarkdownInlines {
		var parser = MarkdownInlineParser(text(of: block), names: names, budget: budget)
		parser.run()
		budget = parser.budget
		return MarkdownInlines(parser)
	}

	/// What stands after the fence of a code block, as it was meant.
	public static func info(_ line: ArraySlice<UInt8>) -> [UInt8] {
		let line = Array(line)
		return MarkdownText.trimmed(MarkdownText.withCharacters(line, 0..<line.count))
	}

	/// The text of a paragraph, a heading or a cell in one piece.
	func text(of block: Int) -> [UInt8] {
		let one = blocks[block]
		var text = MarkdownText.join(bytes, lines[one.lines])
		if one.hasPipeEscapes { MarkdownText.dropPipeEscapes(&text) }
		return text
	}

	/// Where a part of the text of a block stands in the document: a range for each line that it is in.
	public func ranges(of range: Range<Int>, in block: Int) -> [Range<Int>] {
		var places = MarkdownPlaces(bytes, lines[blocks[block].lines], hasPipeEscapes: blocks[block].hasPipeEscapes)
		var ranges: [Range<Int>] = []
		places.visit(range) { ranges.append($0) }
		return ranges
	}
}

extension MarkdownBlock {
	/// `\|` stands for `|`, before anything else is looked at.
	var hasPipeEscapes: Bool { kind == .cell || flags.contains(.aboveTable) }
}

/// From places in the text of a block to places in the document, in ascending order.
struct MarkdownPlaces {
	private let bytes: [UInt8]
	private let lines: ArraySlice<MarkdownLine>
	private let hasPipeEscapes: Bool
	/// The line that `text` is in, where it is in the document, and where the line's end is.
	private var line: Int
	private var text = 0
	private var place = 0

	init(_ bytes: [UInt8], _ lines: ArraySlice<MarkdownLine>, hasPipeEscapes: Bool) {
		self.bytes = bytes
		self.lines = lines
		self.hasPipeEscapes = hasPipeEscapes
		line = lines.startIndex
		if let first = lines.first {
			text = Int(first.spaces)
			place = first.range.lowerBound
		}
	}

	/// `body` gets every piece of `range`. The ranges asked for must not go back.
	mutating func visit(_ range: Range<Int>, _ body: (Range<Int>) -> Void) {
		var from = range.lowerBound
		while line < lines.endIndex {
			let end = lines[line].range.upperBound
			// Up to where `from` is.
			if hasPipeEscapes {
				while place < end, text < from { step(end) }
			} else {
				let count = min(max(from - text, 0), end - place)
				text += count
				place += count
			}
			if from <= text, text < range.upperBound, place < end {
				var start = place
				if hasPipeEscapes {
					while place < end, text < range.upperBound {
						let next = place
						step(end)
						// (The backslash that is left out divides it.)
						if place - next > 1 {
							if next > start { body(start..<next) }
							start = next + 1
						}
					}
				} else {
					let count = min(range.upperBound - text, end - place)
					text += count
					place += count
				}
				if place > start { body(start..<place) }
			}
			if place < end || text >= range.upperBound { return }
			line += 1
			guard line < lines.endIndex else { return }
			text += 1 + Int(lines[line].spaces)
			place = lines[line].range.lowerBound
			from = max(from, text)
		}
	}

	private mutating func step(_ end: Int) {
		if bytes[place] == MarkdownBytes.backslash, place + 1 < end, bytes[place + 1] == MarkdownBytes.pipe { place += 1 }
		place += 1
		text += 1
	}
}

/// The names in a document that something is given for elsewhere in it.
public struct MarkdownNames: Sendable {
	struct Address: Sendable {
		let name: [UInt8]
		let address: [UInt8]
		let title: [UInt8]
		/// `^[name]: …`, of which only the text is shown.
		let isAttributes: Bool
		/// Where it stands.
		let offset: Int
	}
	private(set) var addresses: [Address] = []
	private(set) var notes: [(name: [UInt8], block: Int32)] = []
	/// The indices of both in the order of the names; the first of equal ones counts.
	private var addressOrder: [Int32] = []
	private var noteOrder: [Int32] = []

	/// Longer names lead nowhere.
	static let longest = 1000

	init() {}

	mutating func add(address: Address) { if !address.name.isEmpty { addresses.append(address) } }
	mutating func add(note name: [UInt8], block: Int) {
		if !name.isEmpty { notes.append((name, Int32(truncatingIfNeeded: block))) }
	}

	/// `blocks`: all of them. A note inside another one comes before that.
	mutating func finish(_ blocks: [MarkdownBlock], name: (MarkdownBlock) -> [UInt8]) {
		if blocks.contains(where: { $0.kind == .footnote }) {
			var path: [Int] = []
			for index in 0...blocks.count {
				let parent = index < blocks.count ? Int(blocks[index].parentIndex) : -1
				while let last = path.last, last != parent {
					if blocks[last].kind == .footnote { add(note: name(blocks[last]), block: last) }
					path.removeLast()
				}
				path.append(index)
			}
		}
		addressOrder = Self.order(addresses.count) { [addresses] in addresses[$0].name }
		noteOrder = Self.order(notes.count) { [notes] in notes[$0].name }
	}

	private static func order(_ count: Int, _ name: (Int) -> [UInt8]) -> [Int32] {
		var order = (0..<Int32(count)).map { $0 }
		if count > 1 {
			order.sort { one, other in
				let (a, b) = (name(Int(one)), name(Int(other)))
				return a == b ? one < other : a.lexicographicallyPrecedes(b)
			}
		}
		return order
	}

	private static func find(_ wanted: [UInt8], in order: [Int32], _ name: (Int) -> [UInt8]) -> Int? {
		var low = 0, high = order.count
		while low < high {
			let middle = (low + high) / 2
			if name(Int(order[middle])).lexicographicallyPrecedes(wanted) { low = middle + 1 } else { high = middle }
		}
		return low < order.count && name(Int(order[low])) == wanted ? Int(order[low]) : nil
	}

	/// `budget` is what may still be put in; nothing is found beyond that.
	func address(named name: ArraySlice<UInt8>, _ budget: inout Int) -> Address? {
		guard !addresses.isEmpty, !name.isEmpty, name.count <= Self.longest else { return nil }
		guard let found = Self.find(MarkdownText.folded(name), in: addressOrder, { addresses[$0].name }) else { return nil }
		let size = addresses[found].address.count + addresses[found].title.count
		guard size <= budget else { return nil }
		budget -= size
		return addresses[found]
	}

	/// The block of the footnote.
	func note(named name: ArraySlice<UInt8>) -> Int? {
		guard !notes.isEmpty, !name.isEmpty, name.count <= Self.longest else { return nil }
		return Self.find(MarkdownText.folded(name), in: noteOrder) { notes[$0].name }.map { Int(notes[$0].block) }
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
	static let question = UInt8(ascii: "?"), ampersand = UInt8(ascii: "&"), semicolon = UInt8(ascii: ";"), at = UInt8(ascii: "@")

	@inline(__always) static func isPunctuation(_ byte: UInt8) -> Bool {
		(33...47).contains(byte) || (58...64).contains(byte) || (91...96).contains(byte) || (123...126).contains(byte)
	}
	/// White space around and between words. (Not the vertical tab and the form feed, in most places.)
	@inline(__always) static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 }
	@inline(__always) static func isWideSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
	@inline(__always) static func isBlank(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 }
}

/// What both steps need from a text.
enum MarkdownText {
	private typealias Byte = MarkdownBytes

	/// The lines with a line feed between them.
	static func joinWhole(_ bytes: [UInt8], _ lines: ArraySlice<MarkdownLine>) -> [UInt8] {
		guard let first = lines.first, let last = lines.last else { return [] }
		if lines.count == 1, first.spaces == 0 { return Array(bytes[first.range]) }
		var text: [UInt8] = []
		text.reserveCapacity(last.range.upperBound - first.range.lowerBound + 8)
		var isFirst = true
		for line in lines {
			if !isFirst { text.append(Byte.newline) }
			isFirst = false
			for _ in 0..<line.spaces { text.append(Byte.space) }
			text += bytes[line.range]
		}
		return text
	}

	/// The same without white space at the end.
	static func join(_ bytes: [UInt8], _ lines: ArraySlice<MarkdownLine>) -> [UInt8] {
		var text = joinWhole(bytes, lines)
		while let last = text.last, Byte.isSpace(last) { text.removeLast() }
		return text
	}

	/// In a table `\|` is only a `|`, whatever it stands in.
	static func dropPipeEscapes(_ text: inout [UInt8]) {
		guard text.contains(Byte.pipe) else { return }
		var to = 0, from = 0
		while from < text.count {
			if text[from] == Byte.backslash, from + 1 < text.count, text[from + 1] == Byte.pipe { from += 1 }
			text[to] = text[from]
			to += 1
			from += 1
		}
		text.removeLast(text.count - to)
	}

	// MARK: Characters by name and number

	/// What stands between `start` (after the `&`) and `stop`; `out` gets what it stands for. The length with the `;`,
	/// or 0.
	static func character(_ text: [UInt8], _ start: Int, _ stop: Int, to out: inout [UInt8]) -> Int {
		if stop - start >= 3, text[start] == Byte.hash {
			var index = start + 1, value: UInt32 = 0
			let isHex = text[index] | 0x20 == UInt8(ascii: "x")
			if isHex { index += 1 }
			let digits = index
			while index < stop, isHex ? text[index].isHexDigit : text[index].isDigit {
				let byte = text[index]
				value = value * (isHex ? 16 : 10) + UInt32(byte.isDigit ? byte - 48 : (byte | 0x20) - 87)
				value = min(value, 0x110000)
				index += 1
			}
			guard (1...8).contains(index - digits), index < stop, text[index] == Byte.semicolon else { return 0 }
			append(value == 0 || value >= 0x110000 ? 0xFFFD : value, to: &out)
			return index + 1 - start
		}
		var end = start
		while end < stop, end - start < 32, text[end].isLetter || text[end].isDigit { end += 1 }
		guard end - start >= 2, end - start < 32, end < stop, text[end] == Byte.semicolon else { return 0 }
		return named(text[start..<end], to: &out) ? end + 1 - start : 0
	}

	private static func named(_ name: ArraySlice<UInt8>, to out: inout [UInt8]) -> Bool {
		MarkdownTables.entities.withUTF8Buffer { table in
			// Each round takes the record that the middle falls in.
			var low = 0, high = table.count
			while low < high {
				var start = (low + high) / 2
				while start > low, table[start - 1] != 2 { start -= 1 }
				var at = start, order = 0
				for byte in name {
					if table[at] != byte { order = table[at] < byte ? -1 : 1; break }
					at += 1
				}
				if order == 0, table[at] == 1 {
					at += 1
					while table[at] != 2 { out.append(table[at]); at += 1 }
					return true
				}
				if order < 0 {
					while table[at] != 2 { at += 1 }
					low = at + 1
				} else {
					high = start
				}
			}
			return false
		}
	}

	static func append(_ character: UInt32, to out: inout [UInt8]) {
		// Halves of a pair are no characters.
		let value = (0xD800..<0xE000).contains(character) ? 0xFFFD : character
		if value < 0x80 {
			out.append(UInt8(truncatingIfNeeded: value))
		} else if value < 0x800 {
			out.append(UInt8(truncatingIfNeeded: 0xC0 | value >> 6))
			out.append(UInt8(truncatingIfNeeded: 0x80 | value & 0x3F))
		} else {
			if value < 0x10000 {
				out.append(UInt8(truncatingIfNeeded: 0xE0 | value >> 12))
			} else {
				out.append(UInt8(truncatingIfNeeded: 0xF0 | value >> 18))
				out.append(UInt8(truncatingIfNeeded: 0x80 | value >> 12 & 0x3F))
			}
			out.append(UInt8(truncatingIfNeeded: 0x80 | value >> 6 & 0x3F))
			out.append(UInt8(truncatingIfNeeded: 0x80 | value & 0x3F))
		}
	}

	/// With the characters put in for their names.
	static func withCharacters(_ text: [UInt8], _ range: Range<Int>) -> [UInt8] {
		guard text[range].contains(Byte.ampersand) else { return Array(text[range]) }
		var out: [UInt8] = [], index = range.lowerBound
		while index < range.upperBound {
			let length = text[index] == Byte.ampersand ? character(text, index + 1, range.upperBound, to: &out) : 0
			if length == 0 { out.append(text[index]) }
			index += 1 + length
		}
		return out
	}

	/// Without the backslashes before punctuation.
	static func dropEscapes(_ text: inout [UInt8]) {
		guard text.contains(Byte.backslash) else { return }
		var to = 0, from = 0
		while from < text.count {
			if text[from] == Byte.backslash, from + 1 < text.count, Byte.isPunctuation(text[from + 1]) { from += 1 }
			text[to] = text[from]
			to += 1
			from += 1
		}
		text.removeLast(text.count - to)
	}

	static func trimmed(_ text: [UInt8], _ range: Range<Int>) -> Range<Int> {
		var (from, to) = (range.lowerBound, range.upperBound)
		while from < to, Byte.isSpace(text[from]) { from += 1 }
		while to > from, Byte.isSpace(text[to - 1]) { to -= 1 }
		return from..<to
	}

	/// Without white space around it, and without backslashes.
	static func trimmed(_ text: [UInt8]) -> [UInt8] {
		var out = Array(text[trimmed(text, 0..<text.count)])
		dropEscapes(&out)
		return out
	}

	/// An address as it was meant.
	static func address(_ text: [UInt8], _ range: Range<Int>) -> [UInt8] {
		var out = withCharacters(text, trimmed(text, range))
		dropEscapes(&out)
		return out
	}

	/// A title without its quotation marks.
	static func title(_ text: [UInt8], _ range: Range<Int>) -> [UInt8] {
		guard range.count > 1 else { return [] }
		var out = withCharacters(text, range.lowerBound + 1..<range.upperBound - 1)
		dropEscapes(&out)
		return out
	}

	// MARK: Links

	static func skipBlanks(_ text: [UInt8], _ index: inout Int) {
		while index < text.count, Byte.isBlank(text[index]) { index += 1 }
	}

	/// The content of `[…]` that begins at `index`, which goes after it. Brackets in it need a backslash.
	static func label(_ text: [UInt8], _ index: inout Int) -> Range<Int>? {
		guard index < text.count, text[index] == Byte.open else { return nil }
		let start = index + 1
		var at = start
		while at < text.count, text[at] != Byte.open, text[at] != Byte.close {
			at += text[at] == Byte.backslash && at + 1 < text.count && Byte.isPunctuation(text[at + 1]) ? 2 : 1
			if at - start > MarkdownNames.longest { return nil }
		}
		guard at < text.count, text[at] == Byte.close else { return nil }
		index = at + 1
		return trimmed(text, start..<at)
	}

	/// The address at `index`, which goes after it: in `<…>`, or up to a white space.
	static func target(_ text: [UInt8], _ index: inout Int) -> Range<Int>? {
		var at = index
		if at < text.count, text[at] == Byte.less {
			at += 1
			var end: Int?
			while at < text.count {
				if text[at] == Byte.greater { end = at; at += 1; break }
				if text[at] == Byte.newline || text[at] == Byte.less { return nil }
				at += text[at] == Byte.backslash ? 2 : 1
			}
			// (Something has to follow, even if it is only a line end.)
			guard let end, at < text.count else { return nil }
			defer { index = at }
			return index + 1..<end
		}
		var depth = 0
		while at < text.count {
			let byte = text[at]
			if byte == Byte.backslash, at + 1 < text.count, Byte.isPunctuation(text[at + 1]) { at += 2; continue }
			if byte == Byte.opening {
				depth += 1
				if depth > 32 { return nil }
			} else if byte == Byte.closing {
				if depth == 0 { break }
				depth -= 1
			} else if Byte.isSpace(byte) {
				if at == index { return nil }
				break
			}
			at += 1
		}
		guard at < text.count else { return nil }
		defer { index = at }
		return index..<at
	}

	/// Where the title ends that begins at `index`: `"…"`, `'…'` or `(…)`.
	static func titleEnd(_ text: [UInt8], _ index: Int) -> Int? {
		guard index < text.count else { return nil }
		let first = text[index]
		guard first == Byte.quote || first == Byte.apostrophe || first == Byte.opening else { return nil }
		let last = first == Byte.opening ? Byte.closing : first
		var at = index + 1, end: Int?
		while at < text.count {
			if text[at] == last {
				// One after a backslash ends it only if there is no other.
				if at == index + 1 || text[at - 1] != Byte.backslash { return at + 1 }
				end = at + 1
			} else if text[at] == Byte.opening, first == Byte.opening, text[at - 1] != Byte.backslash || at == index + 1 {
				break
			}
			at += 1
		}
		return end
	}

	/// `[name]: address "title"` at the start of a line, `at`, and where the next line begins. The last line has a line
	/// end too. `offset`: where that is in the document.
	static func addressLine(_ text: [UInt8], _ at: Int, offset: Int) -> (MarkdownNames.Address, Int)? {
		guard at < text.count else { return nil }
		let isAttributes = text[at] == Byte.caret
		var index = isAttributes ? at + 1 : at
		guard let name = label(text, &index), !name.isEmpty, index < text.count, text[index] == Byte.colon else { return nil }
		index += 1
		func skipLine(_ index: inout Int) -> Bool {
			skipBlanks(text, &index)
			guard index < text.count, text[index] == Byte.newline else { return index >= text.count }
			index += 1
			return true
		}
		if skipLine(&index) { skipBlanks(text, &index) }
		let folded = folded(text[name])
		if isAttributes {
			let start = index
			while index < text.count, text[index] != Byte.newline { index += 1 }
			guard index > start else { return nil }
			return (MarkdownNames.Address(name: folded, address: [], title: [], isAttributes: true, offset: offset), min(index + 1, text.count))
		}
		guard let target = target(text, &index) else { return nil }
		let afterTarget = index
		var titleRange = 0..<0
		if skipLine(&index) { skipBlanks(text, &index) }
		if index > afterTarget, let end = titleEnd(text, index) {
			titleRange = index..<end
			index = end
		} else {
			index = afterTarget
		}
		if !skipLine(&index) {
			// It may be the address alone, and the title only the text after it. (cmark keeps it as the title, too.)
			guard !titleRange.isEmpty else { return nil }
			index = afterTarget
			guard skipLine(&index) else { return nil }
		}
		return (
			MarkdownNames.Address(
				name: folded, address: address(text, target), title: title(text, titleRange), isAttributes: false, offset: offset), index)
	}

	// MARK: Unicode

	/// The character at `index`, 0 if there is none that is whole.
	static func scalar(_ text: [UInt8], _ index: Int) -> UInt32 {
		guard index < text.count else { return 0 }
		let first = text[index]
		if first < 0x80 { return UInt32(first) }
		let length = first < 0xC2 ? 0 : first < 0xE0 ? 2 : first < 0xF0 ? 3 : first < 0xF5 ? 4 : 0
		guard length > 0, index + length <= text.count else { return 0 }
		var value = UInt32(first) & (0x7F >> UInt32(length))
		for offset in 1..<length {
			guard text[index + offset] & 0xC0 == 0x80 else { return 0 }
			value = value << 6 | UInt32(text[index + offset] & 0x3F)
		}
		return value
	}

	static func isSpace(_ character: UInt32) -> Bool {
		switch character {
		case 9, 10, 12, 13, 32, 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000: true
		default: false
		}
	}

	static func isPunctuation(_ character: UInt32) -> Bool {
		if character < 0x80 { return Byte.isPunctuation(UInt8(truncatingIfNeeded: character)) }
		var low = 0, high = MarkdownTables.punctuation.count
		while low < high {
			let middle = (low + high) / 2
			if MarkdownTables.punctuation[middle].1 < character { low = middle + 1 } else { high = middle }
		}
		return low < MarkdownTables.punctuation.count && MarkdownTables.punctuation[low].0 <= character
	}

	/// A name for comparing: one space between words, no difference between capital and small letters.
	static func folded(_ name: ArraySlice<UInt8>) -> [UInt8] {
		var out: [UInt8] = []
		out.reserveCapacity(name.count)
		let text = Array(name)
		var index = 0
		while index < text.count {
			let byte = text[index]
			if byte < 0x80 {
				if Byte.isSpace(byte) {
					if let last = out.last, last != Byte.space { out.append(Byte.space) }
				} else {
					out.append((65...90).contains(byte) ? byte | 0x20 : byte)
				}
				index += 1
				continue
			}
			let character = scalar(text, index)
			index += 1
			while index < text.count, text[index] & 0xC0 == 0x80 { index += 1 }
			fold(character == 0 ? 0xFFFD : character, to: &out)
		}
		if out.last == Byte.space { out.removeLast() }
		return out
	}

	private static func fold(_ character: UInt32, to out: inout [UInt8]) {
		let runs = MarkdownTables.folds
		var low = 0, high = runs.count
		while low < high {
			let middle = (low + high) / 2
			if runs[middle].1 < character { low = middle + 1 } else { high = middle }
		}
		if low < runs.count, runs[low].0 <= character, (character - runs[low].0) % runs[low].2 == 0 {
			return append(UInt32(truncatingIfNeeded: Int32(bitPattern: character) + runs[low].3), to: &out)
		}
		for long in MarkdownTables.longFolds where long.0 == character {
			append(long.1, to: &out)
			append(long.2, to: &out)
			if long.3 != 0 { append(long.3, to: &out) }
			return
		}
		append(character, to: &out)
	}
}
