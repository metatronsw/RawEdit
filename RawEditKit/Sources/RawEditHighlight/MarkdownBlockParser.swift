/// RawEdit: from lines to blocks. One pass over the text; every line first goes on with the blocks that are open, then
/// may begin new ones, and what is left of it is text.
///
/// The steps are those of cmark (`blocks.c`, `table.c`, `tasklist.c`), in the same order, as the results have to be the
/// same even where the specification leaves a choice. The parser can begin in the middle of a file (`MarkdownState`).
struct MarkdownBlockParser {
	let bytes: [UInt8]
	private(set) var blocks: [MarkdownBlock] = []
	private(set) var lines: [MarkdownLine] = []
	private(set) var names = MarkdownNames()

	/// Of a longer line only so much tells what it is, and a longer paragraph is taken as several: so a file has
	/// places to begin at everywhere, and what a place depends on is not far. Nil: no such limit.
	var longestLine: Int?

	/// Off: only what tells where the blocks are is wanted. Then the rows of a table have no cells, and
	/// no list is told to be tight.
	var listsCells = true

	/// The innermost block that is open.
	private(set) var current = 0
	/// The blocks before this one were open where the parser began.
	private(set) var firstOwn = 1

	// The line that is being read: `start ..< limit`, and what follows it counts as a line feed.
	private var start = 0
	private var limit = 0
	/// Its real end, if it is longer than `longestLine`.
	private var end = 0
	private var number: Int32 = 0
	private var lastLength = 0
	/// The end of the line without what a heading leaves out.
	private var inputEnd = 0

	private var offset = 0
	private var column = 0
	private var firstNonspace = 0
	private var firstNonspaceColumn = 0
	private var indent = 0
	private var isBlank = false
	/// Only a part of the columns of the tab at `offset` is used up.
	private var isInTab = false
	/// The line cannot be a rule before this.
	private var ruleStop = 0

	/// Lists and notes beyond this in one line are text, so that a line of nothing but markers is not slow.
	private static let deepest = 100
	private static let mostEmptyCells = 0x80000
	private static let mostCells = 0xFFFF

	private typealias Byte = MarkdownBytes
	private typealias Block = MarkdownBlock

	init(_ bytes: [UInt8], from state: MarkdownState = MarkdownState()) {
		self.bytes = bytes
		blocks.reserveCapacity(bytes.count / 64 + 8)
		lines.reserveCapacity(bytes.count / 48 + 8)
		var document = Block(kind: .document, parentIndex: -1, begin: 0, startLine: 1, startColumn: 1, endLine: 1, endColumn: 0)
		document.flags = .open
		blocks.append(document)
		open(state)
		firstOwn = blocks.count
	}

	// MARK: The whole text

	mutating func run() {
		var at = 0
		while at < bytes.count { at = readLine(at) }
		finish()
	}

	/// Reads the line at `from`; returns where the next one begins.
	mutating func readLine(_ from: Int) -> Int {
		var stop = from
		let count = bytes.count
		bytes.withUnsafeBufferPointer { bytes in
			while stop < count, bytes[stop] != Byte.newline, bytes[stop] != Byte.cr { stop += 1 }
		}
		line(from, stop)
		if stop < count, bytes[stop] == Byte.cr { stop += 1; if stop < count, bytes[stop] == Byte.newline { stop += 1 } } else { stop += 1 }
		return min(stop, count)
	}

	/// Closes what is open, and makes the names ready to be asked for.
	mutating func finish(names isNeeded: Bool = true) {
		start = bytes.count
		isAtEnd = true
		while current >= 0 { current = close(current) }
		removeGone()
		guard isNeeded else { return }
		let bytes = bytes, lines = lines
		names.finish(blocks) { $0.lineCount > 0 ? MarkdownText.folded(bytes[lines[Int($0.firstLine)].range]) : [] }
	}
	private var isAtEnd = false

	private mutating func removeGone() {
		guard blocks.contains(where: { $0.flags.contains(.gone) }) else { return }
		var moved = [Int32](repeating: 0, count: blocks.count)
		var kept: [Block] = []
		kept.reserveCapacity(blocks.count)
		for index in blocks.indices {
			moved[index] = Int32(truncatingIfNeeded: kept.count)
			if !blocks[index].flags.contains(.gone) { kept.append(blocks[index]) }
		}
		for index in kept.indices {
			func new(_ old: Int32) -> Int32 { old < 0 ? old : moved[Int(old)] }
			kept[index].parentIndex = new(kept[index].parentIndex)
			kept[index].lastChildIndex = new(kept[index].lastChildIndex)
			kept[index].previousIndex = new(kept[index].previousIndex)
			kept[index].nextIndex = new(kept[index].nextIndex)
		}
		blocks = kept
	}

	// MARK: Where a line stands

	/// Beyond the end of the line there is a line feed.
	@inline(__always) private func byte(_ index: Int) -> UInt8 { index < limit ? bytes[index] : Byte.newline }

