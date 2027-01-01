#if canImport(RawEditHighlight)
import RawEditHighlight
import RawEditEditor
#endif

/// The measures of a page. All of them go by the size of its letters.
public struct PageStyle: Equatable, Sendable {
	/// Of the letters of a paragraph, in points.
	public var size = 14.0
	/// In heights of the letters.
	public var lineHeight = 1.5
	/// Of code, compared to the text around it.
	public var codeSize = 0.85
	/// Of the headings, from level 1.
	public var headingSizes = [2, 1.5, 1.25, 1, 0.875, 0.85]
	public var noteSize = 12.0 / 14
	/// Around the page, in points at a size of 14.
	public var top = 18.0
	public var bottom = 48.0
	public var side = 24.0
	/// A longer block of code has no colours.
	public var colouredCode = 256 << 10
	/// Of a longer paragraph only so much is shown, in bytes.
	public var longestText = 512 << 10

	public init(size: Double = 14) { self.size = size }
	/// Of what is given for a size of 14.
	public var scale: Double { size / 14 }
}

/// What stands beside the first line of an item.
public struct PageSign: Sendable {
	public enum Kind: Sendable, Equatable {
		/// `depth`: 1 for a list that is in no other.
		case bullet(depth: Int)
		case number([Unicode.Scalar])
		case box(isChecked: Bool)
	}
	public let kind: Kind
	/// Where the text beside it begins, and the line it stands on: in the box.
	public let right: Double
	public let baseline: Double
	public let size: Double
}

/// An item laid out: everything about how it looks but the colours. Places are in points from its top left
/// corner, the left edge being the page's.
public final class PageBox {
	public let item: Int
	public let kind: PageItem.Kind
	/// Without the room above it.
	public internal(set) var height = 0.0
	public internal(set) var texts: [PageText] = []
	/// Where the content begins, and how much room it has.
	public internal(set) var left = 0.0
	public internal(set) var room = 0.0
	/// How wide the content is: more than `room` for code and tables that have to be moved sideways.
	public internal(set) var width = 0.0
	/// Of a quote around it: where the bars are, and whether the one of before goes on.
	public internal(set) var bars: [(x: Double, width: Double, goesOn: Bool)] = []
	public internal(set) var signs: [PageSign] = []
	/// 1 to 6 for a heading.
	public internal(set) var level = 0
	/// In a quote or a note.
	public internal(set) var isQuiet = false
	/// Of code: whether its paper begins and ends here. Of a row: whether it is the first and the last.
	public internal(set) var isFirst = true
	public internal(set) var isLast = true
	/// A row of the table that has the darker paper, and where its cells begin and end (one more than there are cells).
	public internal(set) var isStriped = false
	public internal(set) var edges: [Double] = []

	init(item: Int, kind: PageItem.Kind) {
		self.item = item
		self.kind = kind
	}

	/// How many places there are for the characters in it: those of all its texts, with one between two of them.
	public var length: Int { texts.last.map { $0.start + $0.scalars.count } ?? 0 }

	public var movesSideways: Bool { width > room + 0.5 && (kind == .code || kind == .row) }

	/// The place nearest to a point, and the character that is there. `aside`: how far the content is moved to the left.
	public func offset(x: Double, y: Double, aside: Double = 0) -> (offset: Int, isOn: Int?) {
		guard !texts.isEmpty else { return (0, nil) }
		var best = texts[0]
		let x = movesSideways ? x + aside : x
		if texts.count > 1 {
			for text in texts where text.left <= x + 7 { best = text }
		}
		let found = best.offset(x: x - best.left, y: y - best.top)
		return (best.start + found.offset, found.isOn.map { $0 + best.start })
	}

	public func rects(_ range: Range<Int>, aside: Double = 0) -> [PageRect] {
		var rects: [PageRect] = []
		let moved = movesSideways ? aside : 0
		for text in texts {
			let from = max(range.lowerBound - text.start, 0), to = min(range.upperBound - text.start, text.scalars.count)
			guard from < to else { continue }
			for rect in text.rects(from..<to) {
				rects.append(PageRect(x: rect.x + text.left - moved, y: rect.y + text.top, width: rect.width, height: rect.height))
			}
		}
		return rects
	}

	/// The address of the link that a character is in, and which characters are in it.
	public func link(at offset: Int) -> (address: [UInt8], range: Range<Int>)? {
		guard let text = text(at: offset), let run = text.run(at: offset - text.start), run.link >= 0 else { return nil }
		var from = run.range.lowerBound, to = run.range.upperBound
		for one in text.runs where one.link == run.link {
			from = min(from, one.range.lowerBound)
			to = max(to, one.range.upperBound)
		}
		return (text.links[Int(run.link)], from + text.start..<to + text.start)
	}

	func text(at offset: Int) -> PageText? {
		var found: PageText?
		for text in texts where text.start <= offset { found = text }
		return found.flatMap { offset < $0.start + $0.scalars.count ? $0 : nil }
	}

