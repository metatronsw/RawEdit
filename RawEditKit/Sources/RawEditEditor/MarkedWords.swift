#if canImport(RawEditText)
import RawEditText
#endif

/// A word that is lit up wherever it is in view.
struct MarkedWord {
	var bytes: [UInt8]
	var range: Range<Int>
	/// The document's `contentVersion` that it is from.
	var version: Int
}

extension Editor {
	/// What counts as a part of a word: letters, digits, `_`.
	static func isWord(_ scalar: Unicode.Scalar?) -> Bool {
		guard let scalar else { return false }
		if scalar.isASCII { return isWordByte(UInt8(scalar.value)) }
		let properties = scalar.properties
		return properties.isAlphabetic || properties.numericType != nil || properties.generalCategory == .nonspacingMark
	}

	/// The word that the cursor is in, or right behind; or the selection, if that is a word. Numbers are none.
	func wordAtCursor() throws -> Range<Int>? {
		guard mode == .text else { return nil }
		let place = selection?.lowerBound ?? cursor
		var range = try wordRange(at: place)
		func isWord(_ range: Range<Int>) throws -> Bool {
			guard !range.isEmpty, range.count <= Editor.longestMarkedWord else { return false }
			let head = try document.bytes(in: range.lowerBound..<min(range.lowerBound + 4, range.upperBound))
			return Editor.isWord(encoding.decode(head, at: 0).scalar) && !(0x30...0x39).contains(head[0])
		}
		if let selection { return try range == selection ? (isWord(range) ? range : nil) : nil }
		if try isWord(range) { return range }
		guard cursor > 0 else { return nil }
		range = try wordRange(at: previousCharacter(cursor))
		return try range.upperBound == cursor ? (isWord(range) ? range : nil) : nil
	}
	static let longestMarkedWord = 256

	/// Lights up the word at the cursor wherever it is in view, until the cursor leaves it or the text changes. False if
	/// that changes nothing. A program calls this when the cursor has been still for a while (`EditorController` does).
	@discardableResult
	public func markWord() throws -> Bool {
		sync()
		let old = markedWord?.range
		guard let range = try wordAtCursor() else {
			markedWord = nil
			return old != nil
		}
		markedWord = MarkedWord(bytes: try document.bytes(in: range), range: range, version: document.contentVersion)
		return range != old
	}

	/// No word is lit up any more. False if none was.
	@discardableResult
	public func unmarkWord() -> Bool {
		defer { markedWord = nil }
		return markedWord != nil
	}

	/// The word, as long as the cursor is at it.
	func presentWord() -> MarkedWord? {
		guard let word = markedWord else { return nil }
		let isThere = selection.map { $0 == word.range } ?? (word.range.lowerBound...word.range.upperBound).contains(cursor)
		if !isThere || word.version != document.contentVersion || mode != .text { markedWord = nil }
		return composed == nil ? markedWord : nil
	}

	/// Where in this part of the text that word is, by itself and not inside of another.
	func places(of word: [UInt8], in range: Range<Int>, snapshot: TextSnapshot) throws -> [Range<Int>] {
		guard let first = word.first, range.count >= word.count else { return [] }
		let base = max(range.lowerBound - 4, 0)
		let bytes = try snapshot.bytes(in: base..<min(range.upperBound + 4, snapshot.count))
		var found: [Int] = []
		bytes.withUnsafeBufferPointer { bytes in
			var at = range.lowerBound - base
			let last = range.upperBound - base - word.count
			while at <= last {
				if bytes[at] == first {
					var same = 1
					while same < word.count, bytes[at + same] == word[same] { same += 1 }
					if same == word.count { found.append(at) }
				}
				at += 1
			}
		}
		var places: [Range<Int>] = []
		for at in found {
			let end = at + word.count
			if end < bytes.count, Editor.isWord(encoding.decode(bytes, at: end).scalar) { continue }
			if at > 0 {
				var before = at - 1
				if encoding == .utf8 { while before > 0, bytes[before] & 0xC0 == 0x80, at - before < 4 { before -= 1 } }
				let previous = encoding.decode(bytes, at: before)
				if previous.length == at - before, Editor.isWord(previous.scalar) { continue }
			}
			places.append(base + at..<base + end)
		}
		return places
	}
}