	private mutating func findNonspace() {
		if firstNonspace <= offset {
			firstNonspace = offset
			firstNonspaceColumn = column
			while firstNonspace < limit {
				let byte = bytes[firstNonspace]
				if byte == Byte.space {
					firstNonspaceColumn += 1
				} else if byte == Byte.tab {
					firstNonspaceColumn += 4 - firstNonspaceColumn % 4
				} else {
					break
				}
				firstNonspace += 1
			}
		}
		indent = firstNonspaceColumn - column
		isBlank = firstNonspace >= limit
	}

	private mutating func advance(bytes count: Int) {
		var left = count
		while left > 0, offset < limit {
			column += bytes[offset] == Byte.tab ? 4 - column % 4 : 1
			offset += 1
			left -= 1
			isInTab = false
		}
	}

	/// Nothing asks for the column there.
	private mutating func goToEnd() {
		if offset < limit { isInTab = false }
		offset = max(offset, limit)
	}

	private mutating func advance(columns count: Int) {
		var left = count
		while left > 0, offset < limit {
			if bytes[offset] == Byte.tab {
				let width = 4 - column % 4
				isInTab = width > left
				column += min(left, width)
				if !isInTab { offset += 1 }
				left -= width
			} else {
				isInTab = false
				offset += 1
				column += 1
				left -= 1
			}
		}
	}

	private func isBlank(from index: Int) -> Bool {
		var index = index
		while index < limit, Byte.isBlank(bytes[index]) { index += 1 }
		return index >= limit
	}

	private func run(_ index: Int, of byte: UInt8) -> Int {
		var end = index
		while end < limit, bytes[end] == byte { end += 1 }
		return end - index
	}

	// MARK: Blocks

	private mutating func add(_ kind: Block.Kind, to parent: Int, column: Int) -> Int {
		var parent = parent
		while !holds(parent, kind) { parent = close(parent) }
		var block = Block(
			kind: kind, parentIndex: Int32(truncatingIfNeeded: parent), begin: Int32(truncatingIfNeeded: firstNonspace), startLine: number,
			startColumn: Int32(truncatingIfNeeded: column), endLine: number, endColumn: 0)
		block.flags = .open
		block.firstLine = Int32(truncatingIfNeeded: lines.count)
		append(block)
		return blocks.count - 1
	}

	private mutating func append(_ block: Block) {
		var block = block
		let parent = Int(block.parentIndex), index = Int32(truncatingIfNeeded: blocks.count)
		block.previousIndex = blocks[parent].lastChildIndex
		if block.previousIndex >= 0 { blocks[Int(block.previousIndex)].nextIndex = index }
		blocks[parent].lastChildIndex = index
		blocks.append(block)
	}

	private func holds(_ parent: Int, _ kind: Block.Kind) -> Bool {
		switch blocks[parent].kind {
		case .document, .quote, .item, .footnote: kind != .item
		case .list: kind == .item
		case .table: kind == .row
		case .row: kind == .cell
		default: false
		}
	}

	/// Returns the block around it.
	private mutating func close(_ index: Int) -> Int {
		var block = blocks[index]
		let kind = block.kind, parent = Int(block.parentIndex)
		block.flags.remove(.open)
		if isAtEnd {
			block.endLine = number
			block.endColumn = Int32(truncatingIfNeeded: lastLength)
		} else if kind == .document || !block.flags.isDisjoint(with: [.fenced, .underlined]) || number - 1 < block.endLine {
			block.endLine = number
			block.endColumn = Int32(truncatingIfNeeded: end - start)
		} else {
			block.endLine = number - 1
			block.endColumn = Int32(truncatingIfNeeded: lastLength)
		}
		blocks[index] = block
		switch kind {
		case .paragraph:
			if !takeAddresses(index) {
				// Nothing is left of it. It is the last one in its parent, as it was still open.
				blocks[index].flags.insert(.gone)
				blocks[parent].lastChildIndex = blocks[index].previousIndex
				if blocks[index].previousIndex >= 0 { blocks[Int(blocks[index].previousIndex)].nextIndex = -1 }
			}
		case .code where !blocks[index].flags.contains(.fenced):
			// Blank lines at the end of indented code do not belong to it.
			while blocks[index].lineCount > 0 {
				let last = lines[blocks[index].lines.upperBound - 1].range
				if bytes[last].contains(where: { !Byte.isBlank($0) }) { break }
				blocks[index].lineCount -= 1
			}
		case .list: if listsCells, isTight(index) { blocks[index].flags.insert(.tight) }
		default: break
		}
		return parent
	}

	/// No item, and nothing in an item, is followed by a blank line and something more.
	private mutating func isTight(_ list: Int) -> Bool {
		var item = blocks[list].lastChildIndex < 0 ? -1 : list + 1
		while item >= 0 {
			let next = Int(blocks[item].nextIndex)
			if next >= 0, blocks[item].flags.contains(.endsBlank) { return false }
			var child = firstChild(item)
			while child >= 0 {
				let sibling = Int(blocks[child].nextIndex)
				if next >= 0 || sibling >= 0, endsBlank(child) { return false }
				child = sibling
			}
			item = next
		}
		return true
	}

