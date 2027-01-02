#if canImport(RawEditText)
import RawEditText
import RawEditHighlight
#endif

extension Editor {
	/// A block whose end has not been seen yet, while the lines in view are gone through.
	private struct OpenBlock {
		var start: Int
		/// Its indentation, or the level of its heading.
		var rank: Int
		var row: Int
		var beginsAbove = false
		/// Something belongs to it.
		var hasContent = false
		var isFolded = false
		/// The one that this line closes, if it opens none itself; a place in the list of those that were found.
		var closes: Int?
	}

	/// Which lines in view belong together, for `FoldingStyle.ribbon`. Reads the start of each line in view and of the
	/// next one below; what the first is part of is known from `Nesting`.
	func blocks(from top: Int, rows: Int) throws -> [Frame.Block] {
		guard mode == .text, structure != .none, top < cache.count, let first = try lineStart(ofRow: top) else { return [] }
		let found: [Frame.Block]
		if structure == .headings {
			found = try blocksOfHeadings(from: top, rows: rows, first: first)
		} else if let rules = blockRules {
			found = try blocksOfBrackets(from: top, rows: rows, first: first, rules)
		} else {
			found = try blocksOfLines(from: top, rows: rows, first: first)
		}
		// The outer ones first.
		return found.sorted { $0.level != $1.level ? $0.level < $1.level : $0.rows.lowerBound < $1.rows.lowerBound }
	}

	/// `lastRow`: of the line, as far as it is in view.
	func isFolded(at start: Int, lastRow: Int) throws -> Bool {
		guard !folds.isEmpty, !cache[lastRow].isFolded, !cache[lastRow].endsWithNewline else { return cache[lastRow].isFolded }
		guard case .found(let feed) = try document.snapshot().lineFeed(atOrAfter: start, directScan: 64 << 10) else { return false }
		return folds.hidden.part(holding: feed + 1)?.lowerBound == feed + 1
	}

	private func blocksOfLines(from top: Int, rows: Int, first: Int) throws -> [Frame.Block] {
		let snapshot = document.snapshot()
		let bottom = min(top + rows, cache.count)
		var found: [Frame.Block] = []
		var open: [OpenBlock] = []
		for header in try nesting.headers(of: first, in: snapshot, tabWidth: tabWidth, skipsHash: hashIsForCompiler) {
			open.append(OpenBlock(start: header.start, rank: header.indent, row: 0, beginsAbove: true, hasContent: true))
		}
		// A view that begins with the end of a block: there may be nothing in it, or it is folded.
		if let last = open.last {
			var scanner = LineScanner(snapshot, from: last.start, limit: last.start + (16 << 10), tabWidth: tabWidth, chunk: 512)
			if let head = try scanner.next(), folds.hidden.part(holding: head.end)?.lowerBound == head.end { open[open.count - 1].isFolded = true }
			while let line = try scanner.next() {
				if line.start == first { open[open.count - 1].hasContent = false }
				if line.start >= first || (line.indent >= 0 && !(hashIsForCompiler && line.kind == .hash)) { break }
			}
		}
		// Where the last line with text ended.
		var end = 0

		func close(_ line: LineStart?) -> Int? {
			var closed: Int?
			let indent = line?.indent ?? 0
			while let block = open.last, block.rank >= indent {
				open.removeLast()
				guard block.hasContent else {
					if let other = block.closes { found[other].rows = found[other].rows.lowerBound..<max(end, found[other].rows.upperBound) }
					continue
				}
				if block.rank == indent, let line, line.kind == .closer || line.kind == .parenthesis { closed = found.count }
				found.append(Frame.Block(
					start: block.start, rows: block.row..<max(end, block.row), level: open.count, beginsAbove: block.beginsAbove,
					isFolded: block.isFolded))
			}
			return closed
		}

		var index = top
		while index < bottom {
			var last = index
			while last + 1 < bottom, !cache[last + 1].startsLine { last += 1 }
			let start = index == top ? first : cache[index].start
			// (No more of a long line than its start.)
			var scanner = LineScanner(snapshot, from: start, limit: start + (64 << 10), tabWidth: tabWidth, chunk: 512)
			if let line = try scanner.next(headOnly: true), line.indent >= 0, !(hashIsForCompiler && line.kind == .hash) {
				let closed = close(line)
				if !open.isEmpty { open[open.count - 1].hasContent = true }
				let isFolded = try isFolded(at: start, lastRow: last)
				open.append(OpenBlock(
					start: start, rank: line.indent, row: index - top, beginsAbove: cache[index].start != start, hasContent: isFolded,
					isFolded: isFolded, closes: closed))
				end = last - top + 1
			}
			index = last + 1
		}

		// What the next line makes of those that are still open.
		var next: LineStart?
		if let last = cache[bottom - 1].isLast ? nil : cache[bottom - 1].end {
			var start: Int? = last
			if bottom < cache.count ? !cache[bottom].startsLine : !cache[bottom - 1].endsWithNewline {
				if case .found(let feed) = try snapshot.lineFeed(atOrAfter: last, directScan: 64 << 10) { start = feed + 1 } else { start = nil }
			}
			if let start {
				var scanner = LineScanner(snapshot, from: start, limit: start + (64 << 10), tabWidth: tabWidth, chunk: 512)
				while next == nil, let line = try scanner.next() {
					if line.indent >= 0, !(hashIsForCompiler && line.kind == .hash) { next = line }
				}
				if next == nil, scanner.position < snapshot.count {
					// A line too long to be read whole.
					var head = LineScanner(snapshot, from: scanner.position, limit: scanner.position + (16 << 10), tabWidth: tabWidth, chunk: 512)
					if let line = try head.next(headOnly: true), line.indent >= 0 { next = line }
				}
			}
		}
		if let next {
			if let last = open.last, last.rank < next.indent { open[open.count - 1].hasContent = true }
			var isCloser = next.kind == .closer || next.kind == .parenthesis
			if isCloser {
				// One that opens another itself is no part of what it closes.
				var scanner = LineScanner(snapshot, from: next.start, limit: next.start + (16 << 10), tabWidth: tabWidth, chunk: 512)
				_ = try scanner.next()
				while let line = try scanner.next() {
					guard line.indent >= 0, !(hashIsForCompiler && line.kind == .hash) else { continue }
					if line.indent > next.indent { isCloser = false }
					break
				}
			}
			for (level, block) in open.enumerated() where block.hasContent && (block.rank < next.indent || (isCloser && block.rank == next.indent)) {
				found.append(Frame.Block(
					start: block.start, rows: block.row..<bottom - top, level: level, beginsAbove: block.beginsAbove, endsBelow: true,
					isFolded: block.isFolded))
			}
			open = open.map { block in
				var block = block
				if block.rank < next.indent || (isCloser && block.rank == next.indent) {
					if block.hasContent { block.closes = nil }
					block.hasContent = false
				}
				return block
			}
		}
		_ = close(nil)
		// (One that ends right above the view, as the first line in it opens another.)
		return found.filter { !$0.rows.isEmpty }
	}