	/// The word at a place, for a double click.
	public func word(at offset: Int) -> Range<Int> {
		guard let text = texts.last(where: { $0.start <= offset }) else { return 0..<0 }
		let count = text.scalars.count
		guard count > 0 else { return offset..<offset }
		func kind(_ index: Int) -> Int {
			let scalar = text.scalars[index]
			if scalar == " " || scalar == "\n" || scalar == "\t" { return 0 }
			switch scalar.value {
			case 0x30...0x39, 0x41...0x5A, 0x5F, 0x61...0x7A: return 2
			case 0..<0xAA, 0x2000...0x206F, 0x3000...0x303F: return 1
			default: return 2
			}
		}
		let at = min(max(offset - text.start, 0), count - 1)
		let wanted = kind(at)
		var from = at, to = at + 1
		if wanted != 1 {
			while from > 0, kind(from - 1) == wanted { from -= 1 }
			while to < count, kind(to) == wanted { to += 1 }
		}
		return from + text.start..<to + text.start
	}

	/// The characters in a range, with a tab between two cells.
	public func characters(_ range: Range<Int>) -> [Unicode.Scalar] {
		var out: [Unicode.Scalar] = []
		for text in texts {
			let from = max(range.lowerBound - text.start, 0), to = min(range.upperBound - text.start, text.scalars.count)
			if text.start > range.lowerBound, text.start <= range.upperBound, text.start > 0 { out.append("\t") }
			if from < to { out += text.scalars[from..<to] }
		}
		return out
	}
}

/// Where the view is on the page: so many points below the top of an item (with the room above it).
public struct PagePosition: Equatable, Sendable {
	public var item: Int
	public var offset: Double
	public init(item: Int = 0, offset: Double = 0) {
		self.item = item
		self.offset = offset
	}
}

/// The page of a content at some width. Lays out the items that are asked for and keeps the last ones; the heights
/// of the others are guesses, from how long they are. So a place on the page is held as a `PagePosition`, which
/// stays what it is when a guess turns out to be wrong.
public final class PageLayout {
	public let content: PageContent
	public let style: PageStyle
	public let width: Double
	private let fonts: PageFonts
	/// The size of a picture in points, by its address; nil while (or as) there is none: then its words are shown.
	private let imageSize: (_ address: [UInt8]) -> (width: Double, height: Double)?

	private var boxes: [Int: PageBox] = [:]
	/// How many are kept.
	private let keeps = 600
	/// The heights with the rooms above, as sums over stretches (a Fenwick tree), and each by itself.
	private var sums: [Double]
	private var heights: [Float]
	/// For each table and block of code that was in view.
	private var tables: [Int32: [Double]] = [:]
	private var codes: [Int32: Code] = [:]
	private struct Code { var width: Double; var tokens: [CodeToken]; var starts: [Int] }

	public init(
		_ content: PageContent, style: PageStyle, width: Double, fonts: PageFonts,
		imageSize: @escaping (_ address: [UInt8]) -> (width: Double, height: Double)? = { _ in nil }
	) {
		self.content = content
		self.style = style
		self.width = max(width, 40)
		self.fonts = fonts
		self.imageSize = imageSize
		let count = content.items.count
		heights = [Float](repeating: 0, count: count)
		sums = [Double](repeating: 0, count: count + 1)
		for index in 0..<count {
			let height = guess(index)
			heights[index] = Float(height)
			sums[index + 1] += Double(heights[index])
			let next = (index + 1) + ((index + 1) & -(index + 1))
			if next <= count { sums[next] += sums[index + 1] }
		}
	}

	// MARK: Heights

	/// From the top of the page.
	public func top(of item: Int) -> Double {
		var index = min(max(item, 0), heights.count), sum = 0.0
		while index > 0 {
			sum += sums[index]
			index -= index & -index
		}
		return sum
	}

	public var height: Double { top(of: heights.count) + style.bottom * style.scale }

	private func set(_ height: Double, of item: Int) {
		let new = Float(height)
		let change = Double(new) - Double(heights[item])
		guard change != 0 else { return }
		heights[item] = new
		var index = item + 1
		while index <= heights.count {
			sums[index] += change
			index += index & -index
		}
	}

	/// The height of an item with the room above it, as it is.
	private func exactHeight(_ item: Int) -> Double {
		_ = box(item)
		return Double(heights[item])
	}

	/// The room above an item.
	public func gap(_ item: Int) -> Double {
		item == 0 ? style.top * style.scale : Double(content.items[item].gap) * style.size
	}

	private func size(_ item: PageItem) -> Double {
		var container = item.container
		while container >= 0 {
			let one = content.containers[Int(container)]
			if one.kind == .note { return style.size * style.noteSize }
			container = one.parent
		}
		return style.size
	}

