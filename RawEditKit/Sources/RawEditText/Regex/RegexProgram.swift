/// How a document's bytes stand for characters, as far as a regular expression needs it.
public enum RegexEncoding: Sendable, Equatable {
	case utf8
	/// The character of each of the 256 bytes; nil for a byte that has none.
	case singleByte([Unicode.Scalar?])

	func encode(_ text: String) -> [UInt8] {
		switch self {
		case .utf8: return Array(text.utf8)
		case .singleByte(let table):
			return text.unicodeScalars.map { scalar in table.firstIndex(of: scalar).map { UInt8($0) } ?? 0x3F }
		}
	}
}

/// A regular expression made ready to run over bytes: instructions for the
/// characters, and for each set of characters a small automaton that reads the bytes
/// of one. Never changes, so any number of searches on any threads can use it.
final class RegexProgram: Sendable {
	struct Instruction: Sendable {
		enum Operation: Sendable {
			/// One character of the set whose automaton starts at `argument`, then `next`.
			case set
			/// Try `next`, and `other` if that fails.
			case split
			/// Go on if the assertion holds.
			case assertion
			/// Note the position in slot `argument`.
			case save
			case match
		}
		var operation: Operation
		var next = 0
		var other = 0
		var argument = 0
		var assertion = RegexNode.Assertion.lineStart
	}

	/// One byte of a character: where each byte leads (`accept`: the character is complete).
	struct ByteNode: Sendable, Hashable {
		struct Edge: Sendable, Hashable {
			var low: UInt8
			var high: UInt8
			var target: Int
		}
		var edges: [Edge]
	}
	static let accept = -1, nowhere = -2

	let instructions: [Instruction]
	let start: Int
	/// Where a byte leads from each node of the automatons: a row of `classBytes.count`
	/// for every node. `accept`, or `nowhere`.
	let byteTargets: [Int32]
	let encoding: RegexEncoding
	/// Capturing groups, without the whole match.
	let groups: Int
	let names: [String: Int]
	let canBeEmpty: Bool
	/// \b or \B: these need whole characters on both sides.
	let hasWordEdges: Bool
	let hasLineAssertions: Bool
	/// Bytes that the program never tells apart have the same class.
	let byteClasses: [UInt8]
	/// One byte of each class.
	let classBytes: [UInt8]

	static let instructionLimit = 30_000

	init(_ parsed: RegexParser.Result, encoding: RegexEncoding) throws {
		var builder = Builder(encoding: encoding)
		let end = try builder.add(Instruction(operation: .match))
		start = try builder.compile(parsed.node, next: end)
		instructions = builder.instructions
		self.encoding = encoding
		groups = parsed.groups
		names = parsed.names
		canBeEmpty = parsed.node.shortest == 0
		let assertions = builder.instructions.filter { $0.operation == .assertion }.map { $0.assertion }
		hasWordEdges = assertions.contains { $0 == .wordEdge || $0 == .noWordEdge }
		hasLineAssertions = assertions.contains { $0 != .wordEdge && $0 != .noWordEdge }

		var isBorder = [Bool](repeating: false, count: 257)
		for byte in [0x0A, 0x0D] where hasLineAssertions {
			isBorder[byte] = true
			isBorder[byte + 1] = true
		}
		for edge in builder.byteNodes.lazy.flatMap({ $0.edges }) {
			isBorder[Int(edge.low)] = true
			isBorder[Int(edge.high) + 1] = true
		}
		var classes: [UInt8] = [], representatives: [UInt8] = [0]
		for byte in 0..<256 {
			if byte > 0, isBorder[byte] { representatives.append(UInt8(byte)) }
			classes.append(UInt8(representatives.count - 1))
		}
		byteClasses = classes
		classBytes = representatives
		var targets: [Int32] = []
		targets.reserveCapacity(builder.byteNodes.count * representatives.count)
		for node in builder.byteNodes {
			var edge = 0
			for byte in representatives {
				while edge < node.edges.count, node.edges[edge].high < byte { edge += 1 }
				let isIn = edge < node.edges.count && node.edges[edge].low <= byte
				targets.append(Int32(isIn ? node.edges[edge].target : RegexProgram.nowhere))
			}
		}
		byteTargets = targets
	}

	private struct Builder {
		let encoding: RegexEncoding
		var instructions: [Instruction] = []
		/// Number 0 is not used: it stands for "no byte of the character read yet".
		var byteNodes = [ByteNode(edges: [])]
		private var known: [ByteNode: Int] = [:]
		private var roots: [(set: ScalarSet, node: Int)] = []

		init(encoding: RegexEncoding) { self.encoding = encoding }

