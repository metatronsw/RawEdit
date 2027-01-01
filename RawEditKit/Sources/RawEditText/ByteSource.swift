/// A random-access, immutable run of bytes: a file on disk, a memory block, ...
///
/// Everything the document shows is stitched together from byte sources, so a
/// source must never change the bytes it has already exposed.
public protocol ByteSource: AnyObject, Sendable {
    var count: Int { get }
    /// Fills `buffer` with exactly `range.count` bytes. `buffer` must be at least that large.
    func read(_ range: Range<Int>, into buffer: UnsafeMutableRawBufferPointer) throws
}

extension ByteSource {
    public func bytes(in range: Range<Int>) throws -> [UInt8] {
        guard !range.isEmpty else { return [] }
		// (The array's own initializer cannot pass errors on in Embedded Swift.)
		var failure: (any Error)?
		let bytes = [UInt8](unsafeUninitializedCapacity: range.count) { buffer, initialized in
			do {
				try read(range, into: UnsafeMutableRawBufferPointer(buffer))
				initialized = range.count
			} catch {
				failure = error
			}
		}
		if let failure { throw failure }
		return bytes
    }

    /// Streams `range` through a reusable buffer. `body` gets the bytes and their
    /// offset in the source, and returns `false` to stop early.
    package func forEachChunk(
        in range: Range<Int>,
        chunkSize: Int = 1 << 16,
        _ body: (UnsafeRawBufferPointer, Int) throws -> Bool
    ) throws {
        guard !range.isEmpty else { return }
        let buffer = UnsafeMutableRawBufferPointer.allocate(
            byteCount: min(chunkSize, range.count), alignment: 1)
        defer { buffer.deallocate() }
        var position = range.lowerBound
        while position < range.upperBound {
            let n = min(buffer.count, range.upperBound - position)
            let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<n])
            try read(position..<position + n, into: slice)
            if try !body(UnsafeRawBufferPointer(slice), position) { return }
            position += n
        }
    }
}

/// Bytes held in memory.
public final class MemorySource: ByteSource {
    private let storage: [UInt8]

    public init(_ bytes: [UInt8]) { storage = bytes }

	package var bytes: [UInt8] { storage }

    public var count: Int { storage.count }

    public func read(_ range: Range<Int>, into buffer: UnsafeMutableRawBufferPointer) throws {
        precondition(range.lowerBound >= 0 && range.upperBound <= storage.count)
        precondition(buffer.count >= range.count)
        storage.withUnsafeBytes { source in
            buffer.copyMemory(from: UnsafeRawBufferPointer(rebasing: source[range]))
        }
    }
}

/// Append-only store for everything the user types or pastes.
/// Existing bytes never move or change, so readers on other threads stay valid.
package final class AppendBuffer: ByteSource, @unchecked Sendable {
    private let lock = Lock()
    private var storage: [UInt8] = []

    package var count: Int { lock.withLock { storage.count } }

    package init() {}

    package func append(_ bytes: [UInt8]) -> Range<Int> {
        lock.withLock {
            let start = storage.count
            storage.append(contentsOf: bytes)
            return start..<storage.count
        }
    }

    package func read(_ range: Range<Int>, into buffer: UnsafeMutableRawBufferPointer) throws {
        precondition(buffer.count >= range.count)
        lock.withLock {
            precondition(range.lowerBound >= 0 && range.upperBound <= storage.count)
            storage.withUnsafeBytes { source in
                buffer.copyMemory(from: UnsafeRawBufferPointer(rebasing: source[range]))
            }
        }
    }
}

@inline(__always)
package func countNewlines(_ buffer: UnsafeRawBufferPointer) -> Int {
    var n = 0
    for byte in buffer where byte == 0x0A { n &+= 1 }
    return n
}
