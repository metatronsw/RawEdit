import Foundation
import Testing
import RawEditCore
@testable import RawEditEditor

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

let fragments = ["a", "b", "word", "é", "ő", " ", " ", " ", "\t", "\n", "\n", "\r\n", "xyz", "-", "0"]

func randomText(_ n: Int, _ rng: inout SplitMix) -> String {
    (0..<n).map { _ in fragments.randomElement(using: &rng)! }.joined()
}

func makeEditor(_ text: String, columns: Int = 40, rows: Int = 10) -> Editor {
    Editor(document: Document(bytes: Array(text.utf8)), columns: columns, rows: rows)
}

func screen(_ editor: Editor) throws -> [String] {
    let frame = try editor.render()
    return (0..<frame.rows).map { row in
        var line = frame.text(row: row)
        while line.last == " " { line.removeLast() }
        return line
    }
}

/// Lays the whole document out from scratch and checks that what the editor
/// shows (through its incremental row cache) is identical.
func checkRender(_ editor: Editor, _ note: String) throws {
    let frame = try editor.render()
    guard editor.mode == .text else { return }
	var params = editor.params
	params.longLineLimit = .max
    let all = try TextLayout.rows(editor.document.snapshot(), params, from: 0, startsLine: true, maxRows: .max)
    // Rows are contiguous and cover the document.
    var position = 0
    for row in all {
        #expect(row.start == position, "\(note)")
        if editor.params.wrap != .none { #expect(row.cells.count <= max(editor.params.width, 2)) }
        position = row.end
    }
    #expect(position == editor.document.count)
    #expect(all.last?.isLast == true)

    guard let top = all.firstIndex(where: { $0.start == editor.topOffset }) else {
        Issue.record("top offset \(editor.topOffset) is not a row start (\(note))")
        return
    }
    let gutter = editor.gutterWidth
    let scroll = editor.horizontalScroll
    for r in 0..<frame.rows {
        var expected = [Unicode.Scalar](repeating: " ", count: editor.textWidth)
        if top + r < all.count {
            let cells = all[top + r].cells
            for c in 0..<editor.textWidth where c + scroll < cells.count { expected[c] = cells[c + scroll].scalar }
			let mark = cells.count + 1 - scroll
			if all[top + r].isFolded, expected.indices.contains(mark) { expected[mark] = Editor.foldMark[0] }
        } else if gutter == 0, editor.showEndMarks {
            // Past the end of the document; without line numbers the mark is in the text's first column.
            expected[0] = "~"
        }
        let actual = (0..<editor.textWidth).map { frame[gutter + $0, r].scalar }
        #expect(actual == expected, "row \(r) \(note)")
    }
    let cursorRow = all.lastIndex(where: { $0.start <= editor.cursor })!
    if cursorRow >= top, cursorRow < top + frame.rows {
        let column = all[cursorRow].column(of: editor.cursor) - scroll
        if column >= 0, column <= editor.textWidth {
            #expect(frame.cursor?.row == cursorRow - top, "\(note)")
            #expect(frame.cursor?.column == min(gutter + column, editor.width - 1), "\(note)")
        }
    }
}

@Test func editorFuzzRendersLikeAFreshLayout() throws {
    var rng = SplitMix(11)
    let moves: [Editor.Movement] = [
        .left, .right, .up, .down, .lineStart, .lineEnd, .pageUp, .pageDown, .documentStart, .documentEnd,
        .wordLeft, .wordRight,
    ]
    for round in 0..<40 {
        let editor = makeEditor(
            randomText(Int.random(in: 0...400, using: &rng), &rng),
            columns: Int.random(in: 12...60, using: &rng), rows: Int.random(in: 2...12, using: &rng))
        editor.wrap = WrapMode.allCases.randomElement(using: &rng)!
        editor.bufferScreens = Int.random(in: 0...2, using: &rng)
        for step in 0..<150 {
            let note = "round \(round) step \(step)"
            switch Int.random(in: 0..<20, using: &rng) {
            case 0...7:
                try editor.move(moves.randomElement(using: &rng)!, extend: Int.random(in: 0..<4, using: &rng) == 0)
                // After a move the cursor must be on screen.
                #expect(try editor.render().cursor != nil, "\(note)")
            case 8...10:
                try editor.insert(text: randomText(Int.random(in: 1...3, using: &rng), &rng))
                #expect(try editor.render().cursor != nil, "\(note)")
            case 11: try editor.deleteBackward()
            case 12: try editor.deleteForward()
            case 13: try editor.undo()
            case 14: try editor.redo()
            case 15: try editor.scroll(rows: Int.random(in: -15...15, using: &rng))
            case 16:
                editor.resize(columns: Int.random(in: 12...60, using: &rng), rows: Int.random(in: 2...12, using: &rng))
            case 17:
                editor.wrap = WrapMode.allCases.randomElement(using: &rng)!
                editor.wrapColumn = Bool.random(using: &rng) ? nil : Int.random(in: 5...30, using: &rng)
            case 18:
                while let job = editor.prefetchJob() { editor.apply(try job.run()) }
            default:
                editor.overwrite.toggle()
            }
            #expect(editor.cursor <= editor.document.count)
            try checkRender(editor, note)
        }
    }
}

@Test func wordWrapBreaksAtSpaces() throws {
    let editor = makeEditor("the quick brown fox jumps over the lazy dog\nsecond", columns: 6 + 12, rows: 6)
    #expect(editor.gutterWidth == 5)
    editor.wrapColumn = 12
    #expect(try screen(editor) == [
        "   1 the quick",
        "     brown fox",
        "     jumps over",
        "     the lazy dog",
        "   2 second",
        "~",
    ])
    editor.wrap = .character
    #expect(try screen(editor)[0...1] == ["   1 the quick br", "     own fox jump"])
    editor.wrap = .none
    #expect(try screen(editor)[0...1] == ["   1 the quick bro", "   2 second"])
}

@Test func typingOverwriteAndUndoGrouping() throws {
    let editor = makeEditor("hello\nworld")
    for character in "abc" { try editor.insert(text: String(character)) }
    #expect(try screen(editor)[0] == "   1 abchello")
    try editor.undo()  // one step for the whole run of typing
    #expect(try screen(editor)[0] == "   1 hello")
    #expect(!editor.document.isModified)

    editor.overwrite = true
    try editor.move(.lineEnd)
    try editor.move(.left)
    try editor.insert(text: "XYZ")  // replaces "o", then appends: never eats the line feed
    #expect(try screen(editor)[0...1] == ["   1 hellXYZ", "   2 world"])
    try editor.insert(text: "\n")
    #expect(try screen(editor)[0...2] == ["   1 hellXYZ", "   2", "   3 world"])
    try editor.deleteBackward()
    try editor.deleteBackward()
    try editor.deleteBackward()
    #expect(try screen(editor)[0] == "   1 hellX")
}

