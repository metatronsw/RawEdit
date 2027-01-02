#if canImport(RawEditText)
import RawEditText
import RawEditHighlight
#endif

/// What tells which lines belong together: for folding them, and for showing at the top of the view what the lines
/// below are part of.
public enum TextStructure: Sendable {
	/// Nothing: plain text.
	case none
	/// Lines belong to the last line before them that is indented less. What can be folded is between brackets, where the
	/// kind of text has them: see `Editor.blockRules`.
	case indentation
	/// To the heading before them (Markdown, as far as the index of its blocks has got).
	case headings

	/// Text that is not written in blocks.
	private static let plainEndings = ["txt", "text", "log", "csv", "tsv", "srt", "sub", "lst", "nfo", "rtf"]

	static func of(path: String?, language: CodeLanguageKind?) -> TextStructure {
		if language == .markdown { return .headings }
		if language != nil { return .indentation }
		guard let path else { return .none }
		let name = Array(path.utf8)
		guard let dot = name.lastIndex(of: 0x2E), name.lastIndex(of: 0x2F).map({ $0 + 1 < dot }) ?? (dot > 0) else {
			return CommentStyle.of(path: path, language: nil) == nil ? .none : .indentation
		}
		let ending = name[(dot + 1)...].map { (0x41...0x5A).contains($0) ? $0 | 0x20 : $0 }
		return plainEndings.contains { Array($0.utf8) == ending } ? .none : .indentation
	}
}

/// Lines that are folded away. Each range begins after the line feed of the line that stays, and ends where the next
/// line in view begins. They can be inside of each other: what is in a folded part keeps its own folds.
struct Folds: Sendable, Equatable {
	/// By where they begin.
	private(set) var all: [Range<Int>] = []
	/// What is out of view: the outermost ones.
	private(set) var hidden: [Range<Int>] = []

	var isEmpty: Bool { all.isEmpty }

	private mutating func update() {
		hidden.removeAll(keepingCapacity: true)
		for range in all {
			if let last = hidden.last, range.lowerBound < last.upperBound {
				if range.upperBound > last.upperBound { hidden[hidden.count - 1] = last.lowerBound..<range.upperBound }
			} else {
				hidden.append(range)
			}
		}
	}

	mutating func add(_ range: Range<Int>) {
		guard !range.isEmpty, !all.contains(where: { $0.lowerBound == range.lowerBound }) else { return }
		all.insert(range, at: all.firstIndex { $0.lowerBound > range.lowerBound } ?? all.count)
		update()
	}

	mutating func set(_ ranges: [Range<Int>]) {
		all = ranges
		update()
	}

	mutating func remove(from start: Int) {
		all.removeAll { $0.lowerBound == start }
		update()
	}

	/// Brings into view what is at `offset`. True if it was not.
	mutating func open(at offset: Int) -> Bool {
		guard hidden.part(holding: offset) != nil else { return false }
		all.removeAll { $0.contains(offset) }
		update()
		return true
	}

	mutating func removeAll() {
		all = []
		hidden = []
	}

	/// What an edit reaches into is unfolded, the rest moves with its text. Nil: some other change from `offset` on.
	/// `isInLine`: no line feed comes before `offset`; then a part that ended there, with the document, has more to it now.
	/// Returns whether anything was unfolded.
	mutating func edited(at offset: Int, removed: Int?, inserted: Int?, isInLine: Bool) -> Bool {
		guard !all.isEmpty else { return false }
		let count = all.count
		guard let removed, let inserted else {
			all.removeAll { $0.upperBound > offset }
			update()
			return all.count < count
		}
		let end = offset + removed, shift = inserted - removed
		var kept: [Range<Int>] = []
		for range in all {
			if range.upperBound < offset || (range.upperBound == offset && !isInLine) {
				kept.append(range)
			} else if end < range.lowerBound || (end == range.lowerBound && removed == 0) {
				// (A line feed that is typed at the end of the line that stays comes before its own.)
				kept.append(range.lowerBound + shift..<range.upperBound + shift)
			}
		}
		all = kept
		update()
		return all.count < count
	}
}

