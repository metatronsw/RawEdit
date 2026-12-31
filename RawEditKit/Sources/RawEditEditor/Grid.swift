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
}

/// What a renderer draws: `rows` × `columns` cells in row-major order, plus the cursor.
public struct Frame: Sendable {
    public var columns: Int
    public var rows: Int
    public var cells: [Cell]
    public var cursor: (column: Int, row: Int)?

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
        // Soft-wrapped: the row end belongs to the next row, stay on the last character.
        return start + Int(offsets.last ?? 0)
    }

    /// Document offset for a cursor placed at `column`.
    func offset(atColumn column: Int) -> Int {
        column < offsets.count ? start + Int(offsets[max(column, 0)]) : cursorEnd
    }
}

public enum WrapMode: String, Sendable, CaseIterable {
    /// Lines are not wrapped; the view scrolls horizontally.
    case none
    /// Break at spaces where possible.
    case word
    /// Break exactly at the edge.
    case character
}

struct LayoutParams: Sendable, Equatable {
    var encoding: TextEncoding
    var width: Int
    var wrap: WrapMode
    var tabWidth: Int
    /// Unwrapped lines longer than this many bytes are laid out by visible columns only.
    var longLineLimit = TextLayout.longLineLimit
}