	private func firstChild(_ index: Int) -> Int {
		guard blocks[index].lastChildIndex >= 0 else { return -1 }
		var child = index + 1
		// The ones that are gone; each has what is in it (nothing) after it.
		while blocks[child].flags.contains(.gone) { child += 1 }
		return child
	}

	private mutating func endsBlank(_ index: Int) -> Bool {
		var index = index
		while !blocks[index].flags.contains(.isLooked) {
			blocks[index].flags.insert(.isLooked)
			guard blocks[index].kind == .list || blocks[index].kind == .item, blocks[index].lastChildIndex >= 0 else { break }
			index = Int(blocks[index].lastChildIndex)
		}
		return blocks[index].flags.contains(.endsBlank)
	}

	private mutating func addLine(to index: Int) {
		var spaces = 0
		if isInTab {
			spaces = 4 - column % 4
			offset += 1
		}
		blocks[index].lineCount += 1
		// Where a line was cut for looking at it, the rest is there as well.
		let stop = inputEnd == limit ? end : inputEnd
		lines.append(MarkdownLine(offset..<max(offset, stop), spaces: spaces))
	}

	// MARK: One line

	private mutating func line(_ from: Int, _ stop: Int) {
		start = from
		end = stop
		limit = longestLine.map { min(stop, from + $0) } ?? stop
		inputEnd = limit
		offset = from
		column = 0
		firstNonspace = from
		firstNonspaceColumn = 0
		indent = 0
		isBlank = false
		isInTab = false
		ruleStop = 0
		// The mark that some programs put before UTF-8.
		if number == 0, firstOwn == 1, stop - from >= 3, bytes[from] == 0xEF, bytes[from + 1] == 0xBB, bytes[from + 2] == 0xBF { offset += 3 }
		number += 1

		var isAllMatched = false
		if var matched = goOn(&isAllMatched) {
			let container = begin(in: &matched, isAllMatched)
			addText(to: container, matched)
		}
		lastLength = inputEnd - start
	}

	/// Which of the open blocks the line belongs to: the last of them, or nil if there is nothing more to do.
	private mutating func goOn(_ isAllMatched: inout Bool) -> Int? {
		var container = 0
		while blocks[container].lastChildIndex >= 0, blocks[Int(blocks[container].lastChildIndex)].flags.contains(.open) {
			let child = Int(blocks[container].lastChildIndex)
			findNonspace()
			switch blocks[child].kind {
			case .quote:
				guard indent <= 3, byte(firstNonspace) == Byte.greater else { return container }
				advance(columns: indent + 1)
				if Byte.isBlank(byte(offset)) { advance(columns: 1) }
			case .item:
				if indent >= Int(blocks[child].amount) {
					advance(columns: Int(blocks[child].amount))
				} else if isBlank, blocks[child].lastChildIndex >= 0 {
					advance(bytes: firstNonspace - offset)
				} else {
					// (An item may begin with one blank line, not with two.)
					return container
				}
			case .footnote:
				if indent >= 4 { advance(columns: 4) } else if limit > start { return container }
			case .code:
				if !blocks[child].flags.contains(.fenced) {
					if indent >= 4 {
						advance(columns: 4)
					} else if isBlank {
						advance(bytes: firstNonspace - offset)
					} else {
						return container
					}
				} else {
					let fence = blocks[child].detail
					if indent <= 3, byte(firstNonspace) == fence {
						let length = run(firstNonspace, of: fence)
						if length >= max(3, Int(blocks[child].amount) >> 2), isBlank(from: firstNonspace + length) {
							current = close(child)
							return nil
						}
					}
					// As many spaces as the fence had before it.
					var spaces = Int(blocks[child].amount) & 3
					while spaces > 0, Byte.isBlank(byte(offset)) {
						advance(columns: 1)
						spaces -= 1
					}
				}
			case .html: if blocks[child].detail >= 6, isBlank { return container }
			case .paragraph: if isBlank { return container }
			case .table: if !isRow() { return container }
			case .heading, .row, .cell: return container
			case .document, .list, .rule: break
			}
			container = child
		}
		isAllMatched = true
		return container
	}

