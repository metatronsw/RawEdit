#if canImport(RawEditText)
import RawEditText
import RawEditHighlight
#endif

/// UI-independent editor state: cursor, selection, scrolling, wrapping, text and
/// hex views. A front end feeds it key/mouse commands and draws the `Frame` it renders.
///
/// Not thread-safe; use from one thread. Slow work is handed out as `Sendable`
/// jobs (`prefetchJob`, `searchJob`, `findAllJob`) that can run anywhere and whose
/// results are applied back here.
public final class Editor {
    public enum Mode: Sendable { case text, hex }
    public enum HexPane: Sendable { case hex, ascii }
    public enum Movement: Sendable {
        case left, right, up, down
        case lineStart, lineEnd
        case pageUp, pageDown
        case documentStart, documentEnd
        case wordLeft, wordRight
    }

    public let document: TextBuffer

    public private(set) var mode: Mode = .text
    public var encoding: TextEncoding = .utf8
    public var wrap: WrapMode = .word
    /// Wrap at this column instead of the window edge.
    public var wrapColumn: Int?
    public var tabWidth = 4
	/// Where the word wrap may break a row, and what happens to spaces at its end.
	public var gridRules = GridRules.plain
	/// What `shiftLines` puts in front of a line: a tab, or some spaces.
	public var indentText = "\t"
	/// The most text whose lines are indented at once. Tunable for tests.
	var indentLimit = 16 << 20
    /// Typing replaces instead of inserting.
    public var overwrite = false
    public var hexPane: HexPane = .hex
    /// The text column of the hex view shows line feeds, carriage returns, tabs and
    /// the other control characters as signs of their own instead of a dot.
    public var showInvisibles = true
    /// The text view has a column of line numbers on its left.
    public var showLineNumbers = true
	/// Rows past the end of the document are marked with a `~`.
	public var showEndMarks = true
    /// Bytes per row in hex view; nil picks 16 or 8 depending on the width.
    public var hexBytesPerRowSetting: Int?
    /// How many screens of rows to keep laid out above and below the visible part.
    public var bufferScreens = 3
    /// The language whose syntax is coloured in the text view (the cells get a
    /// `TokenClass`); nil for none.
    public var language: CodeLanguageKind? {
        didSet {
			guard language != oldValue else { return }
			colours.removeAll()
			blocks.removeAll()
		}
    }
    /// Whether `chooseLanguage` may pick a language at all (off: no syntax colours).
    public var usesSyntaxColours = true {
        didSet { if !usesSyntaxColours { language = nil } }
    }
	/// The language chosen by the program around the editor, for a document whose file
	/// name does not tell (or that has none). `chooseLanguage` then always takes it.
	public var fixedLanguage: CodeLanguageKind? {
		didSet {
			if usesSyntaxColours { language = fixedLanguage }
			findStructure()
		}
	}
	/// What tells which lines belong together. `chooseLanguage` sets it by the file's name.
	public var structure = TextStructure.none {
		didSet {
			guard structure != oldValue else { return }
			folds.removeAll()
			nesting.removeAll()
			keptScans.removeAll()
			keptScansFarAway.removeAll()
		}
	}
	/// What beside the text folds the lines below a line, or unfolds them.
	public var foldingStyle = FoldingStyle.off {
		didSet { if foldingStyle != .off { usedFoldingStyle = foldingStyle } }
	}
	/// What `toggleFolding` brings back.
	private(set) var usedFoldingStyle = FoldingStyle.triangle
	public var showsFolding: Bool {
		get { foldingStyle != .off }
		set { if newValue != showsFolding { foldingStyle = newValue ? usedFoldingStyle : .off } }
	}
	/// How many columns beside the line numbers are for that.
	private var foldingColumns: Int { foldingStyle == .ribbon ? 2 : foldingStyle == .triangle ? 1 : 0 }
	/// The frame says which rows are those of the cursor's line (`Frame.cursorLine`).
	public var marksCursorLine = false
	/// A bracket that is typed brings the one that closes it along.
	public var closesBrackets = false
	/// Return indents the new line like the one it comes from.
	public var keepsIndentation = false
	/// The brackets that came along and have not been typed over yet.
	var broughtBrackets: [BroughtBracket] = []
	/// The word at the cursor is to be lit up wherever it is in view. When, is up to who runs the editor: see `markWord`.
	public var marksWords = false {
		didSet { if !marksWords { markedWord = nil } }
	}
	var markedWord: MarkedWord?
	/// So many of the lines that the top of the view is part of stay in view above it; 0 for none.
	public var pinnedLines = 0
	var folds = Folds()
	var nesting = Nesting()
	/// For the blocks between brackets.
	var keptScans = KeptScans()
	/// The same for some part that is farther from the start.
	var keptScansFarAway = KeptScans()
	/// The starts of the pinned lines that were drawn last.
	private var drawnPins: [Int] = []
	/// The blocks that were drawn last.
	private var drawnBlocks: [Frame.Block] = []
	/// The headings of Markdown, kept until something changes.
	private var keptHeadings: [MarkdownMark]?
	/// The `contentVersion` that `folds` and `nesting` are for.
	private var structureVersion = 0
	/// The mouse went down on a sign for folding: until it does again, it selects nothing.
	private(set) var clickWasFold = false
	/// The language of the file, known without syntax colours too.
	public private(set) var fileLanguage: CodeLanguageKind?
	/// The name of the file, as given to `chooseLanguage`.
	private(set) var path: String?
	/// How comments are marked, where neither the file's name nor its language tells.
	public var comments: CommentStyle?
	/// Lines that begin with a `#` are instructions to the compiler.
	private(set) var hashIsForCompiler = false
	/// Puts lines into the order of an alphabet, or the reverse of it: their numbers as they come then, equal ones as
	/// they came. Without one it goes by the numbers of the characters.
	public var lineSorter: ((_ lines: [String], _ descending: Bool) -> [Int])?
	/// How much is read at once for an empty line, or to take them all out.
	var scanLimit = 64 << 20
	/// How much can be folded at once.
	var foldLimit = 16 << 20
    /// Colours what is on screen; see `Colouring` for how and for its limits.
    var colours = Colouring()
	/// What is open where in a Markdown document; filled by `blockJob`.
	var blocks = BlockIndex()
	/// The document's `contentVersion` that `blocks` is for.
	private var blocksVersion = 0

    public internal(set) var cursor = 0
    public internal(set) var anchor: Int?
	/// Whether there can be more than one cursor; see `Caret`.
	public var allowsSeveralCarets = false {
		didSet { if !allowsSeveralCarets { dropCarets() } }
	}
	/// The cursors besides `cursor`, in the order of the text.
	public internal(set) var otherCarets: [Caret] = []
	/// Where a drag over lines began: the row, and the column in it.
	var columnStart: (offset: Int, column: Int)?
	/// The cursor that others were put above or below.
	var columnOrigin: Int?
	/// By the number of undo steps there were then.
	var caretSteps: [Int: CaretStep] = [:]
	/// The view does not follow the cursor for the moment.
	var holdsView = false
    /// Offset of the first visible row.
    public internal(set) var topOffset = 0 {
		didSet { if topOffset != oldValue { topShift = 0 } }
	}
	/// How much of that row is above the view, from 0 up to (but not) 1: see `scroll(byRows:)`.
	public internal(set) var topShift = 0.0
	/// How many rows the last frame had.
	private(set) var drawnRows = 0
	/// Where the last of them ends (text view).
	private var drawnEnd = 0
	/// What an input method is still working on: shown at the cursor, but not in the document.
	/// See `compose`.
	public private(set) var composed: ComposedText?
    public private(set) var horizontalScroll = 0
    /// Offset where the last row that `render` drew ends (for a scroll bar).
    public private(set) var visibleEnd = 0
    /// Current search hit (highlighted).
    public internal(set) var match: Range<Int>?
    public private(set) var width: Int
    public private(set) var height: Int
    public var clipboard: [UInt8] = []
	/// Plain movement selects, for keyboards that do not report Shift (`toggleSelecting`).
	public internal(set) var isSelecting = false
    /// Set when a command could not be carried out; the front end shows and clears it.
    public var notice: CodedText?

	/// Where the last replacement of a hit ended, and the content it left.
	private var replacedEnd: (offset: Int, version: Int)?
	/// The word or line that a double or triple click selected, for dragging on from it.
	private var selectedUnit: Range<Int>?
	private var isReverting = false
    private var hexLowNibble = false
    /// The byte as the first hex digit left it, while the second one is awaited.
    private var hexPendingByte: UInt8 = 0
    var preferredColumn: Int?
    private(set) var cache: [Row] = []
    private var cacheVersion = -1
    private var cacheParams: LayoutParams?
    /// What is known about the columns of the long lines in view, by line start.
    private var maps: [Int: ColumnMap] = [:]
    /// The line the cursor was last found in, for as long as the document is unchanged.
    private var knownLine: (version: Int, line: Int, start: Int, end: Int)?
    /// Start of the line the status was last asked about (the cursor's line).
    private var statusLineStart: Int?
    /// Progress of the line index when rows with unknown bounds were last looked at.
    private var provisionalStamp = -1
    /// Tunable for tests; see `TextLayout.longLineLimit` and `ColumnMap`.
    var longLineLimit = TextLayout.longLineLimit
    var columnReach = 8 << 20
    /// How far lookups walk from an estimated position before estimating afresh. Must
    /// be much more than a screen's width, or the view and the cursor would be
    /// estimated separately and drift apart.
    var estimateReach = 64 << 10
    /// The longest piece of line counted at once just to show how many characters the
    /// line has; a longer one is counted in the background.
    var countReach = 1 << 20
    /// The largest insertion (and distance to the measured positions around an edit)
    /// for which positions after the edit are carried over instead of measured again.
    var editReach = 1 << 20
    var checkpointSpacing = 16 << 10
    var columnJobSlice = 16 << 20
    private var knownLineCount = 1

    enum TypingKind { case insert, backspace, delete }
	/// The last rows of the document, for the scroll bar; see `scrollExtent`.
	private var tail: Tail?
    var typingRun: (kind: TypingKind, at: Int, version: Int)?

    static let clipboardLimit = 256 << 20

    public init(document: TextBuffer, columns: Int = 80, rows: Int = 24) {
        self.document = document
        width = max(columns, 8)
        height = max(rows, 1)
    }

    /// Chooses the language to colour: the shell that a `#!` line at the start of the
    /// document names, or else what the file's name tells (its extension, or the whole
    /// name). None if neither tells, or if syntax colours are switched off.
    public func chooseLanguage(forPath path: String?) {
		self.path = path
		defer { findStructure() }
        guard usesSyntaxColours else {
            language = nil
            return
        }
		if let fixedLanguage {
			language = fixedLanguage
			return
		}
        let head = (try? document.bytes(in: 0..<min(document.count, Editor.shebangReach))) ?? []
        language = CodeHighlight.language(forShebang: head) ?? path.flatMap { CodeHighlight.language(forPath: $0) }
    }

	private func findStructure() {
		let kind = fixedLanguage ?? language ?? path.flatMap { CodeHighlight.language(forPath: $0) }
		fileLanguage = kind
		structure = TextStructure.of(path: path, language: kind)
		hashIsForCompiler = CommentStyle.of(path: path, language: kind) == .slashes
	}

    /// How much of the start of the document is read to look for a `#!` line.
    static let shebangReach = 128

    // MARK: Geometry

    public func resize(columns: Int, rows: Int) {
        width = max(columns, 8)
        height = max(rows, 1)
		drawnRows = height
    }

    private static func digits(_ value: Int, radix: Int = 10) -> Int {
        var n = 1
        var v = value
        while v >= radix {
            v /= radix
            n += 1
        }
        return n
    }

    /// Width of the line-number column (none when line numbers are switched off).
    /// Derived from the file size so it does not jump around while the line index is
    /// still being built.
    public var gutterWidth: Int {
		let signs = foldingColumns
        guard showLineNumbers else { return signs > 0 ? signs + 1 : 0 }
        return max(Editor.digits(max(document.count / 20, 9999)), Editor.digits(knownLineCount)) + 1 + signs
    }

    var textWidth: Int { max(width - gutterWidth, 4) }

    var params: LayoutParams {
        LayoutParams(
            encoding: encoding, width: max(wrapColumn ?? textWidth, 1), wrap: wrap, tabWidth: tabWidth,
            longLineLimit: longLineLimit, rules: gridRules, folds: folds.hidden)
    }

    private var hexOffsetDigits: Int { max(8, Editor.digits(document.count, radix: 16)) }
    private var hexGutter: Int { hexOffsetDigits + 2 }
    public var hexBytesPerRow: Int {
        if let setting = hexBytesPerRowSetting { return max(setting, 1) }
        return width >= hexGutter + 16 * 3 + 1 + 1 + 16 ? 16 : 8
    }
    private func hexColumn(_ i: Int) -> Int { hexGutter + i * 3 + i / 8 }
    private var asciiStart: Int {
        let b = hexBytesPerRow
        return hexGutter + b * 3 + (b - 1) / 8 + 1
    }

    // MARK: Row cache

    /// Brings cached state in line with the document and the layout settings.
    func sync() {
		if structureVersion != document.contentVersion {
			structureVersion = document.contentVersion
			folds.removeAll()
			nesting.removeAll()
			keptScans.removeAll()
			keptScansFarAway.removeAll()
			keptHeadings = nil
		}
        let current = params
        let count = document.count
        // The document changed by something other than an edit made here (a reload, a
        // save): a half-typed hex byte is only continued if it is still there.
        if hexLowNibble, cacheVersion != document.version,
            cursor >= count || (try? document.bytes(in: cursor..<cursor + 1)) != [hexPendingByte]
        {
            hexLowNibble = false
        }
        if cacheVersion != document.version || cacheParams != current {
            cache.removeAll()
            if cacheVersion != document.version {
				colours.removeAll()
				tail = nil
				// (A save may change the file that a running job reads, but not the content.)
				if blocksVersion == document.contentVersion { blocks.dropJob() } else { blocks.removeAll() }
				blocksVersion = document.contentVersion
			}
            // Column positions do not depend on the window width, only on how text is decoded.
            if cacheVersion != document.version || cacheParams?.encoding != current.encoding
                || cacheParams?.tabWidth != current.tabWidth || cacheParams?.wrap != current.wrap
            {
                maps.removeAll()
            }
            cacheVersion = document.version
            cacheParams = current
        }
        cursor = min(cursor, count)
        if let a = anchor { anchor = min(a, count) }
        topOffset = min(topOffset, count)
        if let m = match, m.upperBound > count { match = nil }
        resolveProvisionalRows()
    }

    /// With wrapping off, a row may stand in for a line whose start or end the line
    /// index could not tell yet. Once the index has got there, lay those rows out again.
    private func resolveProvisionalRows() {
        guard mode == .text, wrap == .none, let first = cache.first, let last = cache.last else { return }
        let pseudoStart = !first.startsLine && first.start > 0
        guard pseudoStart || last.endIsProvisional else { return }
        let indexer = document.lineIndexer
        let stamp = indexer.isComplete ? Int.max : indexer.indexedBytes
        guard stamp != provisionalStamp else { return }
        provisionalStamp = stamp
        let snapshot = document.snapshot()
        guard pseudoStart, let before = try? snapshot.lineFeed(before: first.start, directScan: 0), before != .unknown
        else {
            // Only the end was open: lay that row out again when it is next needed.
            if last.endIsProvisional,
                (try? snapshot.lineFeed(atOrAfter: last.start, directScan: 0)) ?? .unknown != .unknown
            {
                cache.removeLast()
            }
            return
        }
        // The row began somewhere inside its line and columns were counted from there.
        // Lay the real line out and move the view by the column the old start falls on:
        // exactly if that is within reach, otherwise estimated (and refined in the background).
        let old = first.start
        cache.removeAll()
        guard (try? rebuild(around: old)) != nil, let row = cache.first(where: { $0.start <= old && old < $0.end || $0.isLast }),
            row.start < old
        else { return }
        maps[old] = nil
        var shift = old - row.start
        if row.isLong {
            if shift <= columnReach, let exact = try? locate(row, .byte(old)) {
                shift = exact.column
            } else {
                var map = ColumnMap(start: row.start)
                map.anchor = TextLayout.Position(byte: old, column: shift, character: shift)
                maps[row.start] = map
            }
        } else {
            shift = row.column(of: old)
        }
        horizontalScroll += shift
        preferredColumn = nil
    }

    // MARK: Long lines (wrapping off)

