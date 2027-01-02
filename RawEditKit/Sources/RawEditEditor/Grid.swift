#if canImport(RawEditText)
import RawEditText
#endif

/// Display attributes of one grid cell. Renderers decide what each bit looks like.
public struct CellStyle: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    /// Part of the selection.
    public static let selected = CellStyle(rawValue: 1 << 0)
    /// Line-number / offset column.
    public static let gutter = CellStyle(rawValue: 1 << 1)
    /// Placeholder for a control character or an invalid byte.
    public static let control = CellStyle(rawValue: 1 << 2)
    /// Current search match.
    public static let match = CellStyle(rawValue: 1 << 3)
    /// De-emphasised (filler, zero bytes in hex view).
    public static let dim = CellStyle(rawValue: 1 << 4)
    /// Underlined: in the hex view, the same bytes as the cursor or the selection,
    /// in the column the cursor is not in; in the text, what its language underlines.
    public static let underline = CellStyle(rawValue: 1 << 5)

    /// Bits 6–9 are not flags: they hold the cell's `TokenClass` (syntax colouring).
    static let tokenShift: UInt16 = 6
	/// How the text's language wants the letters. Unlike the colour of a token, these also
	/// show in the selection and in a search hit.
	public static let bold = CellStyle(rawValue: 1 << 10)
	public static let italic = CellStyle(rawValue: 1 << 11)
    public static let tokenMask: UInt16 = 0xF << tokenShift
    /// How many low bits of `rawValue` are in use (flags, token class, letters): renderers
    /// that look styles up in a table need `1 << usedBits` entries.
    public static let usedBits = 12

    public init(token: TokenClass) { rawValue = UInt16(token.rawValue) << CellStyle.tokenShift }

    /// What kind of token the character is part of; `.none` where nothing is coloured.
    /// Selection, search hit and the other flags come first when a renderer picks colours.
    public var token: TokenClass {
        TokenClass(rawValue: UInt8((rawValue & CellStyle.tokenMask) >> CellStyle.tokenShift)) ?? .none
    }
}

/// Kinds of text that syntax colouring tells apart. Renderers decide the colours.
public enum TokenClass: UInt8, Sendable, CaseIterable {
    case none = 0
    case comment, string, number, keyword
    /// Property or key name (JSON key, XML attribute, CSS property).
    case name
    /// Type-like name (XML element, CSS selector).
    case type
    case function, punctuation
}

/// One character position of the grid.
public struct Cell: Sendable, Equatable {
    public var scalar: Unicode.Scalar
    public var style: CellStyle

    public init(_ scalar: Unicode.Scalar, _ style: CellStyle = []) {
        self.scalar = scalar
        self.style = style
    }

    public static let blank = Cell(" ")
    /// Right half of a double-width character; renderers skip it.
    public static let continuation = Cell(Unicode.Scalar(0))
    public var isContinuation: Bool { scalar.value == 0 }

	/// Whether a character that is one cell wide by itself was given two, because the text asks
	/// for its form as an emoji (U+FE0F, which is not in the grid). Renderers add that sign.
	/// `next` is the cell to the right of this one.
	@inline(__always)
	public func isEmojiForm(before next: Cell) -> Bool {
		next.scalar.value == 0 && scalar.value >= 0xA9 && CharacterWidths.code(scalar.value) == 3
	}
}

/// How many cells of the grid a character takes on its own: 0, 1 or 2.
public func gridWidth(of scalar: Unicode.Scalar) -> Int { columnWidth(scalar) }

/// The version of the Unicode standard that the widths are from.
public var gridWidthsUnicodeVersion: String { CharacterWidths.unicodeVersion }

/// What a renderer draws: `rows` × `columns` cells in row-major order, plus the cursor.
public struct Frame: Sendable {
    public var columns: Int
    public var rows: Int
    public var cells: [Cell]
    public var cursor: (column: Int, row: Int)?
	/// More of them (see `Editor.otherCarets`).
	public var otherCursors: [(column: Int, row: Int)] = []
	/// How much of the first row is above the view (a part of a row; see `Editor.topShift`).
	/// Renderers draw the whole grid so much higher.
	public var topShift = 0.0
	/// The cells of the text that an input method is working on.
	public var composed: (columns: Range<Int>, row: Int)?
	/// Lines that stay at the top of the view while it scrolls below them (see `Editor.pinnedLines`): `columns` cells
	/// each. They cover what is in `cells` there, and do not move with `topShift`.
	public var pinned: [Cell] = []
	public var pinnedRows: Int { columns > 0 ? pinned.count / columns : 0 }
	/// The rows of the line that the cursor is in, as far as they are in view (see `Editor.marksCursorLine`).
	public var cursorLine: Range<Int>?
	/// Where the word at the cursor is in view (see `Editor.markWord`), this one among them.
	public var words: [Span] = []
	/// The signs for lines that are folded away.
	public var foldMarks: [Span] = []
	/// The blocks beside the text (see `FoldingStyle.ribbon`), outer ones before those inside of them; and the same for
	/// the pinned lines, whose rows are counted for themselves.
	public var blocks: [Block] = []
	public var pinnedBlocks: [Block] = []
	/// The columns that are kept for them.
	public var blockColumns = 0..<0

	/// Cells side by side.
	public struct Span: Sendable, Equatable {
		public var row: Int
		public var columns: Range<Int>

		public init(row: Int, columns: Range<Int>) {
			self.row = row
			self.columns = columns
		}
	}

