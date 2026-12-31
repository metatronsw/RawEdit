/// RawEdit: taking a scan of Markdown up in the middle of a file.
///
/// What a line means depends on what is open before it: a fence, a list, a quote. All of that fits in a
/// small value, so a scan can begin at any line for which it is known. The colours and the styles are found
/// by two scanners that do not agree in everything (the first knows nothing of lists), so it has both.

/// What is open where a line begins. (Not in the middle of a paragraph: that would take its text as well.)
package struct MarkdownState: Equatable, Sendable {
	/// The block of code that the colours are in.
	package struct Code: Equatable, Sendable {
		let unit: UInt8
		let length: Int32
		/// The language that its content is coloured in; nil if it has one colour.
		package let language: CodeLanguageKind?
	}
	/// A block that goes on after the line before.
	struct Open: Equatable, Sendable {
		let kind: MarkdownBlock.Kind
		/// Of a list or a fence; the kind of raw HTML.
		let sign: UInt8
		/// The columns before the text of an item, the length and the indent of a fence, the columns of a table.
		let amount: Int32
		/// Only for the innermost: an item with nothing in it ends with a blank line.
		let hasContent: Bool
	}

	package var code: Code?
	/// The rest is for the styles: from the outermost one.
	var open: [Open] = []

	/// Where a file begins.
	package init() {}

	/// Inside code that another scanner colours, whose own state is not known here.
	package var isInKnownLanguage: Bool { code?.language != nil }
}

/// A heading, or the address of a link given by name (`[name]: address`).
package struct MarkdownMark: Equatable, Sendable {
	package var offset: Int
	/// 1...6 for a heading, 0 for an address.
	package let level: UInt8
	package init(offset: Int, level: UInt8) { self.offset = offset; self.level = level }
}

/// A place to begin at: the start of a line.
package struct MarkdownPlace: Equatable, Sendable {
	package var offset: Int
	package var state: MarkdownState
	package init(offset: Int, state: MarkdownState) { self.offset = offset; self.state = state }
}

/// Colours and styles of a part of a file that begins in a known state.
package struct MarkdownPart: Sendable {
	package let tokens: [CodeToken]
	package let styles: CodeTextStyles
	/// Where the scan can be taken up again, at least `spacing` bytes from each other. None in code of a
	/// known language.
	package let restarts: [MarkdownPlace]

	package init(_ bytes: [UInt8], from state: MarkdownState, spacing: Int) {
		var scanner = CodeScanner(bytes: bytes)
		MarkdownLanguage().scan(&scanner, in: state.code)
		tokens = scanner.tokens
		var walker = MarkdownStyles(bytes, from: state)
		walker.spacing = spacing
		styles = walker.run()
		restarts = walker.places
	}
}

/// Only the blocks of a part of a file, for an index of it.
package struct MarkdownBlocks: Sendable {
	package let places: [MarkdownPlace]
	package let marks: [MarkdownMark]
	/// Where one of the expected places was found with the state it was expected to have; nothing after that was read.
	package let met: Int?
	/// The start of a last line that has no end here.
	package let openLine: Int?
	/// What is open after the last line; it is the same whatever else follows in that line, if at least
	/// `longestLine` bytes of it are here.
	package let end: MarkdownState

	/// Of a longer line only so much tells what it is, and a longer paragraph is taken as several: so there is
	/// a place to begin at in every part of a file that is not one line.
	package static let longestLine = 64 << 10

	/// `expected`: in order.
	package init(_ bytes: [UInt8], from state: MarkdownState, spacing: Int, expected: [MarkdownPlace] = []) {
		var walker = MarkdownStyles(bytes, from: state)
		walker.spacing = spacing
		walker.findsStyles = false
		walker.expected = expected
		_ = walker.run()
		places = walker.places
		marks = walker.marks
		met = walker.met
		openLine = bytes.last == MarkdownBytes.newline || bytes.isEmpty ? nil : walker.lastLine
		end = walker.end
	}
}
