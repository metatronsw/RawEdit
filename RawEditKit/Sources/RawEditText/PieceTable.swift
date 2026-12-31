/// A run of bytes taken from one source.
package struct Piece: Sendable {
    /// Index into the document's source list (0 = original file, 1 = typed/pasted bytes).
    package var source: Int
    package var offset: Int
    package var length: Int
    /// Cached number of line feeds in this piece, or -1 when not known yet.
    package var newlines: Int = -1

	package init(source: Int, offset: Int, length: Int, newlines: Int = -1) {
		self.source = source
		self.offset = offset
		self.length = length
		self.newlines = newlines
	}

    package var sourceRange: Range<Int> { offset..<offset + length }

    package func prefix(_ n: Int) -> Piece { Piece(source: source, offset: offset, length: n) }
    package func suffix(from n: Int) -> Piece { Piece(source: source, offset: offset + n, length: length - n) }
}

/// The document as an ordered list of pieces. Editing only rearranges this
/// list; no file content is ever copied or moved while editing.
///
/// Cost of an edit is proportional to the number of pieces (i.e. to how many
/// edits were made), never to the size of the file.
package struct PieceTable: Sendable {
    package private(set) var pieces: [Piece] = []
    /// starts[i] is the document offset of pieces[i]; the last element is the total length.
    package private(set) var starts: [Int] = [0]

    package init() {}

    package init(_ pieces: [Piece]) {
        _ = splice(0..<0, with: pieces)
    }

    package var count: Int { starts[starts.count - 1] }

    /// Index of the piece holding the byte at `offset` (requires `offset < count`).
    package func pieceIndex(containing offset: Int) -> Int {
        var low = 0
        var high = pieces.count - 1
        while low < high {
            let mid = (low + high + 1) >> 1
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// The pieces covering `range`, clipped to it.
    package func slices(in range: Range<Int>) -> [Piece] {
        guard !range.isEmpty else { return [] }
        var result: [Piece] = []
        var index = pieceIndex(containing: range.lowerBound)
        while index < pieces.count, starts[index] < range.upperBound {
            let piece = pieces[index]
            let from = max(range.lowerBound - starts[index], 0)
            let to = min(range.upperBound - starts[index], piece.length)
            if from == 0, to == piece.length {
                result.append(piece)
            } else {
                result.append(Piece(source: piece.source, offset: piece.offset + from, length: to - from))
            }
            index += 1
        }
        return result
    }

    package mutating func setNewlines(_ n: Int, at index: Int) {
        pieces[index].newlines = n
    }

    /// Replaces `range` with `new` and returns what was there before.
    /// This is the single editing primitive: insert, delete, overwrite, undo and redo all go through it.
    @discardableResult
    package mutating func splice(_ range: Range<Int>, with new: [Piece]) -> [Piece] {
        precondition(range.lowerBound >= 0 && range.upperBound <= count, "range out of bounds")
        let removed = slices(in: range)

        var first: Int
        var last: Int
        var head: Piece?
        var tail: Piece?
        if range.lowerBound == count {
            first = pieces.count
            last = first
        } else {
            first = pieceIndex(containing: range.lowerBound)
            let inner = range.lowerBound - starts[first]
            if inner > 0 { head = pieces[first].prefix(inner) }
            if range.isEmpty {
                if inner > 0 {
                    tail = pieces[first].suffix(from: inner)
                    last = first + 1
                } else {
                    last = first
                }
            } else {
                let lastIndex = pieceIndex(containing: range.upperBound - 1)
                let innerEnd = range.upperBound - starts[lastIndex]
                if innerEnd < pieces[lastIndex].length { tail = pieces[lastIndex].suffix(from: innerEnd) }
                last = lastIndex + 1
            }
        }

        var replacement: [Piece] = []
        func add(_ piece: Piece) {
            guard piece.length > 0 else { return }
            if let previous = replacement.last, PieceTable.canMerge(previous, piece) {
                replacement[replacement.count - 1] = PieceTable.merged(previous, piece)
            } else {
                replacement.append(piece)
            }
        }
        if let head { add(head) }
        for piece in new { add(piece) }
        if let tail { add(tail) }

        pieces.replaceSubrange(first..<last, with: replacement)

        // Join with the neighbours where the bytes are contiguous in the same source
        // (keeps the table small while typing).
        let end = first + replacement.count
        if end > 0, end < pieces.count, PieceTable.canMerge(pieces[end - 1], pieces[end]) {
            pieces[end - 1] = PieceTable.merged(pieces[end - 1], pieces[end])
            pieces.remove(at: end)
        }
        if first > 0, first < pieces.count, PieceTable.canMerge(pieces[first - 1], pieces[first]) {
            pieces[first - 1] = PieceTable.merged(pieces[first - 1], pieces[first])
            pieces.remove(at: first)
        }

        let from = max(first - 1, 0)
        starts.removeLast(starts.count - (from + 1))
        starts.reserveCapacity(pieces.count + 1)
        for index in from..<pieces.count {
            starts.append(starts[index] + pieces[index].length)
        }
        return removed
    }

    private static func canMerge(_ a: Piece, _ b: Piece) -> Bool {
        a.source == b.source && a.offset + a.length == b.offset
    }

    private static func merged(_ a: Piece, _ b: Piece) -> Piece {
        Piece(
            source: a.source, offset: a.offset, length: a.length + b.length,
            newlines: (a.newlines >= 0 && b.newlines >= 0) ? a.newlines + b.newlines : -1)
    }
}
