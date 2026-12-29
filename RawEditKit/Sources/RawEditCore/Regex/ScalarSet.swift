/// A set of characters, as sorted ranges that neither touch nor overlap.
struct ScalarSet: Sendable, Equatable {
	private(set) var ranges: [ClosedRange<UInt32>]

	init(_ ranges: [ClosedRange<UInt32>] = []) {
		var result: [ClosedRange<UInt32>] = []
		for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
			if let last = result.last, UInt64(range.lowerBound) <= UInt64(last.upperBound) + 1 {
				result[result.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
			} else {
				result.append(range)
			}
		}
		self.ranges = result
	}

	init(_ scalar: Unicode.Scalar) { ranges = [scalar.value...scalar.value] }
	init(_ text: String) { self.init(text.unicodeScalars.map { $0.value...$0.value }) }

	func union(_ other: ScalarSet) -> ScalarSet { ScalarSet(ranges + other.ranges) }

	var inverted: ScalarSet {
		var result: [ClosedRange<UInt32>] = []
		var next: UInt32 = 0
		for range in ranges {
			if range.lowerBound > next { result.append(next...range.lowerBound - 1) }
			next = range.upperBound + 1
		}
		if next <= 0x10FFFF { result.append(next...0x10FFFF) }
		return ScalarSet(result)
	}

	func contains(_ value: UInt32) -> Bool {
		var low = 0, high = ranges.count
		while low < high {
			let mid = (low + high) >> 1
			if ranges[mid].upperBound < value { low = mid + 1 } else { high = mid }
		}
		return low < ranges.count && ranges[low].lowerBound <= value
	}

	/// With the other case of every letter in it.
	var ignoringCase: ScalarSet {
		var added: [ClosedRange<UInt32>] = []
		for range in ranges {
			for area in ScalarSet.casedAreas where area.overlaps(range) {
				for value in range.clamped(to: area) {
					guard let scalar = Unicode.Scalar(value) else { continue }
					for text in [scalar.properties.lowercaseMapping, scalar.properties.uppercaseMapping] {
						let mapped = text.unicodeScalars
						if mapped.count == 1, let one = mapped.first, one != scalar { added.append(one.value...one.value) }
					}
				}
			}
		}
		return added.isEmpty ? self : ScalarSet(ranges + added)
	}

	/// Where the letters with two cases are.
	private static let casedAreas: [ClosedRange<UInt32>] = [
		0x41...0x5A, 0x61...0x7A, 0xB5...0x587, 0x10A0...0x10FF, 0x13A0...0x13FF, 0x1C80...0x1CBF, 0x1D79...0x1FFF,
		0x2126...0x2188, 0x24B6...0x24E9, 0x2C00...0x2D2F, 0xA640...0xA7FF, 0xAB53...0xABBF, 0xFF21...0xFF5A,
		0x10400...0x104FF, 0x10C80...0x10CFF, 0x118A0...0x118DF, 0x16E40...0x16E7F, 0x1E900...0x1E943,
	]

	static let all = ScalarSet([0...0x10FFFF])
	static let lineEnds = ScalarSet("\n\r")
	static let digits = ScalarSet([0x30...0x39])
	static let spaces = ScalarSet([
		0x09...0x0D, 0x20...0x20, 0x85...0x85, 0xA0...0xA0, 0x1680...0x1680, 0x2000...0x200A, 0x2028...0x2029,
		0x202F...0x202F, 0x205F...0x205F, 0x3000...0x3000,
	])
	/// Letters with their marks, digits and the underscore, of every script.
	static let word: ScalarSet = {
		// The big blocks of one kind are not looked at one by one.
		var found: [ClosedRange<UInt32>] = [0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7A3, 0x20000...0x323AF]
		var start: UInt32?
		func end(_ value: UInt32) {
			if let from = start { found.append(from...value - 1) }
			start = nil
		}
		for area: ClosedRange<UInt32> in [0...0x33FF, 0xA000...0xABFF, 0xF900...0xFFFF, 0x10000...0x1FFFF] {
			for value in area {
				var isWord = false
				if let scalar = Unicode.Scalar(value) {
					let properties = scalar.properties
					switch properties.generalCategory {
					case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .connectorPunctuation: isWord = true
					default: isWord = properties.isAlphabetic
					}
				}
				if isWord { if start == nil { start = value } } else { end(value) }
			}
			end(area.upperBound + 1)
		}
		return ScalarSet(found)
	}()
}
