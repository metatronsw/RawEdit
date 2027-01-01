#if canImport(RawEditHighlight)
import RawEditHighlight
#endif

/// Something that holds others and draws something beside them: a quote, an item of a list, a footnote.
public struct PageContainer: Sendable {
	public enum Kind: UInt8, Sendable { case quote, item, note }
	public let kind: Kind
	/// Index in `PageContent.containers`; -1: none.
	public let parent: Int32
	/// Index of the block.
	public let block: Int32
	/// The number of an item or a note; -1 for an item without one.
	public let number: Int32
	/// How many lists it is in.
	public let depth: Int32
	/// Where what is in it begins and ends: from the edges of the page, in sizes of its letters.
	public let left: Float
	public let right: Float
}

/// A piece of the page that is laid out by itself. The page is a row of these, from top to bottom, so that
/// only the ones in view need more than this.
public struct PageItem: Sendable {
	public enum Kind: UInt8, Sendable {
		case text, heading, rule
		/// Up to `PageContent.linesOfCode` lines of a block of code.
		case code
		case row
	}
	public let kind: Kind
	/// Index of the block.
	public let block: Int32
	/// Of code: its first line, an index in `MarkdownDocument.lines`, and how many there are. Of a row: its number in
	/// the table, the head being 0.
	public let from: Int32
	public let count: Int32
	/// The innermost one it is in; -1: none.
	public let container: Int32
	/// How many containers begin with it: their signs stand beside it.
	public let opened: Int32
	/// Nothing of its block comes before it, or after it.
	public let isFirst: Bool
	public internal(set) var isLast: Bool
	/// The room above it, in sizes of the letters.
	public let gap: Float
	/// Its lines in the text, from 1; `endLine` is the first one after it.
	public let line: Int32
	public internal(set) var endLine: Int32
}

/// A Markdown text as a row of `PageItem`s. Made in one go, in a time that only grows with its length, and best on
/// another thread; what is in the items is only looked at when they come into view.
public struct PageContent: Sendable {
	public struct Heading: Equatable, Sendable {
		public let level: Int
		public let title: [Unicode.Scalar]
		/// In the text, from 1.
		public let line: Int
		public let item: Int
	}

	public let document: MarkdownDocument
	public private(set) var items: [PageItem] = []
	public private(set) var containers: [PageContainer] = []
	public private(set) var headings: [Heading] = []
	/// The number of a footnote by its block, and the item it begins with.
	private(set) var notes: [Int: (number: Int, item: Int)] = [:]
	/// The item with the first reference to a note, by the block of the note.
	private(set) var references: [Int: Int] = [:]

	public static let linesOfCode = 64
	/// So many headings are listed.
	public static let mostHeadings = 100_000

	public init(_ bytes: [UInt8]) {
		document = MarkdownDocument(bytes)
		var maker = Maker(document)
		maker.run()
		items = maker.items
		containers = maker.containers
		notes = maker.notes
		headings = maker.headings
		references = maker.references
	}

	/// The item that this line of the text (from 1) is in, or the one before it.
	public func item(atLine line: Int) -> Int {
		var low = 0, high = lastInOrder
		while low < high {
			let middle = (low + high + 1) / 2
			if Int(items[middle].line) <= line { low = middle } else { high = middle - 1 }
		}
		return max(low, 0)
	}

	/// Footnotes stand at the end, wherever they are in the text.
	private var lastInOrder: Int {
		guard !notes.isEmpty else { return items.count - 1 }
		var first = items.count
		for note in notes.values { first = min(first, note.item) }
		// (Before them is a line.)
		return first - 2
	}

