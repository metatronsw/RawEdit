/// A regular expression as it was typed, taken apart.
indirect enum RegexNode {
	enum Assertion: Sendable { case lineStart, lineEnd, textStart, textEnd, wordEdge, noWordEdge }

	case empty
	case set(ScalarSet)
	case assertion(Assertion)
	case sequence([RegexNode])
	/// The first alternative that leads to a match counts.
	case alternatives([RegexNode])
	case repeated(RegexNode, min: Int, max: Int?, greedy: Bool)
	case group(RegexNode, number: Int)

	/// The fewest characters that it matches.
	var shortest: Int {
		switch self {
		case .empty, .assertion: return 0
		case .set: return 1
		case .sequence(let parts): return parts.reduce(0) { min($0 + $1.shortest, 1 << 20) }
		case .alternatives(let parts): return parts.map { $0.shortest }.min() ?? 0
		case .repeated(let node, let min, _, _): return Swift.min(node.shortest * min, 1 << 20)
		case .group(let node, _): return node.shortest
		}
	}
}

struct RegexParser {
	private let text: [Unicode.Scalar]
	private var at = 0
	private var ignoresCase: Bool
	/// `.` matches line ends too: (?s).
	private var dotMatchesAll = false
	private var depth = 0
	private(set) var groups = 0
	private(set) var names: [String: Int] = [:]

	private init(_ text: String, ignoresCase: Bool) {
		self.text = Array(text.unicodeScalars)
		self.ignoresCase = ignoresCase
	}

	struct Result {
		var node: RegexNode
		var groups: Int
		var names: [String: Int]
	}

	static func parse(_ text: String, ignoresCase: Bool) throws -> Result {
		var parser = RegexParser(text, ignoresCase: ignoresCase)
		let node = try parser.alternatives()
		if parser.at < parser.text.count { throw parser.error(.regexStrayClose, parser.at) }
		return Result(node: node, groups: parser.groups, names: parser.names)
	}

	private func error(_ code: TextCode, _ position: Int, _ part: String = "") -> RawEditError {
		.regex(CodedText(code, ["position": .number(position + 1), "text": .plain(part)]))
	}

	private var next: Unicode.Scalar? { at < text.count ? text[at] : nil }

	private mutating func take(_ scalar: Unicode.Scalar) -> Bool {
		guard next == scalar else { return false }
		at += 1
		return true
	}

	private mutating func take(_ string: String) -> Bool {
		let wanted = Array(string.unicodeScalars)
		guard at + wanted.count <= text.count, Array(text[at..<at + wanted.count]) == wanted else { return false }
		at += wanted.count
		return true
	}

	private func set(_ set: ScalarSet) -> RegexNode { .set(ignoresCase ? set.ignoringCase : set) }

	// MARK: Structure

	private mutating func alternatives() throws -> RegexNode {
		var parts = [try sequence()]
		while take("|") { parts.append(try sequence()) }
		return parts.count == 1 ? parts[0] : .alternatives(parts)
	}

	private mutating func sequence() throws -> RegexNode {
		var parts: [RegexNode] = []
		while let scalar = next, scalar != "|", scalar != ")" {
			let start = at
			let node = try single()
			parts.append(try repetition(of: node, from: start))
		}
		return parts.count == 1 ? parts[0] : parts.isEmpty ? .empty : .sequence(parts)
	}

	private mutating func repetition(of node: RegexNode, from start: Int) throws -> RegexNode {
		let sign = at
		let limits: (Int, Int?)
		if take("*") {
			limits = (0, nil)
		} else if take("+") {
			limits = (1, nil)
		} else if take("?") {
			limits = (0, 1)
		} else if let braces = try bracedLimits() {
			limits = braces
		} else {
			return node
		}
		let greedy = !take("?")
		// Another one right after it: a possessive x++, or a slip.
		if next == "*" || next == "+" || next == "?" { throw error(.regexNothingToRepeat, at, String(Character(text[at]))) }
		if case .assertion = node { throw error(.regexNothingToRepeat, sign, String(Character(text[sign]))) }
		return .repeated(node, min: limits.0, max: limits.1, greedy: greedy)
	}

