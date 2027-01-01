#if canImport(RawEditText)
import RawEditText
#endif

/// What stands in front of a `{`: whether that makes it a function, a type or the like.
struct UnitHeader {
	enum Token: Equatable {
		case word([UInt8])
		case sign(UInt8)
		/// `( … )` and `[ … ]` with all that is in them.
		case round, square
	}
	typealias Words = [IndentScanner.StaticWord]
	private static func words(_ text: String) -> Words { text.utf8.split(separator: 0x20).map { IndentScanner.StaticWord(Array($0)) } }

	private static let modifiers = words(
		"public private fileprivate internal open package static final override mutating nonmutating lazy weak unowned required "
			+ "convenience dynamic optional indirect nonisolated isolated distributed async prefix postfix infix borrowing consuming "
			+ "export default declare abstract protected readonly accessor get set")
	private static let types = words(
		"class struct enum union interface namespace record trait impl mod module object extension protocol actor macro")
	private static let functions = words("func fun fn def function init deinit subscript")
	private static let variables = words("var let const")
	private static let control = words(
		"if else for while do switch case default catch try finally return throw new await yield with synchronized using lock foreach "
			+ "when match loop select go defer guard repeat checked fixed until")
	private static let observers = words("didSet willSet")
	private static let typeWord = Array("type".utf8), functionWord = Array("function".utf8), classWord = Array("class".utf8)
	private static let asyncWord = Array("async".utf8), operatorWord = Array("operator".utf8)

	private static func isOne(_ token: Token?, of words: Words) -> Bool {
		guard case .word(let word)? = token else { return false }
		return words.contains { $0.bytes == word }
	}
	private static func isWord(_ token: Token?) -> Bool { if case .word? = token { return true } else { return false } }

	/// Without blanks, strings and comments.
	static func tokens(_ text: ArraySlice<UInt8>) -> [Token] {
		var found: [Token] = []
		var depth = 0
		var at = text.startIndex
		let end = text.endIndex
		while at < end {
			let byte = text[at], next = at + 1 < end ? text[at + 1] : 0
			if byte == 0x2F, next == 0x2F {
				while at < end, text[at] != 0x0A { at += 1 }
				continue
			}
			if byte == 0x2F, next == 0x2A {
				at += 2
				while at < end, !(text[at] == 0x2F && text[at - 1] == 0x2A) { at += 1 }
				at += 1
				continue
			}
			if byte == 0x22 || byte == 0x60 {
				at += 1
				while at < end, text[at] != byte { at += text[at] == 0x5C ? 2 : 1 }
				at += 1
				if depth == 0 { found.append(.sign(byte)) }
				continue
			}
			if Editor.isWordByte(byte) {
				var stop = at
				while stop < end, Editor.isWordByte(text[stop]) { stop += 1 }
				if depth == 0 { found.append(.word(Array(text[at..<stop]))) }
				at = stop
				continue
			}
			switch byte {
			case 0x28, 0x5B:
				if depth == 0 { found.append(byte == 0x28 ? .round : .square) }
				depth += 1
			case 0x29, 0x5D: depth = max(depth - 1, 0)
			default: if depth == 0, byte > 0x20 { found.append(.sign(byte)) }
			}
			at += 1
		}
		return found
	}

	/// Goes past `@name(…)`, `private(set)` and the like.
	private static func skipModifiers(_ tokens: [Token], from start: Int = 0) -> Int {
		var at = start
		while at < tokens.count {
			if tokens[at] == .sign(0x40), at + 1 < tokens.count, isWord(tokens[at + 1]) {
				at += 2
				while at + 1 < tokens.count, tokens[at] == .sign(0x2E), isWord(tokens[at + 1]) { at += 2 }
				if at < tokens.count, tokens[at] == .round { at += 1 }
			} else if isOne(tokens[at], of: modifiers) {
				if at + 1 < tokens.count, tokens[at + 1] == .round {
					// `private(set) var`, but not a function called `get`.
					guard at + 2 < tokens.count, isWord(tokens[at + 2]) else { return at }
					at += 1
				}
				at += 1
			} else {
				break
			}
		}
		return at
	}

	/// Nothing but what can stand in a line of its own before a declaration.
	static func isPrefix(_ line: ArraySlice<UInt8>) -> Bool {
		if line.first == 0x23, line.dropFirst().first == 0x5B { return true }
		let tokens = tokens(line)
		return !tokens.isEmpty && skipModifiers(tokens) == tokens.count
	}

