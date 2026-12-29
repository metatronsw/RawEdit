/// What to search for. Every search (next, previous, all, how many) goes through this,
/// so another kind of matching is one more case here and nothing new for its callers.
///
/// Regular expressions are meant to come as such a case. What they need is prepared:
/// callers never assume that a match is as long as what was typed (`longestMatch`),
/// and making a pattern from text may fail (`Editor.searchPattern`).
public enum SearchPattern: Sendable, Equatable {
	case exact([UInt8])
	/// Letters match in upper and lower case.
	case folded(FoldedPattern)

	/// The most bytes that a match can take.
	public var longestMatch: Int {
		switch self {
		case .exact(let bytes): return bytes.count
		case .folded(let pattern): return pattern.count
		}
	}
}

extension DocumentSnapshot {
	public func firstRange(
		of pattern: SearchPattern, in range: Range<Int>? = nil, isCancelled: () -> Bool = { false }
	) throws -> Range<Int>? {
		switch pattern {
		case .exact(let bytes): return try firstRange(of: bytes, in: range, isCancelled: isCancelled)
		case .folded(let folded): return try firstRange(of: folded, in: range, isCancelled: isCancelled)
		}
	}

	public func lastRange(
		of pattern: SearchPattern, in range: Range<Int>? = nil, isCancelled: () -> Bool = { false }
	) throws -> Range<Int>? {
		switch pattern {
		case .exact(let bytes): return try lastRange(of: bytes, in: range, isCancelled: isCancelled)
		case .folded(let folded): return try lastRange(of: folded, in: range, isCancelled: isCancelled)
		}
	}

	/// Every non-overlapping occurrence, up to `limit`; an empty list if cancelled.
	public func ranges(
		of pattern: SearchPattern, in range: Range<Int>? = nil, limit: Int = .max,
		isCancelled: () -> Bool = { false }
	) throws -> [Range<Int>] {
		switch pattern {
		case .exact(let bytes): return try ranges(of: bytes, in: range, limit: limit, isCancelled: isCancelled)
		case .folded(let folded): return try ranges(of: folded, in: range, limit: limit, isCancelled: isCancelled)
		}
	}

	/// The number of non-overlapping occurrences, without keeping them; nil if cancelled.
	public func matchCount(of pattern: SearchPattern, isCancelled: () -> Bool = { false }) throws -> Int? {
		var n = 0
		let body: (Range<Int>) -> Bool = { _ in
			n += 1
			return true
		}
		switch pattern {
		case .exact(let bytes):
			try forEachMatch(of: bytes, in: 0..<count, blockSize: 1 << 20, isCancelled: isCancelled, body)
		case .folded(let folded):
			try forEachMatch(of: folded, in: 0..<count, blockSize: 1 << 20, isCancelled: isCancelled, body)
		}
		return isCancelled() ? nil : n
	}
}