@Test func selectionCopyPasteAndClick() throws {
    let editor = makeEditor("one two three\nfour")
    try editor.move(.wordRight)
    try editor.move(.wordRight, extend: true)
    #expect(editor.selection == 4..<8)
    #expect(try editor.copy() == Array("two ".utf8))
    let frame = try editor.render()
    #expect(frame[5 + 4, 0].style.contains(.selected))
    #expect(!frame[5 + 3, 0].style.contains(.selected))
    try editor.move(.documentEnd)
    try editor.paste()
    #expect(try screen(editor)[1] == "   2 fourtwo")
    try editor.click(column: 5 + 2, row: 0)
    #expect(editor.cursor == 2)
    try editor.click(column: 5 + 30, row: 1)
    #expect(editor.cursor == editor.document.count)
    try editor.cut()  // nothing selected: no change
    editor.selectAll()
    try editor.cut()
    #expect(editor.document.count == 0)
    #expect(try screen(editor)[0] == "   1")
}

@Test func hexViewShowsAndEditsBytes() throws {
    let editor = makeEditor("Hello, RawEdit!\n\u{0}\u{1}zz", columns: 80, rows: 4)
    try editor.setMode(.hex)
    #expect(try screen(editor)[0...1] == [
        "00000000  48 65 6C 6C 6F 2C 20 52  61 77 45 64 69 74 21 0A  Hello, RawEdit!↵",
        "00000010  00 01 7A 7A                                       .␁zz",
    ])
    editor.overwrite = true
    try editor.insert(text: "4a")
    #expect(try editor.document.bytes(in: 0..<2) == Array("Je".utf8))
    #expect(editor.cursor == 1)
    try editor.insert(text: "7")  // half a byte typed: high nibble replaced, cursor stays
    #expect(try editor.document.bytes(in: 0..<2) == [0x4A, 0x75])
    #expect(try editor.render().cursor?.column == 10 + 3 + 1)
    try editor.undo()
    #expect(try editor.document.bytes(in: 0..<2) == Array("Je".utf8))
    try editor.undo()
    #expect(try editor.document.bytes(in: 0..<2) == Array("He".utf8))

    // Overwrite mode never changes the length.
    let length = editor.document.count
    try editor.deleteForward()
    #expect(editor.notice != nil)
    #expect(editor.document.count == length)

    editor.overwrite = false
    try editor.goTo(offset: 5)
    try editor.insert(text: "ff")
    #expect(editor.document.count == length + 1)
    #expect(try editor.document.bytes(in: 5..<6) == [0xFF])

    editor.hexPane = .ascii
    try editor.insert(text: "Q")
    #expect(try editor.document.bytes(in: 6..<7) == Array("Q".utf8))

    try editor.click(column: 10 + 9 * 3 + 1, row: 0)
    #expect(editor.cursor == 9)
    #expect(editor.hexPane == .hex)
    #expect(editor.pattern(from: "0a 00") == [0x0A, 0x00])  // the pane decides how input is read
    try editor.click(column: 10 + 49 + 1 + 3, row: 1)
    #expect(editor.cursor == 16 + 3)
    #expect(editor.hexPane == .ascii)
    #expect(editor.pattern(from: "0a 00") == Array("0a 00".utf8))
}

@Test func hexPatternAndSearch() throws {
    let editor = makeEditor("abc\u{0}\u{1}abc\u{0}\u{1}", columns: 80, rows: 4)
    try editor.setMode(.hex)
    #expect(editor.pattern(from: "00 01") == [0, 1])
    #expect(try editor.find([0, 1]))
    #expect(editor.selection == 3..<5)
    #expect(try editor.find([0, 1]))
    #expect(editor.selection == 8..<10)
    #expect(try editor.find([0, 1]))  // wraps around
    #expect(editor.selection == 3..<5)
    #expect(try editor.find([0, 1], backward: true))
    #expect(editor.selection == 8..<10)
    #expect(try !editor.find([9, 9]))
}

@Test func findReplaceAndGoToLine() throws {
    let text = (1...200).map { "line \($0) foo bar foo" }.joined(separator: "\n")
    let editor = makeEditor(text, columns: 50, rows: 8)
    #expect(try editor.goTo(line: 150))
    #expect(try editor.status().line == 150)
    #expect(try editor.status().column == 1)
    #expect(try editor.status().lineCount == 200)
    #expect(try screen(editor).contains(" 150 line 150 foo bar foo"))
    #expect(try !editor.goTo(line: 201))

    let foo = editor.pattern(from: "foo")!
    #expect(try editor.find(foo))
    #expect(try editor.status().line == 150)
    try editor.replaceSelection(with: Array("X".utf8))
    #expect(try screen(editor).contains(" 150 line 150 X bar foo"))

    let job = editor.findAllJob(pattern: .exact(foo))
    let matches = try job.run()
    #expect(matches.count == 399)
    #expect(try editor.replaceAll(#require(try job.run(replacingWith: .bytes(Array("quux".utf8)))), version: job.version))
    #expect(try editor.document.bytes(in: 0..<25) == Array("line 1 quux bar quux\nline".utf8))
    #expect(try editor.status().lineCount == 200)
    // A stale result is refused.
    #expect(try !editor.replaceAll(#require(try job.run(replacingWith: .bytes([]))), version: job.version))
    try editor.undo()
    #expect(try editor.findAllJob(pattern: .exact(foo)).run().count == 399)
}

@Test func encodingsDecodeAndEncode() throws {
    // "árvíztűrő" in Latin-2 / CP1250
    let bytes: [UInt8] = [0xE1, 0x72, 0x76, 0xED, 0x7A, 0x74, 0xFB, 0x72, 0xF5]
    let editor = Editor(document: Document(bytes: bytes), columns: 40, rows: 3)
    #expect(try screen(editor)[0] == "   1 \u{FFFD}rv\u{FFFD}zt\u{FFFD}r\u{FFFD}")
    editor.encoding = .latin2
    #expect(try screen(editor)[0] == "   1 árvíztűrő")
    editor.encoding = .windows1250
    #expect(try screen(editor)[0] == "   1 árvíztűrő")
    try editor.move(.documentEnd)
    try editor.insert(text: " Ő€")
    #expect(try editor.document.bytes(in: 9..<12) == [0x20, 0xD5, 0x80])
    #expect(TextEncoding.latin1.encode("é€") == [0xE9, 0x3F])
	// Each byte that is not valid stands by itself, also where a character is cut off.
	let cut: [UInt8] = [0xE6, 0x97, 0x41, 0xC3, 0xA9, 0xF0, 0x9F]
	var read: [UInt32?] = [], at = 0
	while at < cut.count {
		let (scalar, length) = TextEncoding.utf8.decode(cut, at: at)
		read.append(scalar?.value)
		at += length
	}
	#expect(read == [nil, nil, 0x41, 0xE9, nil, nil])
    // The invalid bytes are shown as placeholders but never modified.
    #expect(try editor.document.bytes(in: 0..<9) == bytes)
}

