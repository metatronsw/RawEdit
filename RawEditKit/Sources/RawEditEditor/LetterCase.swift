#if canImport(RawEditText)
import RawEditText
#endif

/// How the letters of the selected text are to be.
public enum LetterCase: String, CaseIterable, Sendable {
	case upper, lower
	/// Every Word Begins with a Capital Letter.
	case capitalized
	/// Words that are written as one: someWords, SomeWords, some_words.
	case camel, pascal, snake
}

extension LetterCase {
	/// `text` with its letters so. Everything that is no word, such as punctuation and indentation, stays as it is.
	public func applied(to text: String) -> String {
		switch self {
		case .upper: return mapped(text) { $0.properties.uppercaseMapping }
		case .lower: return mapped(text) { $0.properties.lowercaseMapping }
		case .capitalized:
			var isInside = false
			return mapped(text) { scalar in
				let isLetter = LetterCase.isLetter(scalar)
				// An apostrophe, and a mark on the letter before it, are inside of a word.
				let joins = scalar == "'" || scalar == "\u{2019}" || scalar.properties.generalCategory == .nonspacingMark
				defer { isInside = isLetter || LetterCase.isDigit(scalar) || (isInside && joins) }
				guard isLetter else { return String(scalar) }
				return isInside ? scalar.properties.lowercaseMapping : scalar.properties.titlecaseMapping
			}
		case .camel, .pascal, .snake: return joined(text)
		}
	}

	private func mapped(_ text: String, _ change: (Unicode.Scalar) -> String) -> String {
		var out = ""
		for scalar in text.unicodeScalars { out += change(scalar) }
		return out
	}

	static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
		scalar.isASCII ? (0x61...0x7A).contains(scalar.value | 0x20) : scalar.properties.isAlphabetic
	}
	static func isDigit(_ scalar: Unicode.Scalar) -> Bool { (0x30...0x39).contains(scalar.value) }
	private static func isUpper(_ scalar: Unicode.Scalar) -> Bool {
		scalar.isASCII ? (0x41...0x5A).contains(scalar.value) : scalar.properties.isUppercase
	}
	/// A letter, a digit, or a mark that belongs to the letter before it.
	private static func isWord(_ scalar: Unicode.Scalar) -> Bool {
		isLetter(scalar) || isDigit(scalar) || scalar.properties.generalCategory == .nonspacingMark
	}

	/// Words next to each other (between them spaces, `_` or a hyphen) become one name; anything else ends it.
	private func joined(_ text: String) -> String {
		let scalars = Array(text.unicodeScalars)
		var out = ""
		var index = 0
		while index < scalars.count {
			guard LetterCase.isWord(scalars[index]) else {
				out.unicodeScalars.append(scalars[index])
				index += 1
				continue
			}
			var words: [[Unicode.Scalar]] = [[]]
			while index < scalars.count {
				let scalar = scalars[index]
				if LetterCase.isWord(scalar) {
					if let last = words[words.count - 1].last, LetterCase.isUpper(scalar) {
						// fooBar, and the S of HTTPServer.
						let next = index + 1 < scalars.count ? scalars[index + 1] : nil
						let startsWord = next.map { LetterCase.isLetter($0) && !LetterCase.isUpper($0) } ?? false
						if !LetterCase.isUpper(last) || startsWord { words.append([]) }
					}
					words[words.count - 1].append(scalar)
					index += 1
					continue
				}
				// Only if another word follows.
				var next = index
				while next < scalars.count, scalars[next] == " " || scalars[next] == "_" { next += 1 }
				if next == index, scalar == "-" { next += 1 }
				guard next > index, next < scalars.count, LetterCase.isWord(scalars[next]) else { break }
				words.append([])
				index = next
			}
			for (number, word) in words.enumerated() {
				if self == .snake, number > 0 { out += "_" }
				for (place, scalar) in word.enumerated() {
					let isCapital = place == 0 && (self == .pascal || (self == .camel && number > 0))
					out += isCapital ? scalar.properties.titlecaseMapping : scalar.properties.lowercaseMapping
				}
			}
		}
		return out
	}
}

extension Editor {
	/// Writes the selected text with its letters so; it stays selected. Characters that the encoding does not have in
	/// that form, and bytes that are no characters, stay as they are.
	@discardableResult
	public func changeCase(to letters: LetterCase) throws -> Bool {
		guard mode == .text, let range = selection else { return false }
		sync()
		guard range.count <= indentLimit else {
			notice = CodedText(.editTooLargeToChange, ["bytes": .number(range.count)])
			return false
		}
		let bytes = try document.bytes(in: range)
		var new: [UInt8] = []
		new.reserveCapacity(bytes.count)
		// Between bytes that are not valid.
		var text = ""
		func flush() {
			guard !text.isEmpty else { return }
			let changed = letters.applied(to: text)
			if encoding == .utf8 {
				new += encoding.encode(changed)
			} else {
				// (A name that was put together has other places; there only what fits is changed.)
				let coded = encoding.encode(changed)
				new += encoding.string(from: coded) == changed ? coded : encoding.encode(text)
			}
			text = ""
		}
		var index = 0
		while index < bytes.count {
			let (scalar, length) = encoding.decode(bytes, at: index)
			if let scalar {
				text.unicodeScalars.append(scalar)
				// A letter at a time where a form may be missing, if each stands for itself.
				if encoding != .utf8, letters == .upper || letters == .lower { flush() }
			} else {
				flush()
				new += bytes[index..<index + length]
			}
			index += length
		}
		flush()
		guard new != bytes else { return false }
		let backwards = cursor == range.lowerBound
		let end = range.lowerBound + new.count
		replaceLines(range, with: new, anchor: backwards ? end : range.lowerBound, cursor: backwards ? range.lowerBound : end)
		try reveal()
		return true
	}
}