extension Array where Element == Range<Int> {
	/// Of sorted ranges that do not overlap, the one with `offset` in it.
	func part(holding offset: Int) -> Range<Int>? {
		guard !isEmpty else { return nil }
		var low = 0, high = count
		while low < high {
			let mid = (low + high) >> 1
			if self[mid].upperBound <= offset { low = mid + 1 } else { high = mid }
		}
		return low < count && self[low].lowerBound <= offset ? self[low] : nil
	}

	/// The one that ends at `offset`.
	func part(endingAt offset: Int) -> Range<Int>? {
		guard !isEmpty, offset > 0, let part = part(holding: offset - 1), part.upperBound == offset else { return nil }
		return part
	}
}

/// The lines that some line is part of, from the outermost on, by where they start.
struct Nesting {
	struct Header: Equatable {
		var start: Int
		var indent: Int
		/// The line to show for it: of a list of parameters over several lines that ends in `) {`, its first one.
		var shown: Int
	}

	/// What is known of some lines: what they are part of, by their start.
	private var known: [Int: [Header]] = [:]
	/// How far back is looked for the outermost line.
	static let reach = 1 << 20

	mutating func removeAll() { known.removeAll() }

	/// Puts one more line under `open`, the ones it may be part of; those it is not are taken away.
	private static func enter(_ line: LineStart, _ open: inout [Header], skipsHash: Bool) {
		guard line.indent >= 0, !(skipsHash && line.kind == .hash) else { return }
		var shown = line.start
		while let last = open.last, last.indent >= line.indent {
			if last.indent == line.indent, line.kind == .parenthesis || line.kind == .opener { shown = last.shown }
			open.removeLast()
		}
		open.append(Header(start: line.start, indent: line.indent, shown: shown))
	}

	/// What `line` is part of, given what the line before it left open.
	private static func around(_ line: LineStart, _ open: [Header]) -> [Header] {
		// The end of a block belongs to it.
		let indent = line.kind == .closer || line.kind == .parenthesis ? line.indent + 1 : line.indent
		return open.filter { $0.indent < indent }
	}

	/// For the line that starts at `start`.
	mutating func headers(of start: Int, in snapshot: TextSnapshot, tabWidth: Int, skipsHash: Bool) throws -> [Header] {
		// The line itself, or for an empty one what comes next.
		var scanner = LineScanner(snapshot, from: start, limit: start + (64 << 10), tabWidth: tabWidth)
		var wanted: LineStart?
		for _ in 0..<64 {
			guard let line = try scanner.next() else { break }
			if line.indent >= 0, !(skipsHash && line.kind == .hash) {
				wanted = line
				break
			}
		}
		guard let wanted, wanted.indent > 0 || wanted.kind == .closer || wanted.kind == .parenthesis else { return [] }

		// Back to a line that is known, or that is part of nothing.
		var passed: [LineStart] = []
		var open: [Header] = []
		var end = start
		search: while end > 0, start - end < Nesting.reach {
			let lines = try LineScanner.lines(before: end, in: snapshot, tabWidth: tabWidth, chunk: end == start ? 4 << 10 : 64 << 10)
			guard let first = lines.first else { break }
			for line in lines.reversed() {
				passed.append(line)
				if let found = known[line.start] {
					open = found
					break search
				}
				if line.indent == 0, line.kind == .plain || line.kind == .closer { break search }
			}
			end = first.start
		}
		if known.count > 4096 { known.removeAll() }
		for (index, line) in passed.reversed().enumerated() {
			if index % 32 == 31 { known[line.start] = open }
			Nesting.enter(line, &open, skipsHash: skipsHash)
		}
		// What is open before the line, whatever it is itself.
		known[start] = open
		return Nesting.around(wanted, open)
	}
}

extension Editor {
	/// A `#` at the start of a line is for the compiler, and not indented with the rest.
	private var skipsHash: Bool { hashIsForCompiler }

