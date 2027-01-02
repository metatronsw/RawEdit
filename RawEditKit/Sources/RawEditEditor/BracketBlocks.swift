#if canImport(RawEditText)
import RawEditText
#endif

/// The blocks that begin with a `{` and go on over several lines, line by line: what is open, and what a line closes. In a
/// markup they are its elements too, in JSON the lists. Of those that begin in the same line only the outermost counts.
struct BlockScan {
	struct Part: Equatable {
		/// Of the bracket.
		var place: Int
		/// The line it is in, and the one below.
		var line: Int
		var next: Int
		/// Where what it belongs to begins, perhaps some lines before its `{`.
		var statement: Int
	}
	struct Closed {
		var part: Part
		/// The line that closes it.
		var line: Int
		/// How many others it is in.
		var level: Int
		/// The sign that closes it is in that line. (An element without an end of its own ends before it.)
		var isInside: Bool

		/// Without any line in between there is nothing to fold.
		var lines: Range<Int>? { line > part.next ? part.next..<line : nil }
	}

	private var scanner: IndentScanner
	private(set) var open: [Part] = []
	/// What the line that was read last has closed.
	private(set) var closed: [Closed] = []
	/// As it was at each `#if`: what comes after its `#else` stands in place of what came before.
	private var conditions: [(scanner: IndentScanner, open: [Part])] = []
	/// The start of the next line.
	var position: Int

	init(_ rules: IndentRules, from position: Int) {
		scanner = IndentScanner(rules, step: 1)
		scanner.notesPairs = true
		self.position = position
	}

	/// The one that the line read last has opened.
	var opened: Part? {
		guard let last = open.last, last.next == position else { return nil }
		return last
	}

	mutating func read(_ line: BlockReader.Line) {
		closed.removeAll(keepingCapacity: true)
		let bytes = line.bytes
		var text = bytes.startIndex
		while text < bytes.endIndex, bytes[text] == 0x20 || bytes[text] == 0x09 { text += 1 }
		let code = bytes[text...]
		position = line.end
		switch scanner.condition(code) {
		case .begins: conditions.append((scanner, open))
		case .changes: if let last = conditions.last { (scanner, open) = last }
		case .ends: _ = conditions.popLast()
		case .none: break
		}
		scanner.base = line.start - bytes.startIndex
		scanner.read(code, column: text - bytes.startIndex, isKnown: false)
		for pair in scanner.pairs {
			guard pair.open < line.start, let index = open.lastIndex(where: { $0.place == pair.open }) else { continue }
			closed.append(Closed(part: open[index], line: line.start, level: index, isInside: pair.close >= line.start + text - bytes.startIndex))
			open.removeLast(open.count - index)
		}
		scanner.pairs.removeAll(keepingCapacity: true)
		if let (place, statement) = scanner.firstOpen(from: line.start) {
			open.append(Part(place: place, line: line.start, next: line.end, statement: statement))
		}
	}
}

/// Gives the lines of a text one after the other.
struct BlockReader {
	struct Line {
		/// Without its end.
		var bytes: ArraySlice<UInt8>
		var start: Int
		/// After its line feed.
		var end: Int
	}
	/// A longer line is taken for one without brackets.
	static let longest = 256 << 10

	let snapshot: TextSnapshot
	private var window: [UInt8] = []
	private var base = 0
	private var chunk = 16 << 10

	init(_ snapshot: TextSnapshot) { self.snapshot = snapshot }

	/// Nil at the end of the text, and for a line that is too long.
	mutating func line(at start: Int) throws -> Line? {
		guard start < snapshot.count else { return nil }
		if start < base || start >= base + window.count {
			base = start
			window = try snapshot.bytes(in: start..<min(start + chunk, snapshot.count))
			chunk = min(chunk * 2, BlockReader.longest)
		}
		while true {
			let from = start - base
			let feed = window.withUnsafeBufferPointer { bytes in
				var index = from
				while index < bytes.count, bytes[index] != 0x0A { index += 1 }
				return index
			}
			if feed < window.count || base + window.count == snapshot.count {
				var end = feed
				if end > from, window[end - 1] == 0x0D { end -= 1 }
				return Line(bytes: window[from..<end], start: start, end: base + min(feed + 1, window.count))
			}
			guard feed - from < BlockReader.longest else { return nil }
			// The rest of it.
			let more = min(max(chunk, 2 * (feed - from)), BlockReader.longest + 1)
			base = start
			window = try snapshot.bytes(in: start..<min(start + more, snapshot.count))
		}
	}