		mutating func add(_ instruction: Instruction) throws -> Int {
			guard instructions.count < instructionLimit else {
				throw RawEditError.regex(CodedText(.regexTooComplex))
			}
			instructions.append(instruction)
			return instructions.count - 1
		}

		/// Adds what matches `node` and then goes on at `next`; returns where it begins.
		mutating func compile(_ node: RegexNode, next: Int) throws -> Int {
			switch node {
			case .empty: return next
			case .set(let set): return try add(Instruction(operation: .set, next: next, argument: root(of: set)))
			case .assertion(let kind): return try add(Instruction(operation: .assertion, next: next, assertion: kind))
			case .sequence(let parts):
				var next = next
				for part in parts.reversed() { next = try compile(part, next: next) }
				return next
			case .alternatives(let parts):
				var result = try compile(parts[parts.count - 1], next: next)
				for part in parts.dropLast().reversed() {
					let first = try compile(part, next: next)
					result = try add(Instruction(operation: .split, next: first, other: result))
				}
				return result
			case .group(let node, let number):
				let end = try add(Instruction(operation: .save, next: next, argument: number * 2 + 1))
				let body = try compile(node, next: end)
				return try add(Instruction(operation: .save, next: body, argument: number * 2))
			case .repeated(let node, let min, let max, let greedy):
				func split(_ body: Int, _ exit: Int) -> Instruction {
					Instruction(operation: .split, next: greedy ? body : exit, other: greedy ? exit : body)
				}
				var next = next, min = min
				if let max {
					let exit = next
					for _ in 0..<max - min { next = try add(split(try compile(node, next: next), exit)) }
				} else {
					let loop = try add(split(0, next))
					let body = try compile(node, next: loop)
					instructions[loop] = split(body, next)
					// Once at least: in at the body, which needs no second copy.
					next = min > 0 ? body : loop
					min = Swift.max(min - 1, 0)
				}
				for _ in 0..<min {
					let before = instructions.count
					next = try compile(node, next: next)
					// Nothing, however often, is nothing.
					if instructions.count == before { break }
				}
				return next
			}
		}

		// MARK: From characters to bytes

		private mutating func node(_ edges: [ByteNode.Edge]) -> Int {
			var merged: [ByteNode.Edge] = []
			for edge in edges {
				if let last = merged.last, last.target == edge.target, Int(last.high) + 1 == Int(edge.low) {
					merged[merged.count - 1].high = edge.high
				} else {
					merged.append(edge)
				}
			}
			let node = ByteNode(edges: merged)
			if let number = known[node] { return number }
			byteNodes.append(node)
			known[node] = byteNodes.count - 1
			return byteNodes.count - 1
		}

		private mutating func root(of set: ScalarSet) -> Int {
			if let same = roots.first(where: { $0.set == set }) { return same.node }
			let result: Int
			switch encoding {
			case .singleByte(let table):
				result = node((0..<256).compactMap { byte in
					guard let scalar = table[byte], set.contains(scalar.value) else { return nil }
					return ByteNode.Edge(low: UInt8(byte), high: UInt8(byte), target: accept)
				})
			case .utf8:
				var sequences: [[ClosedRange<UInt8>]] = []
				for range in set.ranges { Builder.split(range.lowerBound, range.upperBound, into: &sequences) }
				result = tree(sequences[...], depth: 0)
			}
			roots.append((set, result))
			return result
		}

		/// `sequences` are sorted, and at each depth their ranges are the same or apart.
		private mutating func tree(_ sequences: ArraySlice<[ClosedRange<UInt8>]>, depth: Int) -> Int {
			var edges: [ByteNode.Edge] = []
			var index = sequences.startIndex
			while index < sequences.endIndex {
				let range = sequences[index][depth]
				var end = index + 1
				while end < sequences.endIndex, sequences[end][depth] == range { end += 1 }
				let target = sequences[index].count == depth + 1 ? accept : tree(sequences[index..<end], depth: depth + 1)
				edges.append(ByteNode.Edge(low: range.lowerBound, high: range.upperBound, target: target))
				index = end
			}
			return node(edges)
		}