	/// Begins the blocks that the line has the signs of; returns the innermost one.
	/// `matched` may become another one: a paragraph that turns out to be above a table.
	private mutating func begin(in matched: inout Int, _ isAllMatched: Bool) -> Int {
		var container = matched, depth = 0
		var mayBeLazy = blocks[current].kind == .paragraph
		while blocks[container].kind != .code, blocks[container].kind != .html {
			let kind = blocks[container].kind
			depth += 1
			findNonspace()
			let isIndented = indent >= 4, first = byte(firstNonspace), begin = firstNonspace

			if isIndented {
				if !mayBeLazy, !isBlank {
					advance(columns: 4)
					container = add(.code, to: container, column: offset - start + 1)
					return container
				}
				// (Only the box of a task can still come here.)
			} else if first == Byte.greater {
				advance(bytes: firstNonspace + 1 - offset)
				if Byte.isBlank(byte(offset)) { advance(columns: 1) }
				container = add(.quote, to: container, column: begin - start + 1)
				mayBeLazy = false
				continue
			} else if first == Byte.hash, let after = headingStart() {
				let level = run(begin, of: Byte.hash)
				advance(bytes: after - offset)
				container = add(.heading, to: container, column: begin - start + 1)
				blocks[container].detail = UInt8(level)
				if begin + level >= limit { dropClosingHashes() }
				return container
			} else if first == Byte.backtick || first == Byte.tilde, let length = fenceLength(first) {
				container = add(.code, to: container, column: begin - start + 1)
				blocks[container].flags.insert(.fenced)
				blocks[container].detail = first
				blocks[container].amount = Int32(min(length, 255) << 2 | max(0, min(begin - offset, 3)))
				advance(bytes: begin + length - offset)
				return container
			} else if first == Byte.less, let html = htmlKind(isInParagraph: kind == .paragraph) {
				container = add(.html, to: container, column: begin - start + 1)
				blocks[container].detail = html
				mayBeLazy = false
				continue
			} else if kind == .paragraph, let level = underlineLevel(first) {
				if takeAddresses(container) {
					blocks[container].kind = .heading
					blocks[container].flags.insert(.underlined)
					blocks[container].detail = level
					goToEnd()
				}
				return container
			} else if !(kind == .paragraph && !isAllMatched), ruleStop <= firstNonspace, isRule() {
				container = add(.rule, to: container, column: begin - start + 1)
				goToEnd()
				mayBeLazy = false
				continue
			} else if first == Byte.open, depth < Self.deepest, let name = noteName() {
				advance(bytes: noteTextStart(name.upperBound) - offset)
				container = add(.footnote, to: container, column: noteTextStart(name.upperBound) - start + 1)
				lines.append(MarkdownLine(name))
				blocks[container].lineCount = 1
				mayBeLazy = false
				continue
			} else if depth < Self.deepest, let marker = marker(first, interrupts: kind == .paragraph) {
				container = addItem(marker, to: container)
				mayBeLazy = false
				continue
			}

			if !isIndented, kind == .paragraph {
				guard let table = beginTable(container) else { return container }
				if matched == container { matched = table }
				return table
			}
			if !isIndented, kind == .table, !isBlank, let row = addRow(to: container) {
				container = row
				mayBeLazy = false
				continue
			}
			if kind == .item { lookForTask(container) }
			return container
		}
		return container
	}

	private mutating func addText(to container: Int, _ matched: Int) {
		var container = container
		findNonspace()
		let kind = blocks[container].kind
		if listsCells { noteBlank(container, kind) }

		// A line that only goes on with the text of a paragraph needs none of the signs around it.
		if current != matched, container == matched, !isBlank, blocks[current].kind == .paragraph {
			addLine(to: current)
			endLongParagraph()
			return
		}
		while current != matched { current = close(current) }

		switch kind {
		case .code: addLine(to: container)
		case .html:
			addLine(to: container)
			if endsHTML(blocks[container].detail) { container = close(container) }
		case _ where isBlank: break
		case .paragraph:
			advance(bytes: firstNonspace - offset)
			addLine(to: container)
		case .heading:
			if !blocks[container].flags.contains(.underlined) { dropClosingHashes() }
			advance(bytes: firstNonspace - offset)
			addLine(to: container)
		default:
			container = add(.paragraph, to: container, column: firstNonspace - start + 1)
			advance(bytes: firstNonspace - offset)
			addLine(to: container)
		}
		current = container
		endLongParagraph()
	}

	/// Whether a list is tight depends on which of the blocks in it had a blank line at the end.
	private mutating func noteBlank(_ container: Int, _ kind: Block.Kind) {
		if isBlank, blocks[container].lastChildIndex >= 0 { blocks[Int(blocks[container].lastChildIndex)].flags.insert(.endsBlank) }
		let endsBlank = isBlank && kind != .quote && kind != .heading && kind != .rule && !blocks[container].flags.contains(.fenced)
			&& !(kind == .item && blocks[container].lastChildIndex < 0 && blocks[container].startLine == number)
		if endsBlank { blocks[container].flags.insert(.endsBlank) } else { blocks[container].flags.remove(.endsBlank) }
		var parent = Int(blocks[container].parentIndex)
		while parent >= 0 {
			blocks[parent].flags.remove(.endsBlank)
			parent = Int(blocks[parent].parentIndex)
		}
	}

	private mutating func endLongParagraph() {
		guard let longestLine, blocks[current].kind == .paragraph, end - Int(blocks[current].begin) >= longestLine else { return }
		blocks[current].flags.remove(.open)
		current = Int(blocks[current].parentIndex)
	}

	// MARK: Signs

	/// Where the text of a heading begins.
	private func headingStart() -> Int? {
		let level = run(firstNonspace, of: Byte.hash)
		guard level <= 6 else { return nil }
		var index = firstNonspace + level
		if index >= limit { return index }
		guard Byte.isBlank(bytes[index]) else { return nil }
		while index < limit, Byte.isBlank(bytes[index]) { index += 1 }
		return index
	}

