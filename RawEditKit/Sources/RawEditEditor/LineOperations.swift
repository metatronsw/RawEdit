#if canImport(RawEditText)
import RawEditText
#endif

// What is done with whole lines: the ones that the selection touches, or the cursor's. Each is one undo step,
// in the text view only. A folded line counts with everything that is folded under it.

extension Editor {
	/// The lines that the selection (or the cursor) touches, with their line feeds. Nil, with a notice, in the hex
	/// view or where the ends of the line are not known yet.
	func touchedLines() throws -> Range<Int>? {
		guard mode == .text else { return nil }
		sync()
		guard let lines = try lineBounds(selection ?? cursor..<cursor, snapshot: document.snapshot()) else {
			notice = CodedText(.thisLineNotIndexed)
			return nil
		}
		return lines
	}

	/// The same as bytes, if there are not too many to change at once.
	private func touchedText() throws -> (range: Range<Int>, bytes: [UInt8])? {
		guard let lines = try touchedLines() else { return nil }
		guard lines.count <= indentLimit else {
			notice = CodedText(.editTooLargeToChange, ["bytes": .number(lines.count)])
			return nil
		}
		return (lines, try document.bytes(in: lines))
	}

	/// How the line at `offset` ends, or else the one before it: CR LF or LF.
	func lineEnd(near offset: Int) throws -> [UInt8] {
		let snapshot = document.snapshot()
		var feed: Int?
		if case .found(let at) = try snapshot.lineFeed(atOrAfter: offset, directScan: 64 << 10) { feed = at }
		if feed == nil, case .found(let at) = try snapshot.lineFeed(before: offset, directScan: 64 << 10) { feed = at }
		guard let feed, feed > 0, try snapshot.bytes(in: feed - 1..<feed) == [0x0D] else { return [0x0A] }
		return [0x0D, 0x0A]
	}

	/// How many of the last bytes are a line end: 0, 1 or 2.
	static func lineEndLength(_ bytes: [UInt8]) -> Int {
		guard bytes.last == 0x0A else { return 0 }
		return bytes.count > 1 && bytes[bytes.count - 2] == 0x0D ? 2 : 1
	}

	/// The lines without their ends, as places in `bytes`. The end of the last one may be missing.
	static func lines(in bytes: [UInt8]) -> [Range<Int>] {
		var result: [Range<Int>] = []
		var start = 0
		for index in 0..<bytes.count where bytes[index] == 0x0A {
			result.append(start..<(index > start && bytes[index - 1] == 0x0D ? index - 1 : index))
			start = index + 1
		}
		if start < bytes.count { result.append(start..<bytes.count) }
		return result
	}

	static func isBlank(_ bytes: ArraySlice<UInt8>) -> Bool {
		for byte in bytes where byte != 0x20 && byte != 0x09 && byte != 0x0D { return false }
		return true
	}

	/// The spaces and tabs that a line begins with.
	private static func indentation(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
		var end = bytes.startIndex
		while end < bytes.endIndex, bytes[end] == 0x20 || bytes[end] == 0x09 { end += 1 }
		return bytes[bytes.startIndex..<end]
	}

	private static func trimmed(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
		var start = bytes.startIndex, end = bytes.endIndex
		while start < end, bytes[start] == 0x20 || bytes[start] == 0x09 { start += 1 }
		while end > start, bytes[end - 1] == 0x20 || bytes[end - 1] == 0x09 { end -= 1 }
		return bytes[start..<end]
	}

	/// Puts whole lines in front of or behind others; `bytes` end with a line end. At the end of a document whose last
	/// line has none, it goes in front instead. Returns where the first of them begins.
	private func insertLines(_ bytes: [UInt8], at offset: Int) throws -> (start: Int, bytes: [UInt8], at: Int) {
		if offset == document.count, offset > 0, try document.bytes(in: offset - 1..<offset) != [0x0A] {
			let end = try lineEnd(near: offset)
			return (offset + end.count, end + bytes.dropLast(Editor.lineEndLength(bytes)), offset)
		}
		return (offset, bytes, offset)
	}