	/// `body`: what the block begins with.
	static func isUnit(_ header: ArraySlice<UInt8>, body: ArraySlice<UInt8>, style: Style) -> Bool {
		let tokens = tokens(header)
		if style == .rules { return !tokens.isEmpty && tokens.last != .sign(0x23) && tokens.last != .sign(0x24) }
		var at = skipModifiers(tokens)
		if at < tokens.count, style == .script, tokens[at] == .sign(0x2A) || tokens[at] == .sign(0x23) { at += 1 }
		guard at < tokens.count else { return false }
		let first = tokens[at], second = at + 1 < tokens.count ? tokens[at + 1] : nil
		if isOne(first, of: control) { return false }
		// `=` by itself, not the one of `=>` or `==`.
		func isEqual(_ index: Int) -> Bool {
			guard tokens[index] == .sign(0x3D) else { return false }
			return !(index + 1 < tokens.count && (tokens[index + 1] == .sign(0x3E) || tokens[index + 1] == .sign(0x3D)))
				&& !(index > 0 && tokens[index - 1] == .sign(0x3D))
		}
		let equal = (at..<tokens.count).first { isEqual($0) }
		switch style {
		case .rules: return true
		case .swift:
			if first == .word(classWord), isOne(second, of: functions) || isOne(second, of: variables) {
				at += 1
			} else if isOne(first, of: types) {
				return isWord(second)
			}
			if isOne(tokens[at], of: functions) { return second != nil }
			guard isOne(tokens[at], of: variables) else { return false }
			if equal == nil { return true }
			let start = body.drop { $0 <= 0x20 }
			return observers.contains { start.starts(with: $0.bytes) }
		case .script:
			if first == .word(functionWord) || (isOne(first, of: types) && second != nil && second != .round && second != .sign(0x2E)) { return true }
			if first == .word(typeWord), isWord(second) { return equal != nil }
			let isArrow = tokens.count >= 2 && tokens[tokens.count - 2] == .sign(0x3D) && tokens[tokens.count - 1] == .sign(0x3E)
			// `name = function …`, `name: async (…) =>`
			if var value = equal ?? (second == .sign(0x3A) ? at + 1 : nil) {
				value += 1
				if value < tokens.count, tokens[value] == .word(asyncWord) { value += 1 }
				return isArrow || (value < tokens.count && (tokens[value] == .word(functionWord) || tokens[value] == .word(classWord)))
			}
			if isArrow { return false }
			// A method: `name(…)`, `name<T>(…): Type`, `[name]()`
			guard isWord(first) || first == .square, let round = tokens[at...].firstIndex(of: .round), round > at else { return false }
			return round == at + 1 || second == .sign(0x3C)
		case .lines, .statements:
			let round = tokens[at...].firstIndex(of: .round)
			for index in at..<tokens.count {
				if index == equal || index == round { break }
				if isOne(tokens[index], of: types) { return index + 1 < tokens.count }
				if isOne(tokens[index], of: functions) { return true }
			}
			if isOne(first, of: functions) { return true }
			guard style == .statements, let round else { return false }
			// `- (void)name`
			if round == at + 1, first == .sign(0x2D) || first == .sign(0x2B) { return true }
			if tokens[at..<round].contains(.word(operatorWord)) { return true }
			if let equal, equal < round { return false }
			return round > at && isWord(tokens[round - 1]) && !isOne(tokens[round - 1], of: control)
		}
	}

	/// How declarations are written.
	enum Style {
		case swift
		/// JavaScript and TypeScript.
		case script
		/// C and its relatives.
		case statements
		/// Go, Kotlin, Scala: words tell what it is.
		case lines
		/// CSS: every block is one.
		case rules
	}
}

extension Editor {
	/// How far comments and the like around a unit can reach.
	static let unitMargin = 4096

	/// Whether the kind of text has units that `selectUnit` knows.
	public var canSelectUnit: Bool { structure == .headings || unitStyle != nil }

	private var unitStyle: UnitHeader.Style? {
		guard let rules = indentRules else { return nil }
		let language = fixedLanguage ?? language
		if language == .json { return nil }
		if rules.isMarkup || rules.indentsCases { return .script }
		if !rules.hasLineComments { return .rules }
		if rules.continuesLists { return .swift }
		if rules.endsWithLines { return .lines }
		guard rules.hasBareBodies else {
			// SCSS and LESS, or JSON with comments.
			let ending = (path ?? "").utf8.suffix(5)
			return [".scss", ".less"].contains { Array($0.utf8) == Array(ending) } ? .rules : nil
		}
		return .statements
	}

