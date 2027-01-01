import Foundation

/// The order that the system gives to names: by the rules of the user's language, in any case, numbers by their value.
enum LineSorting {
	/// The numbers of the lines, in their new order; equal ones stay as they were.
	static func order(_ lines: [String], descending: Bool) -> [Int] {
		guard lines.count > 1 else { return Array(lines.indices) }
		let work = Work(lines, descending: descending)
		// Parts beside each other on every processor, then two and two of them together.
		var size = max((lines.count + 31) / 32, 512)
		work.each((lines.count + size - 1) / size) { [size] in work.sort(part: $0, size: size) }
		while size < lines.count {
			work.each((lines.count + 2 * size - 1) / (2 * size)) { [size] in work.merge(pair: $0, size: size) }
			work.swap()
			size *= 2
		}
		return work.result
	}

	/// Each part is written by one thread only, and the texts are only read.
	private final class Work: @unchecked Sendable {
		#if canImport(Darwin)
		/// (Strings of Swift would be converted for every comparison: that took five times as long.)
		private let texts: [NSString]
		#else
		private let texts: [String]
		#endif
		private let descending: Bool
		private let count: Int
		private var from: UnsafeMutablePointer<Int>
		private var to: UnsafeMutablePointer<Int>

		init(_ lines: [String], descending: Bool) {
			#if canImport(Darwin)
			texts = lines.map { line in
				let units = Array(line.utf16)
				return NSString(characters: units, length: units.count)
			}
			#else
			texts = lines
			#endif
			self.descending = descending
			count = lines.count
			from = .allocate(capacity: count)
			to = .allocate(capacity: count)
			for index in 0..<count {
				from[index] = index
				to[index] = 0
			}
		}

		deinit {
			from.deallocate()
			to.deallocate()
		}

		var result: [Int] { Array(UnsafeBufferPointer(start: from, count: count)) }
		func swap() { (from, to) = (to, from) }

		func each(_ parts: Int, _ body: @escaping @Sendable (Int) -> Void) {
			DispatchQueue.concurrentPerform(iterations: parts) { part in
				#if canImport(Darwin)
				autoreleasepool { body(part) }
				#else
				body(part)
				#endif
			}
		}

		private func isBefore(_ a: Int, _ b: Int) -> Bool {
			#if canImport(Darwin)
			let order = texts[a].localizedStandardCompare(texts[b] as String)
			#else
			let order = texts[a].localizedStandardCompare(texts[b])
			#endif
			return order == .orderedSame ? a < b : (order == .orderedAscending) != descending
		}

		func sort(part: Int, size: Int) {
			let start = part * size
			var slice = UnsafeMutableBufferPointer(start: from + start, count: min(size, count - start))
			slice.sort(by: isBefore)
		}

		func merge(pair: Int, size: Int) {
			var left = pair * 2 * size
			let middle = min(left + size, count), end = min(middle + size, count)
			var right = middle, out = left
			while out < end {
				if left < middle, right == end || !isBefore(from[right], from[left]) {
					to[out] = from[left]
					left += 1
				} else {
					to[out] = from[right]
					right += 1
				}
				out += 1
			}
		}
	}
}