	private func guess(_ index: Int) -> Double {
		let item = content.items[index]
		let line = style.size * style.lineHeight
		switch item.kind {
		case .rule: return gap(index) + 0.25 * style.size
		case .row: return gap(index) + line + 13 * style.scale
		case .code:
			let padding = (item.isFirst ? 16.0 : 0) + (item.isLast ? 16 : 0)
			return gap(index) + padding * style.scale + Double(item.count) * codeLine
		case .text, .heading:
			let block = content.document.blocks[Int(item.block)]
			guard block.kind.hasInlines, !block.lines.isEmpty else { return gap(index) + line }
			let from = content.document.lines[block.lines.lowerBound].range.lowerBound
			let to = content.document.lines[block.lines.upperBound - 1].range.upperBound
			let size = item.kind == .heading ? style.size * headingSize(block.level) : style.size
			let lines = (Double(to - from) * size * 0.5 / max(room(item).width, 40)).rounded(.up)
			return gap(index) + max(lines, 1) * size * (item.kind == .heading ? 1.25 : style.lineHeight)
		}
	}

	private func headingSize(_ level: Int) -> Double { style.headingSizes[min(max(level, 1), style.headingSizes.count) - 1] }
	private var codeLine: Double { toWhole(style.size * style.codeSize * 1.45 * 64) / 64 }

	/// Where an item begins, and how wide it may be.
	private func room(_ item: PageItem) -> (left: Double, width: Double) {
		let container = item.container < 0 ? nil : content.containers[Int(item.container)]
		let side = style.side * style.scale
		let left = side + Double(container?.left ?? 0) * style.size
		return (left, max(width - side - Double(container?.right ?? 0) * style.size - left, 3 * style.size))
	}

	// MARK: Moving

	/// The position moved by some points, as far as the page goes; `view`: the height of the view.
	public func moved(_ position: PagePosition, by points: Double, view: Double) -> PagePosition {
		guard !content.items.isEmpty else { return PagePosition() }
		var item = min(max(position.item, 0), content.items.count - 1)
		var offset = position.offset
		// Far away it goes by the guesses, as laying out everything on the way would take long.
		if abs(points) > 8 * max(view, 200) {
			return settled(self.position(at: top(of: item) + offset + points), view: view)
		}
		offset += points
		while offset < 0, item > 0 {
			item -= 1
			offset += exactHeight(item)
		}
		while item < content.items.count - 1 {
			let height = exactHeight(item)
			if offset < height { break }
			offset -= height
			item += 1
		}
		return settled(PagePosition(item: item, offset: max(offset, 0)), view: view)
	}

	/// The same position, or the last one where the page still fills the view.
	public func settled(_ position: PagePosition, view: Double) -> PagePosition {
		guard !content.items.isEmpty else { return PagePosition() }
		let last = content.items.count - 1
		var item = min(max(position.item, 0), last)
		var offset = max(position.offset, 0)
		var below = -offset
		var index = item
		while index <= last, below < view { below += exactHeight(index); index += 1 }
		if index > last { below += style.bottom * style.scale }
		guard index > last, below < view else { return PagePosition(item: item, offset: offset) }
		// Up by what is missing.
		offset -= view - below
		while offset < 0, item > 0 {
			item -= 1
			offset += exactHeight(item)
		}
		return PagePosition(item: item, offset: max(offset, 0))
	}

	/// By what is known of the heights.
	public func position(at y: Double) -> PagePosition {
		var index = 0, rest = max(y, 0), step = 1
		while step * 2 <= heights.count { step *= 2 }
		while step > 0 {
			if index + step <= heights.count, sums[index + step] <= rest {
				index += step
				rest -= sums[index]
			}
			step /= 2
		}
		guard index < heights.count else { return PagePosition(item: max(heights.count - 1, 0), offset: 1e9) }
		return PagePosition(item: index, offset: rest)
	}

	public func y(of position: PagePosition) -> Double { top(of: position.item) + position.offset }

	/// The items in a view, and where the top of each is in it (below the room above it).
	public func visible(from position: PagePosition, view: Double) -> [(box: PageBox, y: Double)] {
		var found: [(box: PageBox, y: Double)] = []
		guard !content.items.isEmpty else { return found }
		var index = min(max(position.item, 0), content.items.count - 1)
		var y = -position.offset
		while index < content.items.count, y < view {
			let box = box(index)
			found.append((box, y + gap(index)))
			y += Double(heights[index])
			index += 1
		}
		return found
	}