	/// {3}, {3,} or {3,5}; anything else in braces stands for itself.
	private mutating func bracedLimits() throws -> (Int, Int?)? {
		let start = at
		guard take("{") else { return nil }
		func number(_ at: inout Int) -> Int? {
			var value: Int?
			while at < text.count, let digit = ScalarSet.digits.contains(text[at].value) ? Int(text[at].value) - 0x30 : nil {
				value = min((value ?? 0) * 10 + digit, 1_000_000)
				at += 1
			}
			return value
		}
		if let low = number(&at) {
			if take("}") { return (low, low) }
			if take(",") {
				let high = number(&at)
				if take("}") {
					if let high, high < low { throw error(.regexBadRange, start, String(String.UnicodeScalarView(text[start..<at]))) }
					return (low, high)
				}
			}
		}
		at = start
		return nil
	}

	private mutating func single() throws -> RegexNode {
		let start = at
		let scalar = text[at]
		at += 1
		switch scalar {
		case "(": return try group(start)
		case "[": return try bracketed(start)
		case ".": return .set(dotMatchesAll ? .all : ScalarSet.lineEnds.inverted)
		case "^": return .assertion(.lineStart)
		case "$": return .assertion(.lineEnd)
		case "*", "+", "?": throw error(.regexNothingToRepeat, start, String(Character(scalar)))
		case "{":
			at = start
			if try bracedLimits() != nil { throw error(.regexNothingToRepeat, start, "{") }
			at = start + 1
			return set(ScalarSet(scalar))
		case "\\": return try escape(start)
		default: return set(ScalarSet(scalar))
		}
	}

	private mutating func group(_ start: Int) throws -> RegexNode {
		depth += 1
		defer { depth -= 1 }
		// (Threads other than the first one have small stacks.)
		guard depth <= 50 else { throw error(.regexTooComplex, start) }
		let outer = (ignoresCase, dotMatchesAll)
		var number: Int?
		if take("?") {
			if take("P<") || (take("<") && next != "=" && next != "!") {
				var name = ""
				while let scalar = next, scalar != ">" {
					name.unicodeScalars.append(scalar)
					at += 1
				}
				guard take(">"), !name.isEmpty, names[name] == nil else { throw error(.regexUnsupported, start, "(?<\(name)") }
				groups += 1
				number = groups
				names[name] = groups
			} else if !take(":") {
				// Settings: (?i) up to the end of the group around it, (?i:...) only here.
				var isOn = true
				var known = false
				while let scalar = next, scalar == "i" || scalar == "s" || scalar == "m" || scalar == "-" {
					switch scalar {
					case "i": ignoresCase = isOn
					case "s": dotMatchesAll = isOn
					case "m": if !isOn { throw error(.regexUnsupported, start, "(?-m") }  // ^ and $ always go by lines
					default: isOn = false
					}
					known = known || scalar != "-"
					at += 1
				}
				if known, take(")") { return .empty }
				guard known, take(":") else {
					let end = min(max(at + 1, start + 3), text.count)
					throw error(.regexUnsupported, start, String(String.UnicodeScalarView(text[start..<end])))
				}
			}
		} else {
			groups += 1
			number = groups
		}
		let node = try alternatives()
		guard take(")") else { throw error(.regexOpenGroup, start) }
		(ignoresCase, dotMatchesAll) = outer
		return number.map { .group(node, number: $0) } ?? node
	}

	// MARK: Characters