	// MARK: Removing, copying, pasting

	@discardableResult
	public func deleteLines() throws -> Bool {
		guard var lines = try touchedLines(), !lines.isEmpty || lines.lowerBound > 0 else { return false }
		// The last line has no line end of its own: the one before it goes.
		let hasEnd = try lines.isEmpty ? false : document.bytes(in: lines.upperBound - 1..<lines.upperBound) == [0x0A]
		if !hasEnd, lines.upperBound == document.count, lines.lowerBound > 0 {
			let before = try document.bytes(in: max(lines.lowerBound - 2, 0)..<lines.lowerBound)
			lines = lines.lowerBound - Editor.lineEndLength(before)..<lines.upperBound
			guard !lines.isEmpty else { return false }
			replaceLines(lines, with: [], anchor: nil, cursor: lines.lowerBound)
			try move(.lineStart)
			return true
		}
		replaceLines(lines, with: [], anchor: nil, cursor: lines.lowerBound)
		try reveal()
		return true
	}

	/// The whole lines into `clipboard`, always with a line end. Nil if there is nothing to copy.
	@discardableResult
	public func copyLines() throws -> [UInt8]? {
		guard let lines = try touchedLines() else { return nil }
		guard lines.count <= Editor.clipboardLimit else {
			notice = CodedText(.editTooLargeToCopy, ["bytes": .number(lines.count)])
			return nil
		}
		var bytes = try document.bytes(in: lines)
		if Editor.lineEndLength(bytes) == 0 { bytes += try lineEnd(near: lines.lowerBound) }
		clipboard = bytes
		return bytes
	}

	/// The clipboard as lines of their own, below the touched ones.
	public func pasteLines() throws {
		guard !clipboard.isEmpty, let lines = try touchedLines() else { return }
		var new = clipboard
		if Editor.lineEndLength(new) == 0 { new += try lineEnd(near: lines.lowerBound) }
		let (start, bytes, at) = try insertLines(new, at: lines.upperBound)
		replaceLines(at..<at, with: bytes, anchor: nil, cursor: start)
		try reveal()
	}

	/// The clipboard in place of the touched lines.
	public func overwriteLines() throws {
		guard !clipboard.isEmpty, let lines = try touchedLines() else { return }
		let tail = try document.bytes(in: max(lines.upperBound - 2, lines.lowerBound)..<lines.upperBound)
		let end = lines.upperBound - Editor.lineEndLength(tail)
		replaceLines(
			lines.lowerBound..<end, with: Array(clipboard.dropLast(Editor.lineEndLength(clipboard))), anchor: nil,
			cursor: lines.lowerBound)
		try reveal()
	}

	/// The touched lines once more below themselves; the cursor goes on in the copy.
	public func duplicateLines() throws {
		guard let (lines, found) = try touchedText() else { return }
		var bytes = found
		if Editor.lineEndLength(bytes) == 0 { bytes += try lineEnd(near: lines.lowerBound) }
		let (start, new, at) = try insertLines(bytes, at: lines.upperBound)
		let shift = start - lines.lowerBound
		replaceLines(at..<at, with: new, anchor: anchor.map { $0 + shift }, cursor: cursor + shift)
		try reveal()
	}

	// MARK: Moving