	private mutating func dropClosingHashes() {
		func trim() { while inputEnd > start, Byte.isSpace(bytes[inputEnd - 1]) { inputEnd -= 1 } }
		// (A line that is longer than what is looked at has none.)
		guard limit == end else { return }
		trim()
		var index = inputEnd
		while index > start, bytes[index - 1] == Byte.hash { index -= 1 }
		if index < inputEnd, index > start, Byte.isBlank(bytes[index - 1]) {
			inputEnd = index - 1
			trim()
		}
	}

	private func fenceLength(_ sign: UInt8) -> Int? {
		let length = run(firstNonspace, of: sign)
		guard length >= 3 else { return nil }
		if sign == Byte.backtick, bytes[firstNonspace + length..<limit].contains(Byte.backtick) { return nil }
		return length
	}

	private func underlineLevel(_ first: UInt8) -> UInt8? {
		guard first == Byte.equals || first == Byte.minus, isBlank(from: firstNonspace + run(firstNonspace, of: first)) else { return nil }
		return first == Byte.equals ? 1 : 2
	}

	private mutating func isRule() -> Bool {
		let sign = byte(firstNonspace)
		guard sign == Byte.star || sign == Byte.underscore || sign == Byte.minus else {
			ruleStop = firstNonspace
			return false
		}
		var index = firstNonspace, count = 0
		while index < limit {
			if bytes[index] == sign { count += 1 } else if !Byte.isBlank(bytes[index]) { break }
			index += 1
		}
		if count >= 3, index >= limit { return true }
		ruleStop = index
		return false
	}

	/// `[^name]: text`
	private func noteName() -> Range<Int>? {
		guard byte(firstNonspace + 1) == Byte.caret else { return nil }
		var index = firstNonspace + 2
		while index < limit, bytes[index] != Byte.close, !Byte.isBlank(bytes[index]), bytes[index] != 0 { index += 1 }
		guard index > firstNonspace + 2, byte(index) == Byte.close, byte(index + 1) == Byte.colon else { return nil }
		return firstNonspace + 2..<index
	}

	private func noteTextStart(_ nameEnd: Int) -> Int {
		var index = nameEnd + 2
		while index < limit, Byte.isBlank(bytes[index]) { index += 1 }
		return index
	}

	private struct Marker { let sign: UInt8, number: Int32, length: Int }

	private func marker(_ first: UInt8, interrupts: Bool) -> Marker? {
		var index = firstNonspace + 1, number: Int32 = 0, sign = first
		if first.isDigit {
			number = Int32(first - 48)
			while index - firstNonspace < 9, byte(index).isDigit {
				number = number * 10 + Int32(byte(index) - 48)
				index += 1
			}
			// In the middle of a paragraph a number is more likely part of the text.
			if interrupts, number != 1 { return nil }
			sign = byte(index)
			guard sign == Byte.dot || sign == Byte.closing else { return nil }
			index += 1
		} else if first != Byte.star, first != Byte.minus, first != Byte.plus {
			return nil
		}
		guard Byte.isSpace(byte(index)) else { return nil }
		if interrupts, isBlank(from: index) { return nil }
		return Marker(sign: sign, number: number, length: index - firstNonspace)
	}

	private mutating func addItem(_ marker: Marker, to parent: Int) -> Int {
		var container = parent
		let markerOffset = indent, begin = firstNonspace
		advance(bytes: begin + marker.length - offset)
		let (savedOffset, savedColumn, wasInTab) = (offset, column, isInTab)
		while column - savedColumn <= 5, Byte.isBlank(byte(offset)) { advance(columns: 1) }
		let spaces = column - savedColumn
		var padding = marker.length + spaces
		// Five spaces or more are one, and the rest begins indented code.
		if spaces >= 5 || spaces < 1 || offset >= limit {
			padding = marker.length + 1
			(offset, column, isInTab) = (savedOffset, savedColumn, wasInTab)
			if spaces > 0 { advance(columns: 1) }
		}
		if blocks[container].kind != .list || blocks[container].sign != marker.sign {
			container = add(.list, to: container, column: begin - start + 1)
			blocks[container].sign = marker.sign
			blocks[container].amount = marker.number
		}
		container = add(.item, to: container, column: begin - start + 1)
		blocks[container].amount = Int32(truncatingIfNeeded: markerOffset + padding)
		return container
	}

