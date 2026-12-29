/// Something to search for whose characters may each appear in either of two forms
/// (upper and lower case) that take the same number of bytes.
///
/// The exact search stays separate from this one: it is the default, and faster.
public struct FoldedPattern: Sendable, Equatable {
	let first: [UInt8]
	let second: [UInt8]
	/// Characters of several bytes that differ in more than one of them: the forms
	/// must not be mixed inside these.
	private let whole: [Range<Int>]

	/// Nil if there is nothing to search for, or if a character's forms differ in length.
	public init?(characters: [(first: [UInt8], second: [UInt8])]) {
		var first: [UInt8] = [], second: [UInt8] = [], whole: [Range<Int>] = []
		for character in characters {
			guard character.first.count == character.second.count else { return nil }
			let start = first.count
			first += character.first
			second += character.second
			if zip(character.first, character.second).filter({ $0 != $1 }).count > 1 { whole.append(start..<first.count) }
		}
		guard !first.isEmpty else { return nil }
		self.first = first
		self.second = second
		self.whole = whole
	}

	public var count: Int { first.count }

	@inline(__always)
	func matches(_ slice: UnsafeMutableRawBufferPointer, at i: Int) -> Bool {
		for j in first.indices {
			let byte = slice[i + j]
			if byte != first[j], byte != second[j] { return false }
		}
		for range in whole {
			if !range.allSatisfy({ slice[i + $0] == first[$0] }), !range.allSatisfy({ slice[i + $0] == second[$0] }) {
				return false
			}
		}
		return true
	}
}

extension DocumentSnapshot {
	/// As `forEachMatch` for a plain pattern.
	private func forEachMatch(
		of pattern: FoldedPattern, in range: Range<Int>, blockSize: Int,
		isCancelled: () -> Bool, _ body: (Range<Int>) -> Bool
	) throws {
		let m = pattern.count
		guard range.count >= m else { return }
		let buffer = UnsafeMutableRawBufferPointer.allocate(
			byteCount: min(max(blockSize, m * 2), range.count), alignment: 1)
		defer { buffer.deallocate() }
		var skip = [Int](repeating: m, count: 256)
		for i in 0..<m - 1 {
			skip[Int(pattern.first[i])] = m - 1 - i
			skip[Int(pattern.second[i])] = m - 1 - i
		}
		let last = (pattern.first[m - 1], pattern.second[m - 1])

		var position = range.lowerBound
		var minimumStart = range.lowerBound
		while range.upperBound - position >= m {
			if isCancelled() { return }
			let n = min(buffer.count, range.upperBound - position)
			let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<n])
			try read(position..<position + n, into: slice)
			var i = max(0, minimumStart - position)
			while i <= n - m {
				let candidate = slice[i + m - 1]
				if candidate == last.0 || candidate == last.1, pattern.matches(slice, at: i) {
					let found = position + i..<position + i + m
					if !body(found) { return }
					minimumStart = found.upperBound
					i += m
				} else {
					i += skip[Int(candidate)]
				}
			}
			if position + n == range.upperBound { break }
			position += n - (m - 1)
		}
	}

	public func firstRange(
		of pattern: FoldedPattern, in range: Range<Int>? = nil, blockSize: Int = 1 << 20,
		isCancelled: () -> Bool = { false }
	) throws -> Range<Int>? {
		var result: Range<Int>?
		try forEachMatch(of: pattern, in: range ?? 0..<count, blockSize: blockSize, isCancelled: isCancelled) {
			result = $0
			return false
		}
		return result
	}

	/// Every non-overlapping occurrence, up to `limit`; an empty list if cancelled.
	public func ranges(
		of pattern: FoldedPattern, in range: Range<Int>? = nil, limit: Int = .max, blockSize: Int = 1 << 20,
		isCancelled: () -> Bool = { false }
	) throws -> [Range<Int>] {
		var result: [Range<Int>] = []
		try forEachMatch(of: pattern, in: range ?? 0..<count, blockSize: blockSize, isCancelled: isCancelled) {
			result.append($0)
			return result.count < limit
		}
		return isCancelled() ? [] : result
	}

	public func lastRange(
		of pattern: FoldedPattern, in range: Range<Int>? = nil, blockSize: Int = 1 << 20,
		isCancelled: () -> Bool = { false }
	) throws -> Range<Int>? {
		let range = range ?? 0..<count
		let m = pattern.count
		guard range.count >= m else { return nil }
		let block = max(blockSize, m * 2)
		let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: min(block, range.count), alignment: 1)
		defer { buffer.deallocate() }
		let start0 = pattern.first[0], start1 = pattern.second[0]

		var end = range.upperBound
		while end - range.lowerBound >= m {
			if isCancelled() { return nil }
			let n = min(block, end - range.lowerBound)
			let start = end - n
			let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<n])
			try read(start..<end, into: slice)
			var i = n - m
			while i >= 0 {
				let candidate = slice[i]
				if candidate == start0 || candidate == start1, pattern.matches(slice, at: i) { return start + i..<start + i + m }
				i -= 1
			}
			if start == range.lowerBound { break }
			end = start + (m - 1)
		}
		return nil
	}
}