    /// What is known about the columns of one long line.
    ///
    /// Finding the column of a byte (or the byte of a column) means walking the line,
    /// because tabs and double-width characters make the two differ. `exact` holds
    /// positions measured from the start of the line, a fixed distance apart, so a
    /// lookup only walks from the nearest one. In a line so long that even reaching the
    /// wanted place once would take too long, `anchor` is an estimated position (one
    /// column per byte from the last exact one) that lookups near it are measured from;
    /// a background job extends `exact` until it reaches the anchor and replaces it.
    private struct ColumnMap {
        var exact: [TextLayout.Position]
        var anchor: TextLayout.Position?
        /// Where the latest exact lookup ended, to continue from when scrolling sideways.
        var hint: TextLayout.Position?
        /// The last element of `exact` is where a lookup happened to end, not a regularly
        /// spaced one; the next lookup that goes a little further replaces it.
        var lastIsLoose = false
        /// Where the line's content ends, as last seen (a limit for reading), and
        /// whether that is the real end rather than a stand-in.
        var end = 0
        var endIsKnown = false
        /// Somebody wants the whole line measured (to show how many characters it has).
        var measureToEnd = false
        /// Number of characters in the line, once counted (until the line changes).
        var total: Int?
        /// The measured part has a tab in it: columns after it depend on the column the
        /// text before it ends at.
        var hasTabs = false

        /// Records that everything up to `position` has been measured exactly.
        mutating func extend(to position: TextLayout.Position, spacing: Int) {
            guard position.byte > exact[exact.count - 1].byte else { return }
            if lastIsLoose, exact.count >= 2, position.byte - exact[exact.count - 2].byte < spacing {
                exact[exact.count - 1] = position
            } else {
                exact.append(position)
            }
            lastIsLoose = true
        }

        init(start: Int) { exact = [TextLayout.Position(byte: start, column: 0)] }
    }

    private enum ColumnTarget {
        case byte(Int)
        case column(Int)
        /// The position before the n-th (0-based) character of the line.
        case character(Int)
    }

    private func locate(_ row: Row, _ wanted: ColumnTarget) throws -> TextLayout.Position {
        try locate(start: row.start, end: row.start + row.contentLength, endIsKnown: !row.endIsProvisional, wanted)
    }

    /// The position in a line (from `start` to the end of its content at `end`) of a
    /// byte offset, of the character covering a column, or of the n-th character;
    /// the end of the line's content if the line is shorter than that.
    private func locate(
        start: Int, end: Int, endIsKnown: Bool = true, _ wanted: ColumnTarget
    ) throws -> TextLayout.Position {
        typealias Position = TextLayout.Position
        let snapshot = document.snapshot()
        let layout = params
        var map = maps[start] ?? ColumnMap(start: start)
        if map.end != end || !endIsKnown { map.total = nil }
        map.end = end
        map.endIsKnown = endIsKnown
        if endIsKnown, map.exact[map.exact.count - 1].byte > end {
            // The line has become shorter than what was measured.
            map.exact.removeAll { $0.byte > end }
            map.lastIsLoose = false
            if let hint = map.hint, hint.byte > end { map.hint = nil }
            if let anchor = map.anchor, anchor.byte > end { map.anchor = nil }
        }
        defer { maps[start] = map }
        var target = wanted

        func isAtOrBefore(_ position: Position) -> Bool {
            switch target {
            case .byte(let byte): return position.byte <= byte
            case .column(let column): return position.column <= column
            case .character(let character): return position.character <= character
            }
        }
        /// How far the walk from `position` to the target is (a column or character is about a byte).
        func distance(from position: Position) -> Int {
            switch target {
            case .byte(let byte): return byte - position.byte
            case .column(let column): return column - position.column
            case .character(let character): return character - position.character
            }
        }
        /// The nearest exact position at or before the target.
        func nearestExact() -> (index: Int, position: Position) {
            var low = 0
            var high = map.exact.count - 1
            while low < high {
                let mid = (low + high + 1) >> 1
                if isAtOrBefore(map.exact[mid]) { low = mid } else { high = mid - 1 }
            }
            var position = map.exact[low]
            if let hint = map.hint, isAtOrBefore(hint), hint.byte >= position.byte { position = hint }
            return (low, position)
        }
        /// Measures exactly from the end of the measured part up to `byte`.
        func measure(to byte: Int) throws {
            var tab = false
            let reached = try TextLayout.advance(
                snapshot, layout, from: map.exact[map.exact.count - 1], toByte: byte, contentEnd: end,
                spacing: checkpointSpacing, sawTab: &tab
            ) {
                map.exact.append($0)
                map.lastIsLoose = false
            }
            if tab { map.hasTabs = true }
            map.extend(to: reached, spacing: checkpointSpacing)
        }

        var (low, from) = nearestExact()
        var exact = true

        // Inside the measured part of the line the answer is always exact. Beyond it,
        // only if it is near enough to walk there now.
        if low == map.exact.count - 1, distance(from: from) > columnReach {
            exact = false
            var tries = 0
            var slid = false
            let near = max(columnReach, estimateReach)
            while let anchor = map.anchor, !isAtOrBefore(anchor), -distance(from: anchor) <= near, tries < 8 {
                // Just left of the estimated position.
                tries += 1
                let back: Int
                switch target {
                case .byte(let byte): back = anchor.byte - byte
                // Twice the columns covers two-byte characters; the margin saves doing
                // this again for every further step to the left.
                case .column(let column): back = (anchor.column - column) * 2 + min(4096, near / 4)
                case .character(let character): back = (anchor.character - character) * 2 + min(4096, near / 4)
                }
                let place = try characterBoundary(
                    atOrAfter: max(anchor.byte - back - min(256, near / 8), from.byte), snapshot: snapshot)
                if place <= map.exact[map.exact.count - 1].byte {
                    // The measured part is that near: measure the rest up to the estimate,
                    // which makes it exact. A wanted column or character number was an
                    // estimated one: correct it.
                    try measure(to: anchor.byte)
                    let correction = try settleEstimate(&map, lineStart: start, contentEnd: end, snapshot, layout)
                    switch target {
                    case .byte: break
                    case .column(let column): target = .column(max(column + correction.column, 0))
                    case .character(let character): target = .character(max(character + correction.character, 0))
                    }
                    (low, from) = nearestExact()
                    exact = true
                    break
                }
                // Move the estimate back, keeping what lies between at the columns it had
                // (as measured from the new place).
                var column = max(anchor.column - (anchor.byte - place), from.column)
                var characters = 0
                // The width depends on where tab stops fall, which depends on the column
                // it starts from: measure again from the column the first pass gives.
                for _ in 0..<2 {
                    let reached = try TextLayout.advance(
                        snapshot, layout, from: Position(byte: place, column: column), toByte: anchor.byte,
                        contentEnd: end)
                    characters = reached.character
                    let better = max(anchor.column - (reached.column - column), from.column)
                    if better == column { break }
                    column = better
                }
                map.anchor = Position(
                    byte: place, column: column, character: max(anchor.character - characters, from.character))
                slid = true
            }
            if !exact {
                if let anchor = map.anchor, isAtOrBefore(anchor), slid || distance(from: anchor) <= near {
                    from = anchor
                } else {
                    // Far from everything known: estimate one column and one character per
                    // byte. A wanted byte is taken as it is; otherwise the place must not
                    // be inside a character.
                    var place: Int
                    switch target {
                    case .byte(let wanted):
                        place = min(max(wanted, from.byte), end)
                    case .column, .character:
                        place = min(max(from.byte + distance(from: from), from.byte), end)
                        if encoding == .utf8, place < end {
                            let low = max(place - 3, from.byte)
                            let bytes = try snapshot.bytes(in: low..<place + 1)
                            var i = bytes.count - 1
                            while i > 0, bytes[i] & 0xC0 == 0x80 { i -= 1 }
                            place = low + i
                        }
                    }
                    let walked = place - from.byte
                    from = Position(byte: place, column: from.column + walked, character: from.character + walked)
                    map.anchor = from
                }
            }
        }

        var toByte = end
        var toColumn = Int.max
        var toCharacter = Int.max
        switch target {
        case .byte(let byte): toByte = min(max(byte, from.byte), end)
        case .column(let column): toColumn = column
        case .character(let character): toCharacter = character
        }
        let extendsExact = exact && from.byte >= map.exact[map.exact.count - 1].byte
        var tab = false
        let found = try TextLayout.advance(
            snapshot, layout, from: from, toByte: toByte, contentEnd: end, toColumn: toColumn,
            toCharacter: toCharacter, spacing: extendsExact ? checkpointSpacing : 0, sawTab: &tab
        ) {
            map.exact.append($0)
            map.lastIsLoose = false
        }
        if tab, extendsExact { map.hasTabs = true }
        if exact {
            map.hint = found
            // Remember how far the line is measured, so that this place stays within reach.
            if extendsExact { map.extend(to: found, spacing: checkpointSpacing) }
            try settleEstimate(&map, lineStart: start, contentEnd: end, snapshot, layout)
        }
        return found
    }

    /// Once the exactly measured part of a line has reached its estimated position,
    /// drops the estimate. If the cursor is in the part that was estimated, also moves
    /// the view by what the estimate was off, so that the same text stays on screen.
    /// Returns those differences (exact minus estimated).
    @discardableResult
    private func settleEstimate(
        _ map: inout ColumnMap, lineStart: Int, contentEnd: Int, _ snapshot: TextSnapshot, _ layout: LayoutParams
    ) throws -> (column: Int, character: Int) {
        guard let anchor = map.anchor, map.exact[map.exact.count - 1].byte >= anchor.byte else { return (0, 0) }
        map.anchor = nil
        var low = 0
        var high = map.exact.count - 1
        while low < high {
            let mid = (low + high + 1) >> 1
            if map.exact[mid].byte <= anchor.byte { low = mid } else { high = mid - 1 }
        }
        let exact = try TextLayout.advance(
            snapshot, layout, from: map.exact[low], toByte: anchor.byte, contentEnd: contentEnd)
        let correction = exact.column - anchor.column
        // Only an unwrapped view is positioned by columns of the line.
        if correction != 0, wrap == .none, cursor >= anchor.byte, covers(cursor), cache[find(cursor)].start == lineStart {
            horizontalScroll = max(horizontalScroll + correction, 0)
            preferredColumn = nil
        }
        return (correction, exact.character - anchor.character)
    }

    /// Column of `offset` in its row.
    private func column(of offset: Int, in row: Row) throws -> Int {
        guard row.isLong else { return row.column(of: offset) }
        return try locate(row, .byte(min(max(offset, row.start), row.start + row.contentLength))).column
    }

    /// Document offset for a cursor placed at `column` of `row`.
    func offset(atColumn column: Int, in row: Row) throws -> Int {
        guard row.isLong else { return row.offset(atColumn: column) }
        return try locate(row, .column(max(column, 0))).byte
    }

    /// Brings column positions in line with an edit that replaced `removed` bytes at
    /// `offset` by `inserted` bytes (nil when it was not one such replacement). What
    /// was measured after the edit is kept, moved by what the edit changed, wherever
    /// that is certain to be right; the rest is forgotten and measured again when needed.
    private func invalidateMaps(from offset: Int, removed: Int?, inserted: Int?) {
        let snapshot = document.snapshot()
        let layout = params
        // Taken out one by one, so that each map's positions can be changed in place.
        var old = maps
        maps = [:]
        for start in Array(old.keys) {
            guard var map = old.removeValue(forKey: start) else { continue }
            if start > offset {
                // A line that begins after the edit: its text is the same, further on.
                guard let removed, let inserted, start >= offset + removed else { continue }
                let delta = inserted - removed
                if delta != 0 {
                    map.exact.withUnsafeMutableBufferPointer { positions in
                        for i in positions.indices { positions[i].byte += delta }
                    }
                    map.hint?.byte += delta
                    map.anchor?.byte += delta
                    map.end += delta
                }
                map.measureToEnd = false
                maps[start + delta] = map
                continue
            }
            /// Index of the first position at or after `byte`.
            func firstIndex(atOrAfter byte: Int) -> Int {
                var low = 0
                var high = map.exact.count
                while low < high {
                    let mid = (low + high) >> 1
                    if map.exact[mid].byte < byte { low = mid + 1 } else { high = mid }
                }
                return low
            }
            // Positions before the edit stay as they are, and the line's start. (One right at
			// the edit does not: what comes there may make the character before it wider.)
            let kept = max(firstIndex(atOrAfter: offset), min(map.exact.count, 1))
            map.total = nil
            map.lastIsLoose = false
            // Where the line ends has to be looked up again.
            map.endIsKnown = false
            if let hint = map.hint, hint.byte >= offset { map.hint = nil }
            if let anchor = map.anchor, anchor.byte >= offset { map.anchor = nil }
            defer { maps[start] = map }

            // The part after the edit: measure across the edit to the first position known
            // after it. How far that one moved is how far all the later ones did.
            var carried = false
            if let removed, let inserted, mode == .text, inserted <= editReach, kept > 0 {
                let first = firstIndex(atOrAfter: max(offset + removed, offset + 1))
                let from = map.exact[kept - 1]
                if first < map.exact.count, map.exact[first].byte - removed - from.byte <= editReach,
                    let text = try? snapshot.bytes(in: offset..<offset + inserted), !text.contains(0x0A)
                {
                    let delta = inserted - removed
                    let target = map.exact[first].byte + delta
                    var marks: [TextLayout.Position] = []
                    var tab = false
                    if let reached = try? TextLayout.advance(
                        snapshot, layout, from: from, toByte: target,
						contentEnd: min(target + widthReach, snapshot.count),
                        spacing: checkpointSpacing, sawTab: &tab, { marks.append($0) }),
                        reached.byte == target
                    {
                        let columns = reached.column - map.exact[first].column
                        let characters = reached.character - map.exact[first].character
                        // After a tab, columns move by the same amount only in whole tab stops.
                        if !map.hasTabs || columns % max(layout.tabWidth, 1) == 0 {
                            if delta != 0 || columns != 0 || characters != 0 {
                                map.exact.withUnsafeMutableBufferPointer { positions in
                                    for i in first..<positions.count {
                                        positions[i].byte += delta
                                        positions[i].column += columns
                                        positions[i].character += characters
                                    }
                                }
                            }
                            map.exact.replaceSubrange(kept..<first, with: marks)
                            if tab { map.hasTabs = true }
                            map.lastIsLoose = true
                            carried = true
                        }
                    }
                }
            }
            if !carried { map.exact.removeSubrange(kept...) }
        }
    }

    /// The line the cursor is in: where it starts, and where its content ends if
    /// that is known. Nil if the line index has not reached the cursor yet.
    private func cursorLine() throws -> (line: Int, start: Int, end: Int?)? {
        // The same line as last time, while the cursor stays in it: nothing to look up.
        if let known = knownLine, known.version == document.version, cursor >= known.start, cursor <= known.end {
            return (known.line, known.start, known.end)
        }
        knownLine = nil
        guard let line = try document.line(at: cursor), let start = try document.offset(ofLine: line) else { return nil }
        let snapshot = document.snapshot()
        var end: Int
        switch try snapshot.lineFeed(atOrAfter: cursor, directScan: TextLayout.directScan) {
        case .found(let at):
            end = at
            if at > start, try snapshot.bytes(in: at - 1..<at) == [0x0D] { end = at - 1 }
        case .none: end = document.count
        case .unknown: return (line, start, nil)
        }
        // (A cursor between CR and LF is past `end`: that is looked up every time.)
        knownLine = (document.version, line, start, end)
        return (line, start, end)
    }

    /// Moves within the cursor's line to the 1-based character `column` (to the end of
    /// the line if it has fewer). False if the line's bounds are not known yet.
    public func goTo(column: Int) throws -> Bool {
        sync()
        guard let line = try cursorLine(), let end = line.end else { return false }
        let wanted = max(column, 1) - 1
        let found: TextLayout.Position
        if end - line.start <= longLineLimit {
            found = try TextLayout.advance(
                document.snapshot(), params, from: TextLayout.Position(byte: line.start, column: 0),
                toByte: end, contentEnd: end, toCharacter: wanted)
        } else {
            found = try locate(start: line.start, end: end, .character(wanted))
            if maps[line.start]?.anchor != nil {
                notice = CodedText(.editApproximateColumn)
            }
        }
        try goTo(offset: found.byte)
        return true
    }

    /// Background work that measures a very long line from where its exact column
    /// positions end: towards a place that is only estimated so far, or to its end.
    public struct ColumnJob: Sendable {
        let snapshot: TextSnapshot
        let params: LayoutParams
        let version: Int
        let lineStart: Int
        let from: TextLayout.Position
        let toByte: Int
        let contentEnd: Int
        let spacing: Int

