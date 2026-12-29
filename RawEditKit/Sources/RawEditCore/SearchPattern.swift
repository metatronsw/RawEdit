/// What to search for. Every search (next, previous, all, how many) goes through this.
public enum SearchPattern: Sendable, Equatable {
	case exact([UInt8])
	/// Letters match in upper and lower case.
	case folded(FoldedPattern)
	case regex(RegexPattern)
}

extension DocumentSnapshot {
	/// The first match that begins in `starts` (which may go up to `count + 1`: a regular
	/// expression can match nothing, at the very end). An empty match at `skipped` does
	/// not count.
	public func firstMatch(
		of pattern: SearchPattern, startingIn starts: Range<Int>, skippingEmptyAt skipped: Int? = nil,
		isCancelled: () -> Bool = { false }
	) throws -> Range<Int>? {
		switch pattern {
		case .exact(let bytes):
			return try firstRange(of: bytes, in: span(starts, bytes.count), isCancelled: isCancelled)
		case .folded(let folded):
			return try firstRange(of: folded, in: span(starts, folded.count), isCancelled: isCancelled)
		case .regex(let regex):
			return try firstMatch(of: regex, startingIn: starts, skippingEmptyAt: skipped, isCancelled: isCancelled)
		}
	}

	/// The last match that begins in `starts`.
	public func lastMatch(
		of pattern: SearchPattern, startingIn starts: Range<Int>, isCancelled: () -> Bool = { false }
	) throws -> Range<Int>? {
		switch pattern {
		case .exact(let bytes):
			return try lastRange(of: bytes, in: span(starts, bytes.count), isCancelled: isCancelled)
		case .folded(let folded):
			return try lastRange(of: folded, in: span(starts, folded.count), isCancelled: isCancelled)
		case .regex(let regex): return try lastMatch(of: regex, startingIn: starts, isCancelled: isCancelled)
		}
	}

	/// Where matches of `length` bytes that begin in `starts` lie.
	private func span(_ starts: Range<Int>, _ length: Int) -> Range<Int> {
		let lower = min(starts.lowerBound, count)
		return lower..<max(min(starts.upperBound + length - 1, count), lower)
	}

	/// Every non-overlapping occurrence, up to `limit`; an empty list if cancelled.
	public func ranges(
		of pattern: SearchPattern, in range: Range<Int>? = nil, limit: Int = .max,
		isCancelled: () -> Bool = { false }
	) throws -> [Range<Int>] {
		switch pattern {
		case .exact(let bytes): return try ranges(of: bytes, in: range, limit: limit, isCancelled: isCancelled)
		case .folded(let folded): return try ranges(of: folded, in: range, limit: limit, isCancelled: isCancelled)
		case .regex(let regex):
			var result: [Range<Int>] = []
			let scanner = RegexScanner(regex, self)
			try scanner.forEach(in: range ?? 0..<count + 1, isCancelled: isCancelled) {
				result.append($0)
				return result.count < limit
			}
			return scanner.wasCancelled ? [] : result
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
		case .regex(let regex):
			let scanner = RegexScanner(regex, self)
			n = try scanner.matchCount(isCancelled: isCancelled)
			if scanner.wasCancelled { return nil }
		case .exact(let bytes):
			try forEachMatch(of: bytes, in: 0..<count, blockSize: 1 << 20, isCancelled: isCancelled, body)
		case .folded(let folded):
			try forEachMatch(of: folded, in: 0..<count, blockSize: 1 << 20, isCancelled: isCancelled, body)
		}
		return isCancelled() ? nil : n
	}
}