	/// Where a line of the text (from 1, with a part of it) is on the page.
	public func position(ofLine line: Double) -> PagePosition {
		guard !content.items.isEmpty, line > 1 else { return PagePosition() }
		let index = content.item(atLine: Int(line))
		let item = content.items[index]
		let height = exactHeight(index) - gap(index)
		let next = index + 1 < content.items.count ? Double(content.items[index + 1].line) : Double(item.endLine)
		let end = min(Double(item.endLine), max(next, Double(item.line) + 1))
		let part = min(max((line - Double(item.line)) / max(end - Double(item.line), 1), 0), 1)
		// Between two items the room is passed evenly.
		var rest = 0.0
		if part == 1, next > end, index + 1 < content.items.count {
			rest = min(max((line - end) / (next - end), 0), 1) * gap(index + 1)
		}
		return PagePosition(item: index, offset: gap(index) + part * height + rest)
	}

	/// The line of the text (from 1) that a place on the page comes from.
	public func line(of position: PagePosition) -> Double {
		guard content.items.indices.contains(position.item) else { return 1 }
		let item = content.items[position.item]
		let height = max(exactHeight(position.item) - gap(position.item), 1)
		let part = min(max((position.offset - gap(position.item)) / height, 0), 1)
		return Double(item.line) + part * Double(item.endLine - item.line)
	}

	// MARK: Boxes

	/// The size of a picture is known now: what it is in is laid out anew when it is next asked for. False: it is
	/// in nothing that was laid out.
	public func pictureChanged(_ address: [UInt8]) -> Bool {
		let found = boxes.values.filter { box in box.texts.contains { $0.images.contains { $0.address == address } } }
		for box in found {
			boxes[box.item] = nil
			guard box.kind == .row, let table = block(movedWith: box.item) else { continue }
			// The columns of the whole table may change.
			tables[table] = nil
			for other in boxes.values where other.kind == .row && block(movedWith: other.item) == table { boxes[other.item] = nil }
		}
		return !found.isEmpty
	}

	/// The boxes that are laid out at the moment.
	public var kept: [PageBox] { Array(boxes.values) }

	/// What moves sideways as one: a table or a block of code, by its block.
	public func block(movedWith item: Int) -> Int32? {
		let item = content.items[item]
		switch item.kind {
		case .code: return item.block
		case .row: return content.document.blocks[Int(item.block)].parent.map { Int32($0) }
		default: return nil
		}
	}

	public func box(_ index: Int) -> PageBox {
		if let box = boxes[index] { return box }
		if boxes.count >= keeps {
			boxes = boxes.filter { abs($0.key - index) < keeps / 4 }
		}
		let box = make(index)
		boxes[index] = box
		set(box.height + gap(index), of: index)
		return box
	}

	private func make(_ index: Int) -> PageBox {
		let item = content.items[index]
		let box = PageBox(item: index, kind: item.kind)
		let room = room(item)
		box.left = room.left
		box.room = room.width
		box.width = room.width
		box.isFirst = item.isFirst
		box.isLast = item.isLast
		let block = content.document.blocks[Int(item.block)]
		let size = size(item)
		var isNote = false
		var container = item.container
		while container >= 0 {
			let one = content.containers[Int(container)]
			if one.kind != .item { box.isQuiet = true }
			if one.kind == .note { isNote = true }
			container = one.parent
		}
		switch item.kind {
		case .rule: box.height = Int(item.block) == 0 ? 1 : 0.25 * style.size
		case .text:
			let text = PageText()
			fill(text, Int(item.block), face: [], size: size, room: room.width)
			if isNote, item.isLast, isLastOfNote(index) { addWayBack(text, item, size) }
			text.breakLines(room.width, PageText.Measures(fonts: fonts, size: size, lineHeight: style.lineHeight))
			text.left = room.left
			box.texts = [text]
			box.height = text.height
		case .heading:
			let text = PageText()
			let size = size * headingSize(block.level)
			box.level = block.level
			fill(text, Int(item.block), face: .bold, size: size, room: room.width)
			text.breakLines(room.width, PageText.Measures(fonts: fonts, size: size, lineHeight: 1.25))
			text.left = room.left
			box.texts = [text]
			// A line under the large ones.
			box.height = text.height + (block.level < 3 ? 0.3 * size + 1 : 0)
		case .code: makeCode(box, item)
		case .row: makeRow(box, item, size: size)
		}
		addSurroundings(box, item, index, size: size)
		return box
	}

	/// The signs of the items that begin here, and the bars of the quotes around it.
	private func addSurroundings(_ box: PageBox, _ item: PageItem, _ index: Int, size: Double) {
		var container = item.container
		var opened = item.opened
		let first = box.texts.first
		let baseline = first.map { $0.top + ($0.lines.first?.baseline ?? 0) } ?? style.size
		while container >= 0 {
			let one = content.containers[Int(container)]
			let left = style.side * style.scale + Double(one.left) * style.size
			switch one.kind {
			case .quote:
				box.bars.append((left - 1.25 * style.size, 0.25 * style.size, opened <= 0))
			case .item where opened > 0:
				let block = content.document.blocks[Int(one.block)]
				let kind: PageSign.Kind
				if block.flags.contains(.task) {
					kind = .box(isChecked: block.flags.contains(.checked))
				} else if one.number >= 0 {
					kind = .number(digits(Int(one.number)) + ["."])
				} else {
					kind = .bullet(depth: Int(one.depth))
				}
				box.signs.append(PageSign(kind: kind, right: left, baseline: baseline, size: size))
			case .note where opened > 0:
				box.signs.append(PageSign(kind: .number(digits(Int(one.number)) + ["."]), right: left, baseline: baseline, size: size))
			default: break
			}
			opened -= 1
			container = one.parent
		}
	}