@Test func wideAndCombiningCharacters() throws {
    let editor = makeEditor("a日本b\ne\u{301}x", columns: 20, rows: 3)
    let frame = try editor.render()
    #expect(frame.text(row: 0).hasPrefix("   1 a日本b"))
    #expect(frame[5 + 2, 0].isContinuation)
    #expect(frame[5 + 5, 0].scalar == "b")
    // The combining accent takes no cell of its own.
    #expect(frame[5 + 1, 1].scalar == "x")
    try editor.move(.right)
    try editor.move(.right)
    #expect(try editor.render().cursor?.column == 5 + 3)
}

@Test func aLetterAndItsCombiningMarksAreOneStep() throws {
	// Two marks on the e; the mark that begins the second line has no letter to join.
	let text = "ae\u{301}\u{323}x\n\u{301}b"
	let editor = makeEditor(text)
	let stops = [0, 1, 6, 7, 8, 10, 11]
	for stop in stops.dropFirst() {
		try editor.move(.right)
		#expect(editor.cursor == stop)
	}
	for stop in stops.dropLast().reversed() {
		try editor.move(.left)
		#expect(editor.cursor == stop)
	}
	func content() throws -> String { String(decoding: try editor.document.bytes(in: 0..<editor.document.count), as: UTF8.self) }
	try editor.goTo(offset: 6)
	try editor.deleteBackward()
	#expect(try content() == "ax\n\u{301}b")
	try editor.undo()
	#expect(try content().utf8.elementsEqual(text.utf8))
	try editor.goTo(offset: 1)
	try editor.deleteForward()
	#expect(try content().utf8.elementsEqual("ax\n\u{301}b".utf8))
	// Nothing but marks: a step stays short.
	let marks = makeEditor("a" + String(repeating: "\u{301}", count: 1000))
	try marks.move(.right)
	#expect(marks.cursor == 129)
}

@Test func giantLineWithoutLineFeedsStaysCheap() throws {
    let chunk = Array("0123456789 abcdefghij ".utf8)
    var bytes: [UInt8] = []
    bytes.reserveCapacity(4 << 20)
    while bytes.count < 4 << 20 { bytes.append(contentsOf: chunk) }
    for wrap in WrapMode.allCases {
        let editor = Editor(document: Document(bytes: bytes), columns: 80, rows: 24)
        editor.wrap = wrap
        _ = try editor.render()
        #expect(editor.bufferedRowCount < 200)
        try editor.move(.documentEnd)
        #expect(try editor.render().cursor != nil)
        for _ in 0..<50 { try editor.move(.up) }
        try editor.move(.pageUp)
        try editor.scroll(toFraction: 0.5)
        _ = try editor.render()
        try editor.goTo(offset: 2 << 20)
        try editor.insert(text: "!")
        #expect(try editor.render().cursor != nil)
        while let job = editor.prefetchJob() { editor.apply(try job.run()) }
        // The row cache is bounded no matter how long the line is.
        #expect(editor.bufferedRowCount < 5000, "\(wrap) \(editor.bufferedRowCount)")
    }
}

@Test func prefetchFillsBufferAroundTheView() throws {
    let text = (1...2000).map { "row \($0)" }.joined(separator: "\n")
    let editor = makeEditor(text, columns: 30, rows: 10)
    try editor.goTo(offset: editor.document.count / 2)
    _ = try editor.render()
    let before = editor.bufferedRowCount
    var jobs = 0
    while let job = editor.prefetchJob() {
        editor.apply(try job.run())
        jobs += 1
        #expect(jobs < 50)
    }
    #expect(editor.bufferedRowCount >= before)
    #expect(editor.bufferedRowCount >= 10 * 7)
    // A result computed for an older state is dropped.
    try editor.scroll(rows: 400)
    _ = try editor.render()
    let stale = try #require(editor.prefetchJob())
    try editor.insert(text: "x")
    let count = editor.bufferedRowCount
    editor.apply(try stale.run())
    #expect(editor.bufferedRowCount == count)
}

@Test func jumpsByFractionLandOnLineStarts() throws {
    // 1000 lines of 10 bytes each: 1% is exactly one line, 10% is ten.
    let text = (0..<1000).map { String(format: "line %04d", $0) + "\n" }.joined()
    let editor = makeEditor(text)
    let lineStart = { (offset: Int) in offset % 10 == 0 }

    try editor.jump(byFraction: 0.01)
    #expect(editor.cursor == 100)
    try editor.jump(byFraction: 0.10)
    #expect(editor.cursor == 1100)
    try editor.jump(byFraction: -0.01)
    #expect(editor.cursor == 1000)
    #expect(editor.selection == nil)

    // From inside a line the jump still ends on a line start, and always moves.
    try editor.goTo(offset: 1234)
    try editor.jump(byFraction: 0.001)
    #expect(editor.cursor == 1240)
    try editor.goTo(offset: 1234)
    try editor.jump(byFraction: -0.001)
    #expect(editor.cursor == 1220)

    // With extend the selection grows from where the cursor was.
    try editor.goTo(offset: 500)
    try editor.jump(byFraction: 0.10, extend: true)
    try editor.jump(byFraction: 0.01, extend: true)
    #expect(editor.selection == 500..<1600)

    // The ends are reached and held.
    try editor.goTo(offset: 9950)
    try editor.jump(byFraction: 0.10)
    #expect(editor.cursor == 10000)
    try editor.jump(byFraction: 0.10)
    #expect(editor.cursor == 10000)
    try editor.goTo(offset: 30)
    try editor.jump(byFraction: -0.10)
    #expect(editor.cursor == 0)

    try editor.goTo(fraction: 0.5)
    #expect(editor.cursor == 5000)
    try editor.goTo(fraction: 0.5004)
    #expect(lineStart(editor.cursor) && editor.cursor == 5000)
    try editor.goTo(fraction: 7)
    #expect(editor.cursor == 10000)

    // Hex view: jumps land on row starts.
    try editor.setMode(.hex)
    try editor.goTo(offset: 0)
    try editor.jump(byFraction: 0.01)
    #expect(editor.cursor > 0 && editor.cursor <= 100 && editor.cursor % editor.hexBytesPerRow == 0)
}

