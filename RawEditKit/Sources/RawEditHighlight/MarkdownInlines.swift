/// RawEdit: what is in the text of a paragraph, a heading or a table cell: emphasis, links, code…
///
/// The steps are those of cmark (`inlines.c` and the extensions for bare links and struck out text).

/// The text of a block, and its parts.
public struct MarkdownInlines: Sendable {
	public struct Part: Equatable, Sendable {
		public enum Kind: UInt8, Sendable {
			/// Letters as they are, or what a name such as `&amp;` stands for (`literal`).
			case text
			/// A line end that is only a space, and one that is meant.
			case softBreak, lineBreak
			case code, html
			case emphasis, strong, strike, link, image
			/// `^[text](…)`: only the text is shown.
			case attributes
			/// `[^name]`
			case note
			/// Nothing any more.
			case none
		}
		public internal(set) var kind: Kind
		/// `text` with its signs: `**bold**`, `[text](address)`.
		var outerFrom: Int32
		var outerTo: Int32
		/// `text` without them.
		var from: Int32
		var to: Int32
		/// An index: the letters of a text, the target of a link, the name of a note. -1: none.
		var value: Int32 = -1
		// In the list of the parts inside one part; -1: none.
		var previous: Int32 = -1
		var following: Int32 = -1
		var first: Int32 = -1

		/// The bytes of the whole, and of what is between its signs.
		public var whole: Range<Int> { Int(outerFrom)..<Int(outerTo) }
		public var content: Range<Int> { Int(from)..<Int(to) }
		/// Indices of the first part inside it, and of the one after it.
		public var firstChild: Int? { first < 0 ? nil : Int(first) }
		public var next: Int? { following < 0 ? nil : Int(following) }
	}

	public let text: [UInt8]
	/// In no order; begin with `first`, and go on with `next` and `firstChild`.
	public let parts: [Part]
	/// The first one that is in no other.
	public var first: Int? { parts[0].firstChild }
	/// The letters of texts, the addresses and the titles of links.
	private let values: [[UInt8]]
	/// The block of a footnote for a part of the kind `note`.
	private let notes: [Int]

	init(_ parser: MarkdownInlineParser) {
		text = parser.text
		parts = parser.parts
		values = parser.values
		notes = parser.notes
	}

	/// The letters of a text that differ from those in the source.
	public func literal(of part: Part) -> [UInt8]? { part.kind == .text && part.value >= 0 ? values[Int(part.value)] : nil }
	/// The letters of code: line ends are spaces, and one space at each end is left out.
	public func code(of part: Part) -> [UInt8] {
		var code = Array(text[part.content])
		for index in code.indices where code[index] == MarkdownBytes.newline { code[index] = MarkdownBytes.space }
		if code.count > 1, code.first == MarkdownBytes.space, code.last == MarkdownBytes.space, code.contains(where: { $0 != MarkdownBytes.space }) {
			code = Array(code[1..<code.count - 1])
		}
		return code
	}
	public func address(of part: Part) -> [UInt8] { part.kind == .link || part.kind == .image ? values[Int(part.value)] : [] }
	public func title(of part: Part) -> [UInt8] { part.kind == .link || part.kind == .image ? values[Int(part.value) + 1] : [] }
	/// The block of the footnote.
	public func note(of part: Part) -> Int? { part.kind == .note ? notes[Int(part.value)] : nil }
}

struct MarkdownInlineParser {
	typealias Part = MarkdownInlines.Part
	private typealias Byte = MarkdownBytes
	private typealias Text = MarkdownText

	let text: [UInt8]
	/// Nil: they are not known, as only a part of the document is. Then `[text][name]` is a link, and `[text]` is not.
	private let names: MarkdownNames?
	/// How many bytes of addresses may still be put in for names.
	private(set) var budget: Int

	/// The first holds the others.
	private(set) var parts: [Part] = []
	private(set) var values: [[UInt8]] = []
	private(set) var notes: [Int] = []
	/// The last part so far.
	private var lastPart: Int32 = -1

	private var index = 0
	/// Where the line begins, for the names of footnotes; not after a line end inside of something.
	private var lineStart = 0

	/// A run of `*`, `_` or `~` that may open or close something. The ones still open are linked.
	private struct Sign {
		let byte: UInt8
		let canOpen: Bool
		let canClose: Bool
		let part: Int32
		/// After it.
		let position: Int32
		let length: Int32
		var previous: Int32
		var next: Int32 = -1
	}
	private var signs: [Sign] = []
	private var lastSign: Int32 = -1

	private enum BracketKind { case link, image, attributes }
	private struct Bracket {
		let kind: BracketKind
		let part: Int32
		/// After it.
		let position: Int
		let lineStart: Int
		var hasBracketAfter = false
		/// It is in one that may become a link or a picture.
		let isInLink: Bool
	}
	private var brackets: [Bracket] = []
	/// All the `[` so far belong to links, so that no other one can be around them.
	private var hasNoOpener = true

	/// The last place where a run of so many backticks was seen.
	private var backticks: [Int32] = []
	private var hasSeenBackticks = false
	private static let longestBackticks = 80

	/// Kinds of raw HTML that are known to have no end in the rest of the text.
	private var hasNoComment = false, hasNoData = false, hasNoDeclaration = false, hasNoInstruction = false