	/// Lines that belong together, from the one they belong to on.
	public struct Block: Sendable, Equatable {
		/// The start of its first line, by which it is known.
		public var start: Int
		public var rows: Range<Int>
		/// How many others it is in.
		public var level: Int
		/// It goes on above and below the view.
		public var beginsAbove = false
		public var endsBelow = false
		public var isFolded = false
	}

	/// The innermost block beside a row.
	public func block(at row: Int) -> Block? {
		var found: Block?
		for block in blocks where block.rows.contains(row) && block.level >= found?.level ?? 0 { found = block }
		return found
	}

    public subscript(column: Int, row: Int) -> Cell {
        get { cells[row * columns + column] }
        set { cells[row * columns + column] = newValue }
    }

    /// Plain text of one row (for tests and simple renderers).
    public func text(row: Int) -> String {
        var scalars = String.UnicodeScalarView()
        for column in 0..<columns {
            let cell = self[column, row]
            if !cell.isContinuation { scalars.append(cell.scalar) }
        }
        return String(scalars)
    }
}

/// One laid-out display row of the text view.
public struct Row: Sendable {
    /// Byte range of the document this row shows, including its line terminator.
    public var start: Int
    public var end: Int
    public var cells: [Cell]
    /// For each cell, the offset (relative to `start`) of the character it belongs to.
    var offsets: [Int32]
    /// Relative offset where the visible content ends (start of the line terminator, or row end).
    var contentLength: Int
	/// Relative offset of the first space at the end of the row that has no cell, as it hangs
	/// out of the grid (`GridRules.hangsSpaces`); -1 if there is none.
	var hangStart: Int32 = -1
    /// First row of a line (as opposed to a continuation created by wrapping).
    public var startsLine: Bool
    public var endsWithNewline: Bool
    /// Last row of the document.
    public var isLast: Bool
    /// A whole unwrapped line that is too long to keep laid out: `cells` is empty and
    /// the editor produces the visible columns on demand.
    var isLong = false
    /// The line's end is not known yet (no line feed within reach and the line index
    /// has not got that far); the row stands in for the rest of the document until then.
    var endIsProvisional = false
	/// Lines are folded away under it; `end` is behind them.
	var isFolded = false

    /// Column of the character at `offset`.
    func column(of offset: Int) -> Int {
        let relative = Int32(clamping: offset - start)
        var low = 0
        var high = offsets.count
        while low < high {
            let mid = (low + high) >> 1
            if offsets[mid] >= relative { high = mid } else { low = mid + 1 }
        }
        return low
    }

    /// Where the cursor may rest at the end of this row.
    var cursorEnd: Int {
        if endsWithNewline || isLast { return start + Int(contentLength) }
		if hangStart >= 0 { return start + Int(hangStart) }
        // Soft-wrapped: the row end belongs to the next row, stay on the last character.
        return start + Int(offsets.last ?? 0)
    }

    /// Document offset for a cursor placed at `column`.
    func offset(atColumn column: Int) -> Int {
        column < offsets.count ? start + Int(offsets[max(column, 0)]) : cursorEnd
    }
}

/// What beside the text shows which lines belong together, to fold them and to unfold them.
public enum FoldingStyle: String, Sendable, CaseIterable {
	case off
	/// A sign beside each line that others belong to.
	case triangle
	/// A bar beside all of them, those inside of others on top.
	case ribbon
}

public enum WrapMode: String, Sendable, CaseIterable {
    /// Lines are not wrapped; the view scrolls horizontally.
    case none
    /// Break at spaces where possible.
    case word
    /// Break exactly at the edge.
    case character
}

/// What the word wrap does where programs differ. The plain rules are those of RawEdit and of
/// terminals; the others together are what browsers do with text that keeps its spaces.
public struct GridRules: Sendable, Equatable {
	/// A row may also end after a hyphen or a question mark, unless a sign follows that belongs
	/// to it. (Browsers differ in what these are; this is how Safari has it.)
	public var breaksAfterMarks = false
	/// Spaces at the end of a row take no room: a word that just fits stays, however many
	/// spaces come after it. The spaces that a line begins with are no place to break it.
	public var hangsSpaces = false

	public init(breaksAfterMarks: Bool = false, hangsSpaces: Bool = false) {
		self.breaksAfterMarks = breaksAfterMarks
		self.hangsSpaces = hangsSpaces
	}

	public static let plain = GridRules()
	public static let browser = GridRules(breaksAfterMarks: true, hangsSpaces: true)

	/// Where each row begins if `text` is shown `columns` wide, by the same layout as in the
	/// editor. Ends with an empty row if the text ends with a line feed.
	public func rowStarts(
		in text: TextSnapshot, columns: Int, wrap: WrapMode = .word, tabWidth: Int = 4,
		encoding: TextEncoding = .utf8
	) throws -> [Int] {
		let params = LayoutParams(encoding: encoding, width: columns, wrap: wrap, tabWidth: tabWidth, rules: self)
		var starts: [Int] = []
		var next = 0
		var startsLine = true
		while true {
			// Some rows at a time: their cells take many times the room of the text.
			let rows = try TextLayout.rows(text, params, from: next, startsLine: startsLine, maxRows: 512)
			for row in rows { starts.append(row.start) }
			guard let last = rows.last, !last.isLast else { return starts }
			next = last.end
			startsLine = last.endsWithNewline
		}
	}
}

struct LayoutParams: Sendable, Equatable {
    var encoding: TextEncoding
    var width: Int
    var wrap: WrapMode
    var tabWidth: Int
    /// Unwrapped lines longer than this many bytes are laid out by visible columns only.
    var longLineLimit = TextLayout.longLineLimit
	var rules = GridRules()
	/// Parts that are out of view; see `Folds.hidden`.
	var folds: [Range<Int>] = []
}
