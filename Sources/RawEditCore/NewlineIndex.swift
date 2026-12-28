import Foundation

/// Sparse line index of one byte source.
///
/// Instead of remembering where every line starts (16 GB for a 100 GB log), it
/// stores one running line-feed count per chunk (64 KiB by default, ~13 MB for
/// 100 GB). A lookup is a binary search plus a scan of at most one chunk.
///
/// The index is filled sequentially by `feed`, possibly from a background
/// thread, and can be queried at any time for the part already covered.
final class NewlineIndex: @unchecked Sendable {
    let source: any ByteSource
    let shift: Int

    private let lock = NSLock()
    /// cum[k] = number of line feeds in [0, k << shift)
    private var cum: [Int] = [0]
    /// Line feeds between the last checkpoint and `indexed`.
    private var tail = 0
    private var indexed = 0

    init(source: any ByteSource, shift: Int = 16) {
        self.source = source
        self.shift = shift
    }

    /// Index for a file whose content was overwritten in place: reuses the old
    /// checkpoints and applies the per-chunk change in line-feed counts.
    init(source: any ByteSource, patching old: NewlineIndex, chunkDeltas: [Int: Int]) {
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
    init(source: any ByteSource, continuing old: NewlineIndex) {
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
    init(source: any ByteSource, keepingPrefixOf old: NewlineIndex, before offset: Int) {
        self.source = source
        shift = old.shift
        old.lock.lock()
        defer { old.lock.unlock() }
        let chunks = min(offset, old.indexed, source.count) >> shift
        cum = Array(old.cum[0...chunks])
        tail = 0
        indexed = chunks << shift
    }

    var indexedLength: Int { lock.withLock { indexed } }
    var isComplete: Bool { indexedLength >= source.count }

    /// Consumes the bytes that follow `indexedLength` in the source. Single writer only.
    func feed(_ bytes: UnsafeRawBufferPointer) {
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
    func count(in range: Range<Int>) throws -> Int? {
        guard range.upperBound <= indexedLength else { return nil }
        if range.isEmpty { return 0 }
        if range.lowerBound >> shift == (range.upperBound - 1) >> shift {
            return try scanCount(range)
        }
        return try prefixCount(range.upperBound) - prefixCount(range.lowerBound)
    }

    /// Source offset of the k-th (0-based) line feed inside `range`, or nil if
    /// there is none or the index has not reached that far yet.
    func offsetOfNewline(_ k: Int, in range: Range<Int>) throws -> Int? {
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
    let index: NewlineIndex
    private let stateLock = NSLock()
    private var cancelled = false
    private let runLock = NSLock()

    init(index: NewlineIndex) { self.index = index }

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