	/// The item where a link within the page (`#name`) leads.
	public func item(named name: [Unicode.Scalar], lowercased: (Unicode.Scalar) -> Unicode.Scalar) -> Int? {
		guard !name.isEmpty else { return items.isEmpty ? nil : 0 }
		let wanted = name.map(lowercased)
		var seen = 0, number = 0
		// (`name-1` is the second of that name.)
		var plain = wanted
		if let dash = wanted.lastIndex(of: "-"), dash + 1 < wanted.count {
			var value = 0
			var isNumber = true
			for digit in wanted[(dash + 1)...] {
				guard ("0"..."9").contains(digit), value < 10_000 else { isNumber = false; break }
				value = value * 10 + Int(digit.value - 48)
			}
			if isNumber { number = value; plain = Array(wanted[..<dash]) }
		}
		for heading in headings {
			let slug = Self.slug(heading.title, lowercased)
			if slug == wanted { return heading.item }
			if number > 0, slug == plain {
				if seen == number { return heading.item }
				seen += 1
			}
		}
		return nil
	}

	/// The name of a heading, as GitHub makes it.
	static func slug(_ title: [Unicode.Scalar], _ lowercased: (Unicode.Scalar) -> Unicode.Scalar) -> [Unicode.Scalar] {
		var slug: [Unicode.Scalar] = []
		for scalar in title {
			switch scalar.value {
			case 0x20: slug.append("-")
			case 0x30...0x39, 0x5F, 0x2D, 0x61...0x7A: slug.append(scalar)
			case 0x41...0x5A: slug.append(Unicode.Scalar(UInt8(scalar.value) | 0x20))
			case 0..<0xAA, 0xAB..<0xB5, 0xB6..<0xBA, 0xBB..<0xC0, 0xD7, 0xF7, 0x2000...0x2BFF, 0x3000...0x3004, 0x3007...0x3020,
				0xFE00...0xFE0F, 0xFF00...0xFF0F, 0x1F000...0x1FBFF:
				break
			default: slug.append(lowercased(scalar))
			}
		}
		return slug
	}
}

/// Goes through the blocks once.
private struct Maker {
	private typealias Block = MarkdownBlock

	let document: MarkdownDocument
	var items: [PageItem] = []
	var containers: [PageContainer] = []
	var notes: [Int: (number: Int, item: Int)] = [:]
	var references: [Int: Int] = [:]
	var headings: [PageContent.Heading] = []

	/// The innermost open container, and how many have no item yet.
	private var container: Int32 = -1
	private var opened: Int32 = 0
	private var depth: Int32 = 0
	/// The room asked for since the last item: the largest counts.
	private var gap: Float = 0
	/// The number that the next item of each open list gets; -1: none.
	private var numbers: [Int32] = []
	private var row: Int32 = 0
	private var budget: Int

	/// Sizes of letters (of 14 points): 16, 24 and 3.5 points.
	private static let block: Float = 16.0 / 14, large: Float = 24.0 / 14, small: Float = 0.25

	init(_ document: MarkdownDocument) {
		self.document = document
		budget = document.nameBudget
	}

	mutating func run() {
		let order = noteOrder()
		walk(0)
		if !order.isEmpty {
			add(.rule, 0, gap: Self.block, line: endLine, end: endLine)
			gap = Self.block
			for (number, note) in order.enumerated() {
				notes[note] = (number + 1, items.count)
				open(.note, note, number: Int32(number + 1), left: 2, right: 0)
				walk(note)
				close(note)
			}
		}
	}

	private var endLine: Int32 { items.last?.endLine ?? 1 }

	/// The footnotes that are referred to, in that order.
	private mutating func noteOrder() -> [Int] {
		guard document.blocks.contains(where: { $0.kind == .footnote }) else { return [] }
		var order: [Int] = [], seen: Set<Int> = []
		for index in document.blocks.indices where document.blocks[index].kind.hasInlines {
			let found = document.inlines(of: index, budget: &budget)
			// (Only the ones that can be reached: a part may be left over.)
			var path: [Int] = []
			var part = found.first
			while let one = part {
				if let note = found.note(of: found.parts[one]) {
					if seen.insert(note).inserted {
						order.append(note)
						referring[index, default: []].append(note)
					}
				}
				if let child = found.parts[one].firstChild { path.append(one); part = child; continue }
				var at = one
				while found.parts[at].next == nil, let up = path.popLast() { at = up }
				part = found.parts[at].next
			}
		}
		return order
	}
	/// The notes whose first reference is in a block.
	private var referring: [Int: [Int]] = [:]
	private mutating func noteReferences(in block: Int) {
		for note in referring[block] ?? [] { references[note] = items.count - 1 }
	}

