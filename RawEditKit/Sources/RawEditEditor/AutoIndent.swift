#if canImport(RawEditText)
import RawEditText
import RawEditHighlight
#endif

/// What tells how far lines are indented: the brackets of a language, or the elements of a markup.
struct IndentRules {
	/// Marks that strings stand between.
	var quotes: [UInt8] = [0x22, 0x27]
	var hasLineComments = true
	/// Elements are levels too: `<a>` … `</a>`. In a markup, brackets count in scripts and styles only.
	var hasTags = false
	var isMarkup = false
	/// The names of elements are the same in capitals, and some have no end.
	var isHTML = false
	/// `case` stands one level inside of its `switch`.
	var indentsCases = false
	/// An `if` needs no brackets around a single statement.
	var hasBareBodies = true
	/// A statement may go on after a comma.
	var continuesLists = false
	/// A statement ends with its line, unless the next one goes on with it; else with a `;`.
	var endsWithLines = false
	/// Nothing is known but the brackets: no strings and no comments.
	var hasOnlyBrackets = false
	var isJSON = false
	/// A `[` counts like a `{` for `IndentScanner.pairs`.
	var notesLists = false

	/// Nil for what has no such signs, or where the indentation itself is the sign (Python, YAML).
	static func of(path: String?, language: CodeLanguageKind?, comments: CommentStyle) -> IndentRules? {
		var ending: [UInt8] = []
		if let path {
			let name = Array(path.utf8)
			if let dot = name.lastIndex(of: 0x2E) { ending = name[(dot + 1)...].map { (0x41...0x5A).contains($0) ? $0 | 0x20 : $0 } }
		}
		func isOne(of endings: [String]) -> Bool { endings.contains { Array($0.utf8) == ending } }
		var rules = IndentRules()
		if language == .markdown { return nil }
		if comments.open == "<!--" {
			guard !isOne(of: ["md", "markdown", "mdown"]) else { return nil }
			rules.hasTags = true
			rules.isMarkup = true
			rules.isHTML = language == .html || isOne(of: ["html", "htm", "vue"])
			rules.endsWithLines = true
			return rules
		}
		if comments.open == "/*" {
			rules.hasLineComments = false
			rules.hasBareBodies = false
			return rules
		}
		guard comments.line == "//", !isOne(of: ["fs", "fsx"]) else { return nil }
		if language == .swift || isOne(of: ["swift"]) {
			rules.quotes = [0x22]
			rules.hasBareBodies = false
			rules.continuesLists = true
			rules.endsWithLines = true
		} else if language == .javaScript || language == .jsx || isOne(of: ["ts", "tsx", "jsx"]) {
			rules.quotes = [0x22, 0x27, 0x60]
			rules.indentsCases = true
			rules.endsWithLines = true
			rules.hasTags = language == .jsx || isOne(of: ["tsx", "jsx"])
		} else if language == .json || isOne(of: ["json", "jsonc", "json5", "scss", "less"]) {
			rules.hasBareBodies = false
			rules.isJSON = !isOne(of: ["scss", "less"])
		} else {
			rules.endsWithLines = isOne(of: ["go", "kt", "kts", "scala", "sc", "groovy", "gradle"])
		}
		return rules
	}
}

/// Goes through text line by line and knows what each line is inside of.
struct IndentScanner {
	enum Kind: Equatable {
		case bracket
		/// An element; `isOpen` while its own `<…>` has not ended.
		case tag(name: [UInt8], isOpen: Bool)
		/// `case …:`
		case label
	}
	struct Level {
		var kind: Kind
		/// Of the line that it begins in.
		var indent: Int
		/// Of what is in it, where that is there already.
		var content: Int?
		var cases: Int?
		var isSwitch = false
		/// Round or square: what is in it is a list.
		var isList = false
		/// Where an element begins in what is read.
		var start = 0
	}
	/// A `{` and its `}`, or the first and the last sign of an element.
	struct Pair {
		enum Kind { case code, style, element, list }
		var kind: Kind
		var open: Int
		var close: Int
		/// Where the statement begins that has the brackets.
		var statement: Int
	}
	/// What goes on over the end of a line.
	private enum Inside: Equatable {
		case code
		case comment(depth: Int)
		case markupComment
		/// `hashes`: as many as a raw string has.
		case string(quote: UInt8, hashes: Int)
		/// `<pre>`: everything up to its end.
		case verbatim(name: [UInt8])
	}