@Test func jumpsInAFileWithoutLineFeedsMoveByTheStep() throws {
    // One 2 MB line of two-byte characters: there is no line start to land on.
    let bytes = Array(String(repeating: "é", count: 1 << 20).utf8)
    let editor = Editor(document: Document(bytes: bytes), columns: 80, rows: 24)
    let step = bytes.count / 10
    try editor.goTo(offset: 1_000_000)
    try editor.jump(byFraction: 0.10)
    #expect(editor.cursor >= 1_000_000 + step && editor.cursor <= 1_000_000 + step + 1)
    #expect(editor.cursor % 2 == 0)
    let from = editor.cursor
    try editor.jump(byFraction: -0.10)
    #expect(from - editor.cursor >= step - 1 && from - editor.cursor <= step)
    #expect(editor.cursor % 2 == 0)
    try editor.goTo(fraction: 0.5)
    #expect(abs(editor.cursor - bytes.count / 2) <= 1 && editor.cursor % 2 == 0)
}

/// Edits deep inside long wrapped lines only re-lay out the rows near the edit;
/// the result must still be what laying out the whole document gives.
@Test func editsInsideLongWrappedLinesRenderLikeAFreshLayout() throws {
    var rng = SplitMix(23)
    let pieces = ["a", "bb", "word", "é", " ", " ", "longerword", "-", "x", "\t", "漢"]
    func text(_ n: Int) -> String {
        (0..<n).map { _ in
            Int.random(in: 0..<400, using: &rng) == 0 ? "\n" : pieces.randomElement(using: &rng)!
        }.joined()
    }
    for round in 0..<12 {
        let editor = makeEditor(
            text(Int.random(in: 500...1500, using: &rng)),
            columns: Int.random(in: 14...50, using: &rng), rows: Int.random(in: 3...10, using: &rng))
        editor.wrap = round % 3 == 2 ? .character : .word
        editor.bufferScreens = Int.random(in: 0...2, using: &rng)
        for step in 0..<120 {
            let note = "round \(round) step \(step)"
            switch Int.random(in: 0..<12, using: &rng) {
            case 0:
                try editor.goTo(offset: Int.random(in: 0...editor.document.count, using: &rng))
                try editor.move(.left)
            case 1...4: try editor.insert(text: text(Int.random(in: 1...3, using: &rng)))
            case 5, 6: try editor.deleteBackward()
            case 7, 8: try editor.deleteForward()
            case 9: try editor.undo()
            case 10: try editor.move([.left, .right, .up, .down, .wordLeft, .wordRight].randomElement(using: &rng)!)
            default: try editor.scroll(rows: Int.random(in: -6...6, using: &rng))
            }
            try checkRender(editor, note)
        }
    }
}

// MARK: Long unwrapped lines

/// With wrapping off, compares what the editor shows (long lines laid out by visible
/// columns only) with every line laid out whole.
func checkUnwrappedRender(_ editor: Editor, _ note: String) throws {
    let frame = try editor.render()
    var whole = editor.params
    whole.longLineLimit = .max
    let all = try TextLayout.rows(editor.document.snapshot(), whole, from: 0, startsLine: true, maxRows: .max)
    guard let top = all.firstIndex(where: { $0.start == editor.topOffset }) else {
        Issue.record("top offset \(editor.topOffset) is not a line start (\(note))")
        return
    }
    let gutter = editor.gutterWidth
    let scroll = editor.horizontalScroll
    let visible = editor.textWidth
    for r in 0..<frame.rows {
        var expected = [Unicode.Scalar](repeating: " ", count: visible)
        if top + r < all.count {
            let cells = all[top + r].cells
            for c in 0..<visible where c + scroll < cells.count {
                var cell = cells[c + scroll]
                if cell.isContinuation, c == 0 { cell = .blank }
                if !cell.isContinuation, c == visible - 1, c + scroll + 1 < cells.count, cells[c + scroll + 1].isContinuation {
                    cell = .blank
                }
                expected[c] = cell.scalar
            }
        }
        let actual = (0..<visible).map { frame[gutter + $0, r].scalar }
        #expect(actual == expected, "row \(r) scroll \(scroll) \(note)")
    }
    let cursorRow = all.lastIndex(where: { $0.start <= editor.cursor })!
    if cursorRow >= top, cursorRow < top + frame.rows {
        let column = all[cursorRow].column(of: editor.cursor) - scroll
        if column >= 0, column <= visible {
            #expect(frame.cursor?.row == cursorRow - top, "\(note)")
            #expect(frame.cursor?.column == min(gutter + column, editor.width - 1), "\(note)")
        } else {
            #expect(frame.cursor == nil, "\(note)")
        }
    }
}

let longLinePieces = ["a", "bb", "word ", "é", "ő", "\t", "漢", "e\u{0301}", " ", "\u{01}", "0123456789", "-"]

func longLineText(_ n: Int, newlineOneIn: Int, _ rng: inout SplitMix) -> String {
    (0..<n).map { _ in
        Int.random(in: 0..<newlineOneIn, using: &rng) == 0
            ? ["\n", "\n", "\r\n"].randomElement(using: &rng)! : longLinePieces.randomElement(using: &rng)!
    }.joined()
}