	private mutating func walk(_ top: Int) {
		func live(_ index: Int?) -> Int? {
			var index = index
			while let one = index, document.blocks[one].kind == .footnote { index = document.blocks[one].next }
			return index
		}
		var index = top
		while true {
			enter(index, isTop: index == top)
			let kind = document.blocks[index].kind
			// (The cells are the row's own matter.)
			if kind != .row, document.blocks[index].hasChildren, let child = live(index + 1) { index = child; continue }
			leave(index, isTop: index == top)
			while true {
				if index == top { return }
				if let next = live(document.blocks[index].next) { index = next; break }
				guard let parent = document.blocks[index].parent else { return }
				index = parent
				leave(index, isTop: index == top)
			}
		}
	}

	private mutating func open(_ kind: PageContainer.Kind, _ block: Int, number: Int32 = -1, left: Float, right: Float) {
		let parent = container < 0 ? nil : containers[Int(container)]
		containers.append(PageContainer(
			kind: kind, parent: container, block: Int32(block), number: number, depth: depth, left: (parent?.left ?? 0) + left,
			right: (parent?.right ?? 0) + right))
		container = Int32(containers.count - 1)
		opened += 1
	}

	private mutating func close(_ block: Int) {
		// An item with nothing in it has its sign all the same.
		if opened > 0, containers[Int(container)].kind != .quote { addText(block, .text) }
		if opened > 0 { opened -= 1 }
		container = containers[Int(container)].parent
	}

	private func isTight(_ block: Block) -> Bool {
		guard let parent = block.parent, let list = document.blocks[parent].parent else { return false }
		return document.blocks[list].kind == .list && document.blocks[list].flags.contains(.tight)
	}

	private mutating func enter(_ index: Int, isTop: Bool) {
		let block = document.blocks[index]
		switch block.kind {
		case .document, .footnote, .cell, .html: break
		case .quote: open(.quote, index, left: 1.25, right: 1)
		case .list:
			numbers.append(block.isNumbered ? Int32(clamping: block.firstNumber) : -1)
			depth += 1
		case .item:
			let number = numbers[numbers.count - 1]
			if number >= 0 { numbers[numbers.count - 1] = number &+ 1 }
			// (Between items; the first one of a list has `index` right after the list's.)
			if let parent = block.parent, parent + 1 != index { gap = max(gap, Self.small) }
			open(.item, index, number: number, left: 2, right: 0)
		case .paragraph:
			guard block.lines.count > 0 else { return }
			addText(index, .text)
			if !isTight(block) { gap = Self.block }
		case .heading:
			gap = max(gap, Self.large)
			if headings.count < PageContent.mostHeadings {
				headings.append(PageContent.Heading(level: block.level, title: title(index), line: Int(block.startLine), item: items.count))
			}
			addText(index, .heading)
			gap = Self.block
		case .rule:
			gap = max(gap, Self.large)
			add(.rule, index, gap: gap, line: block.startLine, end: block.startLine + 1)
			gap = Self.large
		case .code: addCode(index, block)
		case .table:
			row = 0
		case .row:
			let isFirst = row == 0
			items.append(PageItem(
				kind: .row, block: Int32(index), from: row, count: 1, container: container, opened: opened, isFirst: isFirst,
				isLast: block.next == nil, gap: isFirst ? items.isEmpty ? 0 : gap : 0, line: block.startLine, endLine: block.endLine + 1))
			row += 1
			opened = 0
			gap = 0
		}
		if block.kind.hasInlines, !referring.isEmpty { noteReferences(in: index) }
		if block.kind == .row, !referring.isEmpty {
			var cell = block.hasChildren ? index + 1 : nil
			while let one = cell {
				noteReferences(in: one)
				cell = document.blocks[one].next
			}
		}
	}

