import RawEditCore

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
        _ snapshot: DocumentSnapshot, _ params: LayoutParams,
        from start: Int, startsLine: Bool,
        limit: Int? = nil, maxRows: Int, mustCover: Int? = nil
    ) throws -> [Row] {
        let count = snapshot.count
        let limit = limit ?? count
        let isTail = limit == count
        let width = params.wrap == .none ? Int.max : max(params.width, 1)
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
                        position = limit
                        if try snapshot.bytes(in: limit - 1..<limit) == [0x0A] { lineFeed = limit - 1 }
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
                if index < 0 || index >= window.count || (index + 4 > window.count && base + window.count < limit) {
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
                                position += length
                                continue
                            }
                        } else {
                            cell = Cell(scalar)
                        }
                    }
                } else {
                    cell = Cell("\u{FFFD}", .control)
                    cellWidth = 1
                }

                if column + cellWidth > width, !cells.isEmpty {
                    if params.wrap == .word, breakPosition >= 0 {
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
                if params.wrap == .word, decoded == " " || decoded == "\t" {
                    breakCells = cells.count
                    breakPosition = position
                }
            }

            let row = Row(
                start: rowStart, end: position, cells: cells, offsets: offsets,
                contentLength: (contentEnd >= 0 ? contentEnd : position) - rowStart,
                startsLine: lineStart, endsWithNewline: endsWithNewline,
                isLast: isTail && position == count && !endsWithNewline,
                isLong: isLong, endIsProvisional: endIsProvisional)
            result.append(row)
            lineStart = endsWithNewline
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

    /// A good place to start laying out so that `offset` is reached: the start of
    /// its line, or a character boundary a bounded distance back if the line is huge.
    static func anchor(_ snapshot: DocumentSnapshot, before offset: Int) throws -> (offset: Int, startsLine: Bool) {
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
    static func lineStart(_ snapshot: DocumentSnapshot, before offset: Int) throws -> (offset: Int, startsLine: Bool) {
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

    /// Where to start laying out so that `offset` is reached, for the given settings.
    static func start(
        _ snapshot: DocumentSnapshot, _ params: LayoutParams, before offset: Int
    ) throws -> (offset: Int, startsLine: Bool) {
        try params.wrap == .none ? lineStart(snapshot, before: offset) : anchor(snapshot, before: offset)
    }

    /// Rows that end exactly at `rowStart`: the previous line (or the earlier part of this one).
    static func rowsBefore(
        _ snapshot: DocumentSnapshot, _ params: LayoutParams, rowStart: Int, startsLine: Bool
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

    /// A character boundary inside a line and the display column it falls on.
    struct Position: Sendable, Equatable {
        var byte: Int
        var column: Int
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
        _ snapshot: DocumentSnapshot, _ params: LayoutParams, from start: Position,
        toByte: Int, contentEnd: Int, toColumn: Int = .max, spacing: Int = 0,
        _ mark: (Position) -> Void = { _ in }
    ) throws -> Position {
        let tabWidth = max(params.tabWidth, 1)
        var position = start.byte
        var column = start.column
        var nextMark = spacing > 0 ? position + spacing : Int.max
        var window: [UInt8] = []
        var base = 0
        while position < toByte {
            var index = position - base
            if index >= window.count || (index + 4 > window.count && base + window.count < contentEnd) {
                base = position
                window = try snapshot.bytes(in: position..<min(position + (1 << 16), contentEnd))
                index = 0
            }
            // Printable ASCII is one column per byte in every supported encoding: skip runs of it.
            let room = min(
                window.count - index, toByte - position,
                toColumn == .max ? Int.max : max(toColumn - column, 0), max(nextMark - position, 0))
            let run = window.withUnsafeBufferPointer { bytes -> Int in
                var n = 0
                while n < room, bytes[index + n] >= 0x20, bytes[index + n] < 0x7F { n += 1 }
                return n
            }
            if run > 0 {
                position += run
                column += run
                continue
            }
            let (decoded, length) = params.encoding.decode(window, at: index)
            let width = cellWidth(decoded, column: column, tabWidth: tabWidth)
            if width > 0, column + width > toColumn { break }
            if position >= nextMark {
                mark(Position(byte: position, column: column))
                nextMark = position + spacing
            }
            position += length
            column += width
        }
        return Position(byte: position, column: column)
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
        _ snapshot: DocumentSnapshot, _ params: LayoutParams, from start: Position,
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
            if index >= bytes.count || (index + 4 > bytes.count && base + bytes.count < contentEnd) {
                base = position
                bytes = try snapshot.bytes(in: position..<min(position + 4096, contentEnd))
                index = 0
            }
            let (decoded, length) = params.encoding.decode(bytes, at: index)
            let width = cellWidth(decoded, column: column, tabWidth: tabWidth)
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