	private let rules: IndentRules
	/// A comment can be inside of another.
	private let nests: Bool
	/// One level, as the text has it, or as wanted.
	var step: Int
	private(set) var levels: [Level] = []
	private var inside = Inside.code
	/// The element whose content is a script or a style.
	private var script: [UInt8]?
	/// The last character of code so far, and the one before it; 0 at the start.
	private var last: UInt8 = 0
	private var lastBut: UInt8 = 0
	/// The line that the present statement began in.
	private var statement: (indent: Int, word: [UInt8]) = (0, [])
	private var lineIndent = 0
	/// The `{` that are open, and the pairs that have ended; only if asked for.
	var notesPairs = false
	/// Where what is read next begins: added to all places that are noted.
	var base = 0
	var pairs: [Pair] = []
	private var braces: [(open: Int, statement: Int, groups: [Int?])] = []
	/// Where the present statement begins, and those around the open `(` and `[`.
	private var begin: Int?
	private var groups: [Int?] = []

	/// Whether anything that began before `place` has not ended yet.
	func isOpen(before place: Int) -> Bool {
		if let first = braces.first, first.open < place { return true }
		return rules.isMarkup && levels.contains { $0.kind != .bracket && $0.kind != .label && $0.start < place }
	}

	/// The first of the brackets and elements that begin at `place` or later and are open.
	/// With where its statement begins.
	func firstOpen(from place: Int) -> (place: Int, statement: Int)? {
		var found: (place: Int, statement: Int)?
		for brace in braces.reversed() {
			guard brace.open >= place else { break }
			found = (brace.open, brace.statement)
		}
		guard rules.hasTags else { return found }
		for level in levels.reversed() {
			guard case .tag = level.kind else { continue }
			guard level.start >= place else { break }
			if level.start < found?.place ?? Int.max { found = (level.start, level.start) }
		}
		return found
	}

	enum Condition { case none, begins, changes, ends }
	/// What the line is for the compiler: `#if`, `#else`, `#endif`.
	func condition(_ line: ArraySlice<UInt8>) -> Condition {
		guard line.first == 0x23, inside == .code, isDirective(line) else { return .none }
		let word = IndentScanner.word(line.dropFirst().drop { $0 == 0x20 || $0 == 0x09 })
		if word.starts(with: [0x69, 0x66]) { return .begins }
		if word.starts(with: [0x65, 0x6C]) { return .changes }
		return word.starts(with: [0x65, 0x6E, 0x64, 0x69]) ? .ends : .none
	}

	private mutating func noteBracket(_ byte: UInt8, at index: Int) {
		let place = base + index
		if rules.notesLists, byte == 0x5B || byte == 0x5D {
			if byte == 0x5B {
				braces.append((place, place, []))
			} else if let last = braces.popLast() {
				pairs.append(Pair(kind: .list, open: last.open, close: place, statement: last.open))
			}
			return
		}
		switch byte {
		case 0x28, 0x5B:
			groups.append(begin)
			begin = nil
		case 0x29, 0x5D: if let outer = groups.popLast() { begin = outer }
		case 0x7B:
			braces.append((place, begin ?? place, groups))
			groups = []
			begin = nil
		case 0x7D:
			guard let last = braces.popLast() else { break }
			pairs.append(Pair(kind: script == IndentScanner.styleWord ? .style : .code, open: last.open, close: place, statement: last.statement))
			groups = last.groups
			begin = nil
		case 0x3B: begin = nil
		default: break
		}
	}
	/// An element, from the `<` on.
	private mutating func noteElement(_ level: Level, end: Int) {
		if notesPairs, case .tag = level.kind { pairs.append(Pair(kind: .element, open: level.start, close: base + end, statement: level.start)) }
	}

	init(_ rules: IndentRules, step: Int) {
		self.rules = rules
		self.step = step
		nests = rules.continuesLists
	}

	/// What the text before the line means for it.
	enum Wish: Equatable {
		case column(Int)
		/// Not to be touched: its spaces are part of a text.
		case keep
		/// To be moved as far as the line before it was: inside of a comment or a string of several lines.
		case follow
	}
	private enum Role { case plain, closer, label, continued(isOwn: Bool) }

