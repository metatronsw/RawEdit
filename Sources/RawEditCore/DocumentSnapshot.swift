import Foundation

/// A frozen, thread-safe view of a document's content at one moment.
///
/// Use it for anything slow (search, export) on a background thread while the
/// user keeps editing. A snapshot stops being valid once the document is saved
/// in place, because that rewrites the file the snapshot reads from.
public struct DocumentSnapshot: Sendable {
    let table: PieceTable
    let sources: [any ByteSource]
    /// Line indexes of the sources, as far as they have been built.
    let indexes: [NewlineIndex]

    public var count: Int { table.count }

    public func read(_ range: Range<Int>, into buffer: UnsafeMutableRawBufferPointer) throws {
        precondition(range.lowerBound >= 0 && range.upperBound <= count, "range out of bounds")
        precondition(buffer.count >= range.count)
        guard !range.isEmpty else { return }
        var index = table.pieceIndex(containing: range.lowerBound)
        var position = range.lowerBound
        var written = 0
        while position < range.upperBound {
            let piece = table.pieces[index]
            let inner = position - table.starts[index]
            let n = min(piece.length - inner, range.upperBound - position)
            try sources[piece.source].read(
                piece.offset + inner..<piece.offset + inner + n,
                into: UnsafeMutableRawBufferPointer(rebasing: buffer[written..<written + n]))
            position += n
            written += n
            index += 1
        }
    }

    public func bytes(in range: Range<Int>) throws -> [UInt8] {
        guard !range.isEmpty else { return [] }
        return try [UInt8](unsafeUninitializedCapacity: range.count) { buffer, initialized in
            try read(range, into: UnsafeMutableRawBufferPointer(buffer))
            initialized = range.count
        }
    }