	init(_ text: [UInt8], names: MarkdownNames?, budget: Int) {
		self.text = text
		self.names = names
		self.budget = budget
	}

	mutating func run() {
		parts.reserveCapacity(8 + text.count / 16)
		parts.append(Part(kind: .none, outerFrom: 0, outerTo: Int32(truncatingIfNeeded: text.count), from: 0, to: Int32(truncatingIfNeeded: text.count)))
		while index < text.count { step() }
		pair(from: 0)
		if text.contains(Byte.at) { findMailAddresses(in: 0) }
	}

	// MARK: Parts

	private mutating func add(_ kind: Part.Kind, _ outer: Range<Int>, _ inner: Range<Int>? = nil, value: Int32 = -1) {
		let inner = inner ?? outer
		append(Part(
			kind: kind, outerFrom: Int32(truncatingIfNeeded: outer.lowerBound), outerTo: Int32(truncatingIfNeeded: outer.upperBound),
			from: Int32(truncatingIfNeeded: inner.lowerBound), to: Int32(truncatingIfNeeded: inner.upperBound), value: value))
	}

	private mutating func append(_ part: Part) {
		var part = part
		part.previous = lastPart
		let index = Int32(truncatingIfNeeded: parts.count)
		if lastPart >= 0 { parts[Int(lastPart)].following = index } else { parts[0].first = index }
		parts.append(part)
		lastPart = index
	}

	private mutating func value(_ bytes: [UInt8]) -> Int32 {
		values.append(bytes)
		return Int32(truncatingIfNeeded: values.count - 1)
	}

	/// Takes a part out of its list. Those lists are all at the top so far, or have been closed.
	private mutating func unlink(_ index: Int32, in parent: Int32 = 0) {
		let (previous, next) = (parts[Int(index)].previous, parts[Int(index)].following)
		if previous >= 0 { parts[Int(previous)].following = next } else if parts[Int(parent)].first == index { parts[Int(parent)].first = next }
		if next >= 0 { parts[Int(next)].previous = previous } else if lastPart == index { lastPart = previous }
		parts[Int(index)].kind = .none
	}

	/// Puts what is after `opener` up to `closer` (-1: everything) in `part`, which takes the place after `opener`.
	private mutating func wrap(_ part: Part, after opener: Int32, upTo closer: Int32) {
		let index = Int32(truncatingIfNeeded: parts.count), first = parts[Int(opener)].following
		var part = part
		part.previous = opener
		part.following = closer
		if first != closer {
			part.first = first
			let last = closer >= 0 ? parts[Int(closer)].previous : lastPart
			parts[Int(first)].previous = -1
			parts[Int(last)].following = -1
		}
		parts.append(part)
		parts[Int(opener)].following = index
		if closer >= 0 { parts[Int(closer)].previous = index } else { lastPart = index }
	}

	// MARK: One step

	/// Where the text may be something else than letters: after these, and `:` and `w` for bare links.
	@inline(__always) private static func isSpecial(_ byte: UInt8) -> Bool {
		// \n \r ! & * :  and  < [ \ ] ^ _ ` w ~
		byte < 64 ? (0x1400_0442_0000_2400 as UInt64) >> UInt64(byte) & 1 != 0
			: byte < 128 && (0x4080_0001_F800_0000 as UInt64) >> UInt64(byte - 64) & 1 != 0
	}

	private mutating func step() {
		let start = index
		switch text[index] {
		case Byte.newline: return newline()
		case Byte.backtick: return code()
		case Byte.backslash: return backslash()
		case Byte.ampersand:
			var letters: [UInt8] = []
			let length = Text.character(text, index + 1, text.count, to: &letters)
			index += 1 + length
			return add(.text, start..<index, value: length > 0 ? value(letters) : -1)
		case Byte.less: return angle()
		case Byte.star, Byte.underscore: return sign()
		case Byte.tilde: return tildes()
		case Byte.open: return bracket(.link, 1)
		case Byte.close: return closeBracket()
		case Byte.bang where at(index + 1) == Byte.open && at(index + 2) != Byte.caret: return bracket(.image, 2)
		case Byte.caret where at(index + 1) == Byte.open: return bracket(.attributes, 2)
		case Byte.colon where !(brackets.last?.isInLink ?? false): if webAddress() { return }
		case UInt8(ascii: "w") where !(brackets.last?.isInLink ?? false): if webName() { return }
		default: break
		}
		var stop = index + 1
		while stop < text.count, !Self.isSpecial(text[stop]) { stop += 1 }
		index = stop
		if stop < text.count, text[stop] == Byte.newline {
			while stop > start, Byte.isSpace(text[stop - 1]) { stop -= 1 }
		}
		add(.text, start..<stop)
	}

	@inline(__always) private func at(_ index: Int) -> UInt8 { index < text.count ? text[index] : 0 }

	private mutating func newline() {
		let start = index
		index += 1
		lineStart = index
		while index < text.count, Byte.isBlank(text[index]) { index += 1 }
		let isMeant = start > 1 && text[start - 1] == Byte.space && text[start - 2] == Byte.space
		add(isMeant ? .lineBreak : .softBreak, start..<index)
	}