	/// The touched lines change places with the line before or after them. They stay selected, and folded.
	@discardableResult
	public func moveLines(down: Bool) throws -> Bool {
		guard let lines = try touchedLines(), !lines.isEmpty else { return false }
		let snapshot = document.snapshot()
		guard down ? lines.upperBound < document.count : lines.lowerBound > 0 else { return false }
		let place = down ? lines.upperBound : lines.lowerBound - 1
		guard let other = try lineBounds(place..<place, snapshot: snapshot) else {
			notice = CodedText(.thisLineNotIndexed)
			return false
		}
		let whole = min(lines.lowerBound, other.lowerBound)..<max(lines.upperBound, other.upperBound)
		guard whole.count <= indentLimit else {
			notice = CodedText(.editTooLargeToChange, ["bytes": .number(whole.count)])
			return false
		}
		var first = try document.bytes(in: down ? lines : other), second = try document.bytes(in: down ? other : lines)
		let missing = Editor.lineEndLength(second) == 0
		if missing {
			// The last line of the document gets the line end of the one that becomes the last.
			let length = Editor.lineEndLength(first)
			second += first.suffix(length)
			first.removeLast(length)
		}
		let shift = down ? second.count : -other.count
		let kept = folds.all.filter { lines.contains($0.lowerBound - 1) }
		let end = whole.lowerBound + second.count + first.count
		replaceLines(
			whole, with: second + first, anchor: anchor.map { min($0 + shift, end) }, cursor: min(cursor + shift, end))
		for fold in kept {
			let moved = fold.lowerBound + shift..<min(fold.upperBound + shift, end)
			if !moved.isEmpty { folds.add(moved) }
		}
		try reveal()
		return true
	}

	// MARK: Empty lines

	/// Takes the lines out that have nothing in them but spaces and tabs: of the touched ones, or of the whole document.
	@discardableResult
	public func removeEmptyLines(everywhere: Bool) throws -> Bool {
		guard mode == .text else { return false }
		sync()
		guard let range = everywhere ? 0..<document.count : try touchedLines() else { return false }
		guard range.count <= scanLimit else {
			notice = CodedText(.editTooLargeToChange, ["bytes": .number(range.count)])
			return false
		}
		var gone: [Range<Int>] = []
		var scanner = LineScanner(document.snapshot(), from: range.lowerBound, limit: range.upperBound, tabWidth: 1)
		var removed = 0
		while let line = try scanner.next() {
			guard line.indent < 0 else { continue }
			if let last = gone.last, last.upperBound == line.start {
				gone[gone.count - 1] = last.lowerBound..<line.end
			} else {
				gone.append(line.start..<line.end)
			}
			removed += line.end - line.start
		}
		guard let first = gone.first, let last = gone.last else {
			notice = CodedText(.noEmptyLines)
			return false
		}
		func moved(_ place: Int) -> Int {
			var result = place
			for range in gone where range.lowerBound < place { result -= min(place, range.upperBound) - range.lowerBound }
			return result
		}
		let newAnchor = anchor.map(moved), newCursor = moved(cursor)
		let whole = first.lowerBound..<last.upperBound
		document.replace(ranges: gone, with: [])
		didEdit(at: whole.lowerBound, removed: whole.count, inserted: whole.count - removed)
		setSelection(anchor: newAnchor, cursor: newCursor)
		try reveal()
		return true
	}

	/// To the next line that has nothing in it but spaces and tabs, or to the one before.
	@discardableResult
	public func goToEmptyLine(forward: Bool) throws -> Bool {
		guard mode == .text else { return false }
		sync()
		let snapshot = document.snapshot()
		guard let here = try lineBounds(cursor..<cursor, snapshot: snapshot) else {
			notice = CodedText(.thisLineNotIndexed)
			return false
		}
		var found: Int?
		if forward {
			var scanner = LineScanner(
				snapshot, from: here.upperBound, limit: min(here.upperBound + scanLimit, snapshot.count), tabWidth: 1)
			while found == nil, let line = try scanner.next() { if line.indent < 0 { found = line.start } }
			// The empty line after the last line feed.
			if found == nil, scanner.position == snapshot.count, cursor < snapshot.count, snapshot.count > 0,
				try snapshot.bytes(in: snapshot.count - 1..<snapshot.count) == [0x0A]
			{
				found = snapshot.count
			}
		} else {
			var end = here.lowerBound
			let limit = max(end - scanLimit, 0)
			while found == nil, end > limit {
				let lines = try LineScanner.lines(before: end, in: snapshot, tabWidth: 1)
				found = lines.last { $0.indent < 0 }?.start
				guard let first = lines.first else { break }
				end = first.start
			}
		}
		guard let found else {
			notice = CodedText(.noEmptyLines)
			return false
		}
		setSelection(anchor: nil, cursor: found)
		try reveal(center: true)
		return true
	}