    /// Streams the whole content into a new file at `path`.
    public func write(
        to path: String, bufferSize: Int = 1 << 20,
        progress: ((_ written: Int, _ total: Int) -> Void)? = nil
    ) throws {
        let file = try openFile(path: path, mode: .create)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bufferSize, alignment: 1)
        defer { buffer.deallocate() }
        var position = 0
        while position < count {
            let n = min(bufferSize, count - position)
            let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<n])
            try read(position..<position + n, into: slice)
            try file.write(at: position, from: UnsafeRawBufferPointer(slice))
            position += n
            progress?(position, count)
        }
        try file.sync()
    }

    // MARK: Line ends

    /// Outcome of looking for a line feed.
    public enum LineFeed: Sendable, Equatable {
        case found(Int)
        /// There is none in that direction.
        case none
        /// Not within direct reach, and the background line index has not got that far yet.
        case unknown
    }

    /// The first line feed at or after `offset`. Reads at most `directScan` bytes itself;
    /// beyond that it relies on the line index, so that the end of a line of many
    /// gigabytes is found without reading the line.
    public func lineFeed(atOrAfter offset: Int, directScan: Int = 1 << 20) throws -> LineFeed {
        let offset = max(offset, 0)
        guard offset < count else { return .none }
        let near = min(offset + max(directScan, 0), count)
        if let found = try firstRange(of: [0x0A], in: offset..<near) { return .found(found.lowerBound) }
        if near == count { return .none }
        var i = table.pieceIndex(containing: near)
        while i < table.pieces.count {
            let piece = table.pieces[i]
            let from = piece.offset + max(near - table.starts[i], 0)
            let index = indexes[piece.source]
            let covered = from..<min(piece.offset + piece.length, max(index.indexedLength, from))
            let whole = covered.upperBound == piece.offset + piece.length
            if !covered.isEmpty, whole, from == piece.offset, piece.newlines == 0 {
                // Known to hold no line feed.
            } else if !covered.isEmpty, let n = try index.count(in: covered), n > 0,
                let at = try index.offsetOfNewline(0, in: covered)
            {
                return .found(table.starts[i] + (at - piece.offset))
            }
            if !whole { return .unknown }
            i += 1
        }
        return .none
    }

    /// The last line feed before `offset`, found the same way.
    public func lineFeed(before offset: Int, directScan: Int = 1 << 20) throws -> LineFeed {
        let offset = min(offset, count)
        guard offset > 0 else { return .none }
        let near = max(offset - max(directScan, 0), 0)
        if let found = try lastRange(of: [0x0A], in: near..<offset) { return .found(found.lowerBound) }
        if near == 0 { return .none }
        var i = table.pieceIndex(containing: near - 1)
        while i >= 0 {
            let piece = table.pieces[i]
            let range = piece.offset..<piece.offset + min(near - table.starts[i], piece.length)
            let index = indexes[piece.source]
            if range.upperBound == piece.offset + piece.length, piece.newlines == 0 {
                // Known to hold no line feed.
            } else {
                guard let n = try index.count(in: range) else { return .unknown }
                if n > 0, let at = try index.offsetOfNewline(n - 1, in: range) {
                    return .found(table.starts[i] + (at - piece.offset))
                }
            }
            i -= 1
        }
        return .none
    }

    // MARK: Search

    /// Scans `range` once and reports non-overlapping occurrences of `pattern` in order.
    /// `body` returns false to stop. Reads block by block; `isCancelled` is polled between blocks.
    private func forEachMatch(
        of pattern: [UInt8], in range: Range<Int>, blockSize: Int,
        isCancelled: () -> Bool, _ body: (Range<Int>) -> Bool
    ) throws {
        let m = pattern.count
        guard m > 0, range.count >= m else { return }
        let block = max(blockSize, m * 2)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: min(block, range.count), alignment: 1)
        defer { buffer.deallocate() }

        // Horspool skip table.
        var skip = [Int](repeating: m, count: 256)
        for i in 0..<m - 1 { skip[Int(pattern[i])] = m - 1 - i }
        let lastByte = pattern[m - 1]

        var position = range.lowerBound
        // Matches must start at or after this (keeps them from overlapping across blocks).
        var minimumStart = range.lowerBound
        while range.upperBound - position >= m {
            if isCancelled() { return }
            let n = min(buffer.count, range.upperBound - position)
            let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<n])
            try read(position..<position + n, into: slice)
            var i = max(0, minimumStart - position)
            while i <= n - m {
                let candidate = slice[i + m - 1]
                if candidate == lastByte {
                    var j = 0
                    while j < m - 1, slice[i + j] == pattern[j] { j += 1 }
                    if j == m - 1 {
                        let found = position + i..<position + i + m
                        if !body(found) { return }
                        minimumStart = found.upperBound
                        i += m
                        continue
                    }
                }
                i += skip[Int(candidate)]
            }
            if position + n == range.upperBound { break }
            // Keep m-1 bytes so a match straddling two blocks is not missed.
            position += n - (m - 1)
        }
    }

    /// First occurrence of `pattern` that lies entirely inside `range`.
    public func firstRange(
        of pattern: [UInt8], in range: Range<Int>? = nil, blockSize: Int = 1 << 20,
        isCancelled: () -> Bool = { false }
    ) throws -> Range<Int>? {
        var result: Range<Int>?
        try forEachMatch(of: pattern, in: range ?? 0..<count, blockSize: blockSize, isCancelled: isCancelled) {
            result = $0
            return false
        }
        return result
    }

    /// Every non-overlapping occurrence of `pattern`, in order, up to `limit` of them.
    /// Returns an empty list if cancelled.
    public func ranges(
        of pattern: [UInt8], in range: Range<Int>? = nil, limit: Int = .max, blockSize: Int = 1 << 20,
        isCancelled: () -> Bool = { false }
    ) throws -> [Range<Int>] {
        var result: [Range<Int>] = []
        try forEachMatch(of: pattern, in: range ?? 0..<count, blockSize: blockSize, isCancelled: isCancelled) {
            result.append($0)
            return result.count < limit
        }
        return isCancelled() ? [] : result
    }

    /// Last occurrence of `pattern` that lies entirely inside `range`.
    public func lastRange(
        of pattern: [UInt8], in range: Range<Int>? = nil, blockSize: Int = 1 << 20,
        isCancelled: () -> Bool = { false }
    ) throws -> Range<Int>? {
        let range = range ?? 0..<count
        let m = pattern.count
        guard m > 0, range.count >= m else { return nil }
        let block = max(blockSize, m * 2)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: block, alignment: 1)
        defer { buffer.deallocate() }
        let firstByte = pattern[0]

        var end = range.upperBound
        while end - range.lowerBound >= m {
            if isCancelled() { return nil }
            let n = min(block, end - range.lowerBound)
            let start = end - n
            let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<n])
            try read(start..<end, into: slice)
            var i = n - m
            while i >= 0 {
                if slice[i] == firstByte {
                    var j = 1
                    while j < m, slice[i + j] == pattern[j] { j += 1 }
                    if j == m { return start + i..<start + i + m }
                }
                i -= 1
            }
            if start == range.lowerBound { break }
            end = start + (m - 1)
        }
        return nil
    }
}