	private mutating func backslash() {
		let start = index
		index += 1
		if index < text.count, Byte.isPunctuation(text[index]) {
			index += 1
			add(.text, start..<index, index - 1..<index)
		} else if index < text.count, text[index] == Byte.newline {
			index += 1
			add(.lineBreak, start..<index)
		} else {
			add(.text, start..<index)
		}
	}

	private mutating func code() {
		let start = index
		while index < text.count, text[index] == Byte.backtick { index += 1 }
		let length = index - start, inner = index
		guard let end = closingBackticks(length) else { return add(.text, start..<index) }
		index = end
		add(.code, start..<end, inner..<end - length)
	}

	private mutating func closingBackticks(_ length: Int) -> Int? {
		if length > Self.longestBackticks || (hasSeenBackticks && Int(backticks[length]) <= index) { return nil }
		if backticks.isEmpty { backticks = [Int32](repeating: 0, count: Self.longestBackticks + 1) }
		var at = index
		while true {
			while at < text.count, text[at] != Byte.backtick { at += 1 }
			guard at < text.count else { break }
			let from = at
			while at < text.count, text[at] == Byte.backtick { at += 1 }
			if at - from <= Self.longestBackticks { backticks[at - from] = Int32(truncatingIfNeeded: from) }
			if at - from == length { return at }
		}
		hasSeenBackticks = true
		return nil
	}

	// MARK: Between < and >

	private mutating func angle() {
		let start = index
		let webEnd = Self.webAddressEnd(text, start + 1), isMail = webEnd == nil
		if let end = webEnd ?? Self.mailAddressEnd(text, start + 1) {
			index = end
			let letters = Text.withCharacters(text, start + 1..<end - 1)
			link(start..<end, start + 1..<end - 1, address: isMail ? Array("mailto:".utf8) + letters : letters, letters: letters)
			return
		}
		if let end = htmlEnd(start + 1) {
			index = end
			return add(.html, start..<end)
		}
		index += 1
		add(.text, start..<index)
	}

	/// Adds a link with only a text in it.
	private mutating func link(_ outer: Range<Int>, _ inner: Range<Int>, address: [UInt8], letters: [UInt8]? = nil) {
		let target = value(address)
		_ = value([])
		add(.link, outer, inner, value: target)
		let part = lastPart
		let first = Int32(truncatingIfNeeded: parts.count)
		var content = Part(kind: .text, outerFrom: parts[Int(part)].from, outerTo: parts[Int(part)].to, from: parts[Int(part)].from, to: parts[Int(part)].to)
		if let letters, !letters.elementsEqual(text[inner]) { content.value = value(letters) }
		parts.append(content)
		parts[Int(part)].first = first
	}

	/// `https://…>`
	private static func webAddressEnd(_ text: [UInt8], _ start: Int) -> Int? {
		var index = start
		guard index < text.count, text[index].isLetter else { return nil }
		while index < text.count, text[index].isLetter || text[index].isDigit || text[index] == Byte.dot || text[index] == Byte.plus
			|| text[index] == Byte.minus { index += 1 }
		guard (2...32).contains(index - start), index < text.count, text[index] == Byte.colon else { return nil }
		while index < text.count, text[index] > 32, text[index] != Byte.less {
			if text[index] == Byte.greater { return index + 1 }
			index += 1
		}
		return nil
	}

	/// `name@place>`
	private static func mailAddressEnd(_ text: [UInt8], _ start: Int) -> Int? {
		var index = start
		while index < text.count, isMailLetter(text[index]) { index += 1 }
		guard index > start, index < text.count, text[index] == Byte.at else { return nil }
		while true {
			index += 1
			let from = index
			while index < text.count, text[index].isLetter || text[index].isDigit || text[index] == Byte.minus { index += 1 }
			guard (1...63).contains(index - from), text[from] != Byte.minus, text[index - 1] != Byte.minus, index < text.count else { return nil }
			if text[index] == Byte.greater { return index + 1 }
			guard text[index] == Byte.dot else { return nil }
		}
	}

	private static func isMailLetter(_ byte: UInt8) -> Bool {
		if byte.isLetter || byte.isDigit { return true }
		switch byte {
		case UInt8(ascii: "."), UInt8(ascii: "!"), UInt8(ascii: "#"), UInt8(ascii: "$"), UInt8(ascii: "%"), UInt8(ascii: "&"),
			UInt8(ascii: "'"), UInt8(ascii: "*"), UInt8(ascii: "+"), UInt8(ascii: "/"), UInt8(ascii: "="), UInt8(ascii: "?"),
			UInt8(ascii: "^"), UInt8(ascii: "_"), UInt8(ascii: "`"), UInt8(ascii: "{"), UInt8(ascii: "|"), UInt8(ascii: "}"),
			UInt8(ascii: "~"), UInt8(ascii: "-"):
			return true
		default: return false
		}
	}