	/// The start of the line that a row in the cache belongs to; nil if it is not known.
	func lineStart(ofRow index: Int) throws -> Int? {
		var index = index
		while index > 0, !cache[index].startsLine { index -= 1 }
		if cache[index].startsLine { return cache[index].start }
		switch try document.snapshot().lineFeed(before: cache[index].start, directScan: 64 << 10) {
		case .found(let feed): return feed + 1
		case .none: return 0
		case .unknown: return nil
		}
	}

	/// The lines that the line at `start` is part of, from the outermost on.
	func headers(of start: Int) throws -> [Int] {
		switch structure {
		case .none: return []
		case .indentation:
			return try nesting.headers(of: start, in: document.snapshot(), tabWidth: tabWidth, skipsHash: skipsHash).map { $0.shown }
		case .headings:
			let marks = headingMarks
			var found: [Int] = []
			var level = 7
			for mark in marks.reversed() where mark.offset <= start && Int(mark.level) < level {
				// The heading itself is not part of its own section.
				level = Int(mark.level)
				if mark.offset < start { found.append(mark.offset) }
				if level == 1 { break }
			}
			return found.reversed()
		}
	}

	/// The lines to keep at the top of the view when it begins with the row at `top`: what the first row below them is
	/// part of.
	func pinned(from top: Int) throws -> [Int] {
		guard mode == .text, pinnedLines > 0, structure != .none, height >= 6, cache[top].start > 0 || topShift > 0 else { return [] }
		let most = min(pinnedLines, height / 3)
		var count = 0
		while top + count < cache.count {
			guard let start = try lineStart(ofRow: top + count) else { return [] }
			let all = try headers(of: start)
			if min(all.count, most) <= count { return Array(all.prefix(most)) }
			count += 1
		}
		return []
	}

	/// The place in `headingMarks` of the heading that starts there.
	private func heading(at start: Int) -> Int? {
		let marks = headingMarks
		var low = 0, high = marks.count
		while low < high {
			let mid = (low + high) >> 1
			if marks[mid].offset < start { low = mid + 1 } else { high = mid }
		}
		return low < marks.count && marks[low].offset == start ? low : nil
	}

	// MARK: Folding

	/// What would be folded under the line that starts at `start`; nil if nothing belongs to it.
	func foldable(at start: Int) throws -> Range<Int>? {
		let snapshot = document.snapshot()
		switch structure {
		case .none: return nil
		case .headings:
			let marks = headingMarks
			guard let index = heading(at: start) else { return nil }
			guard case .found(let feed) = try snapshot.lineFeed(atOrAfter: start, directScan: 64 << 10) else { return nil }
			let next = marks[(index + 1)...].first { $0.level <= marks[index].level }
			let end = next?.offset ?? snapshot.count
			return feed + 1 < end ? feed + 1..<end : nil
		case .indentation:
			if let rules = blockRules { return try foldableBlock(at: start, rules) }
			var scanner = LineScanner(snapshot, from: start, limit: start + foldLimit, tabWidth: tabWidth)
			guard let head = try scanner.next(), head.indent >= 0, head.end - head.start <= longLineLimit else { return nil }
			var end = head.end
			while true {
				guard let line = try scanner.next() else {
					guard scanner.position >= snapshot.count else {
						notice = CodedText(.tooLargeToFold)
						return nil
					}
					break
				}
				guard line.indent >= 0, !(skipsHash && line.kind == .hash) else { continue }
				if line.indent <= head.indent {
					// The line that closes it stays, right below.
					if end > head.end, line.kind == .closer || line.kind == .parenthesis { end = line.start }
					break
				}
				end = line.end
			}
			return end > head.end ? head.end..<end : nil
		}
	}

	/// Whether anything belongs to the line; looks no further than the next line that has text.
	func isFoldable(at start: Int, in snapshot: TextSnapshot) throws -> Bool {
		if structure == .headings { return heading(at: start) != nil }
		if let rules = blockRules { return try beginsBlock(at: start, rules) }
		var scanner = LineScanner(snapshot, from: start, limit: start + (16 << 10), tabWidth: tabWidth, chunk: 512)
		guard let head = try scanner.next(), head.indent >= 0, !(skipsHash && head.kind == .hash) else { return false }
		while let line = try scanner.next() {
			if line.indent >= 0, !(skipsHash && line.kind == .hash) { return line.indent > head.indent }
		}
		return false
	}