	private static func word(_ line: ArraySlice<UInt8>) -> [UInt8] { Array(line.prefix { Editor.isWordByte($0) }) }
	private static func isWord(_ word: [UInt8], _ words: [StaticWord]) -> Bool { words.contains { $0.bytes == word } }
	struct StaticWord {
		let bytes: [UInt8]
		init(_ text: String) { bytes = Array(text.utf8) }
		init(_ bytes: [UInt8]) { self.bytes = bytes }
	}
	private static let labels = ["case", "default"].map { StaticWord($0) }
	private static let bodies = ["if", "for", "while", "else", "foreach"].map { StaticWord($0) }
	private static let lists = ["if", "guard", "while", "for", "let", "var", "case", "else", "switch"].map { StaticWord($0) }
	private static let directives = [
		"if", "ifdef", "ifndef", "else", "elseif", "elif", "endif", "define", "undef", "include", "import", "pragma", "error", "warning", "line",
		"region", "endregion",
	].map { StaticWord($0) }
	private static let voids = [
		"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
	].map { StaticWord($0) }
	private static let optional = ["li", "p", "dt", "dd", "tr", "td", "th", "option"].map { StaticWord($0) }
	private static let frames = ["html", "head", "body"].map { StaticWord($0) }
	private static let switchWord = Array("switch".utf8), whereWord = Array("where".utf8), elseWord = Array("else".utf8)
	private static let scriptWord = Array("script".utf8), styleWord = Array("style".utf8)
	private static let preWord = Array("pre".utf8), areaWord = Array("textarea".utf8)

	/// `#if` and its like.
	private func isDirective(_ line: ArraySlice<UInt8>) -> Bool {
		guard !rules.isMarkup, line.first == 0x23 else { return false }
		return IndentScanner.isWord(IndentScanner.word(line.dropFirst().drop { $0 == 0x20 || $0 == 0x09 }), IndentScanner.directives)
	}

	private var isInCode: Bool { !rules.isMarkup || script != nil }

	/// The name of the element at a `<` or `</`, and where it ends.
	private func name(_ line: ArraySlice<UInt8>, at start: Int) -> (name: [UInt8], end: Int) {
		var end = start
		while end < line.endIndex, Editor.isWordByte(line[end]) || line[end] == 0x2D || line[end] == 0x3A || line[end] == 0x2E { end += 1 }
		let name = Array(line[start..<end])
		return (rules.isHTML ? name.map { (0x41...0x5A).contains($0) ? $0 | 0x20 : $0 } : name, end)
	}

	private func level(of name: [UInt8]) -> Int? {
		levels.lastIndex { if case .tag(let other, _) = $0.kind { return other == name } else { return false } }
	}

	private func base(_ index: Int) -> Int {
		guard index >= 0 else { return 0 }
		return levels[index].content ?? levels[index].indent + step
	}

	/// How far a line is to be indented that begins with `line` (after its blanks).
	func wish(for line: ArraySlice<UInt8>) -> Wish { place(line).wish }

	private func place(_ line: ArraySlice<UInt8>) -> (wish: Wish, role: Role) {
		switch inside {
		case .comment, .markupComment: return (.follow, .plain)
		case .string(let quote, _): return (quote == 0x60 ? .keep : .follow, .plain)
		case .verbatim: return (.keep, .plain)
		case .code: break
		}
		guard let first = line.first else { return (.column(base(levels.count - 1)), .plain) }
		if isDirective(line) { return (.keep, .plain) }
		var top = levels.count - 1
		if top >= 0, case .tag(_, true) = levels[top].kind {
			let closes = first == 0x3E || (first == 0x2F && line.dropFirst().first == 0x3E)
			return (.column(closes ? levels[top].indent : base(top)), closes ? .closer : .plain)
		}
		// The end of something goes where that begins.
		if rules.hasTags, first == 0x3C, line.dropFirst().first == 0x2F {
			let name = name(line, at: line.startIndex + 2).name
			if let index = level(of: name) { return (.column(levels[index].indent), .closer) }
			return (.column(base(top)), .closer)
		}
		if isInCode {
			var closed: Int?
			var index = line.startIndex
			while index < line.endIndex, [0x29, 0x5D, 0x7D].contains(line[index]) || (closed != nil && line[index] == 0x20) {
				defer { index += 1 }
				guard line[index] != 0x20 else { continue }
				while top >= 0, levels[top].kind == .label { top -= 1 }
				guard top >= 0, levels[top].kind == .bracket else { break }
				closed = levels[top].indent
				top -= 1
			}
			if let closed { return (.column(closed), .closer) }
			if [0x29, 0x5D, 0x7D].contains(first) { return (.column(base(top)), .closer) }

			let word = IndentScanner.word(line)
			if isLabel(line, word) {
				var index = levels.count - 1
				while index >= 0, levels[index].kind == .label { index -= 1 }
				if index >= 0, levels[index].isSwitch {
					return (.column(levels[index].cases ?? levels[index].indent + (rules.indentsCases ? step : 0)), .label)
				}
			}
			if let (column, isOwn) = continued(line, word, top: top) { return (.column(column), .continued(isOwn: isOwn)) }
		} else if rules.isHTML, first == 0x3C {
			// One that needs no end ends where the next one of its kind begins.
			let name = name(line, at: line.startIndex + 1).name
			if top >= 0, IndentScanner.isWord(name, IndentScanner.optional), case .tag(name, false) = levels[top].kind {
				return (.column(levels[top].indent), .plain)
			}
		}
		return (.column(base(top)), .plain)
	}