@Test func longUnwrappedLinesRenderLikeWholeLines() throws {
    var rng = SplitMix(41)
    let moves: [Editor.Movement] = [
        .left, .right, .up, .down, .lineStart, .lineEnd, .pageUp, .pageDown, .documentStart, .documentEnd,
        .wordLeft, .wordRight,
    ]
    for round in 0..<24 {
        let editor = makeEditor(
            longLineText(Int.random(in: 50...1200, using: &rng), newlineOneIn: [20, 60, 400, 100_000][round % 4], &rng),
            columns: Int.random(in: 14...60, using: &rng), rows: Int.random(in: 2...10, using: &rng))
        editor.wrap = .none
        // Tiny limits so that ordinary test lines go through the long-line code,
        // but with everything in reach, so that all columns are exact.
        editor.longLineLimit = [8, 16, 64][round % 3]
        editor.checkpointSpacing = [4, 16, 100][round % 3]
        editor.bufferScreens = Int.random(in: 0...2, using: &rng)
        for step in 0..<150 {
            let note = "round \(round) step \(step)"
            switch Int.random(in: 0..<22, using: &rng) {
            case 0...7:
                try editor.move(moves.randomElement(using: &rng)!, extend: Int.random(in: 0..<4, using: &rng) == 0)
                #expect(try editor.render().cursor != nil, "\(note)")
            case 8...10:
                try editor.insert(text: longLineText(Int.random(in: 1...3, using: &rng), newlineOneIn: 30, &rng))
                #expect(try editor.render().cursor != nil, "\(note)")
            case 11: try editor.deleteBackward()
            case 12: try editor.deleteForward()
            case 13: try editor.undo()
            case 14: try editor.redo()
            case 15: try editor.scroll(rows: Int.random(in: -6...6, using: &rng))
            case 16: editor.scroll(columns: Int.random(in: -30...60, using: &rng))
            case 17:
                editor.resize(columns: Int.random(in: 14...60, using: &rng), rows: Int.random(in: 2...10, using: &rng))
            case 18:
                while let job = editor.prefetchJob() { editor.apply(try job.run()) }
            case 19:
                try editor.goTo(offset: Int.random(in: 0...editor.document.count, using: &rng))
                try editor.move(.left)
            case 20:
                // A click lands on the character under it, as in a line laid out whole.
                _ = try editor.render()
                var whole = editor.params
                whole.longLineLimit = .max
                let all = try TextLayout.rows(editor.document.snapshot(), whole, from: 0, startsLine: true, maxRows: .max)
                let top = all.firstIndex(where: { $0.start == editor.topOffset })!
                let row = Int.random(in: 0..<editor.height, using: &rng)
                let column = Int.random(in: 0..<editor.width, using: &rng)
                try editor.click(column: column, row: row)
                let target = all[min(top + row, all.count - 1)]
                #expect(
                    editor.cursor == target.offset(atColumn: max(column - editor.gutterWidth + editor.horizontalScroll, 0)),
                    "\(note)")
            default:
                // Down keeps the column, as in a line laid out whole.
                try editor.move(.right)
                var whole = editor.params
                whole.longLineLimit = .max
                let all = try TextLayout.rows(editor.document.snapshot(), whole, from: 0, startsLine: true, maxRows: .max)
                let index = all.lastIndex(where: { $0.start <= editor.cursor })!
                let column = all[index].column(of: editor.cursor)
                try editor.move(.down)
                #expect(editor.cursor == all[min(index + 1, all.count - 1)].offset(atColumn: column), "\(note)")
            }
            try checkUnwrappedRender(editor, note)
        }
    }
}

@Test func veryLongLinesAreUsableAtOnceAndBecomeExactInTheBackground() throws {
    var rng = SplitMix(43)
    let moves: [Editor.Movement] = [.left, .right, .up, .down, .lineStart, .lineEnd, .pageDown, .pageUp, .wordLeft, .wordRight]
    for round in 0..<10 {
        // Mostly one enormous line (by the tiny limits set below).
        let editor = makeEditor(
            longLineText(Int.random(in: 2000...6000, using: &rng), newlineOneIn: [100_000, 1500][round % 2], &rng),
            columns: Int.random(in: 20...60, using: &rng), rows: Int.random(in: 3...8, using: &rng))
        editor.wrap = .none
        editor.longLineLimit = 32
        editor.checkpointSpacing = 16
        editor.columnReach = [40, 150, 600][round % 3]
        editor.columnJobSlice = [64, 300][round % 2]
        if round % 4 == 3 { editor.estimateReach = 2048 }
        var sawEstimate = false
        for step in 0..<120 {
            let note = "round \(round) step \(step)"
            switch Int.random(in: 0..<14, using: &rng) {
            case 0...4:
                try editor.move(moves.randomElement(using: &rng)!, extend: Int.random(in: 0..<5, using: &rng) == 0)
            case 5, 6:
                try editor.goTo(offset: Int.random(in: 0...editor.document.count, using: &rng))
            case 7: try editor.goTo(fraction: Double.random(in: 0...1, using: &rng))
            case 8: try editor.jump(byFraction: Double.random(in: -0.3...0.3, using: &rng))
            case 9: try editor.insert(text: longLineText(Int.random(in: 1...3, using: &rng), newlineOneIn: 200, &rng))
            case 10: try editor.deleteBackward()
            case 11: try editor.undo()
            case 12:
                editor.scroll(columns: Int.random(in: -40...40, using: &rng))
                try editor.move(.right)
            default: try editor.move(.documentEnd)
            }
            // Usable immediately: the cursor is on screen, whatever is still estimated.
            #expect(try editor.render().cursor != nil, "\(note)")
            if editor.columnJob() != nil { sawEstimate = true }
            // Let the background measuring finish: then everything is exact.
            if Int.random(in: 0..<3, using: &rng) == 0 {
                var rounds = 0
                while true {
                    _ = try editor.render()
                    guard let job = editor.columnJob() else { break }
                    editor.apply(try job.run())
                    rounds += 1
                    #expect(rounds < 10_000, "\(note)")
                    if rounds >= 10_000 { break }
                }
                try checkUnwrappedRender(editor, note)
            }
        }
        #expect(sawEstimate, "round \(round) never needed an estimate")
    }
}

@Test func lineBoundsNotIndexedYetAreFilledInLater() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    // A short line, then one of 3 MB (longer than what is searched directly), then two short ones.
    var bytes = Array("first\n".utf8)
    let chunk = Array("0123456789 abcdefghij ".utf8)
    while bytes.count < 3 << 20 { bytes.append(contentsOf: chunk) }
    let longEnd = bytes.count
    bytes.append(contentsOf: Array("\nnext line\nlast".utf8))
    let path = dir.appendingPathComponent("big.txt").path
    FileManager.default.createFile(atPath: path, contents: Data(bytes))

    let document = try Document(path: path, options: .init(memory: .never))
    // Fewer rows than lines: a document that fits into the view does not scroll.
    let editor = Editor(document: document, columns: 60, rows: 3)
    editor.wrap = .none
    // Nothing is indexed: neither end of the long line can be found from its middle.
    try editor.goTo(offset: 2_000_000)
    let before = try editor.render()
    #expect(before.cursor != nil)
    let shown = before.text(row: 0).dropFirst(editor.gutterWidth)
    #expect(shown.contains("0123456789"))
    try editor.move(.right)
    try editor.insert(text: "!")
    #expect(try editor.undo())
    try editor.goTo(offset: 2_000_000)
    let again = try editor.render()

    try document.lineIndexer.run()
    let after = try editor.render()
    // The row is now the whole line, and the same text is still on screen.
    #expect(editor.topOffset == 6)
    #expect(after.cursor?.column == again.cursor?.column)
    #expect(after.text(row: 0).dropFirst(editor.gutterWidth) == again.text(row: 0).dropFirst(editor.gutterWidth))
    #expect(after.cursor != nil)
    try editor.move(.lineEnd)
    #expect(editor.cursor == longEnd)
    try editor.move(.down)
    try editor.move(.lineStart)
    #expect(editor.cursor == longEnd + 1)
    try editor.move(.up)
    try editor.move(.up)
    #expect(editor.cursor == 0)
}