	/// An empty line with the indentation of this one, and the cursor in it.
	public func insertLine(below: Bool) throws {
		guard let lines = try touchedLines() else { return }
		let from = below ? lineOfCursorEnd(lines) : lines.lowerBound
		let indent = try indentation(of: from)
		let (start, bytes, at) = try insertLines(indent + lineEnd(near: lines.lowerBound), at: below ? lines.upperBound : lines.lowerBound)
		replaceLines(at..<at, with: bytes, anchor: nil, cursor: start + indent.count)
		try reveal()
	}

	private func lineOfCursorEnd(_ lines: Range<Int>) -> Int {
		// What is folded under the line does not count.
		guard let selected = selection, selected.count > 1, case .found(let feed)? = try? document.snapshot().lineFeed(before: selected.upperBound - 1)
		else { return lines.lowerBound }
		return max(feed + 1, lines.lowerBound)
	}

	private func indentation(of start: Int) throws -> [UInt8] {
		Array(Editor.indentation(try document.bytes(in: start..<min(start + 4096, document.count))[...]))
	}

	// MARK: Joining and splitting

	/// Makes one line of the touched ones; of a single one and the next. One space stays where a line ended.
	@discardableResult
	public func joinLines() throws -> Bool {
		guard var lines = try touchedLines() else { return false }
		let selected = selection
		if try document.snapshot().firstRange(of: [0x0A], in: lines.lowerBound..<max(lines.upperBound - 1, lines.lowerBound)) == nil {
			guard lines.upperBound < document.count,
				let next = try lineBounds(lines.upperBound..<lines.upperBound, snapshot: document.snapshot())
			else { return false }
			lines = lines.lowerBound..<next.upperBound
		}
		guard lines.count <= indentLimit else {
			notice = CodedText(.editTooLargeToChange, ["bytes": .number(lines.count)])
			return false
		}
		let bytes = try document.bytes(in: lines)
		var new: [UInt8] = []
		var place = 0
		for (index, line) in Editor.lines(in: bytes).enumerated() {
			var text = bytes[line]
			if index > 0 {
				text = Editor.trimmed(text)
				while let last = new.last, last == 0x20 || last == 0x09 { new.removeLast() }
				place = new.count
				if !new.isEmpty, !text.isEmpty { new.append(0x20) }
			}
			new += text
		}
		let end = lines.lowerBound + new.count
		new += bytes.suffix(Editor.lineEndLength(bytes))
		replaceLines(
			lines, with: new, anchor: selected == nil ? nil : lines.lowerBound, cursor: selected == nil ? lines.lowerBound + place : end)
		try reveal()
		return true
	}