	/// The end of raw HTML; `start` is after the `<`.
	private mutating func htmlEnd(_ start: Int) -> Int? {
		guard start + 2 <= text.count else { return nil }
		if text[start] == Byte.bang {
			guard !hasNoComment else { return nil }
			let next = text[start + 1]
			if next == Byte.minus, at(start + 2) == Byte.minus {
				if at(start + 3) == Byte.greater { return start + 4 }
				if at(start + 3) == Byte.minus, at(start + 4) == Byte.greater { return start + 5 }
				// Each step takes what cannot be the end.
				var index = start + 3
				while index < text.count {
					if text[index] != Byte.minus { index += 1; continue }
					if at(index + 1) != Byte.minus { index += 2; continue }
					if at(index + 2) == Byte.greater { return index + 3 }
					index += 3
				}
				hasNoComment = true
				return nil
			}
			if next == Byte.minus { return nil }
			if next == Byte.open {
				guard !hasNoData, start + 8 <= text.count, asciiLowercased(text[start + 2..<start + 7]).equals("cdata"), text[start + 7] == Byte.open
				else { return nil }
				var index = start + 8
				while index < text.count {
					if text[index] != Byte.close { index += 1; continue }
					if at(index + 1) != Byte.close { index += 2; continue }
					if at(index + 2) == Byte.greater { return index + 3 }
					index += 3
				}
				hasNoData = true
				return nil
			}
			guard !hasNoDeclaration else { return nil }
			var index = start + 1
			while index < text.count, (65...90).contains(text[index]) { index += 1 }
			guard index > start + 1, index < text.count, Byte.isWideSpace(text[index]) else { return nil }
			while index < text.count, text[index] != Byte.greater { index += 1 }
			if index < text.count { return index + 1 }
			hasNoDeclaration = true
			return nil
		}
		if text[start] == Byte.question {
			guard !hasNoInstruction else { return nil }
			var index = start + 1
			while index < text.count {
				if text[index] != Byte.question { index += 1; continue }
				if at(index + 1) == Byte.greater { return index + 2 }
				index += 2
			}
			hasNoInstruction = true
			return nil
		}
		return Self.tagEnd(text, start, text.count)
	}

	/// The end of an HTML tag, `start` being after its `<`.
	static func tagEnd(_ text: [UInt8], _ start: Int, _ stop: Int) -> Int? {
		var index = start
		func skipSpace() -> Bool {
			let from = index
			while index < stop, MarkdownBytes.isWideSpace(text[index]) { index += 1 }
			return index > from
		}
		guard index < stop else { return nil }
		let isClosing = text[index] == Byte.slash
		if isClosing { index += 1 }
		guard index < stop, text[index].isLetter else { return nil }
		while index < stop, text[index].isLetter || text[index].isDigit || text[index] == Byte.minus { index += 1 }
		while true {
			let hasSpace = skipSpace()
			guard index < stop else { return nil }
			if text[index] == Byte.greater { return index + 1 }
			if isClosing { return nil }
			if text[index] == Byte.slash { return index + 1 < stop && text[index + 1] == Byte.greater ? index + 2 : nil }
			// An attribute.
			guard hasSpace, text[index].isLetter || text[index] == Byte.underscore || text[index] == Byte.colon else { return nil }
			while index < stop, text[index].isLetter || text[index].isDigit || text[index] == Byte.underscore || text[index] == Byte.colon
				|| text[index] == Byte.dot || text[index] == Byte.minus { index += 1 }
			let nameEnd = index
			_ = skipSpace()
			guard index < stop, text[index] == Byte.equals else { index = nameEnd; continue }
			index += 1
			_ = skipSpace()
			guard index < stop else { return nil }
			let quote = text[index]
			if quote == Byte.quote || quote == Byte.apostrophe {
				index += 1
				while index < stop, text[index] != quote { index += 1 }
				guard index < stop else { return nil }
				index += 1
			} else {
				let from = index
				scan: while index < stop, !MarkdownBytes.isWideSpace(text[index]) {
					switch text[index] {
					case Byte.quote, Byte.apostrophe, Byte.equals, Byte.less, Byte.greater, Byte.backtick, 0: break scan
					default: index += 1
					}
				}
				guard index > from else { return nil }
			}
		}
	}

	// MARK: Bare links

	/// `https://…`, being at the colon.
	private mutating func webAddress() -> Bool {
		guard index + 3 < text.count, text[index + 1] == Byte.slash, text[index + 2] == Byte.slash else { return false }
		var start = index
		while start > 0, text[start - 1].isLetter { start -= 1 }
		let scheme = asciiLowercased(text[max(start, index - 6)..<index])
		guard scheme.equals("http") || scheme.equals("https") || scheme.equals("ftp"), isHostLetter(index + 3) else { return false }
		let name = index + 3, length = nameLength(name, needsDot: false)
		guard length > 0 else { return false }
		let end = bareEnd(index, name + length)
		guard end > index else { return false }
		// The scheme has been taken for text.
		var left = index - start, part = lastPart
		while left > 0, part >= 0, parts[Int(part)].kind == .text {
			let count = parts[Int(part)].value >= 0 ? 0 : Int(parts[Int(part)].to - parts[Int(part)].from), taken = min(count, left)
			parts[Int(part)].to -= Int32(taken)
			parts[Int(part)].outerTo -= Int32(taken)
			left -= taken
			part = parts[Int(part)].previous
		}
		index = end
		link(start..<end, start..<end, address: Array(text[start..<end]))
		return true
	}

	/// `www.…`
	private mutating func webName() -> Bool {
		if index > 0 {
			let before = text[index - 1]
			guard before == Byte.star || before == Byte.underscore || before == Byte.tilde || before == Byte.opening || Byte.isSpace(before) else { return false }
		}
		let w = UInt8(ascii: "w")
		guard index + 3 < text.count, text[index + 1] == w, text[index + 2] == w, text[index + 3] == Byte.dot else { return false }
		let length = nameLength(index, needsDot: true)
		guard length > 0 else { return false }
		let start = index, end = bareEnd(start, start + length)
		guard end > start else { return false }
		index = end
		link(start..<end, start..<end, address: Array("http://".utf8) + text[start..<end])
		return true
	}

