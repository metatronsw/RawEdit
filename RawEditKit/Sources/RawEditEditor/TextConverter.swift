/// Turns the bytes of a text from one encoding into another, in pieces of any size, so that a file of any size can go
/// through it.
public struct TextConverter {
	public let from: TextEncoding
	public let to: TextEncoding
	/// Characters that the new encoding does not have, and bytes that were not valid in the old one: each became a "?"
	/// (in UTF-8 a U+FFFD).
	public private(set) var lost = 0
	/// Whether anything is different from what came in.
	public private(set) var hasChanged = false
	/// Where the position `mark` of the old bytes is among the new ones, once it was passed.
	public private(set) var newMark: Int?
	private let mark: Int
	private let table: [UInt32: UInt8]
	/// The start of a character whose end has not come yet.
	private var rest: [UInt8] = []
	private var taken = 0
	private var given = 0

	public init(from: TextEncoding, to: TextEncoding, mark: Int = 0) {
		self.from = from
		self.to = to
		self.mark = mark
		var table: [UInt32: UInt8] = [:]
		if to != .utf8 {
			for byte in UInt8(0x80)...0xFF {
				if let scalar = to.decode([byte], at: 0).scalar { table[scalar.value] = byte }
			}
		}
		self.table = table
	}

	/// The new bytes of `bytes`, which follow those of the call before. `isLast`: nothing comes after them.
	public mutating func convert(_ bytes: [UInt8], isLast: Bool) -> [UInt8] {
		let input = rest.isEmpty ? bytes : rest + bytes
		var output: [UInt8] = []
		output.reserveCapacity(input.count + input.count / 8)
		// A UTF-8 character has four bytes at most.
		let end = isLast ? input.count : max(input.count - 3, 0)
		var index = 0
		while index < end {
			if newMark == nil, taken + index >= mark { newMark = given + output.count }
			let first = input[index]
			if first < 0x80 {
				output.append(first)
				index += 1
				continue
			}
			let (scalar, length) = from.decode(input, at: index)
			hasChanged = true
			if let scalar {
				if to == .utf8 {
					append(scalar.value, to: &output)
				} else if let byte = table[scalar.value] {
					output.append(byte)
				} else if !(scalar.value == 0xFEFF && taken + index == 0) {
					// (The mark at the start of a UTF-8 file says nothing anywhere else.)
					output.append(0x3F)
					lost += 1
				}
			} else {
				if to == .utf8 { append(0xFFFD, to: &output) } else { output.append(0x3F) }
				lost += 1
			}
			index += length
		}
		rest = Array(input[index...])
		taken += index
		given += output.count
		if isLast, newMark == nil { newMark = given }
		return output
	}

	private func append(_ value: UInt32, to output: inout [UInt8]) {
		if value < 0x800 {
			output.append(UInt8(0xC0 | value >> 6))
		} else {
			if value < 0x10000 {
				output.append(UInt8(0xE0 | value >> 12))
			} else {
				output.append(UInt8(0xF0 | value >> 18))
				output.append(UInt8(0x80 | value >> 12 & 0x3F))
			}
			output.append(UInt8(0x80 | value >> 6 & 0x3F))
		}
		output.append(UInt8(0x80 | value & 0x3F))
	}
}
