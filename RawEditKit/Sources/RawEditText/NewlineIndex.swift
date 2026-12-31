/// Sparse line index of one byte source.
///
/// Instead of remembering where every line starts (16 GB for a 100 GB log), it
/// stores one running line-feed count per chunk (64 KiB by default, ~13 MB for
/// 100 GB). A lookup is a binary search plus a scan of at most one chunk.
///
/// The index is filled sequentially by `feed`, possibly from a background
/// thread, and can be queried at any time for the part already covered.
package final class NewlineIndex: @unchecked Sendable {
    package let source: any ByteSource
    package let shift: Int

    private let lock = Lock()
    /// cum[k] = number of line feeds in [0, k << shift)
    private var cum: [Int] = [0]
    /// Line feeds between the last checkpoint and `indexed`.
    private var tail = 0
    private var indexed = 0

    package init(source: any ByteSource, shift: Int = 16) {
        self.source = source
        self.shift = shift
    }

    /// Index for a file whose content was overwritten in place: reuses the old
    /// checkpoints and applies the per-chunk change in line-feed counts.
    package init(source: any ByteSource, patching old: NewlineIndex, chunkDeltas: [Int: Int]) {
        precondition(old.isComplete && old.source.count == source.count)
        self.source = source
        shift = old.shift
        old.lock.lock()
        defer { old.lock.unlock() }
        var running = 0
        var patched = old.cum
        for k in 0..<patched.count {
            patched[k] += running
            running += chunkDeltas[k] ?? 0
        }
        cum = patched
        tail = old.tail + (chunkDeltas[patched.count - 1] ?? 0)
        indexed = old.indexed
    }

    /// Index for a file that only grew at its end: keeps everything scanned so far.
    package init(source: any ByteSource, continuing old: NewlineIndex) {
        precondition(source.count >= old.indexedLength)
        self.source = source
        shift = old.shift
        old.lock.lock()
        defer { old.lock.unlock() }
        cum = old.cum
        tail = old.tail
        indexed = old.indexed
    }

    /// Index for a file that changed only at or after `offset`: keeps the checkpoints before it,
    /// so only the rest has to be scanned again.
    package init(source: any ByteSource, keepingPrefixOf old: NewlineIndex, before offset: Int) {
        self.source = source
        shift = old.shift
        old.lock.lock()
        defer { old.lock.unlock() }
        let chunks = min(offset, old.indexed, source.count) >> shift
        cum = Array(old.cum[0...chunks])
        tail = 0
        indexed = chunks << shift
    }

    package var indexedLength: Int { lock.withLock { indexed } }
    package var isComplete: Bool { indexedLength >= source.count }

    /// Consumes the bytes that follow `indexedLength` in the source. Single writer only.
    package func feed(_ bytes: UnsafeRawBufferPointer) {
        var (position, pendingTail, base) = lock.withLock { (indexed, tail, cum[cum.count - 1]) }
        var checkpoints: [Int] = []
        var consumed = 0
        while consumed < bytes.count {
            let chunkEnd = ((position >> shift) + 1) << shift
            let n = min(bytes.count - consumed, chunkEnd - position)
            pendingTail += countNewlines(UnsafeRawBufferPointer(rebasing: bytes[consumed..<consumed + n]))
            position += n
            consumed += n
            if position == chunkEnd {
                base += pendingTail
                checkpoints.append(base)
                pendingTail = 0
            }
        }
        lock.withLock {
            cum.append(contentsOf: checkpoints)
            tail = pendingTail
            indexed = position
        }
    }

    private func scanCount(_ range: Range<Int>) throws -> Int {
        var n = 0
        try source.forEachChunk(in: range) { buffer, _ in
            n += countNewlines(buffer)
            return true
        }
        return n
    }

    /// Line feeds in [0, x). Requires x <= indexedLength.
    private func prefixCount(_ x: Int) throws -> Int {
        let k = x >> shift
        let (base, atEnd, endCount) = lock.withLock { (cum[k], x == indexed, cum[cum.count - 1] + tail) }
        if atEnd { return endCount }
        let chunkStart = k << shift
        if chunkStart == x { return base }
        return base + (try scanCount(chunkStart..<x))
    }

    /// Number of line feeds in `range`, or nil if the index has not reached that far yet.
    package func count(in range: Range<Int>) throws -> Int? {
        guard range.upperBound <= indexedLength else { return nil }
        if range.isEmpty { return 0 }
        if range.lowerBound >> shift == (range.upperBound - 1) >> shift {
            return try scanCount(range)
        }
        return try prefixCount(range.upperBound) - prefixCount(range.lowerBound)
    }

	/// The first line feed of `range`, as far as the index has got: `covered` is up to where
	/// it can tell. Reads two chunks at most, however long the range is.
	package func firstNewline(in range: Range<Int>) throws -> (offset: Int?, covered: Int) {
		let covered = max(min(range.upperBound, indexedLength), range.lowerBound)
		let near = min(((range.lowerBound >> shift) + 1) << shift, covered)
		if let found = try source.firstLineFeed(in: range.lowerBound..<near) { return (found, covered) }
		if near == covered { return (nil, covered) }
		// The first chunk further on that has one.
		let first = near >> shift
		let chunk = lock.withLock { () -> Int? in
			var low = first + 1
			var high = cum.count
			while low < high {
				let mid = (low + high) >> 1
				if cum[mid] > cum[first] { high = mid } else { low = mid + 1 }
			}
			return low < cum.count ? low - 1 : tail > 0 ? cum.count - 1 : nil
		}
		guard let chunk, chunk << shift < covered else { return (nil, covered) }
		return (try source.firstLineFeed(in: chunk << shift..<min((chunk + 1) << shift, covered)), covered)
	}

	/// The last line feed of `range`, which the index must have reached, found the same way.
	package func lastNewline(in range: Range<Int>) throws -> Int? {
		guard !range.isEmpty else { return nil }
		let near = max(((range.upperBound - 1) >> shift) << shift, range.lowerBound)
		if let found = try source.lastLineFeed(in: near..<range.upperBound) { return found }
		if near == range.lowerBound { return nil }
		let last = near >> shift
		let chunk = lock.withLock { () -> Int? in
			// The first checkpoint that has counted all of them: the last one is in the chunk before it.
			var low = 0
			var high = last
			while low < high {
				let mid = (low + high) >> 1
				if cum[mid] == cum[last] { high = mid } else { low = mid + 1 }
			}
			return low > 0 ? low - 1 : nil
		}
		guard let chunk, (chunk + 1) << shift > range.lowerBound else { return nil }
		return try source.lastLineFeed(in: max(chunk << shift, range.lowerBound)..<(chunk + 1) << shift)
	}

    /// Source offset of the k-th (0-based) line feed inside `range`, or nil if
    /// there is none or the index has not reached that far yet.
    package func offsetOfNewline(_ k: Int, in range: Range<Int>) throws -> Int? {
        guard k >= 0, range.upperBound <= indexedLength else { return nil }
        var start = range.lowerBound
        var remaining = k
        let target = try prefixCount(range.lowerBound) + k
        // Largest checkpoint that still lies at or before the wanted line feed.
        let (checkpoint, countAtCheckpoint) = lock.withLock { () -> (Int, Int) in
            var low = 0
            var high = cum.count - 1
            while low < high {
                let mid = (low + high + 1) >> 1
                if cum[mid] <= target { low = mid } else { high = mid - 1 }
            }
            return (low, cum[low])
        }
        if (checkpoint << shift) > start {
            start = checkpoint << shift
            remaining = target - countAtCheckpoint
        }
        guard start < range.upperBound else { return nil }
        var result: Int?
        try source.forEachChunk(in: start..<range.upperBound) { buffer, offset in
            for i in 0..<buffer.count where buffer[i] == 0x0A {
                if remaining == 0 {
                    result = offset + i
                    return false
                }
                remaining -= 1
            }
            return true
        }
        return result
    }
}