	/// `case …`, `default:`, `@unknown default:`.
	private func isLabel(_ line: ArraySlice<UInt8>, _ word: [UInt8]) -> Bool {
		if IndentScanner.isWord(word, IndentScanner.labels) { return true }
		return line.first == 0x40 && line.starts(with: Array("@unknown default".utf8))
	}

	/// For a line that goes on with the statement before it: its column, and whether what it opens is measured from it.
	private func continued(_ line: ArraySlice<UInt8>, _ word: [UInt8], top: Int) -> (column: Int, isOwn: Bool)? {
		guard last != 0, let first = line.first, first != 0x7B else { return nil }
		if top >= 0, case .tag = levels[top].kind { return nil }
		let second = line.dropFirst().first ?? 0x20
		// (A comment is no part of it.)
		if first == 0x2F, second == 0x2F || second == 0x2A { return nil }
		let isInList = top >= 0 && levels[top].kind == .bracket && levels[top].isList
		if last == 0x2C {
			guard rules.continuesLists, !isInList, IndentScanner.isWord(statement.word, IndentScanner.lists) else { return nil }
			return (statement.indent + step, false)
		}
		guard ![0x28, 0x5B, 0x7B, 0x3B, 0x3A].contains(last) else { return nil }
		if last == 0x3D { return (base(top) + step, true) }
		if last == 0x26 || last == 0x7C || ((last == 0x2B || last == 0x2D || last == 0x3F) && lastBut == 0x20), rules.hasLineComments {
			return (base(top) + step, false)
		}
		if first == 0x2E, second != 0x2E, !(0x30...0x39).contains(second) { return (base(top) + step, true) }
		let isSign: Bool
		switch first {
		case 0x3F: isSign = second == 0x20 || second == 0x3F || second == 0x2E
		case 0x26, 0x7C: isSign = second == first
		case 0x2B, 0x3D: isSign = second == 0x20 || second == 0x3D
		case 0x2D: isSign = second == 0x20 || second == 0x3E
		case 0x3A: isSign = second == 0x20
		default: isSign = false
		}
		if isSign, rules.hasLineComments { return (base(top) + step, false) }
		if rules.continuesLists, word == IndentScanner.whereWord { return (statement.indent + step, false) }
		if rules.hasBareBodies, last == 0x29 || statement.word == IndentScanner.elseWord,
			IndentScanner.isWord(statement.word, IndentScanner.bodies), word != IndentScanner.elseWord, last != 0x7D
		{
			return (lineIndent + step, true)
		}
		return nil
	}

