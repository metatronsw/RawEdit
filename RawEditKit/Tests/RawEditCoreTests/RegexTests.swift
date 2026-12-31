import Foundation
import Testing
@testable import RawEditCore
@testable import RawEditText

private func all(_ pattern: String, _ text: String, ignoresCase: Bool = false) throws -> [String] {
	let bytes = Array(text.utf8)
	let snapshot = Document(bytes: bytes).snapshot()
	let regex = SearchPattern.regex(try RegexPattern(pattern, ignoresCase: ignoresCase))
	let ranges = try snapshot.ranges(of: regex)
	#expect(try snapshot.matchCount(of: regex) == ranges.count, "\(pattern) counted in \(text)")
	return ranges.map { String(decoding: bytes[$0], as: UTF8.self) }
}

@Test func whatRegularExpressionsMatch() throws {
	#expect(try all("a.c", "abc aéc a\nc a🎉c") == ["abc", "aéc", "a🎉c"])
	#expect(try all("(?s)a.c", "a\nc") == ["a\nc"])
	#expect(try all("\\w+", "árvíztűrő tükörfúrógép, x_1") == ["árvíztűrő", "tükörfúrógép", "x_1"])
	#expect(try all("\\bár\\b", "ár kár ára ár") == ["ár", "ár"])
	#expect(try all("\\Bár", "ár kár ára ár") == ["ár"])
	#expect(try all("árvíz", "ÁRVÍZ Árvíz", ignoresCase: true) == ["ÁRVÍZ", "Árvíz"])
	#expect(try all("(?i:a)b", "Ab AB ab") == ["Ab", "ab"])
	#expect(try all("[^a-c]+", "abcdefa") == ["def"])
	#expect(try all("[]x-]+", "a]x-b") == ["]x-"])
	#expect(try all("[\\d.]+", "v1.25 b") == ["1.25"])
	#expect(try all("a{2,3}", "a aa aaaaa") == ["aa", "aaa", "aa"])
	#expect(try all("a{,3}{x}", "a{,3}{x}") == ["a{,3}{x}"], "braces that say nothing are characters")
	#expect(try all("<.+?>", "<a><b>") == ["<a>", "<b>"])
	#expect(try all("<.+>", "<a><b>") == ["<a><b>"])
	#expect(try all("a|ab", "ab") == ["a"], "the first alternative, not the longest")
	#expect(try all("ab|a", "ab") == ["ab"])
	#expect(try all("\\x41\\u00e9\\x{1F389}", "Aé🎉") == ["Aé🎉"])
	#expect(try all("a\\n+b", "a\n\nb") == ["a\n\nb"])
	#expect(try all("\\$\\(\\/", "$(/") == ["$(/"])
	// Lines, with either kind of end.
	#expect(try all("^.*$", "one\r\ntwo\n\nfour") == ["one", "two", "", "four"])
	#expect(try all("o$", "o\r\noo\no") == ["o", "o", "o"])
	#expect(try all("\\R", "a\r\nb\nc\rd") == ["\r\n", "\n", "\r"])
	#expect(try all("\\Aa|a\\z", "a\na\na") == ["a", "a"])
	#expect(try all("^", "a\nb\n") == ["", "", ""])
	#expect(try all("x*", "axxb") == ["", "xx", ""], "nothing right behind a match does not count")
	#expect(try all("", "ab") == ["", "", ""])
}

@Test func bytesThatAreNoCharactersMatchNothing() throws {
	let bytes: [UInt8] = [0x61, 0xFF, 0x62, 0xC3, 0x63, 0xC3, 0xA9]
	let snapshot = Document(bytes: bytes).snapshot()
	#expect(try snapshot.ranges(of: .regex(RegexPattern("."))) == [0..<1, 2..<3, 4..<5, 5..<7])
	// One byte for each character.
	let latin = RegexEncoding.singleByte((0...255).map { Unicode.Scalar(UInt8($0)) })
	#expect(try snapshot.ranges(of: .regex(RegexPattern("\\xFFb|\u{E9}", encoding: latin))).first == 1..<3)
	#expect(try snapshot.ranges(of: .regex(RegexPattern("[\\x80-\\xFF]", encoding: latin))).count == 4)
}