	private func isHostLetter(_ index: Int) -> Bool {
		let character = Text.scalar(text, index)
		return !Text.isSpace(character) && !Text.isPunctuation(character)
	}

	/// The length of the name of a computer. No underscore may be in its last two parts.
	private func nameLength(_ start: Int, needsDot: Bool) -> Int {
		let size = text.count - start
		var index = 1, dots = 0, before = 0, last = 0
		while index < size - 1 {
			if text[start + index] == Byte.backslash, index < size - 2 { index += 1 }
			let byte = text[start + index]
			if byte == Byte.underscore {
				last += 1
			} else if byte == Byte.dot {
				before = last
				last = 0
				dots += 1
			} else if byte != Byte.minus, !(byte & 0xC0 == 0x80) {
				if !isHostLetter(start + index) { break }
			} else if byte != Byte.minus {
				// (In the middle of a letter: cmark does not take that for one.)
				break
			}
			index += 1
		}
		if before > 0 || last > 0, dots <= 10 { return 0 }
		return needsDot && dots == 0 ? 0 : index
	}

	/// Goes on up to a white space, and leaves out what rather belongs to the text around the link.
	private func bareEnd(_ start: Int, _ from: Int) -> Int {
		var end = from
		while end < text.count, !Byte.isSpace(text[end]), text[end] != Byte.less { end += 1 }
		return shortened(text, start, end)
	}

	private func shortened(_ text: [UInt8], _ start: Int, _ stop: Int) -> Int {
		var end = stop, opening = 0, closing = 0
		for index in start..<stop {
			if text[index] == Byte.less { end = index; break }
			if text[index] == Byte.opening { opening += 1 } else if text[index] == Byte.closing { closing += 1 }
		}
		while end > start {
			switch text[end - 1] {
			case Byte.closing:
				if closing <= opening { return end }
				closing -= 1
				end -= 1
			case Byte.question, Byte.bang, Byte.dot, UInt8(ascii: ","), Byte.colon, Byte.star, Byte.underscore, Byte.tilde, Byte.apostrophe, Byte.quote:
				end -= 1
			case Byte.semicolon:
				var name = end - 2
				while name > start, text[name].isLetter { name -= 1 }
				end = name >= start && name < end - 2 && text[name] == Byte.ampersand ? name : end - 1
			default: return end
			}
		}
		return end
	}

	// MARK: Brackets

	private mutating func bracket(_ kind: BracketKind, _ length: Int) {
		let start = index, isInLink = (brackets.last?.isInLink ?? false) || kind != .attributes
		index += length
		add(.text, start..<index)
		if !brackets.isEmpty { brackets[brackets.count - 1].hasBracketAfter = true }
		brackets.append(Bracket(kind: kind, part: lastPart, position: index, lineStart: lineStart, isInLink: isInLink))
		if kind != .image { hasNoOpener = false }
	}

	private mutating func closeBracket() {
		index += 1
		let after = index
		func isText(_ parser: inout MarkdownInlineParser) { parser.add(.text, after - 1..<after) }
		guard let opener = brackets.last else { return isText(&self) }
		if opener.kind == .attributes { return closeAttributes(opener) }
		if opener.kind == .link, hasNoOpener {
			brackets.removeLast()
			return isText(&self)
		}
		if let (address, title) = target(opener) {
			let start = Int(parts[Int(opener.part)].from), link = value(address)
			_ = value(title)
			close(opener, Part(
				kind: opener.kind == .image ? .image : .link, outerFrom: Int32(truncatingIfNeeded: start), outerTo: Int32(truncatingIfNeeded: index),
				from: Int32(truncatingIfNeeded: opener.position), to: Int32(truncatingIfNeeded: after - 1), value: link))
			if opener.kind == .link { hasNoOpener = true }
			return
		}
		index = after
		if closeNote(opener) { return }
		brackets.removeLast()
		isText(&self)
	}

	private mutating func close(_ opener: Bracket, _ part: Part) {
		wrap(part, after: opener.part, upTo: -1)
		let link = lastPart
		unlink(opener.part)
		// The signs inside are paired among themselves.
		pair(from: opener.position, in: link)
		brackets.removeLast()
	}

	/// The address and the title after the `]`, given there or by name. `index` goes after them.
	private mutating func target(_ opener: Bracket) -> ([UInt8], [UInt8])? {
		let after = index
		if at(index) == Byte.opening {
			func skipSpace(_ at: inout Int) { while at < text.count, Byte.isWideSpace(text[at]) { at += 1 } }
			var at = index + 1
			skipSpace(&at)
			if let address = Text.target(text, &at) {
				let addressEnd = at
				skipSpace(&at)
				var title = at..<at
				if at > addressEnd, let end = Text.titleEnd(text, at) { title = at..<end; at = end }
				skipSpace(&at)
				if at < text.count, text[at] == Byte.closing {
					index = at + 1
					return (Text.address(text, address), Text.title(text, title))
				}
			}
		}
		var label = Text.label(text, &index)
		if label == nil { index = after }
		guard let names else {
			guard let label, !label.isEmpty else { return nil }
			return ([], [])
		}
		if label?.isEmpty ?? true, !opener.hasBracketAfter { label = opener.position..<after - 1 }
		guard let label, let found = names.address(named: text[label], &budget), !found.isAttributes else { return nil }
		return (found.address, found.title)
	}