	/// `- [ ] text` and `- [x] text`, only for an item that begins its line.
	private mutating func lookForTask(_ item: Int) {
		var index = start
		func skipSpace() -> Bool {
			let from = index
			while index < limit, Byte.isWideSpace(bytes[index]) { index += 1 }
			return index > from
		}
		_ = skipSpace()
		guard index < limit else { return }
		if bytes[index].isDigit {
			// (Any character goes for the dot, even the last digit.)
			let first = index
			while index < limit, bytes[index].isDigit { index += 1 }
			let digits = index
			index += 1
			if !skipSpace() {
				index = digits
				guard digits - first > 1, skipSpace() else { return }
			}
		} else {
			guard bytes[index] == Byte.minus || bytes[index] == Byte.plus || bytes[index] == Byte.star else { return }
			index += 1
			guard skipSpace() else { return }
		}
		guard index + 2 < limit, bytes[index] == Byte.open, bytes[index + 2] == Byte.close else { return }
		let mark = bytes[index + 1]
		guard mark == Byte.space || mark | 0x20 == UInt8(ascii: "x") else { return }
		index += 3
		guard skipSpace() else { return }
		blocks[item].flags.insert(.task)
		blocks[item].flags.remove(.checked)
		var at = start
		while at + 2 < limit {
			if bytes[at] == Byte.open, bytes[at + 1] | 0x20 == UInt8(ascii: "x"), bytes[at + 2] == Byte.close {
				blocks[item].flags.insert(.checked)
				break
			}
			at += 1
		}
		advance(bytes: 3)
	}

	// MARK: Tables

	private struct Cell { var from: Int, to: Int, start: Int }

	/// The cells of a line from `from` on; nil if it is no row. `isIndented`: white space before that is part of it.
	private func rowCells(_ from: Int, isIndented: Bool = false) -> [Cell]? {
		var cells: [Cell] = [], index = from
		func skipSpace() { while index < limit, Byte.isWideSpace(bytes[index]) { index += 1 } }
		guard index < limit else { return nil }
		let beginsWithPipe = bytes[index] == Byte.pipe && !isIndented
		if beginsWithPipe { index += 1 }
		/// Where the text of the cell and the white space before it begin.
		var afterPipe = index
		if beginsWithPipe { skipSpace() }
		while index < limit {
			let first = index
			while index < limit, bytes[index] != Byte.pipe || (index > first && bytes[index - 1] == Byte.backslash) { index += 1 }
			// Only white space after the last `|` is no cell; that has been skipped.
			let begin = cells.isEmpty && !beginsWithPipe ? from : afterPipe
			if cells.count >= Self.mostCells { return nil }
			cells.append(Cell(from: first, to: index, start: begin))
			guard index < limit else { break }
			index += 1
			afterPipe = index
			skipSpace()
		}
		return cells.isEmpty ? nil : cells
	}

	/// Whether `rowCells` has any for this line.
	private func isRow() -> Bool {
		if limit - firstNonspace > Self.mostCells { return rowCells(firstNonspace) != nil }
		var index = firstNonspace
		if byte(index) == Byte.pipe {
			index += 1
			while index < limit, Byte.isWideSpace(bytes[index]) { index += 1 }
		}
		return index < limit
	}

	/// `| --- | :-: |` under the last line of the paragraph makes that line the head of a table, which is returned.
	private mutating func beginTable(_ paragraph: Int) -> Int? {
		guard !blocks[paragraph].flags.contains(.isNoTable), let alignments = tableAlignments() else { return nil }
		// The head, looked at as the line that it was.
		var cells: [Cell]?, head = MarkdownLine(0..<0)
		if blocks[paragraph].lineCount > 0 {
			head = lines[blocks[paragraph].lines.upperBound - 1]
			let saved = limit
			limit = longestLine.map { min(head.range.upperBound, head.range.lowerBound + $0) } ?? head.range.upperBound
			cells = rowCells(head.range.lowerBound, isIndented: head.spaces > 0)
			limit = saved
		}
		guard let cells, cells.count == alignments.count else {
			blocks[paragraph].flags.insert(.isNoTable)
			return nil
		}
		// Places in the head count from the start of the paragraph, over everything that stands before it.
		var length = 0
		for line in lines[blocks[paragraph].lines] { length += line.range.count + Int(line.spaces) + 1 }
		let headStart = length - 1 - head.range.count - Int(head.spaces)
		let column = Int(blocks[paragraph].startColumn), row = blocks[paragraph].startLine
		var table = paragraph
		if blocks[paragraph].lineCount > 1 {
			// What stands before the head stays a paragraph.
			append(blocks[paragraph])
			table = blocks.count - 1
			if current == paragraph { current = table }
			blocks[paragraph].lineCount -= 1
			blocks[paragraph].flags = .aboveTable
			(blocks[paragraph].startLine, blocks[paragraph].startColumn, blocks[paragraph].endLine, blocks[paragraph].endColumn) = (0, 0, 0, 0)
		}
		blocks[table].kind = .table
		blocks[table].lineCount = 0
		blocks[table].begin = head.from
		blocks[table].amount = Int32(cells.count)
		var block = Block(
			kind: .row, parentIndex: Int32(truncatingIfNeeded: table), begin: head.from, startLine: row,
			startColumn: Int32(truncatingIfNeeded: column), endLine: row, endColumn: Int32(truncatingIfNeeded: column + length - 2))
		block.flags = .head
		append(block)
		let headRow = blocks.count - 1, shift = column + headStart + Int(head.spaces) - head.range.lowerBound
		for (index, cell) in cells.enumerated() {
			addCell(
				cell, to: headRow, alignments[index], startColumn: cell.start == head.range.lowerBound ? column + headStart : shift + cell.start,
				endColumn: shift + max(cell.from, cell.to - 1), line: row)
		}
		emptyCells = 0
		self.alignments = alignments
		goToEnd()
		return table
	}
	private var alignments: [Block.Alignment] = []
	private var emptyCells = 0