	private func digits(_ number: Int) -> [Unicode.Scalar] {
		var digits: [Unicode.Scalar] = [], rest = max(number, 0)
		repeat {
			digits.append(Unicode.Scalar(UInt8(48 + rest % 10)))
			rest /= 10
		} while rest > 0
		return digits.reversed()
	}

	// MARK: Text

	/// The text of a block with everything in it. Lines are not broken yet.
	private func fill(_ text: PageText, _ index: Int, face: PageFace, size: Double, room: Double) {
		let block = content.document.blocks[index]
		guard block.kind.hasInlines, !block.lines.isEmpty else { return }
		var budget = content.document.nameBudget
		let found = content.document.inlines(of: index, budget: &budget)
		var state = PageRun(from: 0, face: face, size: size)
		var before: [PageRun] = []
		var path: [Int] = []
		var picture: Int?
		var part = found.first

		func add(_ bytes: ArraySlice<UInt8>) {
			let from = text.scalars.count
			decode(bytes, to: &text.scalars)
			// Line ends are parts of their own.
			for at in from..<text.scalars.count where text.scalars[at] == "\n" || text.scalars[at] == "\r" { text.scalars[at] = " " }
			close(from)
		}
		func close(_ from: Int, _ change: (inout PageRun) -> Void = { _ in }) {
			guard text.scalars.count > from else { return }
			var run = state
			change(&run)
			run.range = from..<text.scalars.count
			text.runs.append(run)
		}

		while let one = part {
			let this = found.parts[one]
			var goesIn = this.firstChild != nil
			before.append(state)
			switch this.kind {
			case .text: if let letters = found.literal(of: this) { add(letters[...]) } else { add(found.text[this.content]) }
			case .softBreak: add([32])
			case .lineBreak:
				if picture != nil { add([32]); break }
				text.scalars.append("\n")
				close(text.scalars.count - 1)
			case .code:
				if picture != nil { add(found.code(of: this)[...]); break }
				let from = text.scalars.count
				decode(found.code(of: this)[...], to: &text.scalars)
				let style = style
				close(from) {
					$0.face.insert(.mono)
					$0.face.remove(.bold)
					$0.size *= style.codeSize
					$0.flags.formUnion([.code, .opens, .closes])
				}
			case .emphasis: state.face.insert(.italic)
			case .strong: state.face.insert(.bold)
			case .strike: state.flags.insert(.strike)
			case .link:
				let address = found.address(of: this)
				if Self.isSafe(address) {
					text.links.append(address)
					state.link = Int32(text.links.count - 1)
				}
			case .image:
				guard picture == nil else { break }
				let address = found.address(of: this)
				if let size = imageSize(address), size.width > 0, size.height > 0 {
					let wanted = size.width * style.scale
					text.images.append(PageImage(address: address, width: wanted, height: size.height * style.scale))
					let number = Int32(text.images.count - 1)
					text.scalars.append("\u{FFFC}")
					close(text.scalars.count - 1) { $0.image = number }
					goesIn = false
				} else {
					// Its words in its place.
					picture = one
					text.images.append(PageImage(address: address, width: 0, height: 0))
					state.face.insert(.italic)
					state.flags.insert(.quiet)
				}
			case .note:
				guard let note = found.note(of: this), let known = content.notes[note] else { break }
				text.links.append(Array("#\u{1}note-".utf8) + bytes(known.item))
				let link = Int32(text.links.count - 1), from = text.scalars.count
				text.scalars += digits(known.number)
				close(from) {
					$0.size *= 0.75
					$0.flags.insert(.raised)
					$0.link = link
				}
			case .html, .attributes, .none: break
			}
			if text.scalars.count > style.longestText {
				text.scalars.append("\u{2026}")
				close(text.scalars.count - 1)
				break
			}
			if goesIn, let child = this.firstChild { path.append(one); part = child; continue }
			var at = one
			state = before.removeLast()
			if picture == at { picture = nil }
			while found.parts[at].next == nil, let up = path.popLast() {
				at = up
				state = before.removeLast()
				if picture == at { picture = nil }
			}
			part = found.parts[at].next
		}
		// Pictures are as wide as the room at most.
		for index in text.images.indices where text.images[index].width > room {
			text.images[index].height *= room / text.images[index].width
			text.images[index].width = room
		}
	}

	private func bytes(_ number: Int) -> [UInt8] { digits(number).map { UInt8(truncatingIfNeeded: $0.value) } }