	/// Goes on over a line that is indented by `column`. `isKnown`: the text is right as it is, so what follows is to
	/// be like it. Returns whether the line says how far a level is.
	@discardableResult
	mutating func read(_ line: ArraySlice<UInt8>, column: Int, isKnown: Bool) -> Int? {
		var found: Int?
		guard !line.isEmpty else {
			read(line, header: column)
			return nil
		}
		let (wish, role) = place(line)
		var header = column
		if case .column = wish {
			let word = IndentScanner.word(line)
			switch role {
			case .plain:
				if isKnown, let top = levels.indices.last, levels[top].content == nil {
					var mayBeSame = false
					if case .tag(let name, _) = levels[top].kind { mayBeSame = IndentScanner.isWord(name, IndentScanner.frames) }
					if column > levels[top].indent {
						levels[top].content = column
						found = column - levels[top].indent
					} else if mayBeSame, column == levels[top].indent {
						levels[top].content = column
					}
				}
				statement = (column, word)
			case .closer: statement = (column, IndentScanner.word(line.drop { !Editor.isWordByte($0) }))
			case .label:
				while levels.last?.kind == .label { levels.removeLast() }
				if isKnown, let top = levels.indices.last, levels[top].cases == nil { levels[top].cases = column }
				statement = (column, word)
				levels.append(Level(kind: .label, indent: column))
			case .continued(let isOwn): if !isOwn { header = statement.indent }
			}
			lineIndent = column
			if notesPairs, rules.endsWithLines, script != IndentScanner.styleWord, line.first != 0x7B, case .plain = role { begin = nil }
			// `- (void)name`, after a line that has no end, like `@implementation A`.
			if notesPairs, !rules.endsWithLines, groups.isEmpty, line.first == 0x2D || line.first == 0x2B,
				line.dropFirst().first(where: { $0 != 0x20 }) == 0x28
			{
				begin = nil
			}
			read(line, header: header)
			// `public:`
			if notesPairs, last == 0x3A, line.allSatisfy({ Editor.isWordByte($0) || $0 == 0x20 || $0 == 0x3A }) { begin = nil }
		} else if !isDirective(line) || inside != .code {
			read(line, header: column)
		}
		return found
	}

	private mutating func note(_ byte: UInt8) {
		lastBut = last
		last = byte
	}

	/// What the line opens and closes.
	private mutating func read(_ line: ArraySlice<UInt8>, header: Int) {
		var at = line.startIndex
		let end = line.endIndex
		func starts(_ text: [UInt8], at place: Int) -> Bool { place + text.count <= end && line[place..<place + text.count].elementsEqual(text) }
		var spaced = false
		while at < end {
			let byte = line[at]
			switch inside {
			case .comment(let depth):
				if byte == 0x2A, starts([0x2A, 0x2F], at: at) {
					inside = depth > 1 ? .comment(depth: depth - 1) : .code
					at += 2
				} else if nests, starts([0x2F, 0x2A], at: at) {
					inside = .comment(depth: depth + 1)
					at += 2
				} else {
					at += 1
				}
				continue
			case .markupComment:
				if byte == 0x2D, starts([0x2D, 0x2D, 0x3E], at: at) {
					inside = .code
					at += 3
				} else {
					at += 1
				}
				continue
			case .string(let quote, let hashes):
				if byte == 0x5C, hashes == 0 {
					at += 2
				} else if byte == quote, quote == 0x60 || starts([quote, quote, quote] + [UInt8](repeating: 0x23, count: hashes), at: at) {
					inside = .code
					note(quote)
					at += quote == 0x60 ? 1 : 3 + hashes
				} else {
					at += 1
				}
				continue
			case .verbatim(let name):
				if byte == 0x3C, starts([0x3C, 0x2F] + name, at: at) { inside = .code } else { at += 1 }
				if inside != .code { continue }
			case .code: break
			}
			guard byte != 0x20, byte != 0x09, byte != 0x0D else {
				spaced = true
				at += 1
				continue
			}
			if spaced, last != 0 { lastBut = 0x20 }
			defer { spaced = false }
			if case .tag(let name, true)? = levels.last?.kind {
				at = readTag(line, at: at, name: name, header: header)
				continue
			}
			if rules.hasTags, byte == 0x3C, let next = readMarkup(line, at: at, header: header) {
				at = next
				continue
			}
			var isText = !isInCode
			if !isText, !rules.isMarkup, case .tag? = levels.last?.kind { isText = byte != 0x7B }
			if isText {
				note(byte)
				at += 1
				continue
			}
			at = readCode(line, at: at, header: header, spaced: spaced)
		}
	}