	/// `^[text](…)`
	private mutating func closeAttributes(_ opener: Bracket) {
		let after = index
		var isFound = false
		if at(index) == Byte.opening {
			var at = index + 1, depth = 0
			scan: while at < text.count {
				switch text[at] {
				case Byte.backslash where at + 1 < text.count && Byte.isPunctuation(text[at + 1]): at += 1
				case Byte.opening:
					depth += 1
					if depth > 32 { at = text.count }
				case Byte.closing:
					if depth == 0 { break scan }
					depth -= 1
				default: break
				}
				at += 1
			}
			if at < text.count { index = at + 1; isFound = true }
		}
		if let label = Text.label(text, &index), let names, names.address(named: text[label], &budget)?.isAttributes ?? false { isFound = true }
		guard isFound else {
			brackets.removeLast()
			return add(.text, index - 1..<index, value: value([Byte.close]))
		}
		close(opener, Part(
			kind: .attributes, outerFrom: parts[Int(opener.part)].from, outerTo: Int32(truncatingIfNeeded: index),
			from: Int32(truncatingIfNeeded: opener.position), to: Int32(truncatingIfNeeded: after - 1)))
	}

	/// `[^name]`. True if it is one, whether or not there is such a note.
	private mutating func closeNote(_ opener: Bracket) -> Bool {
		let first = parts[Int(opener.part)].following
		guard first >= 0, parts[Int(first)].kind == .text, parts[Int(first)].value < 0, parts[Int(first)].from < parts[Int(first)].to,
			text[Int(parts[Int(first)].from)] == Byte.caret, parts[Int(first)].content.count > 1 || parts[Int(first)].following >= 0
		else { return false }
		// The length is counted in the columns of the line, so a name that is broken in two lines is cut.
		let start = Int(parts[Int(opener.part)].from), nameStart = Int(parts[Int(first)].from) + 1
		let length = index - lineStart - (start - opener.lineStart) - 3
		let name = nameStart..<min(nameStart + max(length, 0), text.count)
		// What is in it is only a name.
		while lastSign >= 0, signs[Int(lastSign)].position >= opener.position { remove(lastSign) }
		parts.removeLast(parts.count - Int(opener.part) - 1)
		parts[Int(opener.part)].following = -1
		lastPart = opener.part
		if names == nil {
			add(.note, start..<index, name, value: Int32(notes.count))
			notes.append(-1)
		} else if let block = names?.note(named: text[name]) {
			add(.note, start..<index, name, value: Int32(notes.count))
			notes.append(block)
		} else {
			add(.text, start..<index, value: value([Byte.open, Byte.caret] + text[name] + [Byte.close]))
		}
		unlink(opener.part)
		brackets.removeLast()
		return true
	}

	// MARK: Signs

	/// The character that ends before `index`.
	private func character(before index: Int) -> UInt32 {
		guard index > 0 else { return 10 }
		var start = index - 1
		while start > 0, text[start] & 0xC0 == 0x80 { start -= 1 }
		return Text.scalar(text, start)
	}

	private mutating func sign() {
		let start = index, byte = text[start]
		while index < text.count, text[index] == byte { index += 1 }
		// Any `~` around it is looked past, as if it were not there.
		var before = start, after = index
		while before > 0, text[before - 1] == Byte.tilde { before -= 1 }
		while after < text.count, text[after] == Byte.tilde { after += 1 }
		let (opens, closes, isAfterMark, isBeforeMark) = flanks(character(before: before), after < text.count ? Text.scalar(text, after) : 10)
		if byte == Byte.underscore {
			push(byte, start, canOpen: opens && (!closes || isAfterMark), canClose: closes && (!opens || isBeforeMark))
		} else {
			push(byte, start, canOpen: opens, canClose: closes)
		}
	}

	private mutating func tildes() {
		let start = index
		while index < text.count, text[index] == Byte.tilde, index - start < 100 { index += 1 }
		let (opens, closes, _, _) = flanks(character(before: start), index < text.count ? Text.scalar(text, index) : 10)
		push(Byte.tilde, start, canOpen: opens && index - start <= 2, canClose: closes && index - start <= 2)
	}

	/// Whether a sign between these can open and close something, and whether the two are punctuation.
	private func flanks(_ before: UInt32, _ after: UInt32) -> (Bool, Bool, Bool, Bool) {
		let isSpaceBefore = Text.isSpace(before), isSpaceAfter = Text.isSpace(after)
		let isMarkBefore = Text.isPunctuation(before), isMarkAfter = Text.isPunctuation(after)
		return (
			!isSpaceAfter && (!isMarkAfter || isSpaceBefore || isMarkBefore), !isSpaceBefore && (!isMarkBefore || isSpaceAfter || isMarkAfter),
			isMarkBefore, isMarkAfter)
	}

