/// What differs between two versions of a text, line by line: for content that was changed in several places
/// elsewhere, so that what lies between those places is left alone. It looks for lines that are in both versions
/// exactly once, and goes on between them, so it is quick whatever the texts are; it does not always find the
/// smallest difference.
struct LineDiff {
	struct Hunk: Equatable {
		var old: Range<Int>
		var new: Range<Int>
	}

	/// Longer texts are not compared.
	static let limit = 8 << 20

	private let old: [UInt8], new: [UInt8]
	/// Where each line starts, and the end of the text.
	private let oldStarts: [Int], newStarts: [Int]
	private let oldHashes: [UInt64], newHashes: [UInt64]
	private var hunks: [Hunk] = []

	/// In order, as places in the two texts.
	static func hunks(from old: [UInt8], to new: [UInt8]) -> [Hunk] {
		guard old.count + new.count <= limit else { return [Hunk(old: 0..<old.count, new: 0..<new.count)] }
		var diff = LineDiff(old, new)
		diff.compare(0..<diff.oldHashes.count, 0..<diff.newHashes.count, depth: 16)
		return diff.hunks
	}

	private init(_ old: [UInt8], _ new: [UInt8]) {
		self.old = old
		self.new = new
		(oldStarts, oldHashes) = LineDiff.lines(old)
		(newStarts, newHashes) = LineDiff.lines(new)
	}

	private static func lines(_ text: [UInt8]) -> ([Int], [UInt64]) {
		var starts = [0], hashes: [UInt64] = []
		text.withUnsafeBufferPointer { text in
			var hash: UInt64 = 0xCBF2_9CE4_8422_2325
			for i in 0..<text.count {
				hash = (hash ^ UInt64(text[i])) &* 0x100_0000_01B3
				if text[i] == 0x0A || i == text.count - 1 {
					hashes.append(hash)
					starts.append(i + 1)
					hash = 0xCBF2_9CE4_8422_2325
				}
			}
		}
		return (starts, hashes)
	}

	private func isSame(_ a: Int, _ b: Int) -> Bool {
		guard oldHashes[a] == newHashes[b] else { return false }
		let from = oldStarts[a], other = newStarts[b], count = oldStarts[a + 1] - from
		guard newStarts[b + 1] - other == count else { return false }
		for i in 0..<count where old[from + i] != new[other + i] { return false }
		return true
	}

	private mutating func compare(_ a: Range<Int>, _ b: Range<Int>, depth: Int) {
		var low = a.lowerBound, otherLow = b.lowerBound, high = a.upperBound, otherHigh = b.upperBound
		while low < high, otherLow < otherHigh, isSame(low, otherLow) {
			low += 1
			otherLow += 1
		}
		while low < high, otherLow < otherHigh, isSame(high - 1, otherHigh - 1) {
			high -= 1
			otherHigh -= 1
		}
		if low == high, otherLow == otherHigh { return }
		let anchors = low < high && otherLow < otherHigh && depth > 0 ? anchors(low..<high, otherLow..<otherHigh) : []
		if anchors.isEmpty {
			hunks.append(Hunk(old: oldStarts[low]..<oldStarts[high], new: newStarts[otherLow]..<newStarts[otherHigh]))
			return
		}
		for anchor in anchors {
			compare(low..<anchor.a, otherLow..<anchor.b, depth: depth - 1)
			low = anchor.a + 1
			otherLow = anchor.b + 1
		}
		compare(low..<high, otherLow..<otherHigh, depth: depth - 1)
	}

	/// Lines that are in both exactly once; of those the most that are in the same order.
	private func anchors(_ a: Range<Int>, _ b: Range<Int>) -> [(a: Int, b: Int)] {
		// -1: more than once.
		var places: [UInt64: Int] = [:]
		for j in b { places[newHashes[j]] = places[newHashes[j]] == nil ? j : -1 }
		var seen: [UInt64: Int] = [:]
		for i in a { seen[oldHashes[i]] = seen[oldHashes[i]] == nil ? i : -1 }
		var pairs: [(a: Int, b: Int)] = []
		for i in a where seen[oldHashes[i]] == i {
			if let j = places[oldHashes[i]], j >= 0, isSame(i, j) { pairs.append((i, j)) }
		}
		// The longest rising run of `b`: `ends[n]` is the pair that the best run of n + 1 pairs ends with.
		var ends: [Int] = [], before = [Int](repeating: -1, count: pairs.count)
		for k in 0..<pairs.count {
			var low = 0, high = ends.count
			while low < high {
				let middle = (low + high) / 2
				if pairs[ends[middle]].b < pairs[k].b { low = middle + 1 } else { high = middle }
			}
			if low > 0 { before[k] = ends[low - 1] }
			if low == ends.count { ends.append(k) } else { ends[low] = k }
		}
		var run: [(a: Int, b: Int)] = []
		var k = ends.last ?? -1
		while k >= 0 {
			run.append(pairs[k])
			k = before[k]
		}
		run.reverse()
		return run
	}
}