	/// The line under the head of a table.
	private func tableAlignments() -> [Block.Alignment]? {
		let first = byte(firstNonspace)
		guard first == Byte.pipe || first == Byte.minus || first == Byte.colon || Byte.isWideSpace(first) else { return nil }
		var found: [Block.Alignment] = [], index = firstNonspace
		/// False if there is something else among the spaces: then a colon next to it says nothing.
		func skipSpace() -> Bool {
			let from = index
			while index < limit, Byte.isWideSpace(bytes[index]) { index += 1 }
			return !bytes[from..<index].contains { !Byte.isSpace($0) }
		}
		// (Those after a pipe do not count.)
		var isAfterPipe = first == Byte.pipe
		if first == Byte.pipe { index += 1 }
		while true {
			var isLeft = skipSpace() || isAfterPipe
			if byte(index) == Byte.colon { index += 1 } else { isLeft = false }
			let length = run(index, of: Byte.minus)
			guard length > 0 else { return nil }
			index += length
			var isRight = byte(index) == Byte.colon
			if isRight { index += 1 }
			if !skipSpace() { isRight = false }
			found.append(isLeft ? (isRight ? .center : .left) : isRight ? .right : .none)
			if index >= limit { break }
			guard bytes[index] == Byte.pipe else { return nil }
			index += 1
			isAfterPipe = true
			let after = index
			_ = skipSpace()
			if index >= limit { break }
			index = after
		}
		return found.count >= Self.mostCells ? nil : found
	}

	private mutating func addRow(to table: Int) -> Int? {
		guard emptyCells <= Self.mostEmptyCells else { return nil }
		let column = Int(blocks[table].startColumn)
		guard let cells = rowCells(firstNonspace) else { return nil }
		let row = add(.row, to: table, column: column)
		let count = Int(blocks[table].amount), shift = column - firstNonspace
		if listsCells { for (index, cell) in cells.prefix(count).enumerated() {
			addCell(
				cell, to: row, index < alignments.count ? alignments[index] : .none, startColumn: shift + cell.start,
				endColumn: shift + max(cell.from, cell.to - 1), line: number)
		} }
		if cells.count < count {
			if listsCells {
				for _ in cells.count..<count { addCell(nil, to: row, .none, startColumn: 0, endColumn: 0, line: number) }
			}
			emptyCells += count - cells.count
		}
		goToEnd()
		return row
	}

	private mutating func addCell(_ cell: Cell?, to row: Int, _ alignment: Block.Alignment, startColumn: Int, endColumn: Int, line: Int32) {
		var block = Block(
			kind: .cell, detail: alignment.rawValue, parentIndex: Int32(truncatingIfNeeded: row),
			begin: Int32(truncatingIfNeeded: cell?.from ?? firstNonspace), startLine: line, startColumn: Int32(truncatingIfNeeded: startColumn),
			endLine: line, endColumn: Int32(truncatingIfNeeded: endColumn))
		block.firstLine = Int32(truncatingIfNeeded: lines.count)
		if let cell {
			var (from, to) = (cell.from, cell.to)
			while from < to, Byte.isSpace(bytes[from]) { from += 1 }
			while to > from, Byte.isSpace(bytes[to - 1]) { to -= 1 }
			if from < to {
				lines.append(MarkdownLine(from..<to))
				block.lineCount = 1
			}
		}
		append(block)
	}

	// MARK: Addresses by name

	/// Takes the lines `[name]: address "title"` from the start of a paragraph. False if nothing else is in it.
	private mutating func takeAddresses(_ paragraph: Int) -> Bool {
		let own = blocks[paragraph].lines
		guard let first = lines[own].first else { return false }
		let start = first.range.lowerBound
		guard first.spaces == 0, first.range.count > 0,
			bytes[start] == Byte.open || (bytes[start] == Byte.caret && first.range.count > 1 && bytes[start + 1] == Byte.open)
		else { return true }
		var text = MarkdownText.joinWhole(bytes, lines[own])
		text.append(Byte.newline)
		var at = 0, taken = 0
		while at < text.count, let (address, end) = MarkdownText.addressLine(text, at, offset: Int(lines[own.lowerBound + taken].from)) {
			names.add(address: address)
			for index in at..<end where text[index] == Byte.newline { taken += 1 }
			at = end
		}
		blocks[paragraph].firstLine += Int32(truncatingIfNeeded: taken)
		blocks[paragraph].lineCount -= Int32(truncatingIfNeeded: taken)
		return text[at...].contains { !Byte.isBlank($0) && $0 != Byte.newline }
	}
}