	private func blocksOfHeadings(from top: Int, rows: Int, first: Int) throws -> [Frame.Block] {
		let marks = headingMarks
		let bottom = min(top + rows, cache.count)
		var low = 0, high = marks.count
		while low < high {
			let mid = (low + high) >> 1
			if marks[mid].offset < first { low = mid + 1 } else { high = mid }
		}
		var next = low
		var found: [Frame.Block] = []
		var open: [OpenBlock] = []
		var level = 7
		for mark in marks[..<low].reversed() where Int(mark.level) < level {
			level = Int(mark.level)
			open.append(OpenBlock(start: mark.offset, rank: level, row: 0, beginsAbove: true, hasContent: true))
			if level == 1 { break }
		}
		open.reverse()

		func close(_ rank: Int, at row: Int, endsBelow: Bool) {
			while let block = open.last, block.rank >= rank {
				open.removeLast()
				guard block.hasContent || row > block.row + 1 else { continue }
				found.append(Frame.Block(
					start: block.start, rows: block.row..<max(row, block.row + 1), level: open.count, beginsAbove: block.beginsAbove,
					endsBelow: endsBelow, isFolded: block.isFolded))
			}
		}
		var index = top
		while index < bottom, next < marks.count {
			defer { index += 1 }
			guard cache[index].startsLine || index == top else { continue }
			let start = index == top ? first : cache[index].start
			while next < marks.count, marks[next].offset < start { next += 1 }
			guard next < marks.count, marks[next].offset == start else { continue }
			close(Int(marks[next].level), at: index - top, endsBelow: false)
			var last = index
			while last + 1 < bottom, !cache[last + 1].startsLine { last += 1 }
			let isFolded = try isFolded(at: start, lastRow: last)
			open.append(OpenBlock(
				start: start, rank: Int(marks[next].level), row: index - top, beginsAbove: cache[index].start != start,
				hasContent: isFolded, isFolded: isFolded))
			next += 1
		}
		if !cache[bottom - 1].isLast {
			// One that begins right below ends what it is no part of.
			while next < marks.count, marks[next].offset < cache[bottom - 1].end { next += 1 }
			if next < marks.count, marks[next].offset == cache[bottom - 1].end { close(Int(marks[next].level), at: bottom - top, endsBelow: false) }
			for index in open.indices { open[index].hasContent = true }
			close(0, at: bottom - top, endsBelow: true)
		} else {
			close(0, at: bottom - top, endsBelow: false)
		}
		return found
	}
}