	private mutating func escape(_ start: Int) throws -> RegexNode {
		guard let scalar = next else { throw error(.regexBadEscape, start, "\\") }
		switch scalar {
		case "b": at += 1; return .assertion(.wordEdge)
		case "B": at += 1; return .assertion(.noWordEdge)
		case "A": at += 1; return .assertion(.textStart)
		case "z", "Z": at += 1; return .assertion(.textEnd)
		case "R":
			at += 1
			return .alternatives([.sequence([.set(ScalarSet("\r")), .set(ScalarSet("\n"))]), .set(ScalarSet("\n\r"))])
		default: break
		}
		if let kind = kind(scalar) {
			at += 1
			return .set(kind)
		}
		return set(ScalarSet(try escapedCharacter(start)))
	}

	/// \d, \w, \s and their opposites.
	private func kind(_ scalar: Unicode.Scalar) -> ScalarSet? {
		switch scalar {
		case "d": return .digits
		case "D": return ScalarSet.digits.inverted
		case "w": return .word
		case "W": return ScalarSet.word.inverted
		case "s": return .spaces
		case "S": return ScalarSet.spaces.inverted
		default: return nil
		}
	}

	/// One character written with a backslash (which has been read).
	private mutating func escapedCharacter(_ start: Int) throws -> Unicode.Scalar {
		guard let scalar = next else { throw error(.regexBadEscape, start, "\\") }
		at += 1
		switch scalar {
		case "n": return "\n"
		case "r": return "\r"
		case "t": return "\t"
		case "f": return "\u{0C}"
		case "v": return "\u{0B}"
		case "e": return "\u{1B}"
		case "0": return "\0"
		case "x", "u":
			var digits = ""
			if take("{") {
				while let digit = next, digit != "}", digits.count < 8 {
					digits.unicodeScalars.append(digit)
					at += 1
				}
				guard take("}") else { throw error(.regexBadEscape, start, "\\\(scalar){") }
			} else {
				let wanted = scalar == "x" ? 2 : 4
				while digits.count < wanted, let digit = next {
					digits.unicodeScalars.append(digit)
					at += 1
				}
				guard digits.unicodeScalars.count == wanted else { throw error(.regexBadEscape, start, "\\\(scalar)\(digits)") }
			}
			guard digits.unicodeScalars.allSatisfy({ $0.properties.isASCIIHexDigit }), let value = UInt32(digits, radix: 16),
				let result = Unicode.Scalar(value)
			else { throw error(.regexBadEscape, start, "\\\(scalar)\(digits)") }
			return result
		case "1"..."9": throw error(.regexUnsupported, start, "\\\(scalar)")
		default:
			// A letter without a meaning is a slip; signs stand for themselves.
			if scalar.isASCII, scalar.properties.isAlphabetic { throw error(.regexBadEscape, start, "\\\(scalar)") }
			return scalar
		}
	}

	private mutating func bracketed(_ start: Int) throws -> RegexNode {
		let isNegated = take("^")
		var result: [ClosedRange<UInt32>] = []
		var isFirst = true
		while true {
			guard let scalar = next else { throw error(.regexOpenClass, start) }
			let place = at
			at += 1
			// A ] at once is one of the characters.
			if scalar == "]", !isFirst { break }
			isFirst = false
			var low = scalar
			if scalar == "\\" {
				if let known = next, let kind = kind(known) {
					at += 1
					result += kind.ranges
					continue
				}
				if take("b") { low = "\u{08}" } else { low = try escapedCharacter(place) }
			}
			// A - that is first or last is one of the characters too.
			if next == "-", at + 1 < text.count, text[at + 1] != "]" {
				at += 1
				var high = text[at]
				at += 1
				if high == "\\" {
					if let known = next, kind(known) != nil { throw error(.regexBadRange, place, "\(low)-\\\(known)") }
					high = try escapedCharacter(at - 1)
				}
				guard low.value <= high.value else { throw error(.regexBadRange, place, "\(low)-\(high)") }
				result.append(low.value...high.value)
			} else {
				result.append(low.value...low.value)
			}
		}
		var set = ScalarSet(result)
		if ignoresCase { set = set.ignoringCase }
		return .set(isNegated ? set.inverted : set)
	}
}
