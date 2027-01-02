#if canImport(RawEditText)
import RawEditText
#endif

/// Two brackets of which only the first was typed.
struct BroughtBracket: Equatable {
	var open: Int
	var close: Int
}

extension Editor {
	private static let pairs: [(open: UInt8, close: UInt8)] = [(0x28, 0x29), (0x5B, 0x5D), (0x7B, 0x7D)]

	/// Brackets that came along move with their text; those that an edit reaches into are ordinary ones from then on.
	func moveBrackets(at offset: Int, removed: Int?, inserted: Int?) {
		guard !broughtBrackets.isEmpty else { return }
		guard let removed, let inserted else { return broughtBrackets.removeAll() }
		let end = offset + removed
		broughtBrackets.removeAll { ($0.open >= offset && $0.open < end) || ($0.close >= offset && $0.close < end) }
		for index in broughtBrackets.indices {
			if broughtBrackets[index].open >= end { broughtBrackets[index].open += inserted - removed }
			if broughtBrackets[index].close >= end { broughtBrackets[index].close += inserted - removed }
		}
	}

	/// For something typed: an opening bracket brings its closing one along, and that one can be typed over. False: it
	/// is to be typed like anything else.
	func typeBracket(_ text: String) throws -> Bool {
		guard selection == nil, text.utf8.count == 1, let byte = text.utf8.first else { return false }
		switch try bracket(byte, at: cursor) {
		case .isPlain: return false
		case .passes: stepOver(1)
		case .brings(let close):
			try insertBytes([byte, close], characters: 2, typed: true)
			stepOver(-1)
			broughtBrackets.append(BroughtBracket(open: cursor - 1, close: cursor))
		}
		try reveal()
		return true
	}

	enum TypedBracket {
		/// Like anything else.
		case isPlain
		/// The one that is there already is typed over.
		case passes
		/// Its closing one comes along.
		case brings(UInt8)
	}

	/// What typing this sign at `cursor` does, where nothing is selected.
	func bracket(_ byte: UInt8, at cursor: Int) throws -> TypedBracket {
		guard closesBrackets, mode == .text, !overwrite else { return .isPlain }
		if let pair = Editor.pairs.first(where: { $0.close == byte }) {
			guard let index = broughtBrackets.firstIndex(where: { $0.close == cursor }), cursor < document.count,
				try document.bytes(in: cursor..<cursor + 1) == [pair.close]
			else { return .isPlain }
			broughtBrackets.remove(at: index)
			return .passes
		}
		guard let pair = Editor.pairs.first(where: { $0.open == byte }) else { return .isPlain }
		// Not in front of a word: that is rather to be put in brackets.
		let next = try document.bytes(in: cursor..<min(cursor + 1, document.count)).first
		guard next == nil || [0x20, 0x09, 0x0A, 0x0D, 0x29, 0x5D, 0x7D, 0x2C, 0x3B, 0x3A, 0x2E].contains(next ?? 0) else { return .isPlain }
		// Nor where the closing one is there already and waits for it.
		if next == pair.close, !broughtBrackets.contains(where: { $0.close == cursor }) {
			let near = try document.bytes(in: max(cursor - 2048, 0)..<min(cursor + 2048, document.count))
			let middle = min(cursor, 2048)
			let start = near[..<middle].lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
			let end = near[middle...].firstIndex(of: 0x0A) ?? near.count
			var depth = 0
			for byte in near[start..<end] { if byte == pair.open { depth += 1 } else if byte == pair.close { depth -= 1 } }
			if depth < 0 { return .isPlain }
		}
		return .brings(pair.close)
	}

	/// For Return between two brackets: the closing one goes to a line of its own, and the cursor to one between them,
	/// one level in. False if there are none.
	func breakBrackets() throws -> Bool {
		guard selection == nil, let (bytes, back) = try lineBreak(between: cursor) else { return false }
		try insertBytes(bytes, characters: 0, typed: false)
		stepOver(-back)
		endTypingRun()
		try reveal()
		return true
	}

	/// What Return does.
	enum LineBreak {
		/// As `keepsIndentation` and `closesBrackets` say.
		case usual
		/// Nothing but a new line.
		case plain
		/// The new line is indented like the one before it, whatever is set.
		case indented
	}

	func breakLine(_ kind: LineBreak) throws {
		sync()
		guard mode == .text else { return try move(.down) }
		if !otherCarets.isEmpty { return try breakLineAtCarets(kind) }
		if kind != .plain, try breakBrackets() { return }
		try insertBytes(try lineBreak(at: selection?.lowerBound ?? cursor, kind), characters: 0, typed: true)
	}

	/// The line end, and the blanks that the line of `place` has before it.
	func lineBreak(at place: Int, _ kind: LineBreak) throws -> [UInt8] {
		guard kind == .indented || (kind == .usual && keepsIndentation),
			let line = try lineBounds(place..<place, snapshot: document.snapshot())
		else { return [0x0A] }
		return [0x0A] + (try document.bytes(in: line.lowerBound..<min(line.lowerBound + 4096, place))).prefix { $0 == 0x20 || $0 == 0x09 }
	}

	/// What comes in between the two brackets that `cursor` is between, and how far before its end the cursor is then. Nil
	/// if there are none.
	func lineBreak(between cursor: Int) throws -> (bytes: [UInt8], back: Int)? {
		guard closesBrackets, mode == .text, cursor > 0, cursor < document.count else { return nil }
		let around = try document.bytes(in: cursor - 1..<cursor + 1)
		guard Editor.pairs.contains(where: { $0.open == around[0] && $0.close == around[1] }) else { return nil }
		guard let line = try lineBounds(cursor..<cursor, snapshot: document.snapshot()) else { return nil }
		let indent = try document.bytes(in: line.lowerBound..<min(line.lowerBound + 1024, cursor)).prefix { $0 == 0x20 || $0 == 0x09 }
		let inner: [UInt8] = [0x0A] + indent + encoding.encode(indentText)
		let outer: [UInt8] = [0x0A] + indent
		return (inner + outer, outer.count)
	}

	/// For a backspace right behind an opening bracket: takes the one that came along with it. False if none did.
	func deleteBrackets() throws -> Bool {
		guard let index = broughtBrackets.firstIndex(where: { $0.close == cursor && $0.open == cursor - 1 }) else { return false }
		broughtBrackets.remove(at: index)
		try delete(cursor - 1..<cursor + 1, kind: .backspace)
		return true
	}
}
