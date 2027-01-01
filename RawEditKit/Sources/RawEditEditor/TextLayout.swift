#if canImport(RawEditText)
import RawEditText
#endif

/// Turns bytes into display rows. Pure functions over a snapshot, so they can run
/// on any thread; nothing here depends on the size of the document, only on how
/// many rows are asked for.
enum TextLayout {
    /// With wrapping off a row is a whole line. Lines longer than this many bytes are
    /// not laid out whole: the row only records where the line begins and ends, and
    /// `window` produces the columns that are on screen.
    static let longLineLimit = 4096
    /// How far the ends of a long line are searched for by reading; beyond this the
    /// line index answers (or, until it has got there, the bounds stay open).
    static let directScan = 64 << 10
    /// How far back we look for the start of a line before giving up and starting mid-line.
    static let backScanLimit = 256 << 10

    /// Lays out rows starting at `start` (which must be a row start).
    ///
    /// Stops at `limit`, or after `maxRows` rows. With `mustCover`, rows up to the
    /// one holding that offset do not count against `maxRows`.
    static func rows(
        _ snapshot: TextSnapshot, _ params: LayoutParams,
        from start: Int, startsLine: Bool,
        limit: Int? = nil, maxRows: Int, mustCover: Int? = nil
    ) throws -> [Row] {
        let count = snapshot.count
        let limit = limit ?? count
        let isTail = limit == count
        let width = params.wrap == .none ? Int.max : max(params.width, 1)
		let wrapsWords = params.wrap == .word
		let hangsSpaces = wrapsWords && params.rules.hangsSpaces
		let breaksAfterMarks = wrapsWords && params.rules.breaksAfterMarks
        let tabWidth = max(params.tabWidth, 1)

        var window: [UInt8] = []
        var base = 0
        func load(_ position: Int) throws {
            base = position
            window = try snapshot.bytes(in: position..<min(position + (1 << 16), limit))
        }

        var result: [Row] = []
        var position = start
        var lineStart = startsLine
        var budget = maxRows
        var needCover = mustCover != nil

        while position < limit, needCover || budget > 0 {
            let rowStart = position
            var cells: [Cell] = []
            var offsets: [Int32] = []
            var column = 0
            var breakCells = 0
            var breakPosition = -1
			// For hanging spaces: whether one was seen that is not of the indentation, whether
			// the last character was one, and where those without a cell begin.
			var sawSpace = false
			var isAfterSpace = false
			var hangStart = -1
            var endsWithNewline = false
            var contentEnd = -1
            var isLong = false
            var endIsProvisional = false

            while true {
                if position >= limit { break }
                if params.wrap == .none, position - rowStart >= params.longLineLimit {
                    // Too long to lay out whole: only find where the line ends.
                    isLong = true
                    cells = []
                    offsets = []
                    var lineFeed: Int?
                    if limit < count {
                        // The caller passed the end of this line.
						let end = params.folds.part(endingAt: limit)?.lowerBound ?? limit
                        position = end
                        if try snapshot.bytes(in: end - 1..<end) == [0x0A] { lineFeed = end - 1 }
                    } else {
                        switch try snapshot.lineFeed(atOrAfter: position, directScan: directScan) {
                        case .found(let at):
                            lineFeed = at
                            position = at + 1
                        case .none:
                            position = count
                        case .unknown:
                            position = count
                            endIsProvisional = true
                        }
                    }
                    if let lineFeed {
                        endsWithNewline = true
                        contentEnd = lineFeed
                        if lineFeed > rowStart, try snapshot.bytes(in: lineFeed - 1..<lineFeed) == [0x0D] {
                            contentEnd = lineFeed - 1
                        }
                    }
                    break
                }
                var index = position - base
                // Reload when outside the window, or too close to its end to hold a whole character.
                // and what decides on its width or on a break after it.
                if index < 0 || index >= window.count || (index + 4 + widthReach > window.count && base + window.count < limit) {
                    try load(position)
                    index = 0
                }
                let (decoded, length) = params.encoding.decode(window, at: index)
                if decoded == "\n" {
                    contentEnd = position
                    position += 1
                    endsWithNewline = true
                    break
                }
                if decoded == "\r", index + 1 < window.count, window[index + 1] == 0x0A {
                    contentEnd = position
                    position += 2
                    endsWithNewline = true
                    break
                }

                var cell: Cell
                var cellWidth: Int
                if let scalar = decoded {
                    if scalar == "\t" {
                        cell = .blank
                        cellWidth = tabWidth - column % tabWidth
                    } else if scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) {
                        cell = Cell("\u{00B7}", .control)
                        cellWidth = 1
                    } else {
                        cellWidth = columnWidth(scalar)
                        if cellWidth == 0 {
                            // Combining mark: belongs to the previous cell, takes no room of its own.
                            if cells.isEmpty {
                                cell = Cell(scalar)
                                cellWidth = 1
                            } else {
								// Never at the start of a row.
								if breakPosition == position { breakPosition += length }
                                position += length
								isAfterSpace = false
                                continue
                            }
                        } else {
							if cellWidth == 1, isWidened(scalar, window, next: index + length) { cellWidth = 2 }
                            cell = Cell(scalar)
                        }
                    }
                } else {
                    cell = Cell("\u{FFFD}", .control)
                    cellWidth = 1
                }

				let mayBreakAfter = wrapsWords && (decoded == " " || decoded == "\t")
					&& (!hangsSpaces || sawSpace || !(isAfterSpace || cells.isEmpty))
                if column + cellWidth > width, !cells.isEmpty {
					if hangsSpaces, mayBreakAfter {
						// It hangs, and so do all that follow; a line that ends then ends here.
						hangStart = position - rowStart
						position += length
						position = try pastSpaces(
							snapshot, params.encoding, from: position, limit: min(limit, position + hangReach))
						let end = try snapshot.bytes(in: position..<min(position + 2, limit))
						if end.first == 0x0A || end == [0x0D, 0x0A] {
							contentEnd = position
							position += end[0] == 0x0A ? 1 : 2
							endsWithNewline = true
						}
						break
					}
                    if wrapsWords, breakPosition >= 0 {
                        cells.removeLast(cells.count - breakCells)
                        offsets.removeLast(offsets.count - breakCells)
                        position = breakPosition
                    }
                    break
                }

                let relative = Int32(position - rowStart)
                if decoded == "\t" {
                    for _ in 0..<cellWidth {
                        cells.append(cell)
                        offsets.append(relative)
                    }
                } else {
                    cells.append(cell)
                    offsets.append(relative)
                    if cellWidth == 2 {
                        cells.append(.continuation)
                        offsets.append(relative)
                    }
                }
                column += cellWidth
                position += length
                if mayBreakAfter {
                    breakCells = cells.count
                    breakPosition = position
					sawSpace = true
				} else if breaksAfterMarks, decoded == "-" || decoded == "?",
					mayBreak(after: decoded!, params.encoding, window, next: index + length)
				{
					breakCells = cells.count
					breakPosition = position
                }
				if hangsSpaces { isAfterSpace = decoded == " " }
            }

			// What is folded away under this line belongs to its last row.
			var isFolded = false
			var endsInFold = false
			if endsWithNewline, !params.folds.isEmpty, let fold = params.folds.part(holding: position), fold.lowerBound == position {
				position = fold.upperBound
				isFolded = true
				if position == count { endsInFold = try snapshot.bytes(in: count - 1..<count) != [0x0A] }
			}
            let row = Row(
                start: rowStart, end: position, cells: cells, offsets: offsets,
                contentLength: (contentEnd >= 0 ? contentEnd : position) - rowStart,
				hangStart: Int32(hangStart),
                startsLine: lineStart, endsWithNewline: endsWithNewline,
                isLast: endsInFold || (isTail && position == count && !endsWithNewline),
                isLong: isLong, endIsProvisional: endIsProvisional, isFolded: isFolded)
            result.append(row)
            lineStart = endsWithNewline
			if endsInFold { return result }
            if needCover {
                if let target = mustCover, target < row.end || row.isLast { needCover = false }
            } else {
                budget -= 1
            }
        }