        public func run() throws -> ColumnResult {
            var marks: [TextLayout.Position] = []
            var tab = false
            let reached = try TextLayout.advance(
                snapshot, params, from: from, toByte: toByte, contentEnd: contentEnd, spacing: spacing, sawTab: &tab
            ) { marks.append($0) }
            return ColumnResult(
                version: version, params: params, lineStart: lineStart, contentEnd: contentEnd, from: from,
                marks: marks, reached: reached, sawTab: tab)
        }
    }

    public struct ColumnResult: Sendable {
        let version: Int
        let params: LayoutParams
        let lineStart: Int
        let contentEnd: Int
        let from: TextLayout.Position
        let marks: [TextLayout.Position]
        let reached: TextLayout.Position
        let sawTab: Bool
    }

    /// Next piece of measuring, or nil when no line needs any.
    public func columnJob() -> ColumnJob? {
        sync()
        // The cursor's line first.
        var starts = statusLineStart.map { [$0] } ?? []
        if mode == .text, wrap == .none {
            for row in cache where row.isLong && row.start != statusLineStart { starts.append(row.start) }
        }
        for start in starts {
            guard let map = maps[start] else { continue }
            let from = map.exact[map.exact.count - 1]
            var goal: Int?
            if let anchor = map.anchor, from.byte < anchor.byte {
                goal = anchor.byte
            } else if map.measureToEnd, map.endIsKnown, from.byte < map.end {
                goal = map.end
            }
            guard let goal else { continue }
            return ColumnJob(
                snapshot: document.snapshot(), params: params, version: document.version, lineStart: start,
                from: from, toByte: min(from.byte + columnJobSlice, goal), contentEnd: map.end,
                spacing: checkpointSpacing)
        }
        return nil
    }

    /// Takes over measured columns. Returns true if what is shown changed and should be redrawn.
    @discardableResult
    public func apply(_ result: ColumnResult) -> Bool {
        sync()
        guard result.version == document.version, result.params == params, var map = maps[result.lineStart],
            map.exact[map.exact.count - 1] == result.from
        else { return false }
        if !result.marks.isEmpty {
            map.exact.append(contentsOf: result.marks)
            map.lastIsLoose = false
        }
        map.extend(to: result.reached, spacing: checkpointSpacing)
        if result.sawTab { map.hasTabs = true }
        let hadEstimate = map.anchor != nil
        _ = try? settleEstimate(
            &map, lineStart: result.lineStart, contentEnd: result.contentEnd, document.snapshot(), params)
        var changed = hadEstimate && map.anchor == nil
        if map.measureToEnd, map.endIsKnown, map.exact[map.exact.count - 1].byte >= map.end {
            // The whole line is measured: its length can be shown.
            map.measureToEnd = false
            changed = true
        }
        maps[result.lineStart] = map
        return changed
    }

    /// State of the long-line column maps (diagnostics for tests).
    var columnMapSummary: String {
        maps.sorted { $0.key < $1.key }.map { start, map in
            "line@\(start): \(map.exact.count) exact up to \(map.exact[map.exact.count - 1])"
                + (map.anchor.map { " estimate \($0)" } ?? "") + (map.hint.map { " hint \($0)" } ?? "")
        }.joined(separator: "; ")
    }

    // MARK: Row cache continued

    private func covers(_ offset: Int) -> Bool {
        guard let first = cache.first, let last = cache.last else { return false }
        return offset >= first.start && (offset < last.end || last.isLast)
    }

