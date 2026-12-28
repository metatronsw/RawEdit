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
    let all = try TextLayout.rows(editor.document.snapshot(), editor.params, from: 0, startsLine: true, maxRows: .max)
    // Rows are contiguous and cover the document.
    var position = 0
    for row in all {
        #expect(row.start == position, "\(note)")
        #expect(row.cells.count <= (editor.params.wrap == .none ? TextLayout.maxLineColumns : max(editor.params.width, 2)))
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
        "00000000  48 65 6C 6C 6F 2C 20 52  61 77 45 64 69 74 21 0A  Hello, RawEdit!.",
        "00000010  00 01 7A 7A                                       ..zz",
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

    let job = editor.findAllJob(pattern: foo)
    let matches = try job.run()
    #expect(matches.count == 399)
    #expect(try editor.replaceAll(matches, with: Array("quux".utf8), version: job.version))
    #expect(try editor.document.bytes(in: 0..<25) == Array("line 1 quux bar quux\nline".utf8))
    #expect(try editor.status().lineCount == 200)
    // A stale result is refused.
    #expect(try !editor.replaceAll(matches, with: [], version: job.version))
    try editor.undo()
    #expect(try editor.findAllJob(pattern: foo).run().count == 399)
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