@Test func whatIsWrongWithARegularExpressionIsTold() {
	let cases: [(String, TextCode)] = [
		("(a", .regexOpenGroup), ("a)", .regexStrayClose), ("[a", .regexOpenClass), ("*a", .regexNothingToRepeat),
		("a**", .regexNothingToRepeat), ("a++", .regexNothingToRepeat), ("^*", .regexNothingToRepeat), ("\\q", .regexBadEscape), ("a\\", .regexBadEscape),
		("\\xZZ", .regexBadEscape), ("[z-a]", .regexBadRange), ("a{3,2}", .regexBadRange), ("(a)\\1", .regexUnsupported),
		("(?=a)", .regexUnsupported), ("(?<!a)b", .regexUnsupported), ("(?>a)", .regexUnsupported),
		("((a{1000}){1000}){1000}", .regexTooComplex), ("(?", .regexUnsupported), ("[", .regexOpenClass),
		(String(repeating: "(", count: 100_000), .regexTooComplex),
	]
	for (pattern, code) in cases {
		do {
			_ = try RegexPattern(pattern)
			Issue.record("\(pattern.prefix(30)) was accepted")
		} catch RawEditError.regex(let text) {
			#expect(text.code == code, "\(pattern.prefix(30))")
		} catch { Issue.record("\(error)") }
	}
	#expect(throws: Never.self) { try RegexPattern("(?:){1000000}(a|){3}") }
	#expect(throws: Never.self) { try RegexPattern(String(repeating: "(a|(?:", count: 25) + "b" + String(repeating: "))+", count: 25)) }
}

/// A random expression; none that can match nothing is repeated, because programs
/// disagree about what that means.
private func randomPattern(_ rng: inout SplitMix, depth: Int = 0) -> (text: String, canBeEmpty: Bool) {
	switch Int.random(in: 0..<(depth > 3 ? 4 : 12), using: &rng) {
	case 0, 1: return (["a", "b", "é"].randomElement(using: &rng)!, false)
	case 2: return ([".", "[ab]", "[^a]", "\\w"].randomElement(using: &rng)!, false)
	case 3: return (["^", "$", "\\b", "\\B", "\\n"].randomElement(using: &rng)!, true)
	case 4, 5, 6:
		let a = randomPattern(&rng, depth: depth + 1), b = randomPattern(&rng, depth: depth + 1)
		return (a.text + b.text, a.canBeEmpty && b.canBeEmpty)
	case 7, 8:
		let a = randomPattern(&rng, depth: depth + 1), b = randomPattern(&rng, depth: depth + 1)
		return ("(\(a.text)|\(b.text))", a.canBeEmpty || b.canBeEmpty)
	default:
		let a = randomPattern(&rng, depth: depth + 1)
		guard !a.canBeEmpty else { return a }
		let sign = ["*", "+", "?", "{2}", "{1,2}", "*?", "+?", "??"].randomElement(using: &rng)!
		return ("(\(a.text))\(sign)", !(sign.hasPrefix("+") || sign.hasPrefix("{")))
	}
}

/// Against the system's own engine, with small blocks and few states, so that all the
/// borders are crossed.
@Test func randomRegularExpressionsMatchWhatTheSystemsDo() throws {
	var rng = SplitMix(4711)
	var found = 0
	for _ in 0..<3000 {
		let pattern = randomPattern(&rng).text
		var text = ""
		for _ in 0..<Int.random(in: 0...30, using: &rng) { text += ["a", "b", "é", "a", " ", "\n"].randomElement(using: &rng)! }
		// (At the very end after a line feed the system's ^ does not match; here it does.)
		text += "b"
		let system = try NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
		var expected: [[Range<Int>?]] = []
		var end = -1
		for match in system.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)) {
			let groups = (0..<match.numberOfRanges).map { i -> Range<Int>? in
				guard let range = Range(match.range(at: i), in: text) else { return nil }
				return text.utf8.distance(from: text.startIndex, to: range.lowerBound)
					..< text.utf8.distance(from: text.startIndex, to: range.upperBound)
			}
			if groups[0]!.isEmpty, groups[0]!.lowerBound == end { continue }
			end = groups[0]!.upperBound
			expected.append(groups)
		}
		let regex = try RegexPattern(pattern)
		let snapshot = Document(bytes: Array(text.utf8)).snapshot()
		let scanner = RegexScanner(regex, snapshot, blockSize: 64, stateLimit: 16)
		var ranges: [Range<Int>] = []
		try scanner.forEach(in: 0..<snapshot.count + 1, isCancelled: { false }) { ranges.append($0); return true }
		#expect(ranges == expected.map { $0[0]! }, "\(pattern) in \(text.debugDescription)")
		#expect(try scanner.matchCount(isCancelled: { false }) == ranges.count, "\(pattern) counted in \(text.debugDescription)")
		for groups in expected {
			#expect(try scanner.groups(of: groups[0]!) == groups, "groups of \(pattern) in \(text.debugDescription)")
		}
		found += ranges.count
	}
	#expect(found > 5000)
}