	/// Selects the function, class or the like that the cursor is in, in whole lines and with the comment that documents
	/// it; an element of HTML, a rule of CSS, a section of Markdown. If it is selected already, the next one around it. The
	/// view stays where it is. False if there is none.
	@discardableResult
	public func selectUnit() throws -> Bool {
		sync()
		guard mode == .text else { return false }
		let range = selection ?? cursor..<cursor
		let unit = structure == .headings ? section(around: range) : unitStyle == nil ? nil : try part(around: range, isUnit: true)
		guard let unit else {
			notice = CodedText(.noUnit)
			return false
		}
		setSelection(anchor: unit.lowerBound, cursor: unit.upperBound)
		return true
	}

	/// A heading with all that belongs to it.
	private func section(around range: Range<Int>) -> Range<Int>? {
		let marks = headingMarks
		var level: UInt8 = 7
		for index in marks.indices.reversed() where marks[index].offset <= range.lowerBound && UInt8(marks[index].level) < level {
			level = UInt8(marks[index].level)
			let end = marks[(index + 1)...].first { UInt8($0.level) <= level }?.offset ?? document.count
			let section = marks[index].offset..<end
			if range.upperBound <= end, section != range { return section }
		}
		return nil
	}

	/// The unit that the brackets belong to, if they belong to one. `bytes` begin at `from`.
	func unit(of pair: IndentScanner.Pair, in bytes: [UInt8], from: Int, snapshot: TextSnapshot) throws -> Range<Int>? {
		guard let style = unitStyle else { return nil }
		if pair.kind != .element {
			let header = bytes[max(pair.statement, pair.open - Editor.unitMargin)..<pair.open]
			let body = bytes[pair.open + 1..<min(pair.open + 1 + 256, pair.close)]
			guard UnitHeader.isUnit(header, body: body, style: pair.kind == .style ? .rules : style) else { return nil }
		}

		// What is in the same line after it.
		let close = from + pair.close + 1
		let after = try snapshot.bytes(in: close..<min(close + Editor.unitMargin, snapshot.count))
		let feed = after.firstIndex(of: 0x0A)
		let line = after[..<(feed ?? after.count)]
		var rest = line
		func skipBlanks() { rest = rest.drop { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D } }
		var end = close
		if pair.kind == .code {
			skipBlanks()
			if style == .statements, rest.last(where: { $0 > 0x20 }) == 0x3B,
				rest.allSatisfy({ Editor.isWordByte($0) || [0x20, 0x09, 0x0D, 0x2A, 0x2C, 0x3B, 0x5B, 0x5D].contains($0) })
			{
				// `} name;`
				rest = rest.suffix(0)
				end = close + line.count
			} else if let sign = rest.first, sign == 0x3B || sign == 0x2C {
				rest = rest.dropFirst()
				end = close + rest.startIndex
			}
		}
		skipBlanks()
		let isLast = rest.isEmpty || rest.starts(with: [0x2F, 0x2F])

		// What is before it, back to the start of its line and over the lines that belong to it.
		let start = from + pair.statement
		let before = try snapshot.bytes(in: max(start - (64 << 10), 0)..<start)
		var top = before.count
		while top > 0, before[top - 1] == 0x20 || before[top - 1] == 0x09 { top -= 1 }
		guard isLast, top == 0 ? start == before.count : before[top - 1] == 0x0A else { return start..<end }
		end = close + (feed.map { $0 + 1 } ?? line.count)
		if pair.kind == .code { top = UnitHeader.startOfPrefixes(before[..<top], isGo: style == .lines) }
		return start - before.count + top..<end
	}
}

extension UnitHeader {
	/// `text` ends with a whole line. Where the comments and attributes begin that stand right above its end.
	static func startOfPrefixes(_ text: ArraySlice<UInt8>, isGo: Bool) -> Int {
		var top = text.endIndex
		// In a comment of several lines, up to its first one.
		var isInside = false
		var candidate = top
		while candidate > text.startIndex {
			let start = text[..<(candidate - 1)].lastIndex(of: 0x0A).map { $0 + 1 } ?? text.startIndex
			var line = text[start..<candidate - 1]
			while let last = line.last, last <= 0x20 { line.removeLast() }
			line = line.drop { $0 == 0x20 || $0 == 0x09 }
			candidate = start
			func starts(_ signs: [UInt8]) -> Bool { line.starts(with: signs) }
			if isInside || line.suffix(2).elementsEqual([0x2A, 0x2F]) {
				if starts([0x2F, 0x2A]) {
					guard starts([0x2F, 0x2A, 0x2A]) || starts([0x2F, 0x2A, 0x21]) else { break }
					isInside = false
					top = start
				} else {
					isInside = true
				}
			} else if starts([0x2F, 0x2F, 0x2F]) || starts([0x2F, 0x2F, 0x21]) || (isGo && starts([0x2F, 0x2F])) || isPrefix(line) {
				top = start
			} else {
				break
			}
		}
		return top
	}
}