	/// One thing of code: a string, a comment, a bracket or a character. Returns where the next one is.
	private mutating func readCode(_ line: ArraySlice<UInt8>, at start: Int, header: Int, spaced: Bool) -> Int {
		let byte = line[start], end = line.endIndex
		let next = start + 1 < end ? line[start + 1] : 0
		if byte == 0x2F, !rules.hasOnlyBrackets {
			if next == 0x2F, rules.hasLineComments { return end }
			if next == 0x2A {
				inside = .comment(depth: 1)
				return start + 2
			}
			// A regular expression stands where there can be no division.
			if last == 0 || [0x28, 0x2C, 0x3D, 0x3A, 0x5B, 0x21, 0x26, 0x7C, 0x3F, 0x7B, 0x7D, 0x3B].contains(last) || isAfterReturn(line[..<start]), next != 0x20 {
				var at = start + 1
				var isInClass = false
				while at < end {
					if line[at] == 0x5C { at += 1 } else if line[at] == 0x5B { isInClass = true } else if line[at] == 0x5D { isInClass = false }
					if at < end, line[at] == 0x2F, !isInClass {
						note(0x2F)
						return at + 1
					}
					at += 1
				}
			}
		}
		if notesPairs {
			if begin == nil, byte != 0x3B, byte != 0x7D, byte != 0x29, byte != 0x5D { begin = base + start }
			noteBracket(byte, at: start)
		}
		var quote = start
		while quote < end, line[quote] == 0x23 { quote += 1 }
		if quote < end, !rules.hasOnlyBrackets, rules.quotes.contains(line[quote]), quote == start || line[quote] == 0x22 {
			let hashes = quote - start, sign = line[quote]
			if sign == 0x60 {
				inside = .string(quote: sign, hashes: 0)
				return quote + 1
			}
			if sign == 0x22, quote + 2 < end, line[quote + 1] == sign, line[quote + 2] == sign {
				inside = .string(quote: sign, hashes: hashes)
				return quote + 3
			}
			var at = quote + 1
			while at < end {
				if line[at] == 0x5C, hashes == 0 {
					at += 2
					continue
				}
				if line[at] == sign, at + hashes < end, line[at + 1..<at + 1 + hashes].allSatisfy({ $0 == 0x23 }) {
					note(sign)
					return at + 1 + hashes
				}
				at += 1
			}
			// It does not end: a letter like the one in `'a`, or a mistake that the next line has no part in.
			note(sign)
			return sign == 0x27 ? start + 1 : end
		}
		switch byte {
		case 0x28, 0x5B, 0x7B:
			// (Where a `switch` is only matters to the indentation.)
			let isSwitch = byte == 0x7B && !notesPairs && (statement.word == IndentScanner.switchWord || isSwitch(line[..<start]))
			levels.append(Level(kind: .bracket, indent: header, isSwitch: isSwitch, isList: byte != 0x7B))
			statement.indent = header
		case 0x29, 0x5D, 0x7D:
			while levels.last?.kind == .label { levels.removeLast() }
			if levels.last?.kind == .bracket { levels.removeLast() }
		default: break
		}
		note(byte)
		return start + 1
	}

	private func isAfterReturn(_ line: ArraySlice<UInt8>) -> Bool {
		guard let end = line.lastIndex(where: { $0 != 0x20 }) else { return false }
		let text = line[...end].suffix(6)
		return text.elementsEqual(Array("return".utf8)) && !(text.startIndex > line.startIndex && Editor.isWordByte(line[text.startIndex - 1]))
	}

	/// `return switch x {`, `let a = switch x {`, `} else switch x {`
	private func isSwitch(_ line: ArraySlice<UInt8>) -> Bool {
		// (A whole file can be one line.)
		let line = line.suffix(512)
		var at = line.startIndex
		while at < line.endIndex {
			guard Editor.isWordByte(line[at]) else {
				at += 1
				continue
			}
			let word = IndentScanner.word(line[at...])
			if word == IndentScanner.switchWord { return true }
			at += word.count
		}
		return false
	}

	/// Inside of `<…>`.
	private mutating func readTag(_ line: ArraySlice<UInt8>, at start: Int, name: [UInt8], header: Int) -> Int {
		let byte = line[start], end = line.endIndex
		switch byte {
		case 0x22, 0x27:
			var at = start + 1
			while at < end, line[at] != byte { at += 1 }
			return min(at + 1, end)
		case 0x7B where !rules.isMarkup:
			if notesPairs { noteBracket(byte, at: start) }
			levels.append(Level(kind: .bracket, indent: header))
			note(byte)
			return start + 1
		case 0x2F where start + 1 < end && line[start + 1] == 0x3E:
			noteElement(levels.removeLast(), end: start + 1)
			note(0x3E)
			return start + 2
		case 0x3E:
			if rules.isHTML, IndentScanner.isWord(name, IndentScanner.voids) {
				noteElement(levels.removeLast(), end: start)
			} else {
				levels[levels.count - 1].kind = .tag(name: name, isOpen: false)
				levels[levels.count - 1].content = nil
				if rules.isHTML {
					if name == IndentScanner.scriptWord || name == IndentScanner.styleWord { script = name }
					if name == IndentScanner.preWord || name == IndentScanner.areaWord { inside = .verbatim(name: name) }
				}
			}
			last = 0
			return start + 1
		default: return start + 1
		}
	}