		/// The characters from `low` to `high` as sequences of byte ranges.
		private static func split(_ low: UInt32, _ high: UInt32, into result: inout [[ClosedRange<UInt8>]]) {
			guard low <= high else { return }
			// Not characters, and not valid in UTF-8.
			if low <= 0xDFFF, high >= 0xD800 {
				if low < 0xD800 { split(low, 0xD7FF, into: &result) }
				if high > 0xDFFF { split(0xE000, high, into: &result) }
				return
			}
			for limit: UInt32 in [0x7F, 0x7FF, 0xFFFF] where low <= limit && high > limit {
				split(low, limit, into: &result)
				split(limit + 1, high, into: &result)
				return
			}
			if high > 0x7F {
				for i: UInt32 in 1..<4 {
					let mask: UInt32 = (1 << (6 * i)) - 1
					guard low & ~mask != high & ~mask else { continue }
					if low & mask != 0 {
						split(low, low | mask, into: &result)
						split((low | mask) + 1, high, into: &result)
						return
					}
					if high & mask != mask {
						split(low, (high & ~mask) - 1, into: &result)
						split(high & ~mask, high, into: &result)
						return
					}
				}
			}
			let first = UTF8.encode(Unicode.Scalar(low)!)!, last = UTF8.encode(Unicode.Scalar(high)!)!
			result.append(zip(first, last).map { $0...$1 })
		}
	}
}

/// A regular expression to search for. It is matched in one pass over the bytes, in
/// a time that grows with the length of the text only: there is nothing in it that
/// needs going back (no \1, no lookahead or lookbehind).
///
/// `^` and `$` are the ends of lines, `.` is any character but a line end, letters
/// are those of every script. Bytes that are no character in the encoding match nothing.
public struct RegexPattern: Sendable, Equatable {
	public let text: String
	public let ignoresCase: Bool
	let program: RegexProgram

	public init(_ text: String, ignoresCase: Bool = false, encoding: RegexEncoding = .utf8) throws {
		self.text = text
		self.ignoresCase = ignoresCase
		program = try RegexProgram(try RegexParser.parse(text, ignoresCase: ignoresCase), encoding: encoding)
	}

	public static func == (a: RegexPattern, b: RegexPattern) -> Bool {
		a.text == b.text && a.ignoresCase == b.ignoresCase && a.program.encoding == b.program.encoding
	}
}

/// What takes the place of a match: text with the match's groups in it. $1 and \1 are
/// a group, $0 and $& the whole match, ${name} or ${1} also a group, $$ a dollar sign;
/// \n, \r, \t and \\ as usual.
public struct RegexTemplate: Sendable, Equatable {
	enum Part: Sendable, Equatable {
		case bytes([UInt8])
		case group(Int)
	}
	let parts: [Part]

	/// The same bytes for every match; nil if there are groups in it.
	public var constant: [UInt8]? {
		if parts.isEmpty { return [] }
		if parts.count == 1, case .bytes(let bytes) = parts[0] { return bytes }
		return nil
	}

	public init(_ text: String, for pattern: RegexPattern) throws {
		let program = pattern.program
		let scalars = Array(text.unicodeScalars)
		var parts: [Part] = []
		var literal = ""
		func flush() {
			if !literal.isEmpty { parts.append(.bytes(program.encoding.encode(literal))) }
			literal = ""
		}
		func group(_ number: Int?, _ name: String) throws {
			guard let number, number <= program.groups else {
				throw RawEditError.regex(CodedText(.regexNoGroup, ["text": .plain(name)]))
			}
			flush()
			parts.append(.group(number))
		}
		var i = 0
		while i < scalars.count {
			let scalar = scalars[i]
			i += 1
			guard scalar == "$" || scalar == "\\", i < scalars.count else {
				literal.unicodeScalars.append(scalar)
				continue
			}
			let next = scalars[i]
			if ("0"..."9").contains(next) {
				i += 1
				var number = Int(next.value) - 0x30
				// $12 is group 12 if there is one, otherwise group 1 and a 2.
				if i < scalars.count, ("0"..."9").contains(scalars[i]), number > 0 {
					let longer = number * 10 + Int(scalars[i].value) - 0x30
					if longer <= program.groups {
						number = longer
						i += 1
					}
				}
				try group(number, "\(scalar)\(number)")
			} else if scalar == "$" {
				if next == "$" {
					literal += "$"
					i += 1
				} else if next == "&" {
					i += 1
					try group(0, "$&")
				} else if next == "{", let end = scalars[i...].firstIndex(of: "}") {
					let name = String(String.UnicodeScalarView(scalars[i + 1..<end]))
					i = end + 1
					try group(Int(name).flatMap { $0 >= 0 ? $0 : nil } ?? program.names[name], "${\(name)}")
				} else {
					literal += "$"
				}
			} else {
				i += 1
				switch next {
				case "n": literal += "\n"
				case "r": literal.unicodeScalars.append("\r")
				case "t": literal += "\t"
				default:
					if next.isASCII, next.properties.isAlphabetic {
						throw RawEditError.regex(CodedText(
							.regexBadEscape, ["text": .plain("\\\(next)"), "position": .number(i - 1)]))
					}
					literal.unicodeScalars.append(next)
				}
			}
		}
		flush()
		self.parts = parts
	}
}