	/// The item that an address leads to which `fill` made for a footnote or its way back.
	public static func item(ofNote address: [UInt8]) -> Int? {
		let start = Array("#\u{1}note-".utf8)
		guard address.count > start.count, Array(address[..<start.count]) == start else { return nil }
		var number = 0
		for byte in address[start.count...] { number = number * 10 + Int(byte) - 48 }
		return number
	}

	private func isLastOfNote(_ index: Int) -> Bool {
		guard index + 1 < content.items.count else { return true }
		let next = content.items[index + 1]
		// The next one is in a container that begins with it, and is a note.
		var container = next.container, opened = next.opened
		while container >= 0, opened > 0 {
			if content.containers[Int(container)].kind == .note { return true }
			container = content.containers[Int(container)].parent
			opened -= 1
		}
		return false
	}

	/// The sign after a footnote that leads back to where it is referred to.
	private func addWayBack(_ text: PageText, _ item: PageItem, _ size: Double) {
		var container = item.container
		while container >= 0, content.containers[Int(container)].kind != .note { container = content.containers[Int(container)].parent }
		guard container >= 0, let place = content.references[Int(content.containers[Int(container)].block)] else { return }
		let from = text.scalars.count
		text.links.append(Array("#\u{1}note-".utf8) + bytes(place))
		text.scalars += from > 0 ? [" ", "\u{21A9}", "\u{FE0E}"] : ["\u{21A9}", "\u{FE0E}"]
		var run = PageRun(from: from, face: [], size: size)
		run.range = from..<text.scalars.count
		run.link = Int32(text.links.count - 1)
		text.runs.append(run)
	}

	/// Not an address that runs something or reads files.
	static func isSafe(_ address: [UInt8]) -> Bool {
		func begins(_ text: StaticString) -> Bool {
			address.count >= text.utf8CodeUnitCount && text.withUTF8Buffer { wanted in
				for index in 0..<wanted.count {
					let byte = address[index]
					if (byte >= 65 && byte <= 90 ? byte | 0x20 : byte) != wanted[index] { return false }
				}
				return true
			}
		}
		return !begins("javascript:") && !begins("vbscript:") && !begins("file:") && !begins("data:")
	}

	// MARK: Code

	private func makeCode(_ box: PageBox, _ item: PageItem) {
		let known = code(Int(item.block))
		let padding = 16 * style.scale
		let text = PageText()
		fillCode(text, item, known)
		text.breakLines(
			.infinity, PageText.Measures(fonts: fonts, size: style.size * style.codeSize, lineHeight: 1.45, isCode: true))
		text.left = box.left + padding
		text.top = box.isFirst ? padding : 0
		box.texts = [text]
		box.width = max(known.width, text.width) + 2 * padding
		box.height = text.top + (item.count == 0 ? 0 : text.height) + (box.isLast ? padding : 0)
	}

	private func fillCode(_ text: PageText, _ item: PageItem, _ known: Code) {
		let size = style.size * style.codeSize
		let block = content.document.blocks[Int(item.block)]
		var first = block.lines.lowerBound
		if block.flags.contains(.fenced) { first += 1 }
		let lines = Int(item.from)..<Int(item.from + item.count)
		var plain = PageRun(from: 0, face: .mono, size: size)
		var token = 0
		if !known.starts.isEmpty, !lines.isEmpty {
			// The first token that reaches into these lines.
			let start = known.starts[lines.lowerBound - first]
			var low = 0, high = known.tokens.count
			while low < high {
				let middle = (low + high) / 2
				if known.tokens[middle].range.upperBound <= start { low = middle + 1 } else { high = middle }
			}
			token = low
		}
		for line in lines {
			let one = content.document.lines[line]
			let start = known.starts.isEmpty ? 0 : known.starts[line - first]
			var bytes = [UInt8](repeating: 32, count: Int(one.spaces))
			bytes += content.document.bytes[one.range.lowerBound..<min(one.range.upperBound, one.range.lowerBound + style.longestText)]
			var at = 0
			func add(_ to: Int, _ kind: TokenClass) {
				guard to > at else { return }
				plain.range = text.scalars.count..<text.scalars.count
				decode(bytes[at..<to], to: &text.scalars)
				plain.token = kind
				plain.range = plain.range.lowerBound..<text.scalars.count
				text.runs.append(plain)
				at = to
			}
			while token < known.tokens.count, known.tokens[token].range.lowerBound < start + bytes.count {
				let range = known.tokens[token].range
				add(min(max(range.lowerBound - start, at), bytes.count), .none)
				add(min(max(range.upperBound - start, at), bytes.count), TokenClass(known.tokens[token].kind))
				if range.upperBound > start + bytes.count { break }
				token += 1
			}
			add(bytes.count, .none)
			if line + 1 < lines.upperBound {
				text.scalars.append("\n")
				plain.token = .none
				plain.range = text.scalars.count - 1..<text.scalars.count
				text.runs.append(plain)
			}
		}
	}