@Test func searchingBothWaysAndAcrossBlocks() throws {
	var rng = SplitMix(99)
	var bytes: [UInt8] = []
	for _ in 0..<12_000 {
		bytes += Array(["foo", "bar=12", "key = value7", "é", "x", "aaaa"].randomElement(using: &rng)!.utf8)
		bytes.append([0x20, 0x20, 0x0A].randomElement(using: &rng)!)
	}
	let snapshot = Document(bytes: bytes).snapshot()
	for text in ["\\w+ ?= ?\\w+\\d", "^[^ \\n]+$", "a+b?", "é\\b"] {
		let regex = try RegexPattern(text)
		let pattern = SearchPattern.regex(regex)
		let ranges = try snapshot.ranges(of: pattern)
		#expect(ranges.count > 300)
		var small: [Range<Int>] = []
		try RegexScanner(regex, snapshot, blockSize: 77, stateLimit: 16).forEach(in: 0..<snapshot.count + 1, isCancelled: { false }) {
			small.append($0)
			return true
		}
		#expect(small == ranges)
		#expect(try snapshot.matchCount(of: pattern) == ranges.count)
		for _ in 0..<30 {
			let i = Int.random(in: 1..<ranges.count, using: &rng)
			#expect(try snapshot.lastMatch(of: pattern, startingIn: 0..<ranges[i].lowerBound) == ranges[i - 1])
			#expect(try snapshot.firstMatch(of: pattern, startingIn: ranges[i - 1].upperBound..<snapshot.count + 1) == ranges[i])
		}
	}
	#expect(try snapshot.lastMatch(of: .regex(RegexPattern("nowhere")), startingIn: 0..<snapshot.count + 1) == nil)
	#expect(try snapshot.matchCount(of: .regex(RegexPattern("a")), isCancelled: { true }) == nil)
}

@Test func replacementsWithGroups() throws {
	func replaced(_ pattern: String, _ template: String, _ text: String) throws -> String {
		let regex = try RegexPattern(pattern)
		let document = Document(bytes: Array(text.utf8))
		let snapshot = document.snapshot()
		let ranges = try snapshot.ranges(of: .regex(regex))
		let made = try #require(try snapshot.replacements(for: ranges, with: RegexTemplate(template, for: regex), of: regex))
		document.replace(ranges: ranges, with: made.bytes, ends: made.ends)
		let result = String(decoding: try document.bytes(in: 0..<document.count), as: UTF8.self)
		_ = document.undo()
		#expect(try document.bytes(in: 0..<document.count) == Array(text.utf8), "one step")
		return result
	}
	#expect(try replaced("(\\w+)=(\\w+)", "$2=$1", "a=1 bé=2") == "1=a 2=bé")
	#expect(try replaced("(?<k>\\w)(x)?", "[${k}|${2}|$0]", "axb") == "[a|x|ax][b||b]")
	#expect(try replaced("a", "$$\\t\\n\\\\$ $&\\0", "a") == "$\t\n\\$ aa")
	#expect(try replaced("(a)", "$12", "a") == "a2")
	#expect(try replaced("^", "> ", "a\nb") == "> a\n> b")
	#expect(try replaced("\\s+$", "", "a  \nb\t") == "a\nb")
	#expect(try replaced("(\\d+)", "", "1a22") == "a")
	for bad in ["$2", "${x}", "\\q"] { #expect(throws: RawEditError.self) { try RegexTemplate(bad, for: RegexPattern("(a)")) } }
	#expect(try RegexTemplate("x\\n", for: RegexPattern("a")).constant == Array("x\n".utf8))
}