	/// Breaks the selection, or the cursor's line, at each `separator`, which goes. The new lines have the indentation
	/// of the first and no other spaces around them; between spaces there are no empty lines.
	@discardableResult
	public func splitLines(at separator: String) throws -> Bool {
		guard let lines = try touchedLines() else { return false }
		let mark = encoding.encode(separator.isEmpty ? " " : separator)
		var range = selection ?? lines
		if selection == nil {
			let tail = try document.bytes(in: max(lines.upperBound - 2, lines.lowerBound)..<lines.upperBound)
			range = lines.lowerBound..<lines.upperBound - Editor.lineEndLength(tail)
		}
		guard range.count <= indentLimit else {
			notice = CodedText(.editTooLargeToChange, ["bytes": .number(range.count)])
			return false
		}
		let bytes = try document.bytes(in: range)
		let indent = try indentation(of: lines.lowerBound), feed = try lineEnd(near: lines.lowerBound)
		let isBlank = Editor.isBlank(mark[...])
		var new: [UInt8] = []
		// The indentation is not a place to break at.
		var start = 0, index = selection == nil ? indent.count : Editor.indentation(bytes[...]).count
		var pieces = 0
		func add(_ piece: ArraySlice<UInt8>) {
			if isBlank, pieces > 0, Editor.trimmed(piece).isEmpty { return }
			if pieces > 0 {
				new += feed
				new += indent
				new += Editor.trimmed(piece)
			} else {
				new += piece
			}
			pieces += 1
		}
		while index + mark.count <= bytes.count {
			if bytes[index] == mark[0], bytes[index..<index + mark.count].elementsEqual(mark) {
				add(bytes[start..<index])
				index += mark.count
				start = index
			} else {
				index += 1
			}
		}
		add(bytes[start...])
		guard pieces > 1 else {
			notice = CodedText(.notFound)
			return false
		}
		let end = range.lowerBound + new.count
		replaceLines(range, with: new, anchor: selection == nil ? nil : range.lowerBound, cursor: end)
		try reveal()
		return true
	}

	// MARK: Sorting

	/// The touched lines in alphabetical order (`lineSorter`); equal ones stay as they were.
	@discardableResult
	public func sortLines(descending: Bool = false) throws -> Bool {
		guard selection != nil, let (range, bytes) = try touchedText() else { return false }
		let lines = Editor.lines(in: bytes)
		guard lines.count > 1 else { return false }
		var texts: [String] = []
		texts.reserveCapacity(lines.count)
		for line in lines { texts.append(encoding.string(from: Array(bytes[line]))) }
		let order = lineSorter.map { $0(texts, descending) } ?? Editor.plainOrder(texts, descending: descending)
		let feed = try lineEnd(near: range.lowerBound)
		var new: [UInt8] = []
		new.reserveCapacity(bytes.count + 2)
		for (place, index) in order.enumerated() {
			new += bytes[lines[index]]
			if place < order.count - 1 { new += feed }
		}
		new += bytes.suffix(Editor.lineEndLength(bytes))
		guard new != bytes else { return false }
		replaceLines(range, with: new, anchor: range.lowerBound, cursor: range.lowerBound + new.count)
		try reveal()
		return true
	}

	/// Without regard to upper and lower case, by the numbers of the characters.
	static func plainOrder(_ lines: [String], descending: Bool) -> [Int] {
		// (Bytes of UTF-8 stand in the same order as the characters.)
		var keys: [[UInt8]] = []
		keys.reserveCapacity(lines.count)
		for line in lines {
			var key: [UInt8] = []
			key.reserveCapacity(line.utf8.count)
			for scalar in line.unicodeScalars {
				if scalar.isASCII {
					let byte = UInt8(scalar.value)
					key.append(byte >= 0x41 && byte <= 0x5A ? byte + 0x20 : byte)
				} else {
					key.append(contentsOf: scalar.properties.lowercaseMapping.utf8)
				}
			}
			keys.append(key)
		}
		var order = Array(0..<lines.count)
		order.sort { a, b in
			if keys[a] == keys[b] { return a < b }
			return keys[a].lexicographicallyPrecedes(keys[b]) != descending
		}
		return order
	}
}

/// What a line begins with, and where the next one is.
struct LineStart {
	var start: Int
	/// After its line feed.
	var end: Int
	/// The column of the first character; -1 for a line with nothing in it.
	var indent = -1
	var kind = Kind.plain

	enum Kind {
		case plain
		/// `}`, `]`, `</`: the end of something.
		case closer
		/// `)`: the end of a list of parameters, perhaps, and then the line may open a block.
		case parenthesis
		/// Nothing but a `{`.
		case opener
		/// `#`: in some languages not part of the text around it.
		case hash
	}
}