// MARK: - What is open

extension MarkdownBlockParser {
	/// What the next line depends on, if no paragraph is open.
	var state: [MarkdownState.Open] {
		var path: [MarkdownState.Open] = [], index = current
		while index > 0 {
			let block = blocks[index]
			let isCode = block.kind == .code && block.flags.contains(.fenced)
			if isCode || block.kind == .list || block.kind == .item || block.kind == .quote || block.kind == .footnote
				|| block.kind == .html || block.kind == .table
			{
				path.append(MarkdownState.Open(
					kind: block.kind, sign: block.kind == .list ? block.sign : block.detail, amount: block.kind == .list ? 0 : block.amount,
					hasContent: path.isEmpty && block.kind == .item && block.lastChildIndex >= 0))
			}
			index = Int(block.parentIndex)
		}
		path.reverse()
		return path
	}

	var isParagraphOpen: Bool { blocks[current].kind == .paragraph }

	private mutating func open(_ state: MarkdownState) {
		for open in state.open {
			var block = Block(
				kind: open.kind, detail: open.kind == .list ? 0 : open.sign, sign: open.kind == .list ? open.sign : 0, amount: open.amount,
				parentIndex: Int32(truncatingIfNeeded: current), begin: 0, startLine: 0, startColumn: 1, endLine: 0, endColumn: 0)
			block.flags = open.kind == .code ? [.open, .fenced] : .open
			append(block)
			current = blocks.count - 1
			if open.hasContent {
				append(Block(
					kind: .rule, parentIndex: Int32(truncatingIfNeeded: current), begin: 0, startLine: 0, startColumn: 1, endLine: 0, endColumn: 0))
			}
		}
	}
}

// MARK: - Raw HTML

extension MarkdownBlockParser {
	/// The tags that begin a block wherever they stand.
	private static let blockTags: WordSet = [
		"address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col", "colgroup",
		"dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame",
		"frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link",
		"main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup", "option", "p", "param", "section", "source",
		"summary", "table", "tbody", "td", "tfoot", "th", "thead", "title", "tr", "track", "ul",
	]
	private static let rawTags: WordSet = ["script", "pre", "style", "textarea"]

	private func tagName(_ from: Int) -> [UInt8] {
		var end = from
		while end < limit, end - from < 12, bytes[end].isLetter || bytes[end].isDigit { end += 1 }
		return asciiLowercased(bytes[from..<end])
	}

	private func has(_ text: StaticString, at index: Int) -> Bool {
		guard index + text.utf8CodeUnitCount <= limit else { return false }
		return text.withUTF8Buffer { wanted in
			for offset in 0..<wanted.count where bytes[index + offset] != wanted[offset] { return false }
			return true
		}
	}

	/// 1...7, as the specification numbers them, for a `<` at the first nonspace.
	private func htmlKind(isInParagraph: Bool) -> UInt8? {
		let at = firstNonspace + 1
		switch byte(at) {
		case Byte.bang:
			if has("--", at: at + 1) { return 2 }
			if (65...90).contains(byte(at + 1)) { return 4 }
			return byte(at + 1) == Byte.open && byte(at + 7) == Byte.open && at + 8 <= limit
				&& asciiLowercased(bytes[at + 2..<at + 7]).equals("cdata") ? 5 : nil
		case Byte.question: return 3
		default: break
		}
		let isClosing = byte(at) == Byte.slash, name = tagName(at + (isClosing ? 1 : 0))
		if !name.isEmpty {
			let after = at + (isClosing ? 1 : 0) + name.count, next = byte(after)
			let endsHere = Byte.isWideSpace(next) || next == Byte.greater
			if !isClosing, endsHere, Self.rawTags.contains(name[...]) { return 1 }
			if endsHere || (next == Byte.slash && byte(after + 1) == Byte.greater), Self.blockTags.contains(name[...]) { return 6 }
		}
		// Any other tag, if it is alone in its line and no paragraph is open.
		guard !isInParagraph, let end = MarkdownInlineParser.tagEnd(bytes, at, limit) else { return nil }
		for index in end..<limit where !Byte.isBlank(bytes[index]) && bytes[index] != 12 { return nil }
		return 7
	}

	/// Whether the block ends in this line.
	private func endsHTML(_ kind: UInt8) -> Bool {
		guard kind < 6 else { return false }
		var index = firstNonspace
		while index < limit {
			switch kind {
			case 1:
				if bytes[index] == Byte.less, byte(index + 1) == Byte.slash {
					let name = tagName(index + 2)
					if Self.rawTags.contains(name[...]), byte(index + 2 + name.count) == Byte.greater { return true }
				}
			case 2: if bytes[index] == Byte.minus, has("-->", at: index) { return true }
			case 3: if bytes[index] == Byte.question, byte(index + 1) == Byte.greater { return true }
			case 4: if bytes[index] == Byte.greater { return true }
			default: if bytes[index] == Byte.close, has("]]>", at: index) { return true }
			}
			index += 1
		}
		return false
	}
}
