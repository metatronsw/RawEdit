import RawEditCore

/// Turns bytes into display rows. Pure functions over a snapshot, so they can run
/// on any thread; nothing here depends on the size of the document, only on how
/// many rows are asked for.
enum TextLayout {
    /// Even with wrapping off a row never gets longer than this, so a multi-gigabyte
    /// line without line feeds stays cheap to show.
    static let maxLineColumns = 8192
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
        let width = params.wrap == .none ? maxLineColumns : max(params.width, 1)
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

            while true {
                if position >= limit { break }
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
                contentLength: Int32((contentEnd >= 0 ? contentEnd : position) - rowStart),
                startsLine: lineStart, endsWithNewline: endsWithNewline,
                isLast: isTail && position == count && !endsWithNewline)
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

    /// Rows that end exactly at `rowStart`: the previous line (or the earlier part of this one).
    static func rowsBefore(
        _ snapshot: DocumentSnapshot, _ params: LayoutParams, rowStart: Int, startsLine: Bool
    ) throws -> [Row] {
        guard rowStart > 0 else { return [] }
        let (from, lineStart) = try anchor(snapshot, before: startsLine ? rowStart - 1 : rowStart)
        return try rows(snapshot, params, from: from, startsLine: lineStart, limit: rowStart, maxRows: .max)
            .filter { $0.start < rowStart }
    }
}