	/// Folds what belongs to the line at `offset`, or unfolds it. For a line that nothing belongs to, what it is part
	/// of itself (not with `exactly`).
	@discardableResult
	public func toggleFold(at offset: Int, exactly: Bool = false) throws -> Bool {
		guard mode == .text else { return false }
		sync()
		guard let line = try lineBounds(offset..<offset, snapshot: document.snapshot()) else { return false }
		var start = line.lowerBound
		if case .found(let feed) = try document.snapshot().lineFeed(atOrAfter: start, directScan: 64 << 10),
			let fold = folds.all.first(where: { $0.lowerBound == feed + 1 })
		{
			folds.remove(from: fold.lowerBound)
			try reveal()
			return true
		}
		var range = try foldable(at: start)
		if range == nil, !exactly, notice == nil {
			var around: [Int] = []
			if let rules = blockRules {
				for part in try scan(at: start, rules).open { around.append(part.line) }
				if let line = try lineOfBlock(headedBy: start, rules) { around.append(line) }
			} else {
				around = try headers(of: start)
			}
			for header in around.reversed() {
				range = try foldable(at: header)
				start = header
				if range != nil { break }
			}
		}
		guard let range else {
			if notice == nil { notice = CodedText(.nothingToFold) }
			return false
		}
		folds.add(range)
		leaveFolds(forward: false)
		try reveal()
		return true
	}

	/// Folds everything that can be, or unfolds all.
	public func foldAll(_ isFolded: Bool) throws {
		guard mode == .text else { return }
		sync()
		guard isFolded else {
			folds.removeAll()
			try reveal()
			return
		}
		guard structure != .none else {
			notice = CodedText(.nothingToFold)
			return
		}
		guard document.count <= foldLimit else {
			notice = CodedText(.tooLargeToFold)
			return
		}
		var all: [Range<Int>] = []
		if structure == .headings {
			for mark in headingMarks { if let range = try foldable(at: mark.offset) { all.append(range) } }
		} else if let rules = blockRules {
			all = try allFoldableBlocks(rules)
		} else {
			// In one pass: a line closes what is open above it and not indented less.
			var open: [(indent: Int, head: Int, last: Int)] = []
			func close(_ line: LineStart?) {
				let indent = line?.indent ?? 0
				while let last = open.last, last.indent >= indent {
					open.removeLast()
					var end = last.last
					if end > last.head, let line, line.indent == last.indent, line.kind == .closer || line.kind == .parenthesis { end = line.start }
					if end > last.head { all.append(last.head..<end) }
					if !open.isEmpty { open[open.count - 1].last = max(open[open.count - 1].last, last.last) }
				}
			}
			var scanner = LineScanner(document.snapshot(), from: 0, limit: document.count, tabWidth: tabWidth)
			while let line = try scanner.next() {
				guard line.indent >= 0, !(skipsHash && line.kind == .hash) else { continue }
				close(line)
				if !open.isEmpty { open[open.count - 1].last = line.end }
				open.append((line.indent, line.end, line.end))
			}
			close(nil)
			all.sort { $0.lowerBound < $1.lowerBound }
		}
		folds.set(all)
		leaveFolds(forward: false)
		try reveal()
	}

	/// How many parts of the text are folded.
	public var foldCount: Int { folds.all.count }

	/// A cursor that got into a folded part goes on to where it ends, or back to the line that stands for it.
	func leaveFolds(forward: Bool) {
		guard let fold = try? TextLayout.hiddenPart(document.snapshot(), folds.hidden, at: cursor) else { return }
		if forward, fold.upperBound < document.count || (try? document.bytes(in: document.count - 1..<document.count)) == [0x0A] {
			placeCursor(fold.upperBound)
			return
		}
		let end = (try? document.bytes(in: max(fold.lowerBound - 2, 0)..<fold.lowerBound)) ?? []
		placeCursor(fold.lowerBound - max(Editor.lineEndLength(end), 1))
	}
}