	private mutating func push(_ byte: UInt8, _ start: Int, canOpen: Bool, canClose: Bool) {
		add(.text, start..<index)
		guard canOpen || canClose else { return }
		signs.append(Sign(
			byte: byte, canOpen: canOpen, canClose: canClose, part: lastPart, position: Int32(truncatingIfNeeded: index),
			length: Int32(truncatingIfNeeded: index - start), previous: lastSign))
		if lastSign >= 0 { signs[Int(lastSign)].next = Int32(truncatingIfNeeded: signs.count - 1) }
		lastSign = Int32(truncatingIfNeeded: signs.count - 1)
	}

	private mutating func remove(_ index: Int32) {
		let (previous, next) = (signs[Int(index)].previous, signs[Int(index)].next)
		if previous >= 0 { signs[Int(previous)].next = next }
		if next >= 0 { signs[Int(next)].previous = previous } else { lastSign = previous }
	}

	/// Pairs the open signs from `bottom` on, and forgets them: "process emphasis" of the specification. `parent`: the
	/// part that they are in.
	private mutating func pair(from bottom: Int, in parent: Int32 = 0) {
		var closer: Int32 = -1, candidate = lastSign
		while candidate >= 0, signs[Int(candidate)].position >= bottom {
			closer = candidate
			candidate = signs[Int(candidate)].previous
		}
		guard closer >= 0 else { return }
		// No use in looking further back than this, by the sign and its length modulo 3. (Nothing for `~`.)
		var floor = (0, 0, 0, 0, 0, 0, 0, 0, 0)
		withUnsafeMutableBytes(of: &floor) { raw in
			let floors = raw.bindMemory(to: Int.self)
			for index in 0..<9 { floors[index] = bottom }
			while closer >= 0 {
				let sign = signs[Int(closer)]
				guard sign.canClose else { closer = sign.next; continue }
				let slot = (sign.byte == Byte.star ? 0 : sign.byte == Byte.underscore ? 3 : 6) + Int(sign.length % 3)
				var opener = sign.previous, isFound = false
				while opener >= 0, signs[Int(opener)].position >= floors[slot] {
					let other = signs[Int(opener)]
					if other.canOpen, other.byte == sign.byte,
						!(sign.canOpen || other.canClose) || sign.length % 3 == 0 || (other.length + sign.length) % 3 != 0
					{
						isFound = true
						break
					}
					opener = other.previous
				}
				guard isFound else {
					floors[slot] = Int(sign.position)
					if !sign.canOpen { remove(closer) }
					closer = sign.next
					continue
				}
				closer = join(opener, closer, parent)
			}
		}
		while lastSign >= 0, signs[Int(lastSign)].position >= bottom { remove(lastSign) }
	}

	/// Makes a part from a pair of signs. Returns the sign to go on with.
	private mutating func join(_ opener: Int32, _ closer: Int32, _ parent: Int32) -> Int32 {
		var between = signs[Int(closer)].previous
		while between != opener {
			let previous = signs[Int(between)].previous
			remove(between)
			between = previous
		}
		let (first, last) = (signs[Int(opener)].part, signs[Int(closer)].part), next = signs[Int(closer)].next
		let (left, right) = (parts[Int(first)].content.count, parts[Int(last)].content.count)
		if signs[Int(closer)].byte == Byte.tilde {
			remove(closer)
			remove(opener)
			guard left == right else { return next }
			enclose(.strike, first, last, left, parent)
			return next
		}
		let used = left >= 2 && right >= 2 ? 2 : 1
		enclose(used == 2 ? .strong : .emphasis, first, last, used, parent)
		if left == used { remove(opener) }
		guard right == used else { return closer }
		remove(closer)
		return next
	}

	private mutating func enclose(_ kind: Part.Kind, _ first: Int32, _ last: Int32, _ used: Int, _ parent: Int32) {
		let count = Int32(used)
		parts[Int(first)].to -= count
		parts[Int(first)].outerTo -= count
		let (from, to) = (parts[Int(first)].to, parts[Int(last)].from)
		parts[Int(last)].from += count
		parts[Int(last)].outerFrom += count
		wrap(Part(kind: kind, outerFrom: from, outerTo: to + count, from: from + count, to: to), after: first, upTo: last)
		if parts[Int(first)].from == parts[Int(first)].to { unlink(first, in: parent) }
		if parts[Int(last)].from == parts[Int(last)].to { unlink(last, in: parent) }
	}

	// MARK: Mail addresses

	/// `name@place.net` in the letters that stand next to each other, outside of links.
	private mutating func findMailAddresses(in top: Int32) {
		// The place to go on at in each of the parts around.
		var path: [Int32] = [], index = parts[Int(top)].first
		while true {
			while index < 0 {
				guard let around = path.popLast() else { return }
				index = parts[Int(around)].following
			}
			if parts[Int(index)].kind == .text {
				index = findMailAddresses(from: index, in: path.last ?? top)
			} else if parts[Int(index)].kind != .link, parts[Int(index)].first >= 0 {
				path.append(index)
				index = parts[Int(index)].first
			} else {
				index = parts[Int(index)].following
			}
		}
	}