/// Column (1-based, in characters) of the cursor and the number of characters in its
/// line, counted from the line's start without any of the editor's bookkeeping.
func referenceColumn(_ editor: Editor) throws -> (column: Int, count: Int) {
    let bytes = try editor.document.bytes(in: 0..<editor.document.count)
    var start = editor.cursor
    while start > 0, bytes[start - 1] != 0x0A { start -= 1 }
    var end = editor.cursor
    while end < bytes.count, bytes[end] != 0x0A { end += 1 }
    if end < bytes.count, end > start, bytes[end - 1] == 0x0D { end -= 1 }
    let snapshot = editor.document.snapshot()
    let from = TextLayout.Position(byte: start, column: 0)
    let at = try TextLayout.advance(snapshot, editor.params, from: from, toByte: min(editor.cursor, end), contentEnd: end)
    let whole = try TextLayout.advance(snapshot, editor.params, from: from, toByte: end, contentEnd: end)
    return (at.character + 1, whole.character)
}

@Test func columnsAreCountedInCharacters() throws {
    // Two-byte letters, a double-width character, a tab and a combining accent: each
    // is one character, whatever it takes in bytes or on screen.
    let first = "aé漢\tbe\u{0301}c"
    let text = first + "\nárvíztűrő tükörfúrógép\r\n\nend"
    for long in [false, true] {
        for wrap in [WrapMode.word, .none] {
            let editor = makeEditor(text, columns: 30, rows: 6)
            editor.wrap = wrap
            if long {
                editor.longLineLimit = 4
                editor.checkpointSpacing = 3
            }
            let note = "long \(long) wrap \(wrap)"
            var status = try editor.status()
            #expect(status.column == 1 && status.columnCount == 7, "\(note)")
            // Before each character of the first line in turn; the accent goes with its letter.
            let expected = [0: 1, 1: 2, 3: 3, 6: 4, 7: 5, 8: 6, 11: 7, 12: 8]
            for (offset, column) in expected.sorted(by: { $0.key < $1.key }) {
                try editor.goTo(offset: offset)
                status = try editor.status()
                #expect(status.column == column && status.columnCount == 7, "offset \(offset) \(note)")
                #expect(!status.columnIsEstimate, "\(note)")
            }
            for (offset, column) in expected {
                try editor.goTo(offset: 0)
                #expect(try editor.goTo(column: column), "\(note)")
                #expect(editor.cursor == offset, "column \(column) \(note)")
            }
            // Past the end of the line: its end.
            #expect(try editor.goTo(column: 500))
            #expect(editor.cursor == Array(first.utf8).count, "\(note)")
            _ = try editor.goTo(line: 2)
            try editor.move(.lineEnd)
            status = try editor.status()
            #expect(status.column == 23 && status.columnCount == 22, "\(note)")
            _ = try editor.goTo(line: 3)
            status = try editor.status()
            #expect(status.column == 1 && status.columnCount == 0, "\(note)")
            // Typing changes both.
            _ = try editor.goTo(line: 4)
            try editor.insert(text: "őő")
            status = try editor.status()
            #expect(status.column == 3 && status.columnCount == 5, "\(note)")
        }
    }
}