	/// The colours and the width of a whole block of code.
	private func code(_ index: Int) -> Code {
		if let known = codes[Int32(index)] { return known }
		if codes.count > 32 { codes.removeAll() }
		let block = content.document.blocks[index]
		var lines = block.lines
		var language: CodeLanguageKind?
		if block.flags.contains(.fenced), !lines.isEmpty {
			language = Self.language(MarkdownDocument.info(content.document.bytes[content.document.lines[lines.removeFirst()].range]))
		}
		var code = Code(width: 0, tokens: [], starts: [])
		let font = fonts.font(.mono, style.size * style.codeSize)
		let letter = Double(max(font.width(of: "0"), 0))
		var length = 0, longest = 0
		for line in lines {
			let one = content.document.lines[line]
			length += one.range.count + Int(one.spaces) + 1
			// (Bytes; for a line with other than plain letters it is a little too much.)
			longest = max(longest, one.range.count + Int(one.spaces))
		}
		if longest * lines.count < 4 << 20 {
			longest = 0
			for line in lines {
				var columns = Int(content.document.lines[line].spaces)
				for byte in content.document.bytes[content.document.lines[line].range] {
					if byte == 9 { columns += 8 - columns % 8 } else if byte & 0xC0 != 0x80 { columns += byte >= 0xE3 ? 2 : 1 }
				}
				longest = max(longest, columns)
			}
		}
		code.width = Double(longest) * letter
		if let language, length <= style.colouredCode {
			var bytes: [UInt8] = []
			bytes.reserveCapacity(length)
			for line in lines {
				let one = content.document.lines[line]
				code.starts.append(bytes.count)
				for _ in 0..<one.spaces { bytes.append(32) }
				bytes += content.document.bytes[one.range]
				bytes.append(10)
			}
			var scanner = CodeScanner(bytes: bytes, steps: CodeHighlight.stepLimit(bytes.count))
			language.scan(&scanner)
			var end = 0
			for token in scanner.tokens where token.range.lowerBound >= end && !token.range.isEmpty {
				code.tokens.append(token)
				end = token.range.upperBound
			}
		}
		codes[Int32(index)] = code
		return code
	}

	/// What stands after the fence: a file extension, or the usual name of a language.
	static func language(_ info: [UInt8]) -> CodeLanguageKind? {
		var word: [UInt8] = []
		for byte in info {
			if byte == 0x20 || byte == 0x09 || byte == UInt8(ascii: "{") || byte == UInt8(ascii: ",") { break }
			word.append((0x41...0x5A).contains(byte) ? byte | 0x20 : byte)
		}
		guard !word.isEmpty else { return nil }
		let names: [(StaticString, StaticString)] = [
			("javascript", "js"), ("markdown", "md"), ("shell", "sh"), ("console", "sh"), ("zsh", "sh"),
		]
		for (name, fileExtension) in names where name.withUTF8Buffer({ $0.elementsEqual(word) }) {
			word = fileExtension.withUTF8Buffer { Array($0) }
			break
		}
		return CodeHighlight.language(forExtension: word)
	}

	// MARK: Tables

	/// Between the edge of a cell and its text.
	private var cellSide: Double { 13 * style.scale }
	private var cellTop: Double { 6 * style.scale }

	private func makeRow(_ box: PageBox, _ item: PageItem, size: Double) {
		let row = Int(item.block)
		guard let table = content.document.blocks[row].parent else { return }
		let columns = columns(of: table, room: box.room, size: size)
		let isHead = content.document.blocks[row].flags.contains(.head)
		var x = box.left, tallest = style.lineHeight * size, start = 0
		box.edges = [x]
		var cell = content.document.blocks[row].hasChildren ? row + 1 : nil
		for width in columns {
			let text = PageText()
			var alignment = PageText.Alignment.left
			if let one = cell {
				fill(text, one, face: isHead ? .bold : [], size: size, room: max(width - 2 * cellSide, 1))
				switch content.document.blocks[one].alignment {
				case .center: alignment = .center
				case .right: alignment = .right
				case .none: alignment = isHead ? .center : .left
				case .left: break
				}
				cell = content.document.blocks[one].next
			}
			let inner = max(width - 2 * cellSide, 1)
			text.breakLines(inner, PageText.Measures(fonts: fonts, size: size, lineHeight: style.lineHeight, alignment: alignment))
			text.left = x + cellSide
			text.top = cellTop
			text.start = start
			start += text.scalars.count + 1
			tallest = max(tallest, text.height)
			box.texts.append(text)
			x += width
			box.edges.append(x)
		}
		// Cells stand in the middle of a higher row.
		for text in box.texts { text.top += (tallest - text.height) / 2 }
		box.width = x - box.left
		// (With one of the lines between the rows.)
		box.height = tallest + 2 * cellTop + 1
		box.isStriped = !isHead && item.from % 2 == 0
	}