    /// Index of the last cached row that starts at or before `offset`.
    private func find(_ offset: Int) -> Int {
        var low = 0
        var high = cache.count - 1
        while low < high {
            let mid = (low + high + 1) >> 1
            if cache[mid].start <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    private func extendForward(_ n: Int) throws {
        guard let last = cache.last, !last.isLast else { return }
        cache.append(contentsOf: try TextLayout.rows(
            document.snapshot(), params, from: last.end, startsLine: last.endsWithNewline, maxRows: max(n, 1)))
    }

    /// Prepends the rows of the previous line. Returns how many rows were added.
    @discardableResult
    private func extendBackward() throws -> Int {
        guard let first = cache.first, first.start > 0 else { return 0 }
        let rows = try TextLayout.rowsBefore(
            document.snapshot(), params, rowStart: first.start, startsLine: first.startsLine)
        cache.insert(contentsOf: rows, at: 0)
        return rows.count
    }

    private func rebuild(around offset: Int) throws {
        let snapshot = document.snapshot()
        let (from, startsLine) = try TextLayout.start(snapshot, params, before: offset)
        cache = try TextLayout.rows(
            snapshot, params, from: from, startsLine: startsLine, maxRows: height * 2, mustCover: offset)
    }

	/// (`cache[try rowIndex(…)]` would look the index up in the rows from before it.)
	func row(at index: Int) -> Row { cache[index] }

    /// Index of the row holding `offset`, laying out whatever is needed to get there.
    func rowIndex(for offset: Int) throws -> Int {
        if !covers(offset) {
            let near = 64 << 10
            if let last = cache.last, offset >= last.end, offset - last.end < near {
                while !covers(offset) {
                    let before = cache.count
                    try extendForward(64)
                    if cache.count == before {
                        try rebuild(around: offset)
                        break
                    }
                }
            } else if let first = cache.first, offset < first.start, first.start - offset < near {
                while !covers(offset) {
                    // Nothing can be laid out before a row that stands in for a line whose
                    // start is not known yet: lay out afresh around the wanted place.
                    if try extendBackward() == 0 {
                        try rebuild(around: offset)
                        break
                    }
                }
            } else {
                try rebuild(around: offset)
            }
        }
        return find(offset)
    }

    /// `index` moved by `delta` rows, extending the cache as needed and clamping at the document ends.
    func rowIndex(_ index: Int, offsetBy delta: Int) throws -> Int {
        var target = index + delta
        while target < 0 {
            let added = try extendBackward()
            if added == 0 { break }
            target += added
        }
        target = max(target, 0)
        while target >= cache.count, let last = cache.last, !last.isLast {
            try extendForward(max(target - cache.count + 1, 64))
        }
        return min(target, cache.count - 1)
    }

    /// Drops cached rows that an edit at `offset` may have changed. Rows of earlier
    /// lines are untouched by the edit, and so are this line's rows further up than
    /// two above the edited one: an edit can pull text back onto the row before it
    /// (a shortened word that now fits there), but where that row starts was decided
    /// by text before the edit. Not going back to the start of the line keeps typing
    /// in a line of many megabytes as cheap as anywhere else.
    private func invalidateCache(from offset: Int) {
        guard let first = cache.first else { return }
        if offset < first.start {
            cache.removeAll()
            return
        }
        var i = find(offset)
        var steps = 0
        while i > 0, !cache[i].startsLine, steps < 2 {
            i -= 1
            steps += 1
        }
        // At the top of the cache there is no proof that the row starts are unaffected.
        if i == 0, !cache[0].startsLine, cache[0].start > 0 {
            cache.removeAll()
            return
        }
        cache.removeSubrange(i...)
    }

    private func trimCache() {
        let margin = height * max(bufferScreens, 1) * 2
        guard cache.count > margin * 2 + height + 256, covers(topOffset) else { return }
        let top = find(topOffset)
        let keepEnd = top + height + margin
        if keepEnd < cache.count { cache.removeSubrange(keepEnd...) }
        if top > margin { cache.removeSubrange(0..<top - margin) }
        if maps.count > 64 {
            let kept = Set(cache.lazy.filter { $0.isLong }.map { $0.start })
            maps = maps.filter { kept.contains($0.key) || $0.key == statusLineStart }
        }
    }

	/// The rows of the lines below an edit are the same as before, only further on: they are
	/// put back after the rows of the edited line, which are laid out right away (they are
	/// shown next anyway). Without this, every key would lay out the rest of the screen.
	private func keepRowsBelow(_ old: [Row], from offset: Int, removed: Int, inserted: Int) {
		// The first line whose line feed before it was not part of the edit.
		guard !cache.isEmpty || offset == 0, let next = old.firstIndex(where: { $0.startsLine && $0.start > offset + removed })
		else { return }
		let delta = inserted - removed
		let target = old[next].start + delta
		let from = cache.last?.end ?? 0
		// Unwrapped, a limit would have to be the end of one line, and there may be several.
		let isWrapped = wrap != .none
		guard from < target, isWrapped || inserted <= TextLayout.longLineLimit,
			let rows = try? TextLayout.rows(
				document.snapshot(), params, from: from, startsLine: cache.last?.endsWithNewline ?? true,
				limit: isWrapped ? target : nil, maxRows: isWrapped ? height * 2 + 8 : 0,
				mustCover: isWrapped ? nil : target - 1),
			rows.last?.end == target, rows.last?.endsWithNewline == true
		else { return }
		cache.append(contentsOf: rows)
		cache.append(contentsOf: old[next...].lazy.filter { !$0.endIsProvisional }.map { row in
			var row = row
			row.start += delta
			row.end += delta
			return row
		})
	}

    func didEdit(at offset: Int, removed: Int? = nil, inserted: Int? = nil) {
		var rows = mode == .text && removed != nil && cacheParams == params ? cache : []
		if !folds.isEmpty {
			// Lines that come into view have to be laid out, however many there are: later, as far as they are seen.
			let isInLine = offset > 0 && (try? document.bytes(in: offset - 1..<offset)) != [0x0A]
			if folds.edited(at: offset, removed: removed, inserted: inserted, isInLine: isInLine) { rows = [] }
			if let feed = emptiedFold(after: offset + (inserted ?? 0)) {
				folds.remove(from: feed)
				rows = []
			}
		}
		nesting.removeAll()
		keptScans.edited(at: offset)
		keptScansFarAway.edited(at: offset)
		keptHeadings = nil
		dropCarets()
		if !isReverting { forgetSteps(from: document.undoDepth) }
		moveBrackets(at: offset, removed: removed, inserted: inserted)
		structureVersion = document.contentVersion
        invalidateCache(from: offset)
		if let removed, let inserted, !rows.isEmpty { keepRowsBelow(rows, from: offset, removed: removed, inserted: inserted) }
        invalidateMaps(from: offset, removed: removed, inserted: inserted)
        colours.edited(at: offset, removed: removed, inserted: inserted)
		if language == .markdown { blocks.edited(at: offset, removed: removed, inserted: inserted) }
		blocksVersion = document.contentVersion
		if !folds.isEmpty, !rows.isEmpty { cacheParams = params }
		// The last rows stay what they are if the edit ended before them.
		if let known = tail, !known.fits, let inserted, offset + inserted < document.count - known.full {} else { tail = nil }
        cacheVersion = document.version
        match = nil
        preferredColumn = nil
        hexLowNibble = false
    }

	/// A line feed was typed in front of the one that lines are folded under: they would hang on an empty line.
	private func emptiedFold(after offset: Int) -> Int? {
		guard let fold = folds.all.first(where: { $0.lowerBound > offset && $0.lowerBound - offset <= 2 }),
			offset > 0, (try? document.bytes(in: offset - 1..<offset)) == [0x0A]
		else { return nil }
		return fold.lowerBound
	}

	/// Of a Markdown document, as far as its index has got; in order.
	var headingMarks: [MarkdownMark] {
		if let keptHeadings { return keptHeadings }
		let marks = language == .markdown ? blocks.marks.filter { $0.level > 0 } : []
		keptHeadings = marks
		return marks
	}

	func placeCursor(_ offset: Int) {
		cursor = offset
		preferredColumn = nil
	}

    // MARK: Background prefetch

    /// Layout work to run off the main thread so rows around the visible part
    /// are ready before the user scrolls to them.
    public struct PrefetchJob: Sendable {
        let snapshot: TextSnapshot
        let params: LayoutParams
        let version: Int
        let forward: (offset: Int, startsLine: Bool)?
        let backward: (offset: Int, startsLine: Bool)?
        let rows: Int
        /// Set if the rows are also to be coloured.
        var colour: Colouring.Plan?

        public func run() throws -> PrefetchResult {
            var result = PrefetchResult(version: version, params: params)
            if let forward {
                result.forwardFrom = forward.offset
                result.forward = try TextLayout.rows(
                    snapshot, params, from: forward.offset, startsLine: forward.startsLine, maxRows: rows)
            }
            if let backward {
                result.backwardBefore = backward.offset
                var start = backward.offset
                var startsLine = backward.startsLine
                while result.backward.count < rows, start > 0 {
                    let more = try TextLayout.rowsBefore(snapshot, params, rowStart: start, startsLine: startsLine)
                    guard let first = more.first else { break }
                    result.backward.insert(contentsOf: more, at: 0)
                    start = first.start
                    startsLine = first.startsLine
                }
            }
            if let colour {
                // The bytes of the new rows; a long line among them is left to be coloured
                // when it is shown (only its visible columns are).
                func span(_ rows: [Row]) -> Range<Int>? {
                    guard let first = rows.first, let last = rows.last, !rows.contains(where: { $0.isLong || $0.isFolded }) else { return nil }
                    return first.start..<last.end
                }
                result.colours = try Colouring.prefetch(
                    colour, snapshot, forward: span(result.forward), backward: span(result.backward))
            }
            return result
        }
    }

    public struct PrefetchResult: Sendable {
        let version: Int
        let params: LayoutParams
        var forwardFrom: Int?
        var forward: [Row] = []
        var backwardBefore: Int?
        var backward: [Row] = []
        var colours: Colouring.Prefetched?
    }

    /// Next piece of look-ahead layout, or nil when the buffer around the view is full.
    public func prefetchJob() -> PrefetchJob? {
        sync()
        guard mode == .text, covers(topOffset), let first = cache.first, let last = cache.last else { return nil }
        let top = find(topOffset)
        let margin = height * max(bufferScreens, 0)
        let forward = cache.count - (top + height) < margin && !last.isLast
            ? (offset: last.end, startsLine: last.endsWithNewline) : nil
        let backward = top < margin && first.start > 0
            ? (offset: first.start, startsLine: first.startsLine) : nil
        guard forward != nil || backward != nil else { return nil }
        return PrefetchJob(
            snapshot: document.snapshot(), params: params, version: document.version,
            forward: forward, backward: backward, rows: max(margin, height),
            colour: language.map { colours.plan($0, buffer: first.start..<last.end, blocks) })
    }

    /// Adds prefetched rows; silently ignored if the document or layout changed meanwhile.
    public func apply(_ result: PrefetchResult) {
        sync()
        guard result.version == document.version, result.params == params, !cache.isEmpty else { return }
        if let from = result.forwardFrom, let last = cache.last, from == last.end, !last.isLast {
            cache.append(contentsOf: result.forward)
        }
        if let before = result.backwardBefore, before == cache[0].start {
            cache.insert(contentsOf: result.backward, at: 0)
        }
        if let colours = result.colours, language != nil { self.colours.adopt(colours) }
        trimCache()
    }

	// MARK: Blocks of Markdown

	/// Finds out what is open (a fence, a list) in one more part of a Markdown document.
	public struct BlockJob: Sendable {
		let job: BlockIndex.Job
		public func run() throws -> BlockResult { BlockResult(result: try job.run()) }
	}

	public struct BlockResult: Sendable {
		let result: BlockIndex.Result
	}

	/// The next piece of work for the index that Markdown is coloured by, or nil if there is none. Only one
	/// at a time: another one takes the place of the last.
	public func blockJob() -> BlockJob? {
		guard language == .markdown else { return nil }
		sync()
		return blocks.job(document.snapshot()).map { BlockJob(job: $0) }
	}

	/// Takes over what a job has found, as far as it was not edited meanwhile. Returns true if something
	/// on screen was coloured by a guess and should be redrawn.
	@discardableResult
	public func apply(_ result: BlockResult) -> Bool {
		sync()
		guard language == .markdown else { return false }
		blocks.adopt(result.result)
		keptHeadings = nil
		return mode == .text && topOffset < visibleEnd && colours.isOutdated(topOffset..<drawnEnd, blocks)
	}

	/// The headings and the addresses given by name (`[name]: address`) of a Markdown document, as far as the
	/// index has got.
	public struct Outline: Sendable, Equatable {
		public struct Heading: Sendable, Equatable {
			/// The start of its line.
			public let offset: Int
			/// 1 to 6.
			public let level: Int
		}
		public var headings: [Heading] = []
		public var addresses: [Int] = []
		/// Nothing is missing: the index is whole, and there were not too many to keep (100 000).
		public var isWhole = false
	}

	public func outline() -> Outline {
		sync()
		var outline = Outline()
		guard language == .markdown else { return outline }
		for mark in blocks.marks {
			if mark.level > 0 {
				outline.headings.append(Outline.Heading(offset: mark.offset, level: Int(mark.level)))
			} else {
				outline.addresses.append(mark.offset)
			}
		}
		outline.isWhole = blocks.isWhole && !blocks.hasLeftOutMarks
		return outline
	}

    /// Rows currently laid out (diagnostics).
    public var bufferedRowCount: Int { cache.count }

    // MARK: Mode and view

    public func setMode(_ newMode: Mode) throws {
        guard newMode != mode else { return }
        mode = newMode
		dropCarets()
        hexLowNibble = false
        preferredColumn = nil
        horizontalScroll = 0
        cache.removeAll()
        maps.removeAll()
        topOffset = cursor
		topShift = 0
        try reveal(center: true)
    }

    public var selection: Range<Int>? {
        guard let anchor, anchor != cursor else { return nil }
        return min(anchor, cursor)..<max(anchor, cursor)
    }

    /// Makes sure the cursor is on screen, scrolling as little as possible
    /// (or centring it when `center` is set and it was out of view).
    public func reveal(center: Bool = false) throws {
		if holdsView { return }
        sync()
        if mode == .hex {
            let b = hexBytesPerRow
            let cursorRow = cursor / b
            var topRow = topOffset / b
            if cursorRow < topRow || cursorRow >= topRow + height {
                if center {
                    topRow = max(cursorRow - height / 2, 0)
                } else {
                    topRow = cursorRow < topRow ? cursorRow : cursorRow - height + 1
                }
            }
			if cursorRow == topRow { topShift = 0 }
            topOffset = topRow * b
            return
        }
		if let part = try TextLayout.hiddenPart(document.snapshot(), folds.hidden, at: cursor) {
			_ = folds.open(at: min(cursor, part.upperBound - 1))
			return try reveal(center: center)
		}

        var cursorIndex = try rowIndex(for: cursor)
        var topIndex: Int
        if covers(topOffset) {
            topIndex = find(topOffset)
            if cursorIndex < topIndex || cursorIndex >= topIndex + height {
                if center {
                    topIndex = try rowIndex(cursorIndex, offsetBy: -(height / 2))
                } else {
                    topIndex = cursorIndex < topIndex ? cursorIndex : cursorIndex - height + 1
                }
            }
        } else {
            topIndex = try rowIndex(cursorIndex, offsetBy: -(height / 2))
        }
        topOffset = cache[topIndex].start
        cursorIndex = find(cursor)
		// Not under the lines that stay at the top.
		if pinnedLines > 0, structure != .none {
			while topIndex > 0, cursorIndex - topIndex < pinnedLines, cursorIndex - topIndex < (try pinned(from: topIndex)).count {
				topIndex -= 1
				topOffset = cache[topIndex].start
			}
			cursorIndex = find(cursor)
		}
		if cache[cursorIndex].start == topOffset { topShift = 0 }

        try revealColumn(of: cache[cursorIndex], center: center)
        trimCache()
    }

    /// Scrolls sideways, as little as possible, so that the cursor's column is in view.
    /// (With `center`, a cursor that was out of view ends up mid-screen, with text on both sides.)
    private func revealColumn(of row: Row, center: Bool = false) throws {
        let visible = textWidth
        for _ in 0..<4 {
            let column = try column(of: cursor, in: row)
            if column < horizontalScroll {
                horizontalScroll = max(column - (center ? visible / 2 : 8), 0)
            } else if column >= horizontalScroll + visible {
                horizontalScroll = column - (center ? visible / 2 : visible - 1)
            } else if !row.isLong {
                return
            }
            guard row.isLong else { return }
            // In a line whose columns are estimated, looking up the left edge can adjust
            // the estimate and with it the cursor's column: settle that here, so that
            // drawing finds the cursor where this leaves it.
            let before = horizontalScroll
            _ = try locate(row, .column(horizontalScroll))
            let settled = try self.column(of: cursor, in: row)
            if horizontalScroll == before, settled >= horizontalScroll, settled < horizontalScroll + visible { return }
        }
    }

    public func scroll(rows delta: Int) throws {
		try scroll(rows: delta, shift: topShift)
    }

	/// Scrolls by any part of a row, for views that move by pixels: what is left over is in
	/// `topShift`, and in the frame, whose first row then begins above the view.
	public func scroll(byRows delta: Double) throws {
		guard delta.isFinite else { return }
		// (Further than any document has rows.)
		let place = min(max(topShift + delta, -1e15), 1e15)
		let whole = place.rounded(.down)
		// The next number below 1 would be drawn as 1.
		let shift = place - whole
		try scroll(rows: Int(whole), shift: shift < 0.9999 ? shift : 0.9999)
	}

	private func scroll(rows delta: Int, shift: Double) throws {
		sync()
		if mode == .hex {
			let b = hexBytesPerRow
			let row = topOffset / b + delta
			topOffset = min(max(row, 0), lastHexTop) * b
			topShift = row >= 0 && row < lastHexTop ? shift : 0
			return
		}
		let index = try rowIndex(for: topOffset)
		let rowsAfter = cache.count - index
		let wanted = try rowIndex(index, offsetBy: delta)
		// Going back, rows are only added in front: whether there were as many as asked for.
		let hitStart = delta < 0 && cache.count - wanted - rowsAfter < -delta
		let top = try clampedTop(wanted)
		topOffset = cache[top].start
		topShift = hitStart ? 0 : shift
		try limitShift(at: top)
		trimCache()
	}

	/// The view stops at a whole row where it can go no further. `index`: the first row.
	private func limitShift(at index: Int) throws {
		guard topShift > 0 else { return }
		let start = cache[index].start
		if row(at: try clampedTop(index + 1)).start <= start { topShift = 0 }
	}

	/// The place in the document where the view begins, with the part of the first row that is
	/// above the view.
	public var topPosition: Double {
		guard topShift > 0 else { return Double(topOffset) }
		if mode == .hex { return Double(topOffset) + topShift * Double(hexBytesPerRow) }
		guard covers(topOffset) else { return Double(topOffset) }
		let row = cache[find(topOffset)]
		return Double(topOffset) + topShift * Double(row.end - row.start)
	}

	/// Shows text that an input method is still working on, at the cursor, or takes it away
	/// again (nil). It is in the frames only: the document gets it when it is inserted.
	public func compose(_ text: ComposedText?) throws {
		let text = text.flatMap { $0.scalars.isEmpty ? nil : $0 }
		guard text != composed else { return }
		composed = text
		if text != nil { try reveal() }
	}

    public func scroll(columns delta: Int) {
        horizontalScroll = max(horizontalScroll + delta, 0)
    }

    /// Jumps the view to a position given as a fraction of the document (scroll bar).
    public func scroll(toFraction fraction: Double) throws {
        try scroll(toOffset: Int(Double(document.count) * min(max(fraction, 0), 1)))
    }

	/// Puts the row that holds this byte at the top of the view, as far as the end of
	/// the document lets it.
	public func scroll(toOffset offset: Int) throws {
		sync()
		let offset = min(max(offset, 0), document.count)
		if mode == .hex {
			topOffset = min(offset / hexBytesPerRow, lastHexTop) * hexBytesPerRow
		} else {
			topOffset = row(at: try clampedTop(try rowIndex(for: offset))).start
			trimCache()
		}
	}

	// MARK: The end of the document

	/// The last row of the document is never higher than the middle of the view, and a
	/// document that fits into the view does not scroll at all.
	private var lastHexTop: Int {
		let last = document.count / hexBytesPerRow
		return last < height ? 0 : last - height / 2
	}

	/// The same for the text view: `index` in the cache, or the furthest that is allowed.
	/// Lays out what the view would show from there.
	func clampedTop(_ index: Int) throws -> Int {
		while index + height > cache.count, let last = cache.last, !last.isLast {
			try extendForward(index + height - cache.count)
		}
		guard index + height > cache.count else { return index }
		// Rows are only added in front here.
		let before = cache.count
		_ = try rowIndex(before - 1, offsetBy: 1 - height)
		if cache[0].start == 0, cache.count <= height { return 0 }
		return min(index + cache.count - before, max(cache.count - 1 - height / 2, 0))
	}

	/// The last screen of the document, measured in bytes from its end.
	private struct Tail {
		var params: LayoutParams
		var height: Int
		/// From the first row of the last full screen.
		var full: Int
		/// From the row that is at the top when the view is scrolled as far as it goes.
		var half: Int
		/// The whole document is no more than a screen.
		var fits: Bool
	}

	private func lastRows() throws -> Tail {
		if let tail, tail.params == params, tail.height == height { return tail }
		let snapshot = document.snapshot()
		var rows: ArraySlice<Row>
		if let last = cache.last, last.isLast {
			_ = try rowIndex(cache.count - 1, offsetBy: 1 - height)
			rows = cache[...]
		} else {
			let (from, startsLine) = try TextLayout.start(snapshot, params, before: document.count)
			rows = try TextLayout.rows(
				snapshot, params, from: from, startsLine: startsLine, maxRows: height, mustCover: document.count)[...]
			while rows.count < height, let first = rows.first, first.start > 0 {
				let more = try TextLayout.rowsBefore(
					snapshot, params, rowStart: first.start, startsLine: first.startsLine)
				if more.isEmpty { break }
				rows = more + rows
			}
		}
		let shown = Array(rows.suffix(height))
		let result = Tail(
			params: params, height: height, full: document.count - shown[0].start,
			half: document.count - shown[max(shown.count - 1 - height / 2, 0)].start,
			fits: rows.count <= height && shown[0].start == 0)
		// Not kept while the line index has yet to tell where these lines begin.
		if wrap != .none || shown[0].startsLine || shown[0].start == 0 { tail = result }
		return result
	}

	/// How far the view scrolls, in bytes, and how much of the document a screen shows.
	/// Past the last full screen it still tells what a full one would show, so a scroll
	/// bar does not shrink there. Ask after `render`.
	public struct ScrollExtent: Sendable, Equatable {
		/// The largest `topOffset`; 0 if everything fits.
		public var lastTop: Int
		public var visible: Int
	}

	public func scrollExtent() throws -> ScrollExtent {
		sync()
		let count = document.count
		if mode == .hex {
			let top = lastHexTop * hexBytesPerRow
			return ScrollExtent(lastTop: top, visible: top == 0 ? count : height * hexBytesPerRow)
		}
		let tail = try lastRows()
		if tail.fits { return ScrollExtent(lastTop: 0, visible: count) }
		return ScrollExtent(
			lastTop: count - tail.half,
			visible: topOffset >= count - tail.full ? tail.full : max(visibleEnd - topOffset, 1))
	}

	/// Puts the start of a 1-based line on the first row of the view (a line near the
	/// end as far up as the view goes) and leaves the cursor where it is. False if that line is not known (yet).
	public func scroll(toLine line: Int) throws -> Bool {
		sync()
		guard let offset = try document.offset(ofLine: line - 1) else { return false }
		if mode == .hex {
			topOffset = min(offset / hexBytesPerRow, lastHexTop) * hexBytesPerRow
		} else {
			topOffset = row(at: try clampedTop(try rowIndex(for: offset))).start
			trimCache()
		}
		return true
	}

	/// 1-based number of the line at the top of the view; nil while the line index of
	/// a big file has not got there.
	public var topLine: Int? {
		(try? document.line(at: min(topOffset, document.count)))?.map { $0 + 1 }
	}

	/// The same with the part of that line that is above the view: 12.5 when half of line
	/// 12, wrapped over several rows, has gone past the top. For what follows the scrolling.
	public var topLinePosition: Double? {
		let top = min(topOffset, document.count)
		guard let line = try? document.line(at: top), let start = try? document.offset(ofLine: line) else { return nil }
		let next = (try? document.offset(ofLine: line + 1)) ?? nil
		let length = (next ?? document.count) - start
		return Double(line + 1) + (length > 0 ? min(max(topPosition - Double(start), 0) / Double(length), 1) : 0)
	}

    /// Position of the view in the document, 0...1.
    public var scrollFraction: Double {
        document.count == 0 ? 0 : Double(topOffset) / Double(document.count)
    }

    // MARK: Cursor movement

    func previousCharacter(_ offset: Int) throws -> Int {
        guard offset > 0 else { return 0 }
        let low = max(0, offset - 8)
        let bytes = try document.bytes(in: low..<offset)
        var i = bytes.count - 1
        if encoding == .utf8 {
            while i > 0, bytes[i] & 0xC0 == 0x80, bytes.count - i < 4 { i -= 1 }
        }
        if bytes[i] == 0x0A, i > 0, bytes[i - 1] == 0x0D { i -= 1 }
        return low + i
    }

    private func nextCharacter(_ offset: Int) throws -> Int {
        let count = document.count
        guard offset < count else { return count }
        let bytes = try document.bytes(in: offset..<min(offset + 8, count))
        if bytes[0] == 0x0D, bytes.count > 1, bytes[1] == 0x0A { return offset + 2 }
        return offset + encoding.decode(bytes, at: 0).length
    }

	/// How many combining marks are taken together with their letter at most (a file
	/// may hold nothing but marks).
	private static let marksReach = 64

	/// Whether a combining mark stands at `offset` that is shown in the cell of what
	/// comes before it: at the start of a line it has nothing to join.
	private func joinsPrevious(_ offset: Int) throws -> Bool {
		let count = document.count
		guard offset > 0, offset < count else { return false }
		let bytes = try document.bytes(in: offset - 1..<min(offset + 4, count))
		guard bytes[0] != 0x0A, bytes[1] >= 0x80, let scalar = encoding.decode(bytes, at: 1).scalar else { return false }
		return columnWidth(scalar) == 0
	}

	/// Where the character before `offset` begins: a letter with its combining marks is one.
	func previousBoundary(_ offset: Int) throws -> Int {
		var start = try previousCharacter(offset)
		var marks = 0
		while marks < Editor.marksReach, try joinsPrevious(start) {
			start = try previousCharacter(start)
			marks += 1
		}
		return start
	}

	/// Where the character at `offset` ends, with its combining marks.
	func nextBoundary(_ offset: Int) throws -> Int {
		var end = try nextCharacter(offset)
		var marks = 0
		while marks < Editor.marksReach, try joinsPrevious(end) {
			end = try nextCharacter(end)
			marks += 1
		}
		return end
	}

    static func isWordByte(_ byte: UInt8) -> Bool {
        byte >= 0x80 || byte == 0x5F || (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte)
            || (0x61...0x7A).contains(byte)
    }

    private func wordBoundary(from offset: Int, forward: Bool) throws -> Int {
        let count = document.count
        let span = 4096
        if forward {
            let bytes = try document.bytes(in: offset..<min(offset + span, count))
            var i = 0
            while i < bytes.count, Editor.isWordByte(bytes[i]) { i += 1 }
            while i < bytes.count, !Editor.isWordByte(bytes[i]) { i += 1 }
            return offset + i
        }
        let low = max(0, offset - span)
        let bytes = try document.bytes(in: low..<offset)
        var i = bytes.count
        while i > 0, !Editor.isWordByte(bytes[i - 1]) { i -= 1 }
        while i > 0, Editor.isWordByte(bytes[i - 1]) { i -= 1 }
        return low + i
    }

    public func move(_ movement: Movement, extend: Bool = false) throws {
        sync()
        typingRun = nil
        match = nil
        hexLowNibble = false
		if !otherCarets.isEmpty {
			columnOrigin = nil
			let main = caret
			for index in otherCarets.indices {
				caret = otherCarets[index]
				_ = try moveCaret(movement, extend: extend)
				otherCarets[index] = caret
			}
			caret = main
		}
		let scrolled = try moveCaret(movement, extend: extend)
		mergeCarets()
        if scrolled != 0 { try scroll(rows: scrolled) }
        try reveal()
    }

	/// Moves the cursor and nothing else. Returns how many rows the view is to go along.
	func moveCaret(_ movement: Movement, extend: Bool) throws -> Int {
        if extend {
            if anchor == nil { anchor = cursor }
        } else {
            anchor = nil
        }
        let count = document.count
        var scrolled = 0

        if mode == .hex {
            let b = hexBytesPerRow
            switch movement {
            case .left: cursor = max(cursor - 1, 0)
            case .right: cursor = min(cursor + 1, count)
            case .up: if cursor >= b { cursor -= b }
            case .down: cursor = min(cursor + b, count)
            case .lineStart: cursor = cursor / b * b
            case .lineEnd: cursor = min(cursor / b * b + b - 1, count)
            case .pageUp:
                cursor = max(cursor - b * height, cursor % b)
                scrolled = -height
            case .pageDown:
                cursor = min(cursor + b * height, count)
                scrolled = height
            case .documentStart: cursor = 0
            case .documentEnd: cursor = count
            case .wordLeft: cursor = max(cursor - 8, 0)
            case .wordRight: cursor = min(cursor + 8, count)
            }
        } else {
            switch movement {
            case .left:
                cursor = try previousBoundary(cursor)
                preferredColumn = nil
            case .right:
                cursor = try nextBoundary(cursor)
                preferredColumn = nil
            case .up, .down, .pageUp, .pageDown:
                let delta: Int
                switch movement {
                case .up: delta = -1
                case .down: delta = 1
                case .pageUp: delta = -height
                default: delta = height
                }
                let index = try rowIndex(for: cursor)
				let column: Int
				if let preferredColumn { column = preferredColumn } else { column = try self.column(of: cursor, in: cache[index]) }
                // Extending backwards shifts indexes, so look the row up again afterwards.
                let target = try rowIndex(index, offsetBy: delta)
                cursor = try offset(atColumn: column, in: cache[target])
                preferredColumn = column
                if movement == .pageUp || movement == .pageDown { scrolled = delta }
            case .lineStart:
                cursor = row(at: try rowIndex(for: cursor)).start
                preferredColumn = nil
            case .lineEnd:
                cursor = row(at: try rowIndex(for: cursor)).cursorEnd
                preferredColumn = nil
            case .documentStart:
                cursor = 0
                preferredColumn = nil
            case .documentEnd:
                cursor = count
                preferredColumn = nil
            case .wordLeft:
                cursor = try wordBoundary(from: cursor, forward: false)
                preferredColumn = nil
            case .wordRight:
                cursor = try wordBoundary(from: cursor, forward: true)
                preferredColumn = nil
            }
        }
		if mode == .text {
			switch movement {
			case .right, .wordRight, .documentEnd: leaveFolds(forward: true)
			default: leaveFolds(forward: false)
			}
		}
		return scrolled
    }

    /// Places the cursor at a frame position (mouse click).
    public func click(column: Int, row: Int, extend: Bool = false) throws {
        sync()
		if try clickFolds(column: column, row: row, extend: extend) { return }
		dropCarets()
        typingRun = nil
        if extend {
            if anchor == nil { anchor = cursor }
        } else {
            anchor = nil
        }
        match = nil
        hexLowNibble = false
        preferredColumn = nil
        let row = min(max(row, 0), max(height, drawnRows) - 1)
        if mode == .hex {
            let b = hexBytesPerRow
            let rowStart = topOffset / b * b + row * b
            var i = 0
            if column >= asciiStart {
                hexPane = .ascii
                i = min(column - asciiStart, b - 1)
            } else {
                hexPane = .hex
                while i + 1 < b, hexColumn(i + 1) <= column { i += 1 }
            }
            cursor = min(rowStart + i, document.count)
            return
        }
        let top = try rowIndex(for: topOffset)
        let index = try rowIndex(top, offsetBy: row)
        cursor = try offset(atColumn: max(column - gutterWidth + horizontalScroll, 0), in: cache[index])
    }

	/// Where a click at a frame position would put the cursor, and the cell there. Nothing changes.
	public func place(atColumn column: Int, row: Int) throws -> (offset: Int, column: Int, row: Int) {
		sync()
		let row = min(max(row, 0), max(height, drawnRows) - 1)
		if mode == .hex {
			let b = hexBytesPerRow
			let isText = column >= asciiStart
			var i = 0
			if isText { i = min(column - asciiStart, b - 1) } else { while i + 1 < b, hexColumn(i + 1) <= column { i += 1 } }
			let first = topOffset / b * b
			let offset = min(first + row * b + i, document.count)
			let inRow = offset % b
			return (offset, isText ? asciiStart + inRow : hexColumn(inRow), max(offset - first, 0) / b)
		}
		let top = try rowIndex(for: topOffset)
		let index = try rowIndex(top, offsetBy: row)
		let found = cache[index]
		let offset = try offset(atColumn: max(column - gutterWidth + horizontalScroll, 0), in: found)
		// (Looking for the row may have put others before it.)
		let first = try rowIndex(for: topOffset)
		return (offset, gutterWidth + max(try self.column(of: offset, in: found) - horizontalScroll, 0), index - first)
	}

	/// Puts the cursor there, with nothing selected and no others, and leaves the view where it is.
	public func placeCursor(at offset: Int) {
		sync()
		setSelection(anchor: nil, cursor: min(max(offset, 0), document.count))
	}

	/// A click on a sign for folding, or on the one after a folded line.
	private func clickFolds(column: Int, row: Int, extend: Bool) throws -> Bool {
		if extend { return clickWasFold }
		clickWasFold = false
		guard mode == .text, showsFolding || !folds.isEmpty, row >= 0, row < max(height, drawnRows) else { return false }
		let top = try rowIndex(for: topOffset)
		guard top + row < cache.count else { return false }
		let line = cache[top + row]
		let gutter = gutterWidth
		if foldingStyle == .ribbon, column >= gutter - 3, column < gutter - 1 {
			guard let block = drawnBlocks.last(where: { $0.rows.contains(row) }) else { return false }
			clickWasFold = true
			try clickFold(at: block.start)
			return true
		}
		let isSign = foldingStyle == .triangle && line.startsLine && column == gutter - 2
		let end = gutter + line.cells.count - horizontalScroll
		let isMark = line.isFolded && !line.isLong && column > end && column <= end + Editor.foldMark.count
		guard isSign || isMark, let start = try lineStart(ofRow: top + row) else { return false }
		guard try isMark || line.isFolded ? true : isFoldable(at: start, in: document.snapshot()) else { return false }
		clickWasFold = true
		try clickFold(at: start)
		return true
	}

	/// Folds or unfolds, and leaves the view where it is, also if the cursor is somewhere else.
	private func clickFold(at start: Int) throws {
		let wasInView = covers(cursor) && cursor >= topOffset && cursor < drawnEnd
		let top = topOffset
		try toggleFold(at: start, exactly: true)
		guard !wasInView, mode == .text else { return }
		sync()
		topOffset = try TextLayout.hiddenPart(document.snapshot(), folds.hidden, at: top) == nil ? top : start
	}

	/// What is drawn after a line that others are folded under.
	static let foldMark: [Unicode.Scalar] = ["\u{22EF}"]

	/// A click on one of the lines that stay at the top: goes there.
	public func clickPinned(row: Int) throws {
		sync()
		guard drawnPins.indices.contains(row) else { return }
		setSelection(anchor: nil, cursor: min(drawnPins[row], document.count))
		try reveal()
	}

    /// With several cursors one is left, with what it has selected.
    public func clearSelection() {
		if !otherCarets.isEmpty { return dropCarets() }
        anchor = nil
        match = nil
    }

    public func selectAll() {
        sync()
		dropCarets()
        typingRun = nil
        anchor = 0
        cursor = document.count
    }

	/// Selects these bytes and shows the end of them (or the start, with `cursorAtStart`).
	/// In UTF-8 the edges move outwards to whole characters.
	public func select(_ range: Range<Int>, cursorAtStart: Bool = false) throws {
		sync()
		let count = document.count
		var lower = min(max(range.lowerBound, 0), count)
		var upper = min(max(range.upperBound, lower), count)
		if encoding == .utf8, mode == .text {
			let bytes = try document.bytes(in: max(lower - 3, 0)..<min(lower + 1, count))
			if lower < count {
				var back = 0
				while back < bytes.count - 1, bytes[bytes.count - 1 - back] & 0xC0 == 0x80 { back += 1 }
				// Not a stray continuation byte: those are characters of their own.
				let start = bytes.count - 1 - back
				if back > 0, encoding.decode(try document.bytes(in: lower - back..<min(lower - back + 4, count)), at: 0).length > back,
					bytes[start] >= 0xC2
				{
					lower -= back
				}
			}
			upper = max(try characterBoundary(atOrAfter: upper, snapshot: document.snapshot()), lower)
		}
		setSelection(anchor: cursorAtStart ? upper : lower, cursor: cursorAtStart ? lower : upper)
		try reveal(center: true)
	}

	func setSelection(anchor: Int?, cursor: Int) {
		dropCarets()
		typingRun = nil
		match = nil
		hexLowNibble = false
		preferredColumn = nil
		self.anchor = anchor
		self.cursor = cursor
	}

	public enum SelectionUnit: Sendable { case word, line }

	/// Selects the word or line at a frame position (double and triple click). With
	/// `extend` (dragging on) the selection grows by whole words or lines from there.
	/// In the hex view the same as `click`.
	public func select(_ unit: SelectionUnit, column: Int, row: Int, extend: Bool = false) throws {
		guard mode == .text else { return try click(column: column, row: row, extend: extend) }
		let base = extend ? selectedUnit : nil
		if !extend { selectedUnit = nil }
		try click(column: column, row: row)
		let range: Range<Int>
		switch unit {
		case .word: range = try wordRange(at: cursor)
		case .line:
			guard let line = try lineBounds(cursor..<cursor, snapshot: document.snapshot()) else {
				notice = CodedText(.thisLineNotIndexed)
				return
			}
			range = line
		}
		guard let base, base.upperBound <= document.count else {
			selectedUnit = range
			return setSelection(anchor: range.lowerBound, cursor: range.upperBound)
		}
		if range.lowerBound < base.lowerBound {
			setSelection(anchor: base.upperBound, cursor: range.lowerBound)
		} else {
			setSelection(anchor: base.lowerBound, cursor: max(range.upperBound, base.upperBound))
		}
	}

	/// The word at `offset`; between words the run of blanks, or the one character. At
	/// the end of a line the word before it. Looks at most 4 KiB far each way.
	func wordRange(at offset: Int) throws -> Range<Int> {
		func isWord(_ scalar: Unicode.Scalar?) -> Bool { Editor.isWord(scalar) }
		func isBlank(_ scalar: Unicode.Scalar?) -> Bool { scalar == " " || scalar == "\t" }
		let span = 4096
		let after = try document.bytes(in: offset..<min(offset + span + 4, document.count))
		let before = try document.bytes(in: max(offset - span, 0)..<offset)
		func end(_ belongs: (Unicode.Scalar?) -> Bool) -> Int {
			var i = 0
			while i < after.count, i < span {
				let next = encoding.decode(after, at: i)
				guard belongs(next.scalar) else { break }
				i += next.length
			}
			return offset + i
		}
		func start(_ belongs: (Unicode.Scalar?) -> Bool) -> Int {
			var i = before.count
			while i > 0 {
				var j = i - 1
				if encoding == .utf8 { while j > 0, before[j] & 0xC0 == 0x80, i - j < 4 { j -= 1 } }
				let previous = encoding.decode(before, at: j)
				guard previous.length == i - j, belongs(previous.scalar) else { break }
				i = j
			}
			return offset - before.count + i
		}
		guard let first = after.first, first != 0x0A, first != 0x0D else { return start(isWord)..<offset }
		let here = encoding.decode(after, at: 0)
		if isWord(here.scalar) { return start(isWord)..<end(isWord) }
		if isBlank(here.scalar) { return start(isBlank)..<end(isBlank) }
		return offset..<offset + here.length
	}

	/// Selects the whole lines that the selection (or the cursor) touches, each with its
	/// line feed. The view stays where it is. False while the line index of a big file
	/// has not found the ends of a very long line.
	@discardableResult
	public func selectLines() throws -> Bool {
		sync()
		let snapshot = document.snapshot()
		let old = selection ?? cursor..<cursor
		guard let lines = try lineBounds(old, snapshot: snapshot) else { return false }
		setSelection(anchor: lines.lowerBound, cursor: lines.upperBound)
		return true
	}

	/// The lines that `range` touches, with their line feeds; nil if not known yet. A
	/// range that ends at the start of a line does not touch that line.
	/// What is folded under the last of them belongs to it.
	func lineBounds(_ range: Range<Int>, snapshot: TextSnapshot) throws -> Range<Int>? {
		let lower: Int
		switch try snapshot.lineFeed(before: TextLayout.hiddenPart(snapshot, folds.hidden, at: range.lowerBound).map { $0.lowerBound - 1 } ?? range.lowerBound) {
		case .found(let at): lower = at + 1
		case .none: lower = 0
		case .unknown: return nil
		}
		switch try snapshot.lineFeed(atOrAfter: range.isEmpty ? range.upperBound : range.upperBound - 1) {
		case .found(let at):
			let end = at + 1
			return lower..<(folds.hidden.part(holding: end).map { $0.lowerBound == end ? $0.upperBound : end } ?? end)
		case .none: return lower..<snapshot.count
		case .unknown: return nil
		}
	}

    public func goTo(offset: Int) throws {
        sync()
		dropCarets()
        typingRun = nil
        cursor = min(max(offset, 0), document.count)
        anchor = nil
        match = nil
        preferredColumn = nil
        hexLowNibble = false
        try reveal(center: true)
    }

    /// Jumps to a 1-based line number. False if that line is not known (yet).
    public func goTo(line: Int) throws -> Bool {
        guard let offset = try document.offset(ofLine: line - 1) else { return false }
        try goTo(offset: offset)
        return true
    }

    /// Jumps to a position given as a fraction of the document's size (0...1), measured
    /// in bytes, landing on the start of a line (of a row in hex view).
    public func goTo(fraction: Double) throws {
        let count = document.count
        let target = min(Int(Double(count) * min(max(fraction, 0), 1)), count)
        if mode == .hex {
            try goTo(offset: target / hexBytesPerRow * hexBytesPerRow)
        } else if target >= count {
            try goTo(offset: count)
        } else {
            try goTo(offset: try lineStart(near: target, snapshot: document.snapshot()))
        }
    }

    /// Start of the line containing `target`; in a line too long to search back through
    /// (a file without line feeds), `target` itself, moved onto a character boundary.
    private func lineStart(near target: Int, snapshot: TextSnapshot) throws -> Int {
        let found = try TextLayout.anchor(snapshot, before: target)
        return found.startsLine ? found.offset : try characterBoundary(atOrAfter: target, snapshot: snapshot)
    }

    private func characterBoundary(atOrAfter offset: Int, snapshot: TextSnapshot) throws -> Int {
        guard encoding == .utf8 else { return offset }
        var aligned = offset
        for byte in try snapshot.bytes(in: offset..<min(offset + 4, snapshot.count)) {
            if byte & 0xC0 == 0x80 { aligned += 1 } else { break }
        }
        return aligned
    }

    /// Moves the cursor by a fraction of the document's size (0.01 = 1%), measured in
    /// bytes so that it costs the same in any file, and lands on the start of a line
    /// (of a row in hex view). With `extend` the selection grows to the new position.
    public func jump(byFraction fraction: Double, extend: Bool = false) throws {
        sync()
		dropCarets()
        typingRun = nil
        if extend {
            if anchor == nil { anchor = cursor }
        } else {
            anchor = nil
        }
        match = nil
        preferredColumn = nil
        hexLowNibble = false
        let count = document.count
        let forward = fraction > 0
        let step = max(Int(Double(count) * abs(fraction)), 1)
        let target = forward ? cursor + min(step, count - cursor) : max(cursor - step, 0)

        if mode == .hex {
            let b = hexBytesPerRow
            var landed = target / b * b
            if forward, landed <= cursor { landed = min(landed + b, count) }
            cursor = landed
        } else if target >= count {
            cursor = count
        } else {
            let snapshot = document.snapshot()
            var landed = try lineStart(near: target, snapshot: snapshot)
            if forward, landed <= cursor {
                // The step is shorter than this line: go on to the start of the next one,
                // or just move by the step if no line ends within reach.
                let limit = min(target + TextLayout.backScanLimit, count)
				if let found = try snapshot.firstRange(of: [0x0A], in: target..<limit) {
					landed = found.upperBound
				} else {
					landed = try characterBoundary(atOrAfter: target, snapshot: snapshot)
				}
            }
            cursor = landed
        }
        try reveal(center: true)
    }

    // MARK: Editing

    public func insert(text: String) throws {
        sync()
        if mode == .hex, hexPane == .hex {
            for scalar in text.unicodeScalars {
                guard let digit = Editor.hexValue(scalar) else {
                    notice = CodedText(.editOnlyHexDigits)
                    return
                }
                try typeHexDigit(digit)
            }
            return
        }
		if !otherCarets.isEmpty { return try insertAtCarets(text: text) }
		if try typeBracket(text) { return }
        try insertBytes(encoding.encode(text), characters: text.unicodeScalars.count, typed: true)
    }

    /// Inserts raw bytes (paste).
    public func insert(bytes: [UInt8]) throws {
        sync()
		if !otherCarets.isEmpty { return try pasteAtCarets(bytes) }
        try insertBytes(bytes, characters: bytes.count, typed: false)
    }

    func insertBytes(_ bytes: [UInt8], characters: Int, typed: Bool) throws {
        guard !bytes.isEmpty else { return }
        let count = document.count
        var range = cursor..<cursor
        let selected = selection
        if let selected {
            if mode == .hex, overwrite, selected.count != bytes.count {
                notice = CodedText(.editOverwriteKeepsLength)
                return
            }
            range = selected
        } else if overwrite, mode == .hex {
            range = cursor..<min(cursor + bytes.count, count)
        } else if overwrite, bytes != [0x0A] {
            range = try overwritten(from: cursor, characters: characters)
        }
        var coalesce = false
        if typed, selected == nil, let run = typingRun, run.kind == .insert, run.at == cursor,
            run.version == document.version, bytes[0] != 0x0A
        {
            coalesce = true
        }
        document.replace(range, with: bytes, coalesce: coalesce)
        didEdit(at: range.lowerBound, removed: range.count, inserted: bytes.count)
        cursor = range.lowerBound + bytes.count
        anchor = nil
        typingRun = typed ? (.insert, cursor, document.version) : nil
        try reveal()
    }

	/// What as many characters take the place of, up to the end of the line.
	func overwritten(from start: Int, characters: Int) throws -> Range<Int> {
		var end = start
		for _ in 0..<characters {
			guard end < document.count else { break }
			let next = try document.bytes(in: end..<end + 1)[0]
			if next == 0x0A || next == 0x0D { break }
			end = try nextBoundary(end)
		}
		return start..<end
	}

    private static func hexValue(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar.value {
        case 0x30...0x39: return UInt8(scalar.value - 0x30)
        case 0x41...0x46: return UInt8(scalar.value - 0x41 + 10)
        case 0x61...0x66: return UInt8(scalar.value - 0x61 + 10)
        default: return nil
        }
    }

    private func typeHexDigit(_ digit: UInt8) throws {
        if let selected = selection {
            cursor = selected.lowerBound
            anchor = nil
            hexLowNibble = false
        }
        if !hexLowNibble {
            if overwrite, cursor < document.count {
                let old = try document.bytes(in: cursor..<cursor + 1)[0]
                hexPendingByte = digit << 4 | old & 0x0F
                document.replace(cursor..<cursor + 1, with: [hexPendingByte])
            } else {
                hexPendingByte = digit << 4
                document.replace(cursor..<cursor, with: [hexPendingByte])
            }
            didEdit(at: cursor)
            hexLowNibble = true
        } else {
            let old = try document.bytes(in: cursor..<cursor + 1)[0]
            document.replace(cursor..<cursor + 1, with: [old & 0xF0 | digit], coalesce: true)
            didEdit(at: cursor)
            cursor += 1
        }
        typingRun = nil
        try reveal()
    }

    func delete(_ range: Range<Int>, kind: TypingKind?) throws {
        var coalesce = false
        if let kind, let run = typingRun, run.kind == kind, run.at == cursor, run.version == document.version {
            coalesce = true
        }
        document.replace(range, with: [], coalesce: coalesce)
        didEdit(at: range.lowerBound, removed: range.count, inserted: 0)
        cursor = range.lowerBound
        anchor = nil
        typingRun = kind.map { ($0, cursor, document.version) }
        try reveal()
    }

    private func refuseLengthChange() -> Bool {
        if mode == .hex, overwrite {
            notice = CodedText(.editOverwriteKeepsLength)
            return true
        }
        return false
    }

    public func deleteBackward() throws {
        sync()
		if !otherCarets.isEmpty { return try deleteAtCarets(forward: false) }
        if let selected = selection {
            if refuseLengthChange() { return }
            try delete(selected, kind: nil)
        } else if mode == .hex, overwrite {
            try move(.left)
        } else if cursor > 0 {
			if mode == .text, try deleteBrackets() { return }
            let previous = mode == .text ? try previousBoundary(cursor) : cursor - 1
            try delete(previous..<cursor, kind: .backspace)
        }
    }

    public func deleteForward() throws {
        sync()
		if !otherCarets.isEmpty { return try deleteAtCarets(forward: true) }
        if let selected = selection {
            if refuseLengthChange() { return }
            try delete(selected, kind: nil)
        } else if refuseLengthChange() {
            return
        } else if cursor < document.count {
            let next = mode == .text ? try nextBoundary(cursor) : cursor + 1
            try delete(cursor..<next, kind: .delete)
        }
    }

	/// Deletes what is selected. False, and nothing happens, if nothing is.
	@discardableResult
	public func deleteSelection() throws -> Bool {
		sync()
		if !otherCarets.isEmpty { return try deleteSelectionsOfCarets() }
		guard let selected = selection, !refuseLengthChange() else { return false }
		try delete(selected, kind: nil)
		return true
	}

    @discardableResult
    public func undo() throws -> Bool {
        sync()
        typingRun = nil
        let before = document.count
		let step = caretSteps[document.undoDepth]
        guard let result = document.undo() else { return false }
		isReverting = true
		defer { isReverting = false }
        // As one replacement: the range that changed, and what it took the place of.
        let changed = result.changed
        didEdit(
            at: changed.lowerBound, removed: changed.count - (document.count - before), inserted: changed.count)
        cursor = min(result.affected.upperBound, document.count)
        anchor = nil
		putBack(step?.before)
        try reveal(center: true)
        return true
    }

    @discardableResult
    public func redo() throws -> Bool {
        sync()
        typingRun = nil
        let before = document.count
        guard let result = document.redo() else { return false }
		let step = caretSteps[document.undoDepth]
		isReverting = true
		defer { isReverting = false }
        // As one replacement: the range that changed, and what it took the place of.
        let changed = result.changed
        didEdit(
            at: changed.lowerBound, removed: changed.count - (document.count - before), inserted: changed.count)
        cursor = min(result.affected.upperBound, document.count)
        anchor = nil
		putBack(step?.after)
        try reveal(center: true)
        return true
    }

    // MARK: Clipboard

    /// Copies the selection into `clipboard` and returns it.
    @discardableResult
    public func copy() throws -> [UInt8]? {
        sync()
		if !otherCarets.isEmpty {
			guard let bytes = try bytesOfCarets() else { return nil }
			clipboard = bytes
			return bytes
		}
        guard let selected = selection else { return nil }
        guard selected.count <= Editor.clipboardLimit else {
            notice = CodedText(.editTooLargeToCopy, ["bytes": .number(selected.count)])
            return nil
        }
        clipboard = try document.bytes(in: selected)
        return clipboard
    }

    public func cut() throws {
        guard try copy() != nil else { return }
		if !otherCarets.isEmpty { return _ = try deleteSelectionsOfCarets() }
        try deleteBackward()
    }

    public func paste() throws {
        try insert(bytes: clipboard)
    }

    // MARK: Search and replace

	/// `input` with every letter in upper and lower case, for a search that does not
	/// tell them apart. Nil if that makes no difference: no letters in it, or hex
	/// digits in the hex column. A letter whose two cases differ in length in this
	/// encoding (rare: none in European languages except Turkish) matches as typed only.
	public func foldedPattern(from input: String) -> FoldedPattern? {
		guard hexDigits(in: input) == nil else { return nil }
		var differs = false
		let characters = input.unicodeScalars.map { scalar -> (first: [UInt8], second: [UInt8]) in
			let typed = encoding.encode(String(scalar))
			for other in [scalar.properties.lowercaseMapping, scalar.properties.uppercaseMapping]
			where other != String(scalar) && other.unicodeScalars.count == 1 {
				let bytes = encoding.encode(other)
				if bytes.count == typed.count, encoding.string(from: bytes) == other {
					differs = true
					return (typed, bytes)
				}
			}
			return (typed, typed)
		}
		return differs ? FoldedPattern(characters: characters) : nil
	}

    /// Bytes to search for: hex digits in the hex column of the hex view, otherwise the text in the current encoding.
    public func pattern(from input: String) -> [UInt8]? {
		if let bytes = hexDigits(in: input) { return bytes }
        let bytes = encoding.encode(input)
        return bytes.isEmpty ? nil : bytes
    }

	/// The bytes that `input` spells in hex, if this is the hex column and it does.
	private func hexDigits(in input: String) -> [UInt8]? {
		guard mode == .hex, hexPane == .hex else { return nil }
		let digits = input.unicodeScalars.filter { $0 != " " }.map(Editor.hexValue)
		guard !digits.isEmpty, digits.count % 2 == 0, !digits.contains(where: { $0 == nil }) else { return nil }
		return stride(from: 0, to: digits.count, by: 2).map { digits[$0]! << 4 | digits[$0 + 1]! }
	}

	/// How what is typed into a search is read.
	public enum SearchSyntax: Sendable, CaseIterable {
		case plain
		case regularExpression
	}

	/// What to search for when `text` is typed (in the hex column of the hex view: hex
	/// digits, or an expression for single bytes). Nil if there is nothing to search for; throws if the syntax does not
	/// allow it, with an error to show to the user.
	public func searchPattern(
		for text: String, syntax: SearchSyntax = .plain, ignoresCase: Bool = false
	) throws -> SearchPattern? {
		switch syntax {
		case .plain:
			if ignoresCase, let folded = foldedPattern(from: text) { return .folded(folded) }
			return pattern(from: text).map { .exact($0) }
		case .regularExpression:
			return text.isEmpty ? nil : .regex(try RegexPattern(text, ignoresCase: ignoresCase, encoding: regexEncoding))
		}
	}

	private var regexEncoding: RegexEncoding {
		// In the hex column every byte is a character of its own: \xFF is the byte FF.
		if mode == .hex, hexPane == .hex { return .singleByte((0...255).map { Unicode.Scalar(UInt8($0)) }) }
		guard encoding.isSingleByte else { return .utf8 }
		return .singleByte((0...255).map { encoding.decode([$0], at: 0).scalar })
	}

	/// What takes the place of matches.
	public enum Replacement: Sendable {
		case bytes([UInt8])
		/// Different for each match: with what its groups matched.
		case template(RegexTemplate, RegexPattern)
	}

	/// What `text` stands for when it is to replace matches of `pattern`: as typed, or
	/// for a regular expression with $1 and the like in it (see `RegexTemplate`).
	public func replacement(for text: String, of pattern: SearchPattern) throws -> Replacement {
		guard case .regex(let regex) = pattern else { return .bytes(text.isEmpty ? [] : self.pattern(from: text) ?? []) }
		let template = try RegexTemplate(text, for: regex)
		return template.constant.map { .bytes($0) } ?? .template(template, regex)
	}

    /// A search that can run on any thread. Wraps around the ends of the document.
    public struct SearchJob: Sendable {
        let snapshot: TextSnapshot
        public let pattern: SearchPattern
        let origin: Int
		/// An empty match here is the one that is shown already.
		let skipped: Int?
        let backward: Bool
        let wraps: Bool
		/// The document's `snapshotVersion` when the search began.
        public let version: Int

        public func run(isCancelled: () -> Bool = { false }) throws -> Range<Int>? {
			let end = snapshot.count + 1
			if backward {
				if let found = try snapshot.lastMatch(of: pattern, startingIn: 0..<origin, isCancelled: isCancelled) { return found }
				if isCancelled() || !wraps { return nil }
				return try snapshot.lastMatch(of: pattern, startingIn: origin..<end, isCancelled: isCancelled)
			}
			if let found = try snapshot.firstMatch(
				of: pattern, startingIn: origin..<end, skippingEmptyAt: skipped, isCancelled: isCancelled) { return found }
			if isCancelled() || !wraps { return nil }
			return try snapshot.firstMatch(
				of: pattern, startingIn: 0..<(skipped == nil ? origin : origin + 1), isCancelled: isCancelled)
        }
    }

    /// Search from the cursor. With `wraps` it continues from the other end of the document.
	public func searchJob(
		pattern: SearchPattern, backward: Bool = false, wraps: Bool = true
	) -> SearchJob {
        sync()
        var origin = selection?.lowerBound ?? cursor
		var skipped: Int?
		if !backward, isMatchSelected, let match {
			// After this one: the next may begin inside it, except for a regular
			// expression, where the rest of the same match would be found.
			if case .regex = pattern {
				origin = match.upperBound
				skipped = origin
			} else {
				origin = match.lowerBound + 1
			}
		} else if selection == nil, let replacedEnd,
			replacedEnd == (cursor, document.contentVersion) {
			// Right after a replacement the place that it was made at does not match again.
			skipped = cursor
		}
        return SearchJob(
			snapshot: document.snapshot(), pattern: pattern, origin: origin, skipped: skipped, backward: backward, wraps: wraps,
			version: document.snapshotVersion)
    }

	/// The search hit is what is selected (or, if it is empty, where the cursor is).
	public var isMatchSelected: Bool {
		guard let match else { return false }
		return match.isEmpty ? selection == nil && cursor == match.lowerBound : selection == match
	}

    /// Selects and highlights a search hit. False if the document changed since the search started.
    @discardableResult
    public func show(match found: Range<Int>, version: Int) throws -> Bool {
        sync()
		guard version == document.snapshotVersion, found.upperBound <= document.count else { return false }
		dropCarets()
        typingRun = nil
        anchor = found.isEmpty ? nil : found.lowerBound
        cursor = found.upperBound
        match = found
        hexLowNibble = false
        preferredColumn = nil
        try reveal(center: true)
        return true
    }

    /// Convenience for small documents and tests: searches on the calling thread.
    @discardableResult
    public func find(_ pattern: [UInt8], backward: Bool = false) throws -> Bool {
        let job = searchJob(pattern: .exact(pattern), backward: backward)
        guard let found = try job.run() else { return false }
        return try show(match: found, version: job.version)
    }

    /// Collects every (non-overlapping) occurrence; for "replace all".
    public struct FindAllJob: Sendable {
        let snapshot: TextSnapshot
        public let pattern: SearchPattern
        public let version: Int

        public func run(limit: Int = 20_000_000, isCancelled: () -> Bool = { false }) throws -> [Range<Int>] {
			return try snapshot.ranges(of: pattern, limit: limit, isCancelled: isCancelled)
        }

		/// The occurrences with what is to take their places. Nil if cancelled.
		public func run(replacingWith replacement: Replacement, isCancelled: () -> Bool = { false }) throws -> Replacements? {
			let ranges = try run(isCancelled: isCancelled)
			switch replacement {
			case .bytes(let bytes): return isCancelled() ? nil : Replacements(ranges: ranges, bytes: bytes, ends: nil)
			case .template(let template, let regex):
				guard let made = try snapshot.replacements(for: ranges, with: template, of: regex, isCancelled: isCancelled)
				else { return nil }
				return Replacements(ranges: ranges, bytes: made.bytes, ends: made.ends)
			}
		}
    }

	public struct Replacements: Sendable {
		public let ranges: [Range<Int>]
		let bytes: [UInt8]
		/// Where the bytes of each range end; nil if all of them are for every range.
		let ends: [Int]?
	}

	public func findAllJob(pattern: SearchPattern) -> FindAllJob {
		FindAllJob(snapshot: document.snapshot(), pattern: pattern, version: document.snapshotVersion)
    }

    /// Replaces the current selection (normally the search hit) and leaves the cursor after it.
    public func replaceSelection(with bytes: [UInt8]) throws {
        sync()
        guard let selected = selection ?? (isMatchSelected ? match : nil) else { return }
        if mode == .hex, overwrite, selected.count != bytes.count {
            notice = CodedText(.editOverwriteKeepsLength)
            return
        }
        document.replace(selected, with: bytes)
        didEdit(at: selected.lowerBound, removed: selected.count, inserted: bytes.count)
        cursor = selected.lowerBound + bytes.count
        anchor = nil
        typingRun = nil
		replacedEnd = (cursor, document.contentVersion)
        try reveal()
    }

	/// The same for a search hit, with what `replacement` is for it.
	public func replaceMatch(with replacement: Replacement) throws {
		sync()
		guard isMatchSelected, let match else { return }
		switch replacement {
		case .bytes(let bytes): try replaceSelection(with: bytes)
		case .template(let template, let regex):
			guard let made = try document.snapshot().replacements(for: [match], with: template, of: regex) else { return }
			try replaceSelection(with: made.bytes)
		}
	}

	/// For `shiftLines`: one replacement, and where the cursor and the anchor are then.
	func replaceLines(_ range: Range<Int>, with bytes: [UInt8], anchor: Int?, cursor: Int) {
		sync()
		document.replace(range, with: bytes)
		didEdit(at: range.lowerBound, removed: range.count, inserted: bytes.count)
		setSelection(anchor: anchor, cursor: cursor)
	}

	/// Moves the cursor in the middle of typing: what comes next is still part of the same undo step.
	func stepOver(_ count: Int) {
		let isTyping = typingRun.map { $0.kind == .insert && $0.at == cursor && $0.version == document.version } ?? false
		cursor += count
		preferredColumn = nil
		if isTyping { typingRun?.at = cursor }
	}

	/// The next thing typed starts an undo step of its own.
	public func endTypingRun() { typingRun = nil }

	/// Makes `new` the whole content, as one undo step. Only the part that differs is
	/// replaced; the cursor, the selection and the view stay with the text they are at.
	/// False if `new` is what the document holds already.
	@discardableResult
	public func replaceContent(with new: [UInt8]) throws -> Bool {
		sync()
		typingRun = nil
		let count = document.count
		let snapshot = document.snapshot()
		let step = 1 << 16
		let shorter = min(count, new.count)

		// What is the same at the start, then at the end.
		var prefix = 0
		while prefix < shorter {
			let n = min(step, shorter - prefix)
			let old = try snapshot.bytes(in: prefix..<prefix + n)
			let same = old.withUnsafeBufferPointer { a in
				new.withUnsafeBufferPointer { b in
					var i = 0
					while i < n, a[i] == b[prefix + i] { i += 1 }
					return i
				}
			}
			prefix += same
			if same < n { break }
		}
		if prefix == count, prefix == new.count { return false }
		var suffix = 0
		while suffix < shorter - prefix {
			let n = min(step, shorter - prefix - suffix)
			let old = try snapshot.bytes(in: count - suffix - n..<count - suffix)
			let base = new.count - suffix - n
			let same = old.withUnsafeBufferPointer { a in
				new.withUnsafeBufferPointer { b in
					var i = 0
					while i < n, a[n - 1 - i] == b[base + n - 1 - i] { i += 1 }
					return i
				}
			}
			suffix += same
			if same < n { break }
		}
		if encoding == .utf8 {
			// Whole characters: the cursor may end up at either edge.
			func continues(_ offset: Int) throws -> Bool {
				if offset < new.count, new[offset] & 0xC0 == 0x80 { return true }
				guard offset < count else { return false }
				return try snapshot.bytes(in: offset..<offset + 1)[0] & 0xC0 == 0x80
			}
			var steps = 0
			while prefix > 0, steps < 4, try continues(prefix) {
				prefix -= 1
				steps += 1
			}
			steps = 0
			while suffix > 0, steps < 4, new[new.count - suffix] & 0xC0 == 0x80 {
				suffix -= 1
				steps += 1
			}
		}

		let hunks = differences(
			try snapshot.bytes(in: prefix..<count - suffix), at: prefix, new, in: prefix..<new.count - suffix)
		func moved(_ offset: Int) -> Int {
			var growth = 0
			for hunk in hunks {
				let old = hunk.old
				if offset < old.lowerBound { break }
				if offset == old.lowerBound {
					// Whole lines that come in before this one push it down; what else comes in here goes behind.
					let pushes = old.isEmpty && offset > 0 && offset < count
						&& new[hunk.new.lowerBound - 1] == 0x0A && new[hunk.new.upperBound - 1] == 0x0A
					if !pushes { break }
				} else if offset < old.upperBound {
					return old.lowerBound + growth
				}
				growth += hunk.new.count - old.count
			}
			return offset + growth
		}
		let newCursor = moved(cursor)
		let newTop = moved(topOffset)
		// A selection that the change cuts into is given up.
		var newAnchor = anchor.map(moved)
		if let selected = selection,
			hunks.contains(where: { selected.overlaps($0.old) || ($0.old.isEmpty && selected.contains($0.old.lowerBound)) })
		{
			newAnchor = nil
		}

		let first = hunks[0], last = hunks[hunks.count - 1]
		if hunks.count == 1 {
			document.replace(first.old, with: Array(new[first.new]))
		} else {
			var bytes: [UInt8] = [], ends: [Int] = []
			for hunk in hunks {
				bytes.append(contentsOf: new[hunk.new])
				ends.append(bytes.count)
			}
			document.replace(ranges: hunks.map { $0.old }, with: bytes, ends: ends)
		}
		didEdit(
			at: first.old.lowerBound, removed: last.old.upperBound - first.old.lowerBound,
			inserted: last.new.upperBound - first.new.lowerBound)
		cursor = newCursor
		anchor = newAnchor
		let shift = topShift
		if mode == .hex {
			topOffset = min(newTop, document.count) / hexBytesPerRow * hexBytesPerRow
		} else {
			topOffset = row(at: try rowIndex(for: min(newTop, document.count))).start
		}
		topShift = shift
		return true
	}

	/// The places where `old`, which starts at `offset` of the document, differs from the part `range` of `new`: each
	/// as small as it can be, in order, as places in the document and in `new`. At least one.
	private func differences(_ old: [UInt8], at offset: Int, _ new: [UInt8], in range: Range<Int>) -> [LineDiff.Hunk] {
		var hunks = old.isEmpty || range.isEmpty ? [] : LineDiff.hunks(from: old, to: Array(new[range]))
		// Very many places cost more than what lies between them.
		if hunks.isEmpty || hunks.count > 1000 { hunks = [LineDiff.Hunk(old: 0..<old.count, new: 0..<range.count)] }
		var end = range.lowerBound
		for i in 0..<hunks.count {
			var a = hunks[i].old, b = hunks[i].new
			b = b.lowerBound + range.lowerBound..<b.upperBound + range.lowerBound
			// What is the same at either side, in whole characters.
			var same = 0
			while same < min(a.count, b.count), old[a.lowerBound + same] == new[b.lowerBound + same] { same += 1 }
			var steps = 0
			func continues(_ byte: UInt8) -> Bool { byte & 0xC0 == 0x80 }
			while same > 0, steps < 4,
				(same < a.count && continues(old[a.lowerBound + same])) || (same < b.count && continues(new[b.lowerBound + same]))
			{
				same -= 1
				steps += 1
			}
			a = a.lowerBound + same..<a.upperBound
			b = b.lowerBound + same..<b.upperBound
			same = 0
			while same < min(a.count, b.count), old[a.upperBound - 1 - same] == new[b.upperBound - 1 - same] { same += 1 }
			steps = 0
			while same > 0, steps < 4, continues(new[b.upperBound - same]) {
				same -= 1
				steps += 1
			}
			a = a.lowerBound..<a.upperBound - same
			b = b.lowerBound..<b.upperBound - same
			// Only in, or only out: the same change often fits a little before too, and there it is one of whole lines.
			if a.isEmpty != b.isEmpty {
				let count = max(a.count, b.count), most = min(count, b.lowerBound - end)
				var back = 0
				while back < most, b.lowerBound - back > 0, new[b.lowerBound - back - 1] != 0x0A,
					new[b.lowerBound - back - 1] == (a.isEmpty ? new[b.upperBound - back - 1] : old[a.upperBound - back - 1])
				{ back += 1 }
				if b.lowerBound - back == 0 || new[b.lowerBound - back - 1] == 0x0A {
					a = a.lowerBound - back..<a.upperBound - back
					b = b.lowerBound - back..<b.upperBound - back
				}
			}
			end = b.upperBound
			hunks[i] = LineDiff.Hunk(old: a.lowerBound + offset..<a.upperBound + offset, new: b)
		}
		return hunks
	}

	/// Makes changes that somebody else made (see `TextBuffer.apply`). The cursor, the
	/// selection, the search hit and the view stay with the text they are at; what is typed
	/// next is an undo step of its own. Returns the changes as they were made to this text.
	@discardableResult
	public func apply(_ changes: [TextChange]) throws -> [TextChange] {
		sync()
		let here = try document.apply(changes)
		guard let last = here.first, let first = here.last else { return here }
		let delta = Delta(here)
		func moved(_ range: Range<Int>) -> Range<Int> {
			let start = delta.position(of: range.lowerBound)
			return start..<max(start, delta.position(of: range.upperBound, staysBefore: !range.isEmpty))
		}
		let selected = selection.map(moved)
		let cursorIsAtEnd = selection?.upperBound == cursor
		// A hit that somebody wrote into is none any more.
		let hit = match.flatMap { old in
			here.contains { $0.offset < old.upperBound && $0.offset + $0.removed > old.lowerBound } ? nil : moved(old)
		}
		let hexDigitIsAwaited = hexLowNibble
		let column = preferredColumn
		let newTop = delta.position(of: topOffset)
		var others: [Caret] = []
		for other in otherCarets {
			let range = moved(other.range)
			let isAtEnd = other.cursor == other.range.upperBound
			others.append(Caret(cursor: isAtEnd ? range.upperBound : range.lowerBound, anchor: isAtEnd ? range.lowerBound : range.upperBound))
		}

		let removed = last.offset + last.removed - first.offset
		didEdit(at: first.offset, removed: removed, inserted: removed + delta.growth)
		typingRun = nil
		if let selected {
			cursor = cursorIsAtEnd ? selected.upperBound : selected.lowerBound
			anchor = cursorIsAtEnd ? selected.lowerBound : selected.upperBound
		} else {
			cursor = delta.position(of: cursor)
			if anchor != nil { anchor = cursor }
		}
		otherCarets = others
		caretSteps = [:]
		selectedUnit = selectedUnit.map(moved)
		match = hit
		preferredColumn = column
		if hexDigitIsAwaited, cursor < document.count, try document.bytes(in: cursor..<cursor + 1) == [hexPendingByte] {
			hexLowNibble = true
		}
		let shift = topShift
		if mode == .hex {
			topOffset = min(newTop, document.count) / hexBytesPerRow * hexBytesPerRow
		} else {
			topOffset = row(at: try rowIndex(for: min(newTop, document.count))).start
		}
		topShift = shift
		return here
	}

    /// Replaces all matches in one undo step. False if the document changed since they were found.
    @discardableResult
    public func replaceAll(_ found: Replacements, version: Int) throws -> Bool {
        sync()
		guard version == document.snapshotVersion, let first = found.ranges.first else { return false }
		if let ends = found.ends {
			document.replace(ranges: found.ranges, with: found.bytes, ends: ends)
		} else {
			document.replace(ranges: found.ranges, with: found.bytes)
		}
        didEdit(at: first.lowerBound)
        cursor = first.lowerBound + (found.ends?.first ?? found.bytes.count)
        anchor = nil
        typingRun = nil
        try reveal(center: true)
        return true
    }

    // MARK: Status

    public struct Status: Sendable {
        public var offset: Int
        public var count: Int
        /// 1-based line of the cursor; nil while the line index has not reached it.
        public var line: Int?
        /// 1-based position of the cursor within its line, counted in characters;
        /// nil when the line is unknown.
        public var column: Int?
        /// Number of characters in the line; nil until it has been measured.
        public var columnCount: Int?
        /// `column` is an estimate: the line is too long to have been measured up to
        /// the cursor yet (a background job is doing that).
        public var columnIsEstimate = false
        /// Total number of lines; nil until the index is complete.
        public var lineCount: Int?
        /// How much of the document the line index covers, 0...1.
        public var indexedFraction: Double
        public var selectionLength: Int
		/// How many cursors there are.
		public var caretCount = 1
    }

    public func status() throws -> Status {
        sync()
        let summary = try document.lineSummary()
        knownLineCount = summary.lineCount
        var status = Status(
            offset: cursor, count: document.count, line: nil, column: nil,
            lineCount: summary.isComplete ? summary.lineCount : nil,
            indexedFraction: document.count == 0 ? 1 : Double(summary.coveredBytes) / Double(document.count),
            selectionLength: otherCarets.reduce(selection?.count ?? 0) { $0 + ($1.selection?.count ?? 0) })
		status.caretCount = caretCount
        if summary.isComplete {
            status.indexedFraction = 1
        } else {
            // Progress of the background pass over the file itself; the summary only
            // counts whole pieces, which for an unedited file is all or nothing.
            let indexer = document.lineIndexer
            if indexer.totalBytes > 0, !indexer.isComplete {
                status.indexedFraction = Double(indexer.indexedBytes) / Double(indexer.totalBytes)
            }
        }
        statusLineStart = nil
        if let span = try cursorLine() {
            status.line = span.line + 1
            do {
                if let end = span.end, end - span.start <= longLineLimit {
                    // An ordinary line: counted as it is.
                    let snapshot = document.snapshot()
                    let from = TextLayout.Position(byte: span.start, column: 0)
                    let at = try TextLayout.advance(
                        snapshot, params, from: from, toByte: min(cursor, end), contentEnd: end)
                    status.column = at.character + 1
                    status.columnCount = try TextLayout.advance(
                        snapshot, params, from: at, toByte: end, contentEnd: end
                    ).character
                } else {
                    // A long line: positions in it are kept, and measured in the background
                    // where they are too far to walk to now.
                    statusLineStart = span.start
                    if wrap != .none, maps.count > 4 { maps = maps.filter { $0.key == span.start } }
                    let end = span.end ?? document.count
                    let at = try locate(
                        start: span.start, end: end, endIsKnown: span.end != nil, .byte(min(cursor, end)))
                    status.column = at.character + 1
                    if let anchor = maps[span.start]?.anchor, anchor.byte <= cursor { status.columnIsEstimate = true }
                    if let known = span.end, var map = maps[span.start] {
                        if let total = map.total {
                            status.columnCount = total
                        } else if map.anchor == nil,
                            known - map.exact[map.exact.count - 1].byte <= min(countReach, columnReach)
                        {
                            let total = try locate(start: span.start, end: known, .byte(known)).character
                            status.columnCount = total
                            // Remembered; and the next lookup continues from the cursor, not from the end.
                            maps[span.start]?.total = total
                            maps[span.start]?.hint = map.hint
                        } else {
                            map.measureToEnd = true
                            maps[span.start] = map
                        }
                    }
                }
            }
        }
        return status
    }

    // MARK: Rendering

	/// The view as it is now. `extraRows`: so many more below it, for a view with room for a
	/// part of a row, or whose first row is partly above it (`topShift`).
    public func render(extraRows: Int = 0) throws -> Frame {
        sync()
		let rows = height + max(extraRows, 0)
		drawnRows = rows
        var frame = Frame(
            columns: width, rows: rows, cells: Array(repeating: .blank, count: width * rows), cursor: nil)
        switch mode {
        case .text:
            // Looking up columns can replace an estimate in a very long line by the exact
            // value, which moves the view sideways; then draw again from the new place.
            for attempt in 0..<4 {
                let before = horizontalScroll
                try renderText(&frame)
                if horizontalScroll == before || attempt == 3 { break }
                if covers(cursor), covers(topOffset) {
                    let index = find(cursor)
                    let top = find(topOffset)
                    if index >= top, index < top + height { try revealColumn(of: cache[index]) }
                }
                frame.cells = Array(repeating: .blank, count: width * rows)
                frame.cursor = nil
            }
        case .hex:
			try renderHex(&frame)
			if marksCursorLine, let row = frame.cursor?.row { frame.cursorLine = row..<row + 1 }
        }
		frame.topShift = topShift
		if composed != nil, let row = frame.cursor?.row { frame.foldMarks.removeAll { $0.row == row } }
		if let composed { frame.show(composed, from: mode == .hex ? 0 : gutterWidth, shifts: mode == .text) }
        return frame
    }

    private func put(_ cell: Cell, _ column: Int, _ row: Int, _ frame: inout Frame) {
        guard column >= 0, column < frame.columns, row >= 0, row < frame.rows else { return }
        frame[column, row] = cell
    }

    private func renderText(_ frame: inout Frame) throws {
        let gutter = gutterWidth
        let visible = textWidth
        if wrap != .none, wrapColumn == nil { horizontalScroll = 0 }
        let scroll = horizontalScroll
        // Only what is shown; rows beyond the screen are prepared by the background prefetch.
        var top = try clampedTop(try rowIndex(for: topOffset))
        topOffset = cache[top].start
		if topShift > 0 {
			try limitShift(at: top)
			top = find(topOffset)  // rows may have been added in front
		}
		while top + frame.rows > cache.count, let last = cache.last, !last.isLast {
			try extendForward(top + frame.rows - cache.count)
		}
        let shown = cache[top..<min(top + frame.rows, cache.count)]
        visibleEnd = cache[min(top + height, cache.count) - 1].end
		drawnEnd = cache[min(top + frame.rows, cache.count) - 1].end
        let selected = selection
		// Of the others only what is in view.
		let inView = otherCarets.filter { $0.range.upperBound >= cache[top].start && $0.range.lowerBound <= drawnEnd }
		let otherSelections = inView.compactMap { $0.selection }
		frame.otherCursors = []
		frame.words = []
		frame.foldMarks = []
		frame.cursorLine = marksCursorLine ? cursorRows(from: top, rows: frame.rows) : nil
		let word = presentWord()
		var wordPlaces: [Range<Int>] = []
		if let word { wordPlaces = try self.wordPlaces(word, from: top, rows: shown.count, snapshot: document.snapshot()) }
		var nextPlace = 0
		var hasOtherPlace = false
        var lineNumber: Int?
        var lineLookedUp = false
        // Syntax colours: for ordinary rows, of everything on screen at once; a long
        // line is looked up by itself, for the columns of it that are shown.
        let snapshot = document.snapshot()
        var screenColours: Colouring.Run?
        if let language {
            colours.beginFrame()
            if !shown.contains(where: { $0.isLong || $0.isFolded }) {
                screenColours = try colours.run(covering: cache[top].start..<drawnEnd, snapshot, language, blocks)
            }
        }

		// (Of blocks between brackets, all in view at once.)
		var foldStarts: [Int]?
		if foldingStyle == .triangle, blockRules != nil {
			foldStarts = []
			for block in try blocks(from: top, rows: frame.rows) where !block.beginsAbove { foldStarts?.append(block.start) }
		}
        for r in 0..<frame.rows {
            let index = top + r
            guard index < cache.count else {
                if showEndMarks { put(Cell("~", [.gutter, .dim]), 0, r, &frame) }
                continue
            }
            let row = cache[index]
            for c in 0..<gutter { put(Cell(" ", .gutter), c, r, &frame) }
			if foldingStyle == .triangle, row.startsLine, structure != .none {
				var last = index
				while last + 1 < cache.count, !cache[last + 1].startsLine { last += 1 }
				if cache[last].isFolded {
					put(Cell("\u{25B8}", .gutter), gutter - 2, r, &frame)
				} else {
					let canFold: Bool
					if let foldStarts { canFold = foldStarts.contains(row.start) } else { canFold = try isFoldable(at: row.start, in: snapshot) }
					if canFold { put(Cell("\u{25BE}", [.gutter, .dim]), gutter - 2, r, &frame) }
				}
			}
            if row.startsLine, showLineNumbers {
                if !lineLookedUp {
                    lineNumber = try document.line(at: row.start)
                    lineLookedUp = true
                } else if let n = lineNumber {
                    lineNumber = n + 1
                }
                if let n = lineNumber {
                    var c = gutter - 2 - foldingColumns
                    for digit in String(n + 1).unicodeScalars.reversed() {
                        guard c >= 0 else { break }
                        put(Cell(digit, .gutter), c, r, &frame)
                        c -= 1
                    }
                }
            }
            // A long line only has the cells of the visible columns (plus one, to see
            // whether a double-width character is cut by the right edge).
            var cells = row.cells
            var first = scroll
            var window: TextLayout.Window?
            if row.isLong {
                let contentEnd = row.start + Int(row.contentLength)
                let from = try locate(row, .column(scroll))
                let laidOut = try TextLayout.window(
                    snapshot, params, from: from, contentEnd: contentEnd, columns: scroll..<scroll + visible + 1)
                cells = laidOut.cells
                first = 0
                window = laidOut
                // Shorter than the left edge: nothing of it, not even its line end, is in view.
                if from.byte >= contentEnd, from.column < scroll { window?.reachedEnd = false }
            }
			let rowSelections = otherSelections.isEmpty ? [] : otherSelections.filter { $0.lowerBound < row.end && $0.upperBound > row.start }
            var tokens: TokenCursor?
            if let language {
                if let window {
                    if let first = window.offsets.first, let last = window.offsets.last,
                        let run = try colours.run(covering: first..<last + 4, snapshot, language, blocks)
                    {
                        tokens = TokenCursor(run, from: first)
                    }
                } else if let run = try screenColours == nil
					? colours.run(
						covering: row.start..<(row.isFolded ? max(row.start + Int(row.contentLength), row.start + 1) : row.end), snapshot, language, blocks)
					: screenColours
				{
                    tokens = TokenCursor(run, from: row.start)
                }
            }
            for c in 0..<visible {
                let i = c + first
                guard i < cells.count else { break }
                var cell = cells[i]
                // A double-width character cut in half by the edge shows as a blank.
                if cell.isContinuation, c == 0 { cell = .blank }
                if !cell.isContinuation, c == visible - 1, i + 1 < cells.count, cells[i + 1].isContinuation {
                    cell = .blank
                }
                let offset = window.map { $0.offsets[i] } ?? row.start + Int(row.offsets[i])
                if let style = tokens?.style(at: offset) { cell.style.formUnion(style) }
                if let selected, selected.contains(offset) { cell.style.insert(.selected) }
				for other in rowSelections where other.contains(offset) { cell.style.insert(.selected) }
                if let match, match.contains(offset) { cell.style.insert(.match) }
                put(cell, gutter + c, r, &frame)
            }
			let lineEnd = row.start + Int(row.contentLength)
            if row.endsWithNewline, selected?.contains(lineEnd) ?? false || rowSelections.contains(where: { $0.contains(lineEnd) }),
                window?.reachedEnd ?? true
            {
                let c = cells.count - first
                if c >= 0, c < visible { put(Cell(" ", .selected), gutter + c, r, &frame) }
            }
			// The number of the next line is not the next number.
			if row.isFolded { lineLookedUp = false }
			if row.isFolded, window?.reachedEnd ?? true {
				for (index, sign) in Editor.foldMark.enumerated() {
					let c = cells.count - first + 1 + index
					if c >= 0, c < visible {
						put(Cell(sign, .dim), gutter + c, r, &frame)
						frame.foldMarks.append(Frame.Span(row: r, columns: gutter + c..<gutter + c + 1))
					}
				}
			}
			if let word {
				func add(_ columns: Range<Int>) {
					let columns = columns.clamped(to: 0..<visible)
					if !columns.isEmpty { frame.words.append(Frame.Span(row: r, columns: gutter + columns.lowerBound..<gutter + columns.upperBound)) }
				}
				if let window, let from = window.offsets.first, let to = window.offsets.last {
					let near = max(from - word.bytes.count, row.start)..<min(to + 4 + word.bytes.count, row.start + Int(row.contentLength))
					for place in near.isEmpty ? [] : try places(of: word.bytes, in: near, snapshot: snapshot) {
						let start = window.offsets.firstIndex { $0 >= place.lowerBound } ?? window.offsets.count
						if place != word.range { hasOtherPlace = true }
						add(start..<max(window.offsets.firstIndex { $0 >= place.upperBound } ?? window.offsets.count, start))
					}
				} else if !row.isLong {
					let end = row.start + Int(row.contentLength)
					while nextPlace < wordPlaces.count, wordPlaces[nextPlace].upperBound <= row.start { nextPlace += 1 }
					var place = nextPlace
					while place < wordPlaces.count, wordPlaces[place].lowerBound < end {
						if wordPlaces[place] != word.range { hasOtherPlace = true }
						add(row.column(of: wordPlaces[place].lowerBound) - first..<row.column(of: wordPlaces[place].upperBound) - first)
						place += 1
					}
				}
			}
        }

		func cell(of cursor: Int) throws -> (column: Int, row: Int)? {
			guard covers(cursor) else { return nil }
            let index = find(cursor)
			guard index >= top, index < top + frame.rows else { return nil }
			let column = try column(of: cursor, in: cache[index]) - scroll
			return column >= 0 && column <= visible ? (min(gutter + column, width - 1), index - top) : nil
        }
		frame.cursor = try cell(of: cursor)
		for other in inView { if let place = try cell(of: other.cursor) { frame.otherCursors.append(place) } }
		// The word at the cursor is no news without another one.
		if !hasOtherPlace { frame.words = [] }
		try drawPins(from: top, &frame)
		drawnBlocks = foldingStyle == .ribbon ? try blocks(from: top, rows: frame.rows) : []
		frame.blocks = drawnBlocks
		frame.pinnedBlocks = []
		frame.blockColumns = foldingStyle == .ribbon ? gutter - 3..<gutter : 0..<0
		if foldingStyle == .ribbon {
			for (level, start) in drawnPins.enumerated() {
				frame.pinnedBlocks.append(Frame.Block(start: start, rows: level..<drawnPins.count, level: level, endsBelow: true))
			}
		}
    }

	/// The rows of the cursor's line; none while several lines are selected.
	private func cursorRows(from top: Int, rows: Int) -> Range<Int>? {
		guard covers(cursor) else { return nil }
		let end = min(top + rows, cache.count)
		var low = find(cursor), high = low
		while low > top, !cache[low].startsLine { low -= 1 }
		while high + 1 < end, !cache[high + 1].startsLine { high += 1 }
		guard low < end, high >= top else { return nil }
		if let selection, selection.lowerBound < cache[low].start || selection.upperBound > cache[high].end - (cache[high].endsWithNewline ? 1 : 0) {
			return nil
		}
		return max(low, top) - top..<min(high + 1, end) - top
	}

	/// Where the word is in these rows, without the long ones among them.
	private func wordPlaces(_ word: MarkedWord, from top: Int, rows: Int, snapshot: TextSnapshot) throws -> [Range<Int>] {
		var found: [Range<Int>] = []
		var index = top
		while index < top + rows {
			guard !cache[index].isLong else {
				index += 1
				continue
			}
			let start = cache[index].start
			var end = start
			while index < top + rows, !cache[index].isLong {
				let row = cache[index]
				index += 1
				end = row.start + Int(row.contentLength)
				if row.isFolded { break }
			}
			if end > start { found += try places(of: word.bytes, in: start..<end, snapshot: snapshot) }
		}
		return found
	}

	/// The lines that the top of the view is part of.
	private func drawPins(from top: Int, _ frame: inout Frame) throws {
		drawnPins = try pinned(from: top)
		frame.pinned = []
		guard !drawnPins.isEmpty else { return }
		let gutter = gutterWidth, visible = textWidth
		let snapshot = document.snapshot()
		var params = params
		params.wrap = .none
		for start in drawnPins {
			var cells = [Cell](repeating: .blank, count: frame.columns)
			for c in 0..<min(gutter, cells.count) { cells[c] = Cell(" ", .gutter) }
			if showLineNumbers, let n = try document.line(at: start) {
				var c = gutter - 2 - foldingColumns
				for digit in String(n + 1).unicodeScalars.reversed() where c >= 0 {
					cells[c] = Cell(digit, .gutter)
					c -= 1
				}
			}
			// No more of it than fits: each column is a few bytes at most, but for what has no width.
			let near = try snapshot.bytes(in: start..<min(start + visible * 8 + 64, snapshot.count))
			var end = start + (near.firstIndex(of: 0x0A) ?? near.count)
			if end > start, near[end - start - 1] == 0x0D { end -= 1 }
			let line = try TextLayout.window(
				snapshot, params, from: TextLayout.Position(byte: start, column: 0), contentEnd: end, columns: 0..<visible)
			var tokens: TokenCursor?
			if let language, let last = line.offsets.last,
				let run = try colours.run(covering: start..<min(last + 4, snapshot.count), snapshot, language, blocks)
			{
				tokens = TokenCursor(run, from: start)
			}
			for (c, cell) in line.cells.enumerated() where c < visible && gutter + c < cells.count {
				var cell = cell
				if c == visible - 1, c + 1 < line.cells.count, line.cells[c + 1].isContinuation { cell = .blank }
				if let style = tokens?.style(at: line.offsets[c]) { cell.style.formUnion(style) }
				cells[gutter + c] = cell
			}
			frame.pinned += cells
		}
	}

    private static let hexDigits = Array("0123456789ABCDEF".unicodeScalars)

    /// The sign shown for a control character: arrows for line feed, carriage return
    /// and tab, the Unicode control picture for the others.
    static func sign(forControl byte: UInt8) -> Unicode.Scalar {
        switch byte {
        case 0x0A: return "\u{21B5}"  // ↵
        case 0x0D: return "\u{2190}"  // ←
        case 0x09: return "\u{2192}"  // →
        case 0x7F: return "\u{2421}"  // ␡
        default: return Unicode.Scalar(0x2400 + UInt32(byte))!
        }
    }

    private func renderHex(_ frame: inout Frame) throws {
        let b = hexBytesPerRow
        let count = document.count
		let height = frame.rows
        topOffset = min(topOffset / b, lastHexTop) * b
		if topOffset / b >= lastHexTop { topShift = 0 }
        let bytes = try document.bytes(in: min(topOffset, count)..<min(count, topOffset + b * height))
        visibleEnd = min(count, topOffset + b * self.height)
        let selected = selection
        let ascii = asciiStart
        // The bytes the cursor is on (or the selection) are marked in both columns: as
        // usual where the cursor is, underlined in the other one.
        let marked = selected ?? (cursor < count ? cursor..<cursor + 1 : nil)
        let inHex = hexPane == .hex

        // UTF-8: a character of several bytes is shown at its first byte, the cells of
        // its other bytes are filled in, also when its bytes are in two rows. (A wide
        // character whose first byte is the last of a row takes one cell more to the
        // right.) Not shown: what has no width of its own, a combining mark.
        // Per byte, from `lead` bytes before the view to 3 after it: 0 = shown as a
        // single byte, 1 = filler, 2 = right half of a wide character, otherwise the character.
        let lead = min(3, topOffset)
        var whole: [UInt32] = []
        if encoding == .utf8 {
            let around = try document.bytes(
                in: min(topOffset, count) - min(lead, count)..<min(count, topOffset + b * height + 3))
            whole = [UInt32](repeating: 0, count: around.count)
            var i = 0
            while i < around.count {
                guard around[i] >= 0xC2 else {
                    i += 1
                    continue
                }
                let (scalar, length) = encoding.decode(around, at: i)
                if let scalar, length > 1 {
                    let cells = columnWidth(scalar)
                    // Where in its row the first byte is.
                    let place = ((i - lead) % b + b) % b
                    let spills = cells == 2 && place == b - 1
                    if cells >= 1, cells <= length, !spills || ascii + b < width {
                        whole[i] = scalar.value
                        for k in 1..<length { whole[i + k] = k < cells && place + k < b ? 2 : 1 }
                    }
                }
                i += length
            }
        }

        for r in 0..<height {
            let rowStart = topOffset + r * b
            guard rowStart <= count else {
                if showEndMarks { put(Cell("~", [.gutter, .dim]), 0, r, &frame) }
                continue
            }
            var value = rowStart
            for c in stride(from: hexOffsetDigits - 1, through: 0, by: -1) {
                put(Cell(Editor.hexDigits[value & 0xF], .gutter), c, r, &frame)
                value >>= 4
            }
            for c in hexOffsetDigits..<hexGutter { put(Cell(" ", .gutter), c, r, &frame) }
            for i in 0..<b {
                let offset = rowStart + i
                guard offset < count else { break }
                let byte = bytes[offset - topOffset]
                var style: CellStyle = byte == 0 ? .dim : []
                if let match, match.contains(offset) { style.insert(.match) }
                var hexStyle = style
                var textStyle = style
                if let marked, marked.contains(offset) {
                    let here: CellStyle = selected != nil ? .selected : []
                    hexStyle.insert(inHex ? here : .underline)
                    textStyle.insert(inHex ? .underline : here)
                }
                let column = hexColumn(i)
                put(Cell(Editor.hexDigits[Int(byte >> 4)], hexStyle), column, r, &frame)
                put(Cell(Editor.hexDigits[Int(byte & 0xF)], hexStyle), column + 1, r, &frame)

                var shown = Cell(".", textStyle.union(.dim))
                let part = whole.isEmpty ? 0 : whole[offset - topOffset + lead]
                if part == 1 {
                    shown.scalar = "\u{B7}"
                } else if part == 2 {
                    shown = .continuation
                } else if part != 0, let scalar = Unicode.Scalar(part) {
                    shown = Cell(scalar, textStyle)
                    if i == b - 1, columnWidth(scalar) == 2 { put(.continuation, ascii + b, r, &frame) }
                } else if showInvisibles, byte != 0, byte < 0x20 || byte == 0x7F {
                    shown.scalar = Editor.sign(forControl: byte)
                } else if byte >= 0x20, byte < 0x7F {
                    shown = Cell(Unicode.Scalar(byte), textStyle)
                } else if byte >= 0xA0, encoding.isSingleByte,
                    let scalar = encoding.decode([byte], at: 0).scalar, columnWidth(scalar) == 1
                {
                    shown = Cell(scalar, textStyle)
                }
                put(shown, ascii + i, r, &frame)
            }
        }

        let relative = cursor - topOffset
        if relative >= 0, relative < b * height {
            let i = relative % b
            let column = hexPane == .hex ? hexColumn(i) + (hexLowNibble ? 1 : 0) : ascii + i
            frame.cursor = (min(column, width - 1), relative / b)
        }
    }
}
