#if canImport(RawEditText)
import RawEditText
#endif

extension Editor {
	/// How many lines `togglePinnedLines` keeps at the top.
	public static let usualPinnedLines = 5

	/// Lines are indented by spaces (see `indentText`); then the Tab key makes spaces too, up to the next stop.
	public var indentsWithSpaces: Bool {
		let units = indentText.utf8
		return !units.isEmpty && units.allSatisfy { $0 == 0x20 }
	}

	/// Sets how wide a tab is, and whether lines are indented by one or by so many spaces.
	public func setIndentation(width: Int, spaces: Bool) {
		let width = min(max(width, 1), 16)
		tabWidth = width
		indentText = spaces ? String(repeating: " ", count: width) : "\t"
	}

	func insertTab() throws {
		if !otherCarets.isEmpty { return try insertTabAtCarets() }
		sync()
		try insert(text: try tab(at: selection?.lowerBound ?? cursor))
	}

	/// What Tab puts there.
	func tab(at from: Int) throws -> String {
		guard indentsWithSpaces else { return "\t" }
		let width = max(indentText.utf8.count, 1)
		var column = 0
		if case .found(let feed) = try document.snapshot().lineFeed(before: from, directScan: 64 << 10), from - feed <= 64 << 10 {
			column = try displayColumn(of: from, lineStart: feed + 1)
		} else if from <= 64 << 10 {
			column = try displayColumn(of: from, lineStart: 0)
		}
		return String(repeating: " ", count: width - column % width)
	}

	private func displayColumn(of offset: Int, lineStart: Int) throws -> Int {
		try TextLayout.advance(
			document.snapshot(), params, from: TextLayout.Position(byte: lineStart, column: 0), toByte: offset, contentEnd: offset
		).column
	}

	/// Puts `indentText` in front of the lines that the selection (or the cursor)
	/// touches, or takes one level away; one undo step, and the selection stays on its
	/// text. Text view only. False if nothing changed.
	@discardableResult
	public func shiftLines(outwards: Bool) throws -> Bool {
		guard mode == .text else { return false }
		sync()
		let snapshot = document.snapshot()
		let old = selection ?? cursor..<cursor
		guard old.count <= indentLimit else { return tooLarge(old.count) }

		let first: Int
		switch try snapshot.lineFeed(before: old.lowerBound) {
		case .found(let at): first = at + 1
		case .none: first = 0
		case .unknown:
			notice = CodedText(.thisLineNotIndexed)
			return false
		}
		// A selection that ends at the start of a line does not touch that line.
		var starts = [first]
		if !old.isEmpty {
			starts += try snapshot.ranges(of: [0x0A], in: old.lowerBound..<old.upperBound - 1).map { $0.upperBound }
		}

		let unit = encoding.encode(indentText)
		let spaces = !unit.isEmpty && unit.allSatisfy { $0 == 0x20 } ? unit.count : max(tabWidth, 1)
		// Reads on into the last line, to see what it begins with.
		let end = min(starts[starts.count - 1] + (outwards ? spaces : 1), snapshot.count)
		guard end - first <= indentLimit else { return tooLarge(end - first) }
		let bytes = try snapshot.bytes(in: first..<end)
		var new: [UInt8] = []
		new.reserveCapacity(bytes.count + starts.count * unit.count)
		// What is replaced ends here: undoing puts the cursor there, so it must not be
		// inside a character that was only looked at.
		var used = 0
		var changes: [(at: Int, removed: Int, inserted: Int)] = []
		for (index, start) in starts.enumerated() {
			let from = start - first
			let next = index + 1 < starts.count ? starts[index + 1] - first : bytes.count
			var removed = 0
			if outwards {
				if from < next, bytes[from] == 0x09 {
					removed = 1
				} else {
					while removed < spaces, from + removed < next, bytes[from + removed] == 0x20 { removed += 1 }
				}
			} else if starts.count == 1 || (from < bytes.count && bytes[from] != 0x0A && bytes[from] != 0x0D) {
				// Empty lines among others stay empty.
				new += unit
				changes.append((start, 0, unit.count))
			}
			if removed > 0 { changes.append((start, removed, 0)) }
			used = index + 1 < starts.count ? next : from + removed
			new += bytes[from + removed..<used]
		}
		guard new[...] != bytes[..<used] else { return false }

		/// Where a position goes. A selection that begins at a line's start keeps the
		/// line whole, with what was put in front.
		func moved(_ place: Int, isSelectionStart: Bool) -> Int {
			var result = place
			for change in changes where change.at < place || (change.at == place && !isSelectionStart) {
				result += change.inserted - min(change.removed, place - change.at)
			}
			return result
		}
		let lower = moved(old.lowerBound, isSelectionStart: !old.isEmpty)
		let upper = moved(old.upperBound, isSelectionStart: false)
		let backwards = cursor == old.lowerBound
		replaceLines(
			first..<first + used, with: new, anchor: old.isEmpty ? nil : backwards ? upper : lower,
			cursor: old.isEmpty || !backwards ? upper : lower)
		try reveal()
		return true
	}

	private func tooLarge(_ bytes: Int) -> Bool {
		notice = CodedText(.editTooLargeToIndent, ["bytes": .number(bytes)])
		return false
	}
}