	/// At a `<`. Nil if it is no markup but a sign.
	private mutating func readMarkup(_ line: ArraySlice<UInt8>, at start: Int, header: Int) -> Int? {
		let end = line.endIndex
		let next = start + 1 < end ? line[start + 1] : 0x20
		if next == 0x2F {
			let (name, after) = name(line, at: start + 2)
			if let script, script != name { return nil }
			script = nil
			var at = after
			while at < end, line[at] != 0x3E { at += 1 }
			if let index = level(of: name) {
				// What has no end of its own ends here too.
				while levels.count > index + 1 { noteElement(levels.removeLast(), end: start - 1) }
				noteElement(levels.removeLast(), end: min(at, end - 1))
			}
			note(0x3E)
			return min(at + 1, end)
		}
		if script != nil { return nil }
		if rules.isMarkup {
			if line[start...].starts(with: [0x3C, 0x21, 0x2D, 0x2D]) {
				inside = .markupComment
				return start + 4
			}
			if next == 0x21 || next == 0x3F {
				var at = start + 1
				while at < end, line[at] != 0x3E { at += 1 }
				return min(at + 1, end)
			}
		} else if Editor.isWordByte(last) || last == 0x29 || last == 0x5D {
			// `a < b` and `f<T>()`, but not `return <p>`.
			guard line[..<start].suffix(7).starts(with: Array("return".utf8)) else {
				if case .tag? = levels.last?.kind {} else { return nil }
				return open(line, at: start, header: header)
			}
		}
		return open(line, at: start, header: header)
	}

	private mutating func open(_ line: ArraySlice<UInt8>, at start: Int, header: Int) -> Int? {
		let next = start + 1 < line.endIndex ? line[start + 1] : 0x20
		guard (0x41...0x5A).contains(next) || (0x61...0x7A).contains(next) || next == 0x5F || (next == 0x3E && !rules.isMarkup) else { return nil }
		let (name, after) = name(line, at: start + 1)
		if rules.isHTML, IndentScanner.isWord(name, IndentScanner.optional), let top = levels.last, case .tag(name, false) = top.kind {
			noteElement(levels.removeLast(), end: start - 1)
		}
		levels.append(Level(kind: .tag(name: name, isOpen: true), indent: header, start: base + start))
		return after
	}
}

extension Editor {
	/// How much of the text before the lines is read to know what they are in.
	static let autoIndentReach = 1 << 20

	/// Whether `autoIndentLines` knows the kind of text.
	public var canAutoIndent: Bool { indentRules != nil }
	var indentRules: IndentRules? {
		// Plain text has none, whatever its comments would be taken for.
		structure == .indentation ? IndentRules.of(path: path, language: fixedLanguage ?? language, comments: commentStyle) : nil
	}