	/// Looks at the texts from `first` on; returns the part after them.
	private mutating func findMailAddresses(from first: Int32, in parent: Int32) -> Int32 {
		var letters: [UInt8] = [], pieces: [(part: Int32, start: Int)] = [], next = first
		while next >= 0, parts[Int(next)].kind == .text {
			pieces.append((next, letters.count))
			let part = parts[Int(next)]
			if part.value >= 0 { letters += values[Int(part.value)] } else { letters += text[part.content] }
			next = part.following
		}
		guard letters.contains(Byte.at) else { return next }
		let found = mailAddresses(letters)
		guard !found.isEmpty else { return next }

		let before = parts[Int(first)].previous
		var chain: [Int32] = [], piece = 0, at = 0
		/// The letters `at ..< end` as parts.
		func take(_ parser: inout Self, _ end: Int) -> [Int32] {
			var taken: [Int32] = []
			while at < end {
				while piece + 1 < pieces.count, pieces[piece + 1].start <= at { piece += 1 }
				let stop = min(end, piece + 1 < pieces.count ? pieces[piece + 1].start : letters.count)
				var part = parser.parts[Int(pieces[piece].part)]
				if part.value >= 0 {
					if at > pieces[piece].start || stop - at < parser.values[Int(part.value)].count { part.value = parser.value(Array(letters[at..<stop])) }
				} else {
					let isWhole = at == pieces[piece].start && stop - at == part.content.count
					part.from += Int32(at - pieces[piece].start)
					part.to = part.from + Int32(stop - at)
					if !isWhole { (part.outerFrom, part.outerTo) = (part.from, part.to) }
				}
				(part.previous, part.following) = (-1, -1)
				parser.parts.append(part)
				taken.append(Int32(parser.parts.count - 1))
				at = stop
			}
			return taken
		}
		func join(_ parser: inout Self, _ list: [Int32]) {
			for index in list.indices.dropFirst() {
				parser.parts[Int(list[index - 1])].following = list[index]
				parser.parts[Int(list[index])].previous = list[index - 1]
			}
		}
		for one in found {
			chain += take(&self, one.range.lowerBound)
			let inside = take(&self, one.range.upperBound)
			join(&self, inside)
			let address = value((one.needsScheme ? Array("mailto:".utf8) : []) + letters[one.range])
			_ = value([])
			let (from, to) = (parts[Int(inside[0])].outerFrom, parts[Int(inside[inside.count - 1])].outerTo)
			var link = Part(kind: .link, outerFrom: from, outerTo: to, from: from, to: to, value: address)
			link.first = inside[0]
			parts.append(link)
			chain.append(Int32(parts.count - 1))
		}
		chain += take(&self, letters.count)
		join(&self, chain)
		for piece in pieces { parts[Int(piece.part)].kind = .none }
		if before >= 0 { parts[Int(before)].following = chain[0] } else { parts[Int(parent)].first = chain[0] }
		parts[Int(chain[0])].previous = before
		parts[Int(chain[chain.count - 1])].following = next
		if next >= 0 { parts[Int(next)].previous = chain[chain.count - 1] }
		return next
	}

	private func mailAddresses(_ text: [UInt8]) -> [(range: Range<Int>, needsScheme: Bool)] {
		var found: [(range: Range<Int>, needsScheme: Bool)] = []
		/// Nothing before `floor` can belong to an address any more.
		var floor = 0, at = 0
		func isLetter(_ byte: UInt8) -> Bool { byte.isLetter || byte.isDigit }
		search: while true {
			while at < text.count, text[at] != Byte.at { at += 1 }
			guard at < text.count else { return found }
			var needsScheme = true, isChat = false, dots = 0
			while true {
				var start = at
				back: while start > floor {
					let byte = text[start - 1]
					switch byte {
					case _ where isLetter(byte), Byte.dot, Byte.plus, Byte.minus, Byte.underscore: break
					case Byte.colon:
						if hasScheme("mailto:", text, start, floor) {
							needsScheme = false
						} else if hasScheme("xmpp:", text, start, floor) {
							needsScheme = false
							isChat = true
						} else {
							break back
						}
					default: break back
					}
					start -= 1
				}
				if start == at {
					at += 1
					floor = at
					continue search
				}
				var end = at + 1, other = false
				while end < text.count {
					let byte = text[end]
					if isLetter(byte) { end += 1; continue }
					if byte == Byte.at { other = true; break }
					if byte == Byte.dot, end < text.count - 1, isLetter(text[end + 1]) {
						dots += 1
					} else if !(byte == Byte.slash && isChat), byte != Byte.minus, byte != Byte.underscore {
						break
					}
					end += 1
				}
				if other {
					floor = at + 1
					at = end
					continue
				}
				guard end - at >= 2, dots > 0, text[end - 1].isLetter || text[end - 1] == Byte.dot else {
					at = end
					floor = end
					continue search
				}
				end = shortened(text, at, end)
				guard end > at else {
					at += 1
					floor = at
					continue search
				}
				found.append((start..<end, needsScheme))
				at = end
				floor = end
				continue search
			}
		}
	}

	/// Whether the colon before `end` is that of `scheme`, which is no part of a longer word.
	private func hasScheme(_ scheme: StaticString, _ text: [UInt8], _ end: Int, _ floor: Int) -> Bool {
		let start = end - scheme.utf8CodeUnitCount
		guard start >= floor else { return false }
		let isSame = scheme.withUTF8Buffer { wanted in
			for index in 0..<wanted.count where text[start + index] != wanted[index] { return false }
			return true
		}
		return isSame && (start == floor || !(text[start - 1].isLetter || text[start - 1].isDigit))
	}
}