	private mutating func leave(_ index: Int, isTop: Bool) {
		let block = document.blocks[index]
		switch block.kind {
		case .quote:
			close(index)
			gap = max(gap, Self.block)
		case .item: close(index)
		case .list:
			numbers.removeLast()
			depth -= 1
			// Not within another item.
			if let parent = block.parent, document.blocks[parent].kind != .item { gap = max(gap, Self.block) }
		case .table: gap = max(gap, Self.block)
		default: break
		}
	}

	private mutating func add(_ kind: PageItem.Kind, _ block: Int, gap: Float, line: Int32, end: Int32) {
		items.append(PageItem(
			kind: kind, block: Int32(block), from: 0, count: 0, container: container, opened: opened, isFirst: true, isLast: true,
			gap: items.isEmpty ? 0 : gap, line: line, endLine: max(end, line + 1)))
		opened = 0
	}

	private mutating func addText(_ index: Int, _ kind: PageItem.Kind) {
		let block = document.blocks[index]
		add(kind, index, gap: gap, line: block.startLine, end: block.endLine + 1)
		gap = 0
	}

	private mutating func addCode(_ index: Int, _ block: Block) {
		gap = max(gap, 0)
		var lines = block.lines
		var line = block.startLine
		if block.flags.contains(.fenced), !lines.isEmpty {
			lines.removeFirst()
			line += 1
		}
		var from = lines.lowerBound
		let size = PageContent.linesOfCode
		repeat {
			let to = min(from + size, lines.upperBound)
			let isFirst = from == lines.lowerBound, isLast = to == lines.upperBound
			let begin = line + Int32(from - lines.lowerBound)
			items.append(PageItem(
				kind: .code, block: Int32(index), from: Int32(from), count: Int32(to - from), container: container, opened: opened,
				isFirst: isFirst, isLast: isLast, gap: isFirst && !items.isEmpty ? gap : 0, line: isFirst ? block.startLine : begin,
				endLine: isLast ? max(block.endLine + 1, begin + 1) : begin + Int32(size)))
			opened = 0
			from = to
		} while from < lines.upperBound
		gap = Self.block
	}

	/// The letters of a heading.
	private mutating func title(_ index: Int) -> [Unicode.Scalar] {
		let found = document.inlines(of: index, budget: &budget)
		var title: [Unicode.Scalar] = []
		var path: [Int] = []
		var part = found.first
		while let one = part {
			let this = found.parts[one]
			switch this.kind {
			case .text:
				if let letters = found.literal(of: this) { decode(letters[...], to: &title) } else { decode(found.text[this.content], to: &title) }
			case .code: decode(found.code(of: this)[...], to: &title)
			case .softBreak, .lineBreak: title.append(" ")
			default: break
			}
			if let child = this.firstChild { path.append(one); part = child; continue }
			var at = one
			while found.parts[at].next == nil, let up = path.popLast() { at = up }
			part = found.parts[at].next
		}
		while title.last == " " { title.removeLast() }
		return title
	}
}

/// UTF-8 to characters; U+FFFD for what is none.
func decode(_ bytes: ArraySlice<UInt8>, to out: inout [Unicode.Scalar]) {
	var index = bytes.startIndex
	let end = bytes.endIndex
	while index < end {
		let first = bytes[index]
		if first < 0x80 {
			out.append(first == 0 ? "\u{FFFD}" : Unicode.Scalar(first))
			index += 1
			continue
		}
		let length = first < 0xC2 || first > 0xF4 ? 0 : first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4
		var value = UInt32(first) & (length == 2 ? 0x1F : length == 3 ? 0x0F : 0x07)
		var taken = 1
		while taken < length, index + taken < end, bytes[index + taken] & 0xC0 == 0x80 {
			value = value << 6 | UInt32(bytes[index + taken] & 0x3F)
			taken += 1
		}
		if length > 0, taken == length, value >= (length == 2 ? 0x80 : length == 3 ? 0x800 : 0x10000), let scalar = Unicode.Scalar(value) {
			out.append(scalar)
		} else {
			out.append("\u{FFFD}")
		}
		index += taken
	}
}