	/// How wide the columns are: as their content wants it if there is room; otherwise the wide ones give, down to
	/// their longest word. Goes by the first 200 rows, so that a table of any length is there at once.
	private func columns(of table: Int, room: Double, size: Double) -> [Double] {
		if let known = tables[Int32(table)] { return known }
		if tables.count > 64 { tables.removeAll() }
		var wanted: [Double] = [], least: [Double] = []
		var row = content.document.blocks[table].hasChildren ? table + 1 : nil
		var count = 0
		while let one = row, count < 200 {
			let isHead = content.document.blocks[one].flags.contains(.head)
			var cell = content.document.blocks[one].hasChildren ? one + 1 : nil
			var column = 0
			while let place = cell {
				let text = PageText()
				fill(text, place, face: isHead ? .bold : [], size: size, room: room)
				let measures = PageText.Measures(fonts: fonts, size: size, lineHeight: style.lineHeight)
				text.breakLines(1e7, measures)
				if column == wanted.count { wanted.append(0); least.append(0) }
				wanted[column] = max(wanted[column], text.width.rounded(.up) + 2 * cellSide)
				least[column] = max(least[column], min(text.longestWord(), 16 * size) + 2 * cellSide)
				column += 1
				cell = content.document.blocks[place].next
			}
			count += 1
			row = content.document.blocks[one].next
		}
		var widths = wanted
		let total = wanted.reduce(0, +)
		if total > room {
			let smallest = least.reduce(0, +)
			if smallest >= room {
				widths = least
			} else {
				let part = (room - smallest) / max(total - smallest, 1)
				for column in widths.indices { widths[column] = least[column] + (wanted[column] - least[column]) * part }
			}
		}
		tables[Int32(table)] = widths
		return widths
	}

	// MARK: Searching and copying

	/// The characters of an item without laying it out: each of its texts, with its `start`. For a search through the
	/// whole page, on another thread with a layout of its own.
	public func letters(of index: Int) -> [(start: Int, scalars: [Unicode.Scalar])] {
		let item = content.items[index]
		let text = PageText()
		switch item.kind {
		case .rule: return []
		case .text, .heading: fill(text, Int(item.block), face: [], size: style.size, room: width)
		case .code: fillCode(text, item, Code(width: 0, tokens: [], starts: []))
		case .row:
			var cells: [(start: Int, scalars: [Unicode.Scalar])] = [], start = 0
			var cell = content.document.blocks[Int(item.block)].hasChildren ? Int(item.block) + 1 : nil
			while let one = cell {
				let text = PageText()
				fill(text, one, face: [], size: style.size, room: width)
				cells.append((start, text.scalars))
				start += text.scalars.count + 1
				cell = content.document.blocks[one].next
			}
			return cells
		}
		return [(0, text.scalars)]
	}

	/// The characters between two places, with the signs of lists; an item and a place in its box each.
	/// Of a very long part only the first `limit` characters.
	public func characters(from: (item: Int, offset: Int), to: (item: Int, offset: Int), limit: Int = 32 << 20) -> [Unicode.Scalar] {
		var out: [Unicode.Scalar] = []
		guard from.item <= to.item, content.items.indices.contains(from.item) else { return out }
		for index in from.item...min(to.item, content.items.count - 1) {
			let box = boxes[index] ?? make(index)
			let start = index == from.item ? from.offset : 0
			let end = index == to.item ? to.offset : box.length
			if index > from.item {
				let item = content.items[index]
				out.append("\n")
				if item.isFirst, item.gap > 0.5 { out.append("\n") }
			}
			if start == 0, index > from.item || end > 0 {
				for sign in box.signs.reversed() {
					switch sign.kind {
					case .bullet: out += ["-", " "]
					case .number(let number): out += number + [" "]
					case .box(let isChecked): out += ["-", " ", "[", isChecked ? "x" : " ", "]", " "]
					}
				}
			}
			if start < end { out += box.characters(start..<end) }
			if out.count > limit { break }
		}
		// Pictures have no letters.
		return out.filter { $0 != "\u{FFFC}" }
	}
}

extension PageText {
	/// The widest part that is not broken; for a text that is broken nowhere else yet.
	func longestWord() -> Double {
		var longest: Float = 0, from: Float = 0, last: Float = 0
		for index in scalars.indices where widths[index] >= 0 {
			let scalar = scalars[index]
			if scalar == " " || scalar == "\n" || PageScript.isWide(scalar) {
				longest = max(longest, last - from)
				from = places[index] + widths[index]
				last = from
				if PageScript.isWide(scalar) { longest = max(longest, widths[index]) }
			} else {
				last = places[index] + widths[index]
			}
		}
		return Double(max(longest, last - from).rounded(.up))
	}
}