	/// Goes on over the next line. False at the end of the text.
	mutating func advance(_ scan: inout BlockScan) throws -> Bool {
		if let line = try line(at: scan.position) {
			scan.read(line)
			return true
		}
		guard scan.position < snapshot.count, case .found(let feed) = try snapshot.lineFeed(atOrAfter: scan.position) else { return false }
		scan.position = feed + 1
		return true
	}
}

/// What was open at some lines, in order, so that what is in view can be known without reading everything before it again.
struct KeptScans {
	private(set) var all: [BlockScan] = []
	/// How much is read before a line far into the text whose indentation does not tell where to begin. A jump there, as
	/// when the scroller is dragged, is to be done within a frame.
	static let reach = 64 << 10
	static let spacing = 4 << 10
	static let most = 4096

	mutating func removeAll() { all.removeAll() }

	/// What comes before an edit stays.
	mutating func edited(at offset: Int) {
		while let last = all.last, last.position > offset { all.removeLast() }
	}

	func last(before line: Int) -> BlockScan? {
		var low = 0, high = all.count
		while low < high {
			let mid = (low + high) >> 1
			if all[mid].position <= line { low = mid + 1 } else { high = mid }
		}
		return low > 0 ? all[low - 1] : nil
	}

	mutating func restart(_ scan: BlockScan) { all = [scan] }

	mutating func add(_ scan: BlockScan) {
		guard let last = all.last, scan.position >= last.position + KeptScans.spacing else { return }
		if all.count >= KeptScans.most { all.removeFirst(KeptScans.most / 2) }
		all.append(scan)
	}
}

extension Editor {
	/// For text whose blocks are between brackets; nil where the indentation tells them.
	var blockRules: IndentRules? {
		guard var rules = indentRules else { return nil }
		rules.notesLists = rules.isJSON
		return rules
	}

	/// What is open where the line at `line` begins. Farther into a text than `autoIndentReach`, what began long before it may
	/// not be known.
	func scan(at line: Int, _ rules: IndentRules) throws -> BlockScan {
		let snapshot = document.snapshot()
		var scan: BlockScan
		// From the start of the text as far as that is near, and from there on by themselves: going back and forth between
		// the two forgets neither.
		let isNear = line <= Editor.autoIndentReach
		var kept = isNear ? keptScans : keptScansFarAway
		if let last = kept.last(before: line), isNear || line - last.position <= KeptScans.reach {
			scan = last
		} else {
			scan = BlockScan(rules, from: isNear ? 0 : try startOfScan(for: line, in: snapshot, reach: KeptScans.reach))
			kept.restart(scan)
		}
		var reader = BlockReader(snapshot)
		if scan.position < line {
			// (Not to be copied while it grows.)
			if isNear { keptScans.removeAll() } else { keptScansFarAway.removeAll() }
			while scan.position < line, try reader.advance(&scan) { kept.add(scan) }
			if isNear { keptScans = kept } else { keptScansFarAway = kept }
		}
		return scan
	}

	/// What would be folded under the line.
	func foldableBlock(at start: Int, _ rules: IndentRules) throws -> Range<Int>? {
		var scan = try scan(at: start, rules)
		var reader = BlockReader(document.snapshot())
		guard scan.position == start, try reader.advance(&scan), let part = scan.opened else { return nil }
		while try reader.advance(&scan) {
			for closed in scan.closed where closed.part == part { return closed.lines }
			guard scan.position - start <= foldLimit else {
				notice = CodedText(.tooLargeToFold)
				return nil
			}
		}
		return nil
	}

	/// For a line of the head of a block, before the one with its `{`: that line.
	func lineOfBlock(headedBy start: Int, _ rules: IndentRules) throws -> Int? {
		var scan = try scan(at: start, rules)
		var reader = BlockReader(document.snapshot())
		let end = try reader.line(at: start)?.end ?? start
		for _ in 0..<200 {
			guard try reader.advance(&scan), scan.closed.isEmpty else { return nil }
			if let part = scan.opened { return part.statement < end ? part.line : nil }
		}
		return nil
	}