/// Reads lines one after the other, and of each only as much as it takes to find the next.
struct LineScanner {
	private let snapshot: TextSnapshot
	private let limit: Int
	private let tabWidth: Int
	/// The start of the next line.
	private(set) var position: Int
	private var window: [UInt8] = []
	private var base: Int
	private var chunk: Int

	/// From a line's start up to `limit`. `chunk`: how much is read at first; if the lines go on, more and more.
	init(_ snapshot: TextSnapshot, from start: Int, limit: Int, tabWidth: Int, chunk: Int = 4096) {
		self.snapshot = snapshot
		self.limit = min(limit, snapshot.count)
		self.tabWidth = max(tabWidth, 1)
		self.chunk = chunk
		position = start
		base = start
	}

	/// Nil at the end, also if the limit is inside the next line.
	/// `headOnly`: no further than to the text it begins with; then its end is not known, and there is no next one.
	mutating func next(headOnly: Bool = false) throws -> LineStart? {
		guard position < limit else { return nil }
		var line = LineStart(start: position, end: position)
		var at = position
		var column = 0
		var isBlank = true
		// For a `{`: whether anything follows it.
		var isAlone = false
		while at < limit {
			if at - base >= window.count {
				base = at
				window = try snapshot.bytes(in: at..<min(at + chunk, limit))
				chunk = min(chunk * 4, 256 << 10)
			}
			let from = at - base
			let tab = tabWidth
			var feed: Int?
			var index = from
			window.withUnsafeBufferPointer { bytes in
				let count = bytes.count
				if isBlank {
					while index < count {
						let byte = bytes[index]
						if byte == 0x20 { column += 1 } else if byte == 0x09 { column += tab - column % tab } else if byte != 0x0D { break }
						index += 1
					}
					if index < count, bytes[index] != 0x0A {
						isBlank = false
						line.indent = column
						switch bytes[index] {
						case 0x7D, 0x5D: line.kind = .closer
						case 0x29: line.kind = .parenthesis
						case 0x23: line.kind = .hash
						case 0x3C: if index + 1 < count, bytes[index + 1] == 0x2F { line.kind = .closer }
						case 0x7B: isAlone = true
						default: break
						}
						index += 1
					}
				}
				while index < count, isAlone {
					let byte = bytes[index]
					if byte == 0x0A { break }
					if byte != 0x20, byte != 0x09, byte != 0x0D { isAlone = false }
					index += 1
				}
				while index < count, bytes[index] != 0x0A { index += 1 }
				if index < count { feed = index }
			}
			at = base + index
			if feed != nil {
				at += 1
				break
			}
			if headOnly, !isBlank { break }
			// (A longer line than was read: the rest of it too.)
			if at >= limit, limit < snapshot.count { return nil }
		}
		if isAlone { line.kind = .opener }
		line.end = at
		position = at
		return line
	}

	/// Some of the lines before the line that starts at `end`, in order; the last of them ends there.
	static func lines(before end: Int, in snapshot: TextSnapshot, tabWidth: Int, chunk: Int = 64 << 10) throws -> [LineStart] {
		guard end > 0 else { return [] }
		var start = max(end - chunk, 0)
		if start > 0 {
			if let feed = try snapshot.firstRange(of: [0x0A], in: start..<end - 1) {
				start = feed.upperBound
			} else {
				// One long line.
				guard case .found(let feed) = try snapshot.lineFeed(before: end - 1) else {
					return [LineStart(start: 0, end: end, indent: 0)]
				}
				start = feed + 1
			}
		}
		var scanner = LineScanner(snapshot, from: start, limit: end, tabWidth: tabWidth, chunk: end - start)
		var lines: [LineStart] = []
		while let line = try scanner.next() { lines.append(line) }
		// Too long to be read whole; only its start counts.
		if lines.last?.end != end { lines.append(LineStart(start: lines.last?.end ?? start, end: end, indent: 0)) }
		return lines
	}
}