        // A document that ends with a line feed (or is empty) has one more, empty line.
        if isTail, position == count, needCover || budget > 0,
            result.last?.endsWithNewline ?? (start == count && startsLine)
        {
            result.append(Row(
                start: count, end: count, cells: [], offsets: [], contentLength: 0,
                startsLine: true, endsWithNewline: false, isLast: true))
        }
        return result
    }

	/// How many bytes of spaces hang from one row at most.
	private static let hangReach = 64 << 10

	/// The end of the spaces from `start` on, with the marks that join the last one.
	private static func pastSpaces(
		_ snapshot: TextSnapshot, _ encoding: TextEncoding, from start: Int, limit: Int
	) throws -> Int {
		var position = start
		while position < limit {
			let bytes = try snapshot.bytes(in: position..<min(position + 4096, limit))
			let spaces = bytes.firstIndex { $0 != 0x20 } ?? bytes.count
			position += spaces
			if spaces < bytes.count { break }
		}
		while position < limit {
			let bytes = try snapshot.bytes(in: position..<min(position + 4, limit))
			let (scalar, length) = encoding.decode(bytes, at: 0)
			guard let scalar, columnWidth(scalar) == 0 else { break }
			position += length
		}
		return position
	}

	/// Whether a row may end after a hyphen or a question mark, by what comes after it.
	private static func mayBreak(
		after mark: Unicode.Scalar, _ encoding: TextEncoding, _ bytes: [UInt8], next: Int
	) -> Bool {
		guard next < bytes.count else { return false }
		let following = bytes[next]
		if following >= 0x80 {
			return mark == "?" && encoding.decode(bytes, at: next).scalar?.value != 0xA0
		}
		switch following {
		// The end of the line, space, tab, - ? , .
		case 0x0A, 0x20, 0x09, 0x2D, 0x3F, 0x2C, 0x2E: return false
		case 0x0D: return next + 1 >= bytes.count || bytes[next + 1] != 0x0A
		// ! " ' ) / : ; ] }
		case 0x21, 0x22, 0x27, 0x29, 0x2F, 0x3A, 0x3B, 0x5D, 0x7D: return mark == "-"
		default: return true
		}
	}

    /// A good place to start laying out so that `offset` is reached: the start of
    /// its line, or a character boundary a bounded distance back if the line is huge.
    static func anchor(_ snapshot: TextSnapshot, before offset: Int) throws -> (offset: Int, startsLine: Bool) {
        if offset <= 0 { return (0, true) }
        let low = max(0, offset - backScanLimit)
        if let found = try snapshot.lastRange(of: [0x0A], in: low..<offset) {
            return (found.upperBound, true)
        }
        if low == 0 { return (0, true) }
        var aligned = low
        for byte in try snapshot.bytes(in: low..<min(low + 4, offset)) {
            if byte & 0xC0 == 0x80 { aligned += 1 } else { break }
        }
        return (aligned, false)
    }

    /// Where a row holding `offset` starts when wrapping is off: the true start of its
    /// line, however far back that is. If the line index cannot tell yet, a character
    /// boundary a bounded distance back, with `startsLine` false; such a row stands in
    /// for the line until the index catches up.
    static func lineStart(_ snapshot: TextSnapshot, before offset: Int) throws -> (offset: Int, startsLine: Bool) {
        if offset <= 0 { return (0, true) }
        switch try snapshot.lineFeed(before: offset, directScan: directScan) {
        case .found(let at): return (at + 1, true)
        case .none: return (0, true)
        case .unknown:
            var aligned = max(offset - (1 << 20), 0)
            for byte in try snapshot.bytes(in: aligned..<min(aligned + 4, offset)) {
                if byte & 0xC0 == 0x80 { aligned += 1 } else { break }
            }
            return (aligned, false)
        }
    }

	/// The folded part that `offset` is in. The end of the document is in the last one if no line feed comes before it.
	static func hiddenPart(_ snapshot: TextSnapshot, _ folds: [Range<Int>], at offset: Int) throws -> Range<Int>? {
		if let part = folds.part(holding: offset) { return part }
		guard offset == snapshot.count, let part = folds.last, part.upperBound == offset,
			try snapshot.bytes(in: offset - 1..<offset) != [0x0A]
		else { return nil }
		return part
	}

    /// Where to start laying out so that `offset` is reached, for the given settings.
    static func start(
        _ snapshot: TextSnapshot, _ params: LayoutParams, before offset: Int
    ) throws -> (offset: Int, startsLine: Bool) {
		// Of a folded part, the line that it is folded under.
		let offset = try hiddenPart(snapshot, params.folds, at: offset).map { $0.lowerBound - 1 } ?? offset
        return try params.wrap == .none ? lineStart(snapshot, before: offset) : anchor(snapshot, before: offset)
    }

    /// Rows that end exactly at `rowStart`: the previous line (or the earlier part of this one).
    static func rowsBefore(
        _ snapshot: TextSnapshot, _ params: LayoutParams, rowStart: Int, startsLine: Bool
    ) throws -> [Row] {
        guard rowStart > 0 else { return [] }
        // Wrapping off: a row that does not start a line stands in for a line whose
        // start is not known yet, so nothing can be laid out before it.
        if params.wrap == .none, !startsLine { return [] }
        let (from, lineStart) = try start(snapshot, params, before: startsLine ? rowStart - 1 : rowStart)
        return try rows(snapshot, params, from: from, startsLine: lineStart, limit: rowStart, maxRows: .max)
            .filter { $0.start < rowStart }
    }

    // MARK: Long lines

    /// A character boundary inside a line: the display column it falls on (tabs
    /// expanded, double-width characters counting two) and how many characters come
    /// before it in the line (each counting one; combining marks belong to their letter).
    struct Position: Sendable, Equatable {
        var byte: Int
        var column: Int
        var character = 0
    }

    /// Display width of one decoded character at `column`, by the same rules as `rows`.
    @inline(__always)
    private static func cellWidth(_ decoded: Unicode.Scalar?, column: Int, tabWidth: Int) -> Int {
        guard let scalar = decoded else { return 1 }
        if scalar == "\t" { return tabWidth - column % tabWidth }
        if scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) { return 1 }
        let width = columnWidth(scalar)
        // A combining mark takes no room, except at the very start where it has nothing to join.
        return width == 0 && column == 0 ? 1 : width
    }

    /// Walks forward from `start` without producing cells, up to `toByte` or to the
    /// character that covers `toColumn`, whichever comes first, and returns where it
    /// stopped. With `spacing`, reports a position about every that many bytes.
    ///
    /// `contentEnd` is where the line's content ends. `toByte` need not be a character
    /// boundary: a character that begins before it is taken whole, so the result is
    /// always a boundary (at most a few bytes past `toByte`).
    static func advance(
        _ snapshot: TextSnapshot, _ params: LayoutParams, from start: Position,
        toByte: Int, contentEnd: Int, toColumn: Int = .max, toCharacter: Int = .max, spacing: Int = 0,
        _ mark: (Position) -> Void = { _ in }
    ) throws -> Position {
        var sawTab = false
        return try advance(
            snapshot, params, from: start, toByte: toByte, contentEnd: contentEnd, toColumn: toColumn,
            toCharacter: toCharacter, spacing: spacing, sawTab: &sawTab, mark)
    }

    /// As above; also sets `sawTab` if a tab was passed (after one, columns depend on
    /// the column the text starts at).
    static func advance(
        _ snapshot: TextSnapshot, _ params: LayoutParams, from start: Position,
        toByte: Int, contentEnd: Int, toColumn: Int = .max, toCharacter: Int = .max, spacing: Int = 0,
        sawTab: inout Bool, _ mark: (Position) -> Void = { _ in }
    ) throws -> Position {
        let tabWidth = max(params.tabWidth, 1)
        let utf8 = params.encoding == .utf8
        var position = start.byte
        var column = start.column
        var character = start.character
        var nextMark = spacing > 0 ? position + spacing : Int.max
        var window: [UInt8] = []
        var base = 0
        while position < toByte {
            var index = position - base
            if index >= window.count || (index + 4 + widthReach > window.count && base + window.count < contentEnd) {
                base = position
                window = try snapshot.bytes(in: position..<min(position + (1 << 16), contentEnd))
                index = 0
            }
            // Printable ASCII is one column per byte in every supported encoding, and in
            // UTF-8 the two-byte letters below U+0300 are one column each: skip runs of those.
            let room = min(window.count - index, toByte - position, max(nextMark - position, 0))
            let most = min(
                toColumn == .max ? Int.max : max(toColumn - column, 0),
                toCharacter == .max ? Int.max : max(toCharacter - character, 0))
            let (run, letters) = window.withUnsafeBufferPointer { bytes -> (Int, Int) in
                var n = 0
                var count = 0
                while n < room, count < most {
                    let byte = bytes[index + n]
                    if byte >= 0x20, byte < 0x7F {
                        n += 1
                    } else if utf8, byte >= 0xC2, byte <= 0xCB, n + 2 <= room, bytes[index + n + 1] & 0xC0 == 0x80,
						// (Two of them may be followed by U+FE0F: © and ®.)
						byte != 0xC2 || (bytes[index + n + 1] != 0xA9 && bytes[index + n + 1] != 0xAE)
					{
                        n += 2
                    } else {
                        break
                    }
                    count += 1
                }
                return (n, count)
            }
            if run > 0 {
                position += run
                column += letters
                character += letters
                continue
            }
            let (decoded, length) = params.encoding.decode(window, at: index)
            var width = cellWidth(decoded, column: column, tabWidth: tabWidth)
			if width == 1, let decoded, isWidened(decoded, window, next: index + length) { width = 2 }
            if width > 0, column + width > toColumn || character >= toCharacter { break }
            if position >= nextMark {
                mark(Position(byte: position, column: column, character: character))
                nextMark = position + spacing
            }
            if window[index] == 0x09 { sawTab = true }
            position += length
            column += width
            if width > 0 { character += 1 }
        }
        return Position(byte: position, column: column, character: character)
    }

    /// The cells of some columns of a long line.
    struct Window: Sendable {
        /// Column of `cells[0]`.
        var firstColumn: Int
        var cells: [Cell] = []
        /// For each cell, the document offset of the character it belongs to.
        var offsets: [Int] = []
        /// The line's content ended inside (or before) these columns.
        var reachedEnd = false
    }

    /// Lays out the cells of `columns` of a line, starting from a known position at or
    /// before the first of them. `contentEnd` is where the line's visible content ends.
    static func window(
        _ snapshot: TextSnapshot, _ params: LayoutParams, from start: Position,
        contentEnd: Int, columns: Range<Int>
    ) throws -> Window {
        let tabWidth = max(params.tabWidth, 1)
        var result = Window(firstColumn: columns.lowerBound)
        var position = start.byte
        var column = start.column
        var bytes: [UInt8] = []
        var base = 0
        while position < contentEnd, column < columns.upperBound {
            var index = position - base
            if index >= bytes.count || (index + 4 + widthReach > bytes.count && base + bytes.count < contentEnd) {
                base = position
                bytes = try snapshot.bytes(in: position..<min(position + 4096, contentEnd))
                index = 0
            }
            let (decoded, length) = params.encoding.decode(bytes, at: index)
            var width = cellWidth(decoded, column: column, tabWidth: tabWidth)
			if width == 1, let decoded, isWidened(decoded, bytes, next: index + length) { width = 2 }
            if width > 0 {
                var cell: Cell
                if let scalar = decoded {
                    if scalar == "\t" {
                        cell = .blank
                    } else if scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) {
                        cell = Cell("\u{00B7}", .control)
                    } else {
                        cell = Cell(scalar)
                    }
                } else {
                    cell = Cell("\u{FFFD}", .control)
                }
                for k in 0..<width where columns.contains(column + k) {
                    // Past its first column a tab stays blank and a wide character continues.
                    result.cells.append(k == 0 || decoded == "\t" ? cell : .continuation)
                    result.offsets.append(position)
                }
            }
            position += length
            column += width
        }
        result.reachedEnd = position >= contentEnd
        return result
    }
}