@Test func columnsInVeryLongLinesStayRightThroughEditsAndBecomeExactInTheBackground() throws {
    var rng = SplitMix(47)
    let moves: [Editor.Movement] = [.left, .right, .up, .down, .lineStart, .lineEnd, .pageDown, .wordLeft, .wordRight]
    var sawEstimate = false
    var sawUnknownCount = false
    var keptAfterEdit = 0
    for round in 0..<12 {
        // Rounds without tabs: there, what is measured after an edit can always be kept.
        var text = longLineText(Int.random(in: 2000...6000, using: &rng), newlineOneIn: [100_000, 1500][round % 2], &rng)
        if round % 3 == 0 { text = text.replacingOccurrences(of: "\t", with: "_") }
        let editor = makeEditor(
            text, columns: Int.random(in: 20...60, using: &rng), rows: Int.random(in: 3...8, using: &rng))
        editor.wrap = [.none, .word, .character][round % 3]
        editor.longLineLimit = 32
        editor.checkpointSpacing = 16
        editor.columnReach = [40, 150, 600][round % 3]
        editor.countReach = [20, 100][round % 2]
        editor.columnJobSlice = [64, 300][round % 2]
        editor.editReach = [8, 4096][round % 4 == 3 ? 0 : 1]

        func finishMeasuring(_ note: String) throws {
            var rounds = 0
            while true {
                _ = try editor.render()
                _ = try editor.status()
                guard let job = editor.columnJob() else { break }
                editor.apply(try job.run())
                rounds += 1
                #expect(rounds < 10_000, "\(note)")
                if rounds >= 10_000 { break }
            }
        }

        for step in 0..<150 {
            let note = "round \(round) step \(step)"
            var edited = false
            switch Int.random(in: 0..<14, using: &rng) {
            case 0...3: try editor.move(moves.randomElement(using: &rng)!, extend: Int.random(in: 0..<5, using: &rng) == 0)
            case 4: try editor.goTo(fraction: Double.random(in: 0...1, using: &rng))
            case 5: try editor.jump(byFraction: Double.random(in: -0.3...0.3, using: &rng))
            case 6: _ = try editor.goTo(column: Int.random(in: 1...3000, using: &rng))
            case 7, 8:
                try editor.insert(text: longLineText(Int.random(in: 1...3, using: &rng), newlineOneIn: 60, &rng))
                edited = true
            case 9:
                try editor.deleteBackward()
                edited = true
            case 10:
                try editor.deleteForward()
                edited = true
            case 11:
                try editor.undo()
                edited = true
            case 12:
                try editor.redo()
                edited = true
            default: try editor.move(.documentEnd)
            }
            _ = try editor.render()
            let reference = try referenceColumn(editor)
            var status = try editor.status()
            // Whatever is shown as known is right.
            if status.columnIsEstimate { sawEstimate = true } else { #expect(status.column == reference.column, "\(note)") }
            if let count = status.columnCount {
                #expect(count == reference.count, "\(note)")
                if edited, reference.count > 400 { keptAfterEdit += 1 }
            } else {
                sawUnknownCount = true
            }
            if Int.random(in: 0..<3, using: &rng) == 0 {
                try finishMeasuring(note)
                status = try editor.status()
                #expect(!status.columnIsEstimate, "\(note)")
                #expect(status.column == reference.column, "\(note)")
                #expect(status.columnCount == reference.count, "\(note)")
                // Going to that column leads back here (unless the cursor was put inside a character).
                let cursor = editor.cursor
                try editor.move(.lineStart)
                #expect(try editor.goTo(column: reference.column), "\(note)")
                #expect(try referenceColumn(editor).column == reference.column, "\(note)")
                // (The cursor may have been put before combining marks, which belong to the letter.)
                #expect(editor.cursor >= cursor, "\(note)")
                try editor.goTo(offset: cursor)
                if editor.wrap == .none { try checkUnwrappedRender(editor, note) }
            }
        }
    }
    #expect(sawEstimate)
    #expect(sawUnknownCount)
    // Edits in long lines mostly keep the line's length known, without measuring again.
    #expect(keptAfterEdit > 100, "kept \(keptAfterEdit)")
}

@Test func hexViewMarksTheSameBytesInBothColumns() throws {
    let editor = makeEditor("Hello, RawEdit!\n\u{0}\u{1}zz", columns: 80, rows: 4)
    try editor.setMode(.hex)
    func hexColumn(_ i: Int) -> Int { 10 + i * 3 + i / 8 }
    let textStart = 60
    /// Styles of byte `i` of the first row: its two hex digits and its character.
    func styles(_ i: Int) throws -> (hex: CellStyle, text: CellStyle) {
        let frame = try editor.render()
        #expect(frame[hexColumn(i), 0].style == frame[hexColumn(i) + 1, 0].style)
        return (frame[hexColumn(i), 0].style, frame[textStart + i, 0].style)
    }

    // The cursor is on a hex number: the character it stands for is underlined.
    try editor.goTo(offset: 4)
    #expect(try styles(4) == ([], .underline))
    #expect(try styles(3) == ([], []))
    #expect(try styles(5) == ([], []))
    // And the other way round.
    editor.hexPane = .ascii
    #expect(try styles(4) == (.underline, []))
    #expect(try styles(5) == ([], []))

    // A selection: selected where the cursor is, underlined in the other column.
    try editor.move(.right, extend: true)
    try editor.move(.right, extend: true)
    try editor.move(.right, extend: true)
    for i in 4..<7 { #expect(try styles(i) == (.underline, .selected), "byte \(i)") }
    #expect(try styles(3) == ([], []))
    #expect(try styles(7) == ([], []))  // the cursor itself is after the selection
    editor.hexPane = .hex
    for i in 4..<7 { #expect(try styles(i) == (.selected, .underline), "byte \(i)") }

    // At the very end of the file there is no byte to mark.
    try editor.move(.documentEnd)
    let frame = try editor.render()
    #expect(!frame.cells.contains { $0.style.contains(.underline) })
}

@Test func hexViewShowsControlCharactersAsSigns() throws {
    let editor = makeEditor("a\tb\r\n\u{0}\u{1B}\u{7F} z", columns: 80, rows: 3)
    try editor.setMode(.hex)
    // Line feed, carriage return and tab as arrows, other controls as their pictures;
    // NUL stays a dot and the space stays empty.
    #expect(try screen(editor)[0] == "00000000  61 09 62 0D 0A 00 1B 7F  20 7A                    a→b←↵.␛␡ z")
    let frame = try editor.render()
    #expect(frame[61, 0].style == .dim)
    editor.showInvisibles = false
    #expect(try screen(editor)[0].hasSuffix("a.b..... z"))
}

@Test func hexViewShowsWholeCharactersAtTheirFirstByte() throws {
    // é (2 bytes), 漢 (3 bytes, double width), a combining accent on its own (2 bytes),
    // an invalid byte, an emoji (4 bytes, double width); then ő split between two rows:
    // it is shown where it starts, and its second byte is a filler in the next row.
    let bytes = Array("aé漢e\u{0301}".utf8) + [0xFF] + Array("😀xő".utf8)
    #expect(bytes.count == 17)
    let editor = Editor(document: Document(bytes: bytes), columns: 80, rows: 3)
    try editor.setMode(.hex)
    let frame = try editor.render()
    let text = (0..<16).map { frame[60 + $0, 0] }
    let expected: [Unicode.Scalar] = ["a", "é", "·", "漢", "\u{0}", "·", "e", ".", ".", ".", "😀", "\u{0}", "·", "·", "x", "ő"]
    #expect(text.map(\.scalar) == expected)
    #expect(text[2].style == .dim && text[5].style == .dim)
    #expect(text[1].style == [])
    #expect(frame[60, 1].scalar == "·")
    #expect(frame[60, 1].style == .dim)

    // A wide character starting at the last byte of a row takes one more cell there;
    // scrolled so that it starts above the view, its other bytes are still fillers.
    let wide = Editor(document: Document(bytes: Array(String(repeating: "x", count: 15).utf8) + Array("漢yz".utf8) + [UInt8](repeating: 0x41, count: 40)), columns: 80, rows: 2)
    try wide.setMode(.hex)
    var shown = try wide.render()
    #expect(shown[75, 0].scalar == "漢" && shown[76, 0].isContinuation)
    #expect(shown[60, 1].scalar == "·" && shown[61, 1].scalar == "·" && shown[62, 1].scalar == "y")
    try wide.scroll(rows: 1)
    shown = try wide.render()
    #expect(wide.topOffset == 16)
    #expect(shown[60, 0].scalar == "·" && shown[61, 0].scalar == "·" && shown[62, 0].scalar == "y")

    // Selecting the first byte of é marks that cell only; its second byte is its own cell.
    try editor.goTo(offset: 2)
    let marked = try editor.render()
    #expect(marked[61, 0].style == [])
    #expect(marked[62, 0].style == [.dim, .underline])

    // Single-byte encodings are unchanged: every byte is a character.
    editor.encoding = .latin2
    #expect(try editor.render()[61, 0].scalar == "Ă")
}

/// A file on disk whose line index has not been built (as right after opening a huge file).
final class UnindexedFile {
    let path: String
    init(_ bytes: [UInt8]) {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-tests-\(UUID().uuidString)").path
        FileManager.default.createFile(atPath: path, contents: Data(bytes))
    }
    deinit { try? FileManager.default.removeItem(atPath: path) }
}

@Test func movingBeforeARowWhoseLineStartIsNotKnownYet() throws {
    // One line of 3 MiB, wrapping off, index not built: the row the view shows starts
    // somewhere inside the line. Going to just before that start used to never return.
    let file = UnindexedFile([UInt8](repeating: 0x61, count: 3 << 20))
    for viaKeys in [true, false] {
        let editor = Editor(document: try Document(path: file.path, options: .init(memory: .never)), columns: 80, rows: 24)
        editor.wrap = .none
        try editor.goTo(offset: 2_500_000)
        try editor.move(.lineStart)
        let start = editor.cursor
        #expect(start > 0 && start < 2_500_000)
        if viaKeys {
            try editor.move(.left)
            #expect(editor.cursor == start - 1)
            try editor.move(.wordLeft)
        } else {
            try editor.goTo(offset: start - 100)
            #expect(editor.cursor == start - 100)
            try editor.scroll(toFraction: Double(start - 5000) / Double(3 << 20))
        }
        let frame = try editor.render()
        #expect(frame.text(row: 0).contains("aaaa"))
        // Once the index is there, it is one line from the start of the file.
        try editor.document.lineIndexer.run()
        try editor.move(.lineStart)
        #expect(editor.cursor == 0)
    }
}

@Test func halfTypedHexByteAfterSaveAndReload() throws {
    let file = UnindexedFile(Array("AB".utf8))
    let doc = try Document(path: file.path, options: .init(memory: .never))
    let editor = Editor(document: doc, columns: 80, rows: 24)
    try editor.setMode(.hex)
    try editor.goTo(offset: 2)
    // Saving between the two digits of a byte: the second digit still completes it.
    try editor.insert(text: "4")
    try doc.save()
    try editor.insert(text: "1")
    #expect(try doc.bytes(in: 0..<doc.count) == Array("ABA".utf8))
    try doc.save()

    // The file becomes shorter on disk between the two digits: the byte is gone, the
    // second digit starts a new one (this used to read past the end).
    try editor.goTo(offset: 3)
    try editor.insert(text: "4")
    try doc.save()
    FileManager.default.createFile(atPath: file.path, contents: Data("A".utf8))
    try doc.reloadFromDisk()
    try editor.insert(text: "1")
    #expect(try doc.bytes(in: 0..<doc.count) == [0x41, 0x10])
    _ = try editor.render()
}

@Test func lineNumbersCanBeSwitchedOff() throws {
    let editor = makeEditor("first\nsecond line\n", columns: 30, rows: 5)
    let gutter = editor.gutterWidth
    #expect(gutter == 5)
    #expect(try screen(editor) == ["   1 first", "   2 second line", "   3", "~", "~"])
    try editor.click(column: gutter + 2, row: 1)
    #expect(editor.cursor == 8)
    #expect(try editor.render().cursor?.column == gutter + 2)

    editor.showLineNumbers = false
    #expect(editor.gutterWidth == 0)
    #expect(try screen(editor) == ["first", "second line", "", "~", "~"])
    let cursor = try editor.render().cursor
    #expect(cursor?.column == 2 && cursor?.row == 1)
    try editor.click(column: 3, row: 0)
    #expect(editor.cursor == 3)

    // The text gets the columns of the numbers: a line of the window's width fits again.
    let wide = makeEditor(String(repeating: "x", count: 30) + "\n", columns: 30, rows: 4)
    #expect(try screen(wide)[1].hasSuffix("xxxxx"))
    wide.showLineNumbers = false
    #expect(try screen(wide) == [String(repeating: "x", count: 30), "", "~", "~"])
    try checkRender(wide, "without line numbers")
    wide.showLineNumbers = true
    try checkRender(wide, "with line numbers again")
}

// MARK: Changes from outside

@Test func outsideChangesLeaveTheCursorWithItsText() throws {
	func change(_ offset: Int, _ removed: Int, _ inserted: String) -> TextChange {
		TextChange(offset: offset, removed: removed, inserted: Array(inserted.utf8))
	}
	let editor = makeEditor("one two three")
	try editor.select(4..<7)
	try editor.apply([change(7, 0, "!"), change(4, 0, "x"), change(0, 1, "ON")])
	#expect(editor.selection == 6..<9)
	#expect(try String(decoding: editor.document.bytes(in: 0..<editor.document.count), as: UTF8.self) == "ONne xtwo! three")
	// The place was deleted: there.
	try editor.apply([change(5, 5, "")])
	#expect(editor.selection == nil)
	#expect(editor.cursor == 5)
	// Typing goes on as a step of its own.
	try editor.insert(text: "a")
	try editor.apply([change(0, 0, "-")])
	try editor.insert(text: "b")
	#expect(editor.cursor == 8)
	_ = try editor.undo()
	#expect(try String(decoding: editor.document.bytes(in: 0..<editor.document.count), as: UTF8.self) == "-ONne a three")
}

@Test func outsideChangesKeepTheViewAndTheCachesRight() throws {
	for wrap in [WrapMode.word, .character, .none] {
		for seed in 0..<12 as Range<UInt64> {
			var rng = SplitMix(seed + 900)
			let editor = makeEditor(randomText(600, &rng), columns: 30, rows: 8)
			editor.wrap = wrap
			editor.longLineLimit = 40
			editor.checkpointSpacing = 16
			editor.language = seed % 3 == 0 ? .conf : nil
			for step in 0..<60 {
				let count = editor.document.count
				let bytes = try editor.document.bytes(in: 0..<count)
				func whole(_ offset: Int) -> Int {
					var offset = offset
					while offset < count, bytes[offset] & 0xC0 == 0x80 { offset += 1 }
					return offset
				}
				switch Int.random(in: 0..<6, using: &rng) {
				case 0: try editor.move([.down, .right, .pageDown, .up, .left].randomElement(using: &rng)!, extend: Bool.random(using: &rng))
				case 1: try editor.insert(text: randomText(2, &rng))
				case 2: _ = try editor.undo()
				default:
					var changes: [TextChange] = []
					var end = count
					for _ in 0..<Int.random(in: 1...3, using: &rng) {
						let from = whole(Int.random(in: 0...end, using: &rng))
						let to = whole(min(from + Int.random(in: 0...6, using: &rng), end))
						guard from <= end, to <= end else { break }
						changes.append(TextChange(offset: from, removed: to - from, inserted: Array(randomText(3, &rng).utf8)))
						end = from
					}
					// The character at the cursor and the row at the top are the same ones afterwards.
					let cursor = editor.cursor, top = editor.topOffset
					func touches(_ offset: Int) -> Bool { changes.contains { $0.offset <= offset && offset <= $0.offset + $0.removed } }
					func shift(_ offset: Int) -> Int {
						changes.reduce(0) { $0 + ($1.offset < offset ? $1.inserted.count - $1.removed : 0) }
					}
					try editor.apply(changes)
					if !touches(cursor) { #expect(editor.cursor == cursor + shift(cursor)) }
					if !touches(top) {
						let row = editor.topOffset
						#expect(row <= top + shift(top))
						#expect(top + shift(top) - row <= (wrap == .none ? 4000 : 120))
					}
				}
				try checkRender(editor, "wrap \(wrap) seed \(seed) step \(step)")
			}
		}
	}
}