	/// Indents the lines that the selection (or the cursor) touches as the brackets before them want it, and in the way
	/// that the text before them is. One undo step; the selection stays on its text. False if nothing changed.
	@discardableResult
	public func autoIndentLines() throws -> Bool {
		guard let touched = try touchedLines() else { return false }
		guard let rules = indentRules else {
			notice = CodedText(.noAutoIndent)
			return false
		}
		guard touched.count <= indentLimit else {
			notice = CodedText(.editTooLargeToIndent, ["bytes": .number(touched.count)])
			return false
		}
		let snapshot = document.snapshot()
		var from = 0
		if touched.lowerBound > Editor.autoIndentReach {
			from = touched.lowerBound
			if let header = try headers(of: from).first, from - header <= Editor.autoIndentReach { from = header }
		}
		let bytes = try snapshot.bytes(in: from..<touched.upperBound)
		let first = touched.lowerBound - from

		var scanner = IndentScanner(rules, step: 0)
		let usual = max(indentsWithSpaces ? indentText.utf8.count : tabWidth, 1)
		scanner.step = usual
		var steps = [Int](repeating: 0, count: 17)
		var tabbed = 0, spaced = 0
		var usesSpaces = indentsWithSpaces
		// How far the last line of code was moved.
		var shift = 0
		var changes: [(at: Int, old: Int, new: [UInt8])] = []
		let isSingle = bytes[first...].dropLast().firstIndex(of: 0x0A) == nil
		var start = 0
		while start < bytes.count || (start == first && first == bytes.count) {
			let end = bytes[start...].firstIndex(of: 0x0A) ?? bytes.count
			var text = start
			var column = 0
			while text < end, bytes[text] == 0x20 || bytes[text] == 0x09 {
				column += bytes[text] == 0x20 ? 1 : max(tabWidth, 1) - column % max(tabWidth, 1)
				text += 1
			}
			var stop = end
			if stop > text, bytes[stop - 1] == 0x0D { stop -= 1 }
			let line = bytes[text..<stop]
			if start < first {
				if text > start, !line.isEmpty { if bytes[start] == 0x09 { tabbed += 1 } else if column > 1 { spaced += 1 } }
				if let step = scanner.read(line, column: column, isKnown: true), step < steps.count {
					steps[step] += 1
					// (As most of the text has it; where two are as frequent, the one that is set.)
					if steps[step] > steps[min(scanner.step, 16)] { scanner.step = step }
				}
			} else {
				if start == first, tabbed != spaced { usesSpaces = spaced > tabbed }
				var wanted = column
				var isText = false
				if !line.isEmpty || isSingle {
					switch scanner.wish(for: line) {
					case .column(let place):
						wanted = place
						shift = wanted - column
					case .follow:
						isText = true
						if !line.isEmpty { wanted = max(column + shift, 0) }
					case .keep: break
					}
				}
				if isText {
					// Its own blanks stay as they are: only what stands in front of them changes.
					var new = ArraySlice(bytes[start..<text])
					if shift > 0 { new = (blanks(shift, usesSpaces: usesSpaces) + new)[...] }
					var gone = shift
					while gone < 0, let blank = new.popFirst() { gone += blank == 0x20 ? 1 : max(tabWidth, 1) }
					if !line.isEmpty, shift != 0, !new.elementsEqual(bytes[start..<text]) { changes.append((from + start, text - start, Array(new))) }
				} else if wanted != column || (!line.isEmpty && !isBlank(bytes[start..<text], for: wanted, usesSpaces: usesSpaces)) {
					let new = blanks(wanted, usesSpaces: usesSpaces)
					if !new.elementsEqual(bytes[start..<text]) { changes.append((from + start, text - start, new)) }
				}
				scanner.read(line, column: wanted, isKnown: false)
			}
			if end == bytes.count { break }
			start = end + 1
		}
		guard let one = changes.first, let other = changes.last else { return false }

		let range = one.at..<other.at + other.old
		var new: [UInt8] = []
		var copied = range.lowerBound
		for change in changes {
			new += bytes[copied - from..<change.at - from]
			new += change.new
			copied = change.at + change.old
		}
		let selected = selection
		func moved(_ place: Int) -> Int {
			var result = place
			for change in changes where change.at <= place {
				if place >= change.at + change.old, selected == nil || place > change.at || change.old > 0 {
					result += change.new.count - change.old
				} else if selected == nil || place > change.at {
					// Among the blanks: to the text behind them.
					result += change.at + change.new.count - place
				}
			}
			return result
		}
		replaceLines(range, with: new, anchor: selected == nil ? nil : anchor.map(moved), cursor: moved(cursor))
		try reveal()
		return true
	}

	private func blanks(_ column: Int, usesSpaces: Bool) -> [UInt8] {
		guard !usesSpaces else { return [UInt8](repeating: 0x20, count: column) }
		let tab = max(tabWidth, 1)
		return [UInt8](repeating: 0x09, count: column / tab) + [UInt8](repeating: 0x20, count: column % tab)
	}

	/// Whether a line that stays where it is may keep its blanks.
	private func isBlank(_ old: ArraySlice<UInt8>, for column: Int, usesSpaces: Bool) -> Bool {
		old.isEmpty || old.allSatisfy { $0 == (usesSpaces ? 0x20 : 0x09) } || blanks(column, usesSpaces: usesSpaces).elementsEqual(old)
	}
}