/// Drives the line index of the original file. Thread-safe: call `run()` from a
/// background thread or task while the UI keeps using the document. Until it
/// finishes, line numbers are only known for the part scanned so far.
public final class LineIndexer: @unchecked Sendable {
    package let index: NewlineIndex
    private let stateLock = Lock()
    private var cancelled = false
    private let runLock = Lock()

    package init(index: NewlineIndex) { self.index = index }

    public var totalBytes: Int { index.source.count }
    public var indexedBytes: Int { index.indexedLength }
    public var isComplete: Bool { index.isComplete }

    public func cancel() { stateLock.withLock { cancelled = true } }

    /// Scans until the whole source is indexed or `cancel()` is called.
    /// Returns true when the index is complete.
    @discardableResult
    public func run(bufferSize: Int = 1 << 20, onProgress: ((_ indexed: Int, _ total: Int) -> Void)? = nil) throws -> Bool {
        runLock.lock()
        defer { runLock.unlock() }
        let total = index.source.count
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bufferSize, alignment: 1)
        defer { buffer.deallocate() }
        while true {
            let position = index.indexedLength
            if position >= total { return true }
            if stateLock.withLock({ cancelled }) { return false }
            let n = min(bufferSize, total - position)
            let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<n])
            try index.source.read(position..<position + n, into: slice)
            index.feed(UnsafeRawBufferPointer(slice))
            onProgress?(position + n, total)
        }
    }
}

extension ByteSource {
	/// The first line feed in `range`, found by reading.
	func firstLineFeed(in range: Range<Int>) throws -> Int? {
		var result: Int?
		try forEachChunk(in: range) { buffer, offset in
			var i = 0
			// Eight bytes at a time: a byte is a line feed if it is zero after the exclusive or.
			while i + 8 <= buffer.count {
				let word = UInt64(littleEndian: buffer.loadUnaligned(fromByteOffset: i, as: UInt64.self)) ^ 0x0A0A_0A0A_0A0A_0A0A
				let zeros = (word &- 0x0101_0101_0101_0101) & ~word & 0x8080_8080_8080_8080
				if zeros != 0 {
					result = offset + i + (zeros.trailingZeroBitCount >> 3)
					return false
				}
				i += 8
			}
			while i < buffer.count {
				if buffer[i] == 0x0A {
					result = offset + i
					return false
				}
				i += 1
			}
			return true
		}
		return result
	}

	func lastLineFeed(in range: Range<Int>) throws -> Int? {
		var result: Int?
		try forEachChunk(in: range) { buffer, offset in
			var end = buffer.count
			while end >= 8 {
				let word = UInt64(littleEndian: buffer.loadUnaligned(fromByteOffset: end - 8, as: UInt64.self)) ^ 0x0A0A_0A0A_0A0A_0A0A
				// (This one tells only whether there is any.)
				if (word &- 0x0101_0101_0101_0101) & ~word & 0x8080_8080_8080_8080 != 0 { break }
				end -= 8
			}
			while end > 0 {
				end -= 1
				if buffer[end] == 0x0A {
					result = offset + end
					break
				}
			}
			return true
		}
		return result
	}
}