	/// The same without looking for where it ends.
	func beginsBlock(at start: Int, _ rules: IndentRules) throws -> Bool {
		var scan = try scan(at: start, rules)
		var reader = BlockReader(document.snapshot())
		guard scan.position == start, try reader.advance(&scan), let part = scan.opened, try reader.advance(&scan) else { return false }
		return scan.open.contains(part)
	}

	/// Everything that can be folded.
	func allFoldableBlocks(_ rules: IndentRules) throws -> [Range<Int>] {
		var scan = BlockScan(rules, from: 0)
		var reader = BlockReader(document.snapshot())
		var all: [Range<Int>] = []
		while try reader.advance(&scan) {
			for closed in scan.closed { if let lines = closed.lines { all.append(lines) } }
		}
		all.sort { $0.lowerBound != $1.lowerBound ? $0.lowerBound < $1.lowerBound : $0.upperBound < $1.upperBound }
		// (Both parts of an `#if` can close the same one.)
		var kept: [Range<Int>] = []
		for range in all where kept.last?.lowerBound != range.lowerBound { kept.append(range) }
		return kept
	}

	/// Those in view, for `FoldingStyle.ribbon`. What is folded is stepped over: nothing in it is open behind it.
	func blocksOfBrackets(from top: Int, rows: Int, first: Int, _ rules: IndentRules) throws -> [Frame.Block] {
		struct Shown {
			var place: Int
			var row: Int
			var beginsAbove: Bool
			var isFolded: Bool
		}
		let snapshot = document.snapshot()
		let bottom = min(top + rows, cache.count)
		var scan = try scan(at: first, rules)
		guard scan.position == first else { return [] }
		var reader = BlockReader(snapshot)
		var shown: [Shown] = []
		for part in scan.open where folds.hidden.part(holding: part.line) == nil {
			shown.append(Shown(place: part.place, row: 0, beginsAbove: true, isFolded: folds.hidden.part(holding: part.next)?.lowerBound == part.next))
		}
		var found: [Frame.Block] = []
		func add(_ part: BlockScan.Part, level: Int, to row: Int, endsBelow: Bool = false) {
			guard let one = shown.last(where: { $0.place == part.place }), one.row < row else { return }
			found.removeAll { $0.start == part.line }
			found.append(Frame.Block(
				start: part.line, rows: one.row..<row, level: level, beginsAbove: one.beginsAbove, endsBelow: endsBelow, isFolded: one.isFolded))
		}

		// The last line goes on below the view.
		let isCut = bottom < cache.count ? !cache[bottom].startsLine : !cache[bottom - 1].endsWithNewline && !cache[bottom - 1].isLast
		var index = top
		while index < bottom {
			var last = index
			while last + 1 < bottom, !cache[last + 1].startsLine { last += 1 }
			defer { index = last + 1 }
			let start = index == top ? first : cache[index].start
			guard let line = try reader.line(at: start) else {
				scan.position = cache[last].end
				continue
			}
			scan.read(line)
			let opened = scan.opened
			for closed in scan.closed where closed.lines != nil {
				// A line that opens another one is no part of what it closes.
				let isPart = closed.isInside && opened == nil
				add(closed.part, level: closed.level, to: isPart ? last - top + 1 : index - top, endsBelow: isPart && isCut && last + 1 == bottom)
			}
			if let opened {
				shown.append(Shown(
					place: opened.place, row: index - top, beginsAbove: cache[index].start != start, isFolded: try isFolded(at: start, lastRow: last)))
			}
		}

		// What the next line makes of those that are still open. At the end of the text they are no blocks: nothing closes them.
		if let hidden = folds.hidden.part(holding: scan.position), hidden.lowerBound == scan.position { scan.position = hidden.upperBound }
		guard scan.position < snapshot.count else { return found }
		if let line = try reader.line(at: scan.position) { scan.read(line) }
		let opened = scan.opened
		for closed in scan.closed where closed.lines != nil {
			add(closed.part, level: closed.level, to: bottom - top, endsBelow: isCut || (closed.isInside && opened == nil))
		}
		for (level, part) in scan.open.enumerated() where part != opened { add(part, level: level, to: bottom - top, endsBelow: true) }
		return found
	}
}
