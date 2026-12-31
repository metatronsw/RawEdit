import Foundation
import Testing
import RawEditCore
import RawEditHighlight
@testable import RawEditEditor

// MARK: Sample documents

private let words = ["alpha", "béta", "gamma", "name", "id", "értek", "x", "user_id", "a1", "URL"]
private let texts = [
    "plain text", "árvíztűrő tükörfúrógép", "with \\\"quotes\\\" inside", "a: b, c", "{\\\"k\\\": [1, 2]}", "http://example.com/a?b=1",
    "back\\\\slash", "true", "12", "", " ", "tab\\there", "/* not a comment */", "ends with \\\\",
]

/// Random JSON of about `size` bytes: `pretty` with one value per line, otherwise all in one line.
func sampleJSON(_ size: Int, _ rng: inout SplitMix, pretty: Bool) -> String {
    var out = ""
    func newline(_ depth: Int) {
        if pretty { out += "\n" + String(repeating: "  ", count: depth) }
    }
    func value(_ depth: Int) {
        switch Int.random(in: 0..<(depth < 4 ? 10 : 7), using: &rng) {
        case 0: out += "\(Int.random(in: -1000...100000, using: &rng))"
        case 1: out += ["3.25", "-0.5e-3", "1E+9", "0"].randomElement(using: &rng)!
        case 2: out += ["true", "false", "null"].randomElement(using: &rng)!
        case 3...6: out += "\"" + texts.randomElement(using: &rng)! + "\""
        case 7, 8:
            out += "{"
            let n = Int.random(in: 0...5, using: &rng)
            for i in 0..<n {
                newline(depth + 1)
                out += "\"" + words.randomElement(using: &rng)! + (pretty ? "\": " : "\":")
                value(depth + 1)
                if i < n - 1 { out += "," }
            }
            if n > 0 { newline(depth) }
            out += "}"
        default:
            out += "["
            let n = Int.random(in: 0...6, using: &rng)
            for i in 0..<n {
                newline(depth + 1)
                value(depth + 1)
                if i < n - 1 { out += "," }
            }
            if n > 0 { newline(depth) }
            out += "]"
        }
    }
    out += "["
    while out.utf8.count < size {
        newline(1)
        value(1)
        out += ","
    }
    newline(1)
    out += "null"
    newline(0)
    out += "]"
    if pretty { out += "\n" }
    return out
}

/// Random XML of about `size` bytes, with tags and comments that run over several lines.
func sampleXML(_ size: Int, _ rng: inout SplitMix) -> String {
    var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<root>\n"
    func element(_ depth: Int) {
        let pad = String(repeating: "  ", count: depth)
        let name = ["item", "ns:entry", "a", "szakasz", "row-1"].randomElement(using: &rng)!
        out += pad + "<" + name
        for _ in 0..<Int.random(in: 0...3, using: &rng) {
            // Some attributes on lines of their own.
            out += Bool.random(using: &rng) ? " " : "\n" + pad + "    "
            out += words.randomElement(using: &rng)! + "="
            out += Bool.random(using: &rng) ? "\"é > 1 & 'x'\"" : "'" + words.randomElement(using: &rng)! + "'"
        }
        switch Int.random(in: 0..<(depth < 4 ? 6 : 4), using: &rng) {
        case 0:
            out += "/>\n"
        case 1:
            out += ">szöveg &amp; jel &#x41; és & magában</" + name + ">\n"
        case 2:
            out += "><![CDATA[ if (a < b && c > d) { \"x\" } ]]></" + name + ">\n"
        case 3:
            out += ">\n" + pad + "  <!-- megjegyzés\n" + pad + "       <nem címke attr=\"1\">\n" + pad + "  -->\n" + pad + "</" + name + ">\n"
        default:
            out += ">\n"
            for _ in 0..<Int.random(in: 1...4, using: &rng) { element(depth + 1) }
            out += pad + "</" + name + ">\n"
        }
    }
    while out.utf8.count < size { element(1) }
    return out + "</root>\n"
}

/// Random configuration file of about `size` bytes: lines of the kinds the general scanner tells apart.
func sampleConf(_ size: Int, _ rng: inout SplitMix) -> String {
    let values = [
        "\"quoted # text\"", "'single'", "30s", "10M", "0644", "1.2.3", "50%", "0xFF", "-5", "true", "No", "off", "null", "#ffcc00", "#fff",
        "$HOME/${APP}/x", "http://example.com:8080/a?b=1", "it's", "plain", "árvíztűrő", "[1, 2]", "{a = 1}", "a;b;c", "on-failure",
        "#12345", "127.0.0.1", "2026-12-28", "a#b", "\"open",
    ]
    var out = ""
    while out.utf8.count < size {
        let pad = String(repeating: " ", count: [0, 0, 0, 2, 4, 8].randomElement(using: &rng)!)
        let word = words.randomElement(using: &rng)!
        func some(_ count: ClosedRange<Int>) -> String {
            (0..<Int.random(in: count, using: &rng)).map { _ in values.randomElement(using: &rng)! }.joined(separator: " ")
        }
        switch Int.random(in: 0..<16, using: &rng) {
        case 0: out += pad + "# megjegyzés: " + some(0...3)
        case 1: out += pad + "; " + word
        case 2: out += "[" + word + (Bool.random(using: &rng) ? " \"sub\"" : "") + "]"
        case 3: out += "[[" + word + "." + word + "]]  # " + word
        case 4: out += pad + "<" + word + " *:80 " + some(0...1) + ">"
        case 5: out += pad + "</" + word + ">"
        case 6, 7: out += pad + word + (Bool.random(using: &rng) ? " = " : "=") + some(0...3)
        case 8: out += pad + word + ": " + some(0...2)
        case 9: out += pad + word + ":"
        case 10: out += pad + "- " + word + ": " + some(1...2)
        case 11: out += pad + "- " + some(1...2) + " # " + word
        case 12: out += pad + "Directive" + word + " " + some(1...3) + " # tail"
        case 13: out += "/dev/sda1 /" + word + " ext4 defaults,noatime 0 1"
        case 14: out += "*/5 * * * * root /usr/bin/" + word + " " + some(0...2)
        default: out += pad + some(0...2)
        }
        out += Int.random(in: 0..<12, using: &rng) == 0 ? "\n\n" : "\n"
    }
    return out
}

/// Random shell script of about `size` bytes. `overLines`: also what goes on over lines (strings,
/// here-documents, lines ending in a backslash), which a scan begun in the middle cannot know about.
func sampleShell(_ size: Int, _ rng: inout SplitMix, overLines: Bool) -> String {
    let arguments = [
        "\"text $name ${v:-x} $(basename \"$f\" .txt) `date`\"", "'single $x # no'", "$'a\\tb'", "$1", "$@", "${#list}", "${v#pre}", "a#b",
        "42", "-n", "$((i + 1 << 2))", "x{1,2}y", "árvíztűrő", "> out.txt", "2>&1", "< in.txt", "<<< \"here\"", "<(sort a)", "c\\#d", "in", "fi",
        "$(ls -l | wc -l)", "`pwd`", "*.txt", "1 << 2",
    ]
    var out = "#!/bin/sh\n"
    while out.utf8.count < size {
        let pad = String(repeating: " ", count: [0, 0, 4, 8].randomElement(using: &rng)!)
        let word = words.randomElement(using: &rng)!
        func some(_ count: ClosedRange<Int>) -> String {
            (0..<Int.random(in: count, using: &rng)).map { _ in arguments.randomElement(using: &rng)! }.joined(separator: " ")
        }
        switch Int.random(in: 0..<(overLines ? 20 : 16), using: &rng) {
        case 0: out += pad + "# megjegyzés " + some(0...2)
        case 1: out += pad + "NAME_" + word + "=" + some(1...1) + " N=3 cmd " + some(0...2) + " # tail"
        case 2: out += pad + "if [ -f \"$" + word + "\" ]; then echo " + some(0...2) + "; elif ! test -d y; then exit 1; else :; fi"
        case 3: out += pad + "for i in " + some(1...3) + "; do echo $i; done"
        case 4: out += pad + "case $(uname -s) in"
        case 5: out += pad + "  Linux|" + word + ") echo in " + some(0...1) + " ;;"
        case 6: out += pad + "esac"
        case 7: out += word + "() {"
        case 8: out += pad + "}"
        case 9: out += pad + "function f_" + word + " { local a=1; return 0; }"
        case 10: out += pad + "while read -r line; do x=$((x + 1)); done < file | sort && echo ok || echo no &"
        case 11: out += pad + "(( i++ )); [[ $a == " + word + " ]] && { echo yes; }"
        case 12: out += pad + "echo " + some(1...4)
        case 13: out += pad + "x=$(cmd " + some(0...2) + ")"
        case 14: out += pad + "select o in a b; do break; done; time sleep 1"
        case 15: out += pad + word + " " + some(0...3) + " | " + word + " " + some(0...2)
        case 16: out += pad + "cat <<EOF | tr a b\nbody $name ${v} $(no) # 'q'\n EOF\nEOF"
        case 17: out += pad + "cat <<-'END' <<OTHER\n\traw $name\n\tEND\nsecond $" + word + "\nOTHER"
        case 18: out += pad + "text=\"első sor\n# not a comment $" + word + " $(echo \"in\nside\")\nif then\" 'single\nover lines'"
        default: out += pad + "echo " + some(1...2) + " \\\n    if " + some(1...2)
        }
        out += Int.random(in: 0..<12, using: &rng) == 0 ? "\n\n" : "\n"
    }
    return out
}

// MARK: Reference

/// The token class of every byte of the document, from one scan of all of it.
func referenceClasses(_ document: TextBuffer, _ language: CodeLanguageKind) throws -> [TokenClass] {
    let bytes = try document.bytes(in: 0..<document.count)
    var scanner = CodeScanner(bytes: bytes)
    language.scan(&scanner)
    var classes = [TokenClass](repeating: .none, count: bytes.count)
    for token in scanner.tokens {
        for index in token.range { classes[index] = TokenClass(token.kind) }
    }
    return classes
}

/// Draws the editor and compares the token class of every text cell with `classes`.
/// The rows are laid out afresh from the top of the view, whole (long lines too),
/// unless the caller has them already (`rows`, beginning at the top of the view).
func colourCheck(_ editor: Editor, _ classes: [TokenClass], rows known: [Row]? = nil) throws -> (cells: Int, wrong: Int) {
    let frame = try editor.render()
    var whole = editor.params
    whole.longLineLimit = .max
    let rows = try known ?? TextLayout.rows(
        editor.document.snapshot(), whole, from: editor.topOffset, startsLine: true, maxRows: frame.rows)
    #expect(rows.first?.start == editor.topOffset)
    let gutter = editor.gutterWidth
    let scroll = editor.horizontalScroll
    var cells = 0
    var wrong = 0
    for r in 0..<min(frame.rows, rows.count) {
        let row = rows[r]
        for c in 0..<editor.textWidth where c + scroll < row.cells.count {
            cells += 1
            let expected = classes[row.start + Int(row.offsets[c + scroll])]
            if frame[gutter + c, r].style.token != expected { wrong += 1 }
        }
    }
    return (cells, wrong)
}

private let letters: [TokenClass: Character] = [
    .none: ".", .comment: "c", .string: "s", .number: "n", .keyword: "k", .name: "p", .type: "t", .function: "f",
    .punctuation: "o",
]

/// The token classes of one row's text cells as letters (`.` for none), without trailing blanks.
func classRow(_ editor: Editor, _ row: Int) throws -> String {
    let frame = try editor.render()
    var line = String((editor.gutterWidth..<frame.columns).map { letters[frame[$0, row].style.token]! })
    while line.last == "." { line.removeLast() }
    return line
}

func prefetchAll(_ editor: Editor) throws {
    var rounds = 0
    while let job = editor.prefetchJob(), rounds < 64 {
        editor.apply(try job.run())
        rounds += 1
    }
}

// MARK: Tests

@Test func jsonAndXMLCellsGetTheirTokenClasses() throws {
    let json = makeEditor("{\"a\": 1, \"b\": [true, null], \"s\": \"x\"}\n// note\n", columns: 60)
    #expect(try classRow(json, 0).isEmpty)
    json.language = .json
    #expect(try classRow(json, 0) == "opppo.no.pppo.okkkko.kkkkoo.pppo.ssso")
    #expect(try classRow(json, 1) == "ccccccc")
    // The gutter has no class, and the text is what it was.
    let frame = try json.render()
    #expect((0..<json.gutterWidth).allSatisfy { frame[$0, 0].style.token == .none })
    #expect(try screen(json)[0].hasSuffix("{\"a\": 1, \"b\": [true, null], \"s\": \"x\"}"))

    // Selection and search hit are flags beside the class; renderers put them first.
    json.selectAll()
    let selected = try json.render()
    let brace = selected[json.gutterWidth, 0].style
    #expect(brace.contains(.selected) && brace.token == .punctuation)
    json.clearSelection()
    #expect(try json.find(Array("true".utf8)))
    let hit = try json.render()[json.gutterWidth + 15, 0].style
    #expect(hit.contains(.match) && hit.token == .keyword)

    // The hex view is not coloured.
    try json.setMode(.hex)
    let hex = try json.render()
    #expect(hex.cells.allSatisfy { $0.style.token == .none })
    try json.setMode(.text)
    #expect(try classRow(json, 1) == "ccccccc")

    let xml = makeEditor("<a b=\"c\">t &amp; u</a><!-- n -->\n<x:y\n  k='v'/>\n", columns: 60)
    xml.chooseLanguage(forPath: "/tmp/file.SVG")
    #expect(xml.language == .xml)
    #expect(try classRow(xml, 0) == "ot.posss" + "o" + ".." + "kkkkk" + ".." + "oo" + "t" + "o" + String(repeating: "c", count: 10))
    #expect(try classRow(xml, 1) == "ottt")
    #expect(try classRow(xml, 2) == ".." + "p" + "o" + "sss" + "oo")
    xml.chooseLanguage(forPath: "/tmp/file.txt")
    #expect(xml.language == nil)
    #expect(try classRow(xml, 0).isEmpty)

    // Configuration files and shell scripts: by extension, by name, by the `#!` line (which comes first).
    let conf = makeEditor("# note\n[Unit]\nAfter = network.target # why\nPort 22\n", columns: 60)
    conf.chooseLanguage(forPath: "/etc/systemd/system/app.service")
    #expect(conf.language == .conf)
    #expect(try classRow(conf, 0) == "cccccc")
    #expect(try classRow(conf, 1) == "otttto")
    #expect(try classRow(conf, 2) == "ppppp.o................ccccc")
    #expect(try classRow(conf, 3) == "kkkk.nn")
    conf.chooseLanguage(forPath: "/etc/fstab")
    #expect(conf.language == .conf)
    let shell = makeEditor("#!/usr/bin/env bash\nif true; then echo \"$x\"; fi # end\n", columns: 60)
    for path in [nil, "/tmp/run", "/tmp/notes.txt", "/tmp/data.json", "/etc/fstab"] {
        shell.chooseLanguage(forPath: path)
        #expect(shell.language == .shell, "\(path ?? "no path")")
    }
    #expect(try classRow(shell, 0) == String(repeating: "c", count: 19))
    #expect(try classRow(shell, 1) == "kk.ffffo.kkkk.ffff.sppso.kk.ccccc")
    // A `#!` line that names something else leaves it to the name.
    let node = makeEditor("#!/usr/bin/env node\n{}\n", columns: 60)
    node.chooseLanguage(forPath: "/tmp/run")
    #expect(node.language == nil)
    node.chooseLanguage(forPath: "/tmp/run.sh")
    #expect(node.language == .shell)
    node.usesSyntaxColours = false
    node.chooseLanguage(forPath: "/tmp/run.sh")
    #expect(node.language == nil)

    // A cell is no bigger for it.
    #expect(MemoryLayout<Cell>.size == 6 && MemoryLayout<CellStyle>.size == 2)
    for token in TokenClass.allCases { #expect(CellStyle(token: token).token == token) }
    #expect(CellStyle(token: .punctuation).union([.selected, .underline]).token == .punctuation)
}

@Test func coloursInTheMiddleOfAFileMatchAWholeScan() throws {
    var rng = SplitMix(71)
    // Also the scanners' own samples of CSS and HTML (with scripts and styles in it), many times over.
    let samples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("RawEditHighlightTests/Fixtures/highlight")
    let css = String(repeating: try String(contentsOf: samples.appendingPathComponent("sample.css"), encoding: .utf8), count: 16)
    let html = String(repeating: try String(contentsOf: samples.appendingPathComponent("sample.html"), encoding: .utf8), count: 20)
    for (language, text) in [
        (CodeLanguageKind.json, sampleJSON(400_000, &rng, pretty: true)), (.xml, sampleXML(400_000, &rng)),
        (.css, css), (.html, html),
        // Every line of these begins in the starting state (the shell sample has nothing that goes on over lines).
        (.conf, sampleConf(300_000, &rng)), (.shell, sampleShell(300_000, &rng, overLines: false)),
    ] {
        let editor = makeEditor(text, columns: 90, rows: 24)
        editor.language = language
        let classes = try referenceClasses(editor.document, language)
        var cells = 0
        for wrap in [WrapMode.word, .none] {
            editor.wrap = wrap
            for round in 0..<24 {
                // Somewhere new (a segment of its own, begun before the view), then around it.
                try editor.goTo(fraction: Double.random(in: 0...1, using: &rng))
                var steps: [() throws -> Void] = [
                    { try editor.move(.pageDown) }, { try editor.move(.pageUp) }, { try editor.scroll(rows: -7) },
                    { try editor.scroll(rows: 40) }, { try editor.move(.up) }, { try editor.jump(byFraction: -0.01) },
                ]
                steps.shuffle(using: &rng)
                if round % 3 == 0 { try prefetchAll(editor) }
                for step in [{}] + steps {
                    try step()
                    let result = try colourCheck(editor, classes)
                    #expect(result.wrong == 0, "\(language) wrap \(wrap) round \(round) at \(editor.topOffset)")
                    cells += result.cells
                }
            }
        }
        #expect(cells > 50_000)
        // All that from a bounded number of segments.
        #expect(editor.colours.segments.count <= editor.colours.segmentLimit)
    }
}

@Test func coloursFollowEdits() throws {
    var rng = SplitMix(5)
    // JSON, begun in the middle of the file: every line start is a sound place to begin
    // (this scanner's strings end with their line), so the colours must always be
    // exactly those of a whole scan. XML is scanned from the start of the file here
    // (a line start inside a tag would not do), which leaves restarts and edits to test.
    let jsonPieces = ["\"", "{", "}", ":", ",", "1", "true", " ", "\n", "x", "\\", "//", "[", "]", "\"k\": ", "é"]
    let xmlPieces = [
        "<", ">", "<!--", "-->", "\"", "'", "=", "&", ";", "<![CDATA[", "]]>", "/", "a", " ", "\n", "<script>", "</script>",
        "<style>", "</style>", "{", "&amp;", "<b c=\"d\">",
    ]
    // The configuration scanner keeps nothing between lines, so it is begun in the middle as well. A shell
    // script is scanned from the start (a line start inside a string or a here-document would not do).
    let confPieces = ["#", ";", "=", ":", ": ", " ", "\n", "\"", "'", "[", "]", "- ", "<", ">", "$", "{", "}", "x", "1", "true", "é", "#fff", ","]
    let shellPieces = [
        "\"", "'", "`", "$(", ")", "$", "{", "}", "#", " ", "\n", "\\", "<<EOF\n", "EOF\n", "<<-'E'\n", "((", "))", ";", "if ", "=", "x", "1", "é",
        "|", "in ", "$((", "${",
    ]
    for (language, text, pieces, lead) in [
        (CodeLanguageKind.json, sampleJSON(60_000, &rng, pretty: true), jsonPieces, 4096),
        (.xml, sampleXML(60_000, &rng), xmlPieces, 1 << 30),
        (.conf, sampleConf(60_000, &rng), confPieces, 4096),
        (.shell, sampleShell(60_000, &rng, overLines: true), shellPieces, 1 << 30),
    ] {
        let editor = makeEditor(text, columns: 70, rows: 16)
        editor.language = language
        editor.colours.lead = lead
        editor.colours.slack = 512
        editor.colours.resumeLimit = 32 << 10
        editor.colours.trimAt = 8 << 10
        for wrap in [WrapMode.word, .none] {
            editor.wrap = wrap
            for round in 0..<60 {
                switch Int.random(in: 0..<10, using: &rng) {
                case 0, 1: try editor.goTo(offset: Int.random(in: 0...editor.document.count, using: &rng))
                case 2: try editor.move([.pageDown, .pageUp, .down, .up, .wordRight].randomElement(using: &rng)!)
                case 3: try editor.deleteBackward()
                case 4: try editor.deleteForward()
                case 5: try editor.undo()
                case 6:
                    try editor.move(.wordRight, extend: true)
                    try editor.insert(text: pieces.randomElement(using: &rng)!)
                default: try editor.insert(text: pieces.randomElement(using: &rng)!)
                }
                if round % 7 == 0 { try prefetchAll(editor) }
                let result = try colourCheck(editor, try referenceClasses(editor.document, language))
                #expect(result.wrong == 0, "\(language) wrap \(wrap) round \(round) at \(editor.cursor)")
            }
        }
    }
}

@Test func typingScansOnlyFromTheLastRestart() throws {
    var rng = SplitMix(9)
    let editor = makeEditor(sampleJSON(600_000, &rng, pretty: true), columns: 100, rows: 40)
    editor.language = .json
    try editor.goTo(fraction: 0.5)
    _ = try editor.render()
    // Arriving somewhere costs a run-up; from then on only what changes is scanned.
    #expect(editor.colours.scannedBytes > editor.colours.lead / 2)
    #expect(editor.colours.scannedBytes < editor.colours.lead * 3)
    for (count, action) in [
        (30, { try editor.insert(text: "x") }), (30, { try editor.move(.down) }), (5, { try editor.move(.pageDown) }),
        (10, { try editor.insert(text: "\"") }), (10, { try editor.deleteBackward() }), (10, { try editor.undo() }),
    ] as [(Int, () throws -> Void)] {
        for _ in 0..<count {
            let before = editor.colours.scannedBytes
            try action()
            _ = try editor.render()
            #expect(editor.colours.scannedBytes - before < 16 << 10)
        }
    }
    let result = try colourCheck(editor, try referenceClasses(editor.document, .json))
    #expect(result.wrong == 0 && result.cells > 500)
}

@Test func prefetchedRowsAreColouredInTheBackground() throws {
    var rng = SplitMix(23)
    let editor = makeEditor(sampleXML(500_000, &rng), columns: 90, rows: 20)
    editor.language = .xml
    let classes = try referenceClasses(editor.document, .xml)
    try editor.goTo(fraction: 0.6)
    _ = try editor.render()
    try prefetchAll(editor)
    // Three screens either way are laid out and coloured: moving within them scans nothing.
    let before = editor.colours.scannedBytes
    for step in [-20, -20, -15, 30, 30, 30, 20, -10] {
        try editor.scroll(rows: step)
        let result = try colourCheck(editor, classes)
        #expect(result.wrong == 0, "after \(step) rows")
    }
    #expect(editor.colours.scannedBytes == before)
}

@Test func aHugeLineOfJSONIsColouredFromAGuess() throws {
    var rng = SplitMix(31)
    let text = sampleJSON(1_000_000, &rng, pretty: false)
    #expect(!text.contains("\n"))
    let editor = makeEditor(text, columns: 100, rows: 12)
    editor.language = .json
    let classes = try referenceClasses(editor.document, .json)
    var cells = 0
    var wrong = 0
    var wrongPlaces = 0
    // Wrapped: rows all over the line. Whether a place is inside a string can only be
    // guessed, so a few places may be off; from a place that was right, scrolling stays right.
    editor.wrap = .word
    for _ in 0..<60 {
        try editor.goTo(offset: Int.random(in: 0..<editor.document.count, using: &rng))
        var here = 0
        for step in [0, 3, 30, -5, 100] {
            try editor.scroll(rows: step)
            let result = try colourCheck(editor, classes)
            cells += result.cells
            here += result.wrong
        }
        wrong += here
        if here > 0 { wrongPlaces += 1 }
    }
    #expect(cells > 100_000)
    #expect(wrongPlaces == 0, "\(wrongPlaces) of 60 places, \(wrong) of \(cells) cells")

    // Typing there: scanned again from a restart near the cursor, not from the run-up.
    try editor.goTo(offset: 600_000)
    for piece in ["x", "\"", ",", "1", "\""] {
        let before = editor.colours.scannedBytes
        try editor.insert(text: piece)
        let result = try colourCheck(editor, try referenceClasses(editor.document, .json))
        #expect(result.wrong == 0, "after typing \(piece)")
        #expect(editor.colours.scannedBytes - before < 16 << 10)
    }
    while try editor.undo() {}

    // Unwrapped: one row, only its visible columns are coloured, wherever they are.
    editor.wrap = .none
    var whole = editor.params
    whole.longLineLimit = .max
    let line = try TextLayout.rows(editor.document.snapshot(), whole, from: 0, startsLine: true, maxRows: 1)
    cells = 0
    wrongPlaces = 0
    for _ in 0..<40 {
        try editor.goTo(offset: Int.random(in: 0..<editor.document.count, using: &rng))
        var here = 0
        for columns in [0, 40, -200, 3000] {
            editor.scroll(columns: columns)
            let result = try colourCheck(editor, classes, rows: line)
            cells += result.cells
            here += result.wrong
        }
        if here > 0 { wrongPlaces += 1 }
    }
    #expect(cells > 10_000 && wrongPlaces == 0, "\(wrongPlaces) of 40 places")
    #expect(editor.colours.segments.count <= editor.colours.segmentLimit)
}

@Test func languagesWithoutRestartsAreColouredInSmallFilesOnly() throws {
    var rng = SplitMix(3)
    let line = "let value = \"text\" + String(12) // note\n/* a\n   b */ func run() { }\n"
    let editor = makeEditor(String(repeating: line, count: 400), columns: 80, rows: 20)
    editor.chooseLanguage(forPath: "main.swift")
    #expect(editor.language == .swift)
    #expect(try classRow(editor, 0).hasPrefix("kkk.......o.ssssss.o."))
    #expect(try classRow(editor, 0).hasSuffix(".ccccccc"))
    for _ in 0..<12 {
        try editor.goTo(offset: Int.random(in: 0...editor.document.count, using: &rng))
        try editor.insert(text: ["\"", "/*", "x", "\n"].randomElement(using: &rng)!)
        let result = try colourCheck(editor, try referenceClasses(editor.document, .swift))
        #expect(result.wrong == 0)
    }
    // Past the size that is scanned from the start every time: no colours at all.
    editor.colours.resumeLimit = 8 << 10
    editor.colours.removeAll()
    try editor.goTo(offset: 0)
    #expect(try classRow(editor, 0).isEmpty)
}

/// Not a test of behaviour: prints what colouring adds to a step and to a typed
/// character, on files made in a temporary folder (processor time, so a busy
/// machine does not spoil it). Run with RAWEDIT_MEASURE=12 (megabytes per file) in
/// an optimized build: `swift test -c release -Xswiftc -enable-testing --filter measure`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_MEASURE"] != nil))
func measureWhatColouringCosts() throws {
    var rng = SplitMix(1)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-colour-\(getpid())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let megabytes = Int(ProcessInfo.processInfo.environment["RAWEDIT_MEASURE"] ?? "") ?? 12
    let files: [(name: String, text: String, wrap: WrapMode)] = [
        ("lines.json", sampleJSON(megabytes << 20, &rng, pretty: true), .word),
        ("lines.xml", sampleXML(megabytes << 20, &rng), .word),
        ("one-line.json", sampleJSON(megabytes << 20, &rng, pretty: false), .word),
        ("one-line.json", sampleJSON(megabytes << 20, &rng, pretty: false), .none),
		("small.md", sampleMarkdown(200 << 10, &rng, fences: 1), .word),
		("blocks.md", sampleMarkdown(megabytes << 20, &rng, fences: 1), .word),
    ]
    /// Milliseconds of processor time of this thread per call: other programs running
    /// at the same time do not count. Measured in five parts, the best of which is
    /// returned (what the action costs when nothing gets in its way).
    func time(_ count: Int, _ body: () throws -> Void) rethrows -> Double {
        func now() -> Double {
            var spec = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &spec)
            return Double(spec.tv_sec) * 1e3 + Double(spec.tv_nsec) / 1e6
        }
        var best = Double.infinity
        let part = max(count / 5, 1)
        for _ in 0..<max(count / part, 1) {
            let start = now()
            for _ in 0..<part { try body() }
            best = min(best, (now() - start) / Double(part))
        }
        return best
    }
    for file in files {
        let path = folder.appendingPathComponent(file.name).path
        try Data(file.text.utf8).write(to: URL(fileURLWithPath: path))
        var report = "\(file.name) (\(file.text.utf8.count >> 20) MB, wrap \(file.wrap.rawValue)), ms per action, plain / coloured:"
        var rows: [String: [Double]] = [:]
        var order: [String] = []
        for coloured in [false, true] {
            let editor = Editor(document: try Document(path: path), columns: 160, rows: 50)
            editor.wrap = file.wrap
            if coloured { editor.chooseLanguage(forPath: path) }
            func add(_ name: String, _ value: Double) {
                if rows[name] == nil { order.append(name) }
                rows[name, default: []].append(value)
            }
			if coloured, editor.language == .markdown {
				// The index of blocks, which is made in the background; then after one letter.
				func index() throws { while let job = editor.blockJob() { editor.apply(try job.run()) } }
				let all = try time(1) { try index() }
				report += String(format: "\n  block index: %.1f ms, %d places, %d bytes for each", all, editor.blocks.count, MemoryLayout<BlockIndex.Entry>.stride)
				try editor.goTo(fraction: 0.5)
				let one = try time(200) { try editor.insert(text: "x"); try index() }
				report += String(format: ", after a letter %.3f ms", one)
			}
            try editor.goTo(fraction: 0.5)
            _ = try editor.render()
            add("step down", try time(2000) { try editor.move(.down); _ = try editor.render() })
            add("step right", try time(2000) { try editor.move(.right); _ = try editor.render() })
            add("page down", try time(300) { try editor.move(.pageDown); _ = try editor.render() })
            add("page up", try time(300) { try editor.move(.pageUp); _ = try editor.render() })
            add("type a letter", try time(1000) { try editor.insert(text: "x"); _ = try editor.render() })
            add("type a quote", try time(200) { try editor.insert(text: "\""); _ = try editor.render() })
            add("backspace", try time(1200) { try editor.deleteBackward(); _ = try editor.render() })
            var place = 0.07
            add("jump elsewhere", try time(200) {
                place = (place + 0.377).truncatingRemainder(dividingBy: 1)
                try editor.goTo(fraction: place)
                _ = try editor.render()
            })
            if coloured { report += "\n  (scanned in all: \(editor.colours.scannedBytes >> 10) KB, segments: \(editor.colours.segments.count))" }
        }
        if !file.text.contains("\n"), file.wrap == .none {
            // How often the guess about a place in a line without line feeds is wrong.
            let document = try Document(path: path)
            let classes = try referenceClasses(document, .json)
            let snapshot = document.snapshot()
            let places = 2000
            for lead in [64 << 10, 4 << 10] {
                var wrongGuess = 0
                var wrongBlind = 0
                for _ in 0..<places {
                    let at = Int.random(in: (128 << 10)..<document.count - (16 << 10), using: &rng)
                    func isWrong(_ tokens: [CodeToken], base: Int) -> Bool {
                        var found = [TokenClass](repeating: .none, count: 2000)
                        for token in tokens {
                            for index in token.range where index + base >= at && index + base < at + 2000 {
                                found[index + base - at] = TokenClass(token.kind)
                            }
                        }
                        return found != Array(classes[at..<at + 2000])
                    }
                    let segment = try Colouring.fresh(snapshot, .json, covering: at..<at + 2000, lead: lead, slack: 4096)
                    if isWrong(segment.tokens, base: segment.base) { wrongGuess += 1 }
                    // Without the guess: as if the run-up began outside a string.
                    let from = at - lead
                    let blind = Colouring.scan(try snapshot.bytes(in: from..<at + 2000 + 4096), .json, isTail: false)
                    if isWrong(blind.tokens, base: from) { wrongBlind += 1 }
                }
                report += "\n  places coloured wrongly with \(lead >> 10) KB of run-up: \(wrongGuess) of \(places) with the guess, \(wrongBlind) without"
            }
        }
        if file.wrap == .word {
            // The scanner by itself.
            let language = CodeHighlight.language(forPath: path)!
            let bytes = Array(file.text.utf8.prefix(4 << 20))
            var tokens = 0
            let each = time(5) { tokens = Colouring.scan(bytes, language, isTail: true).tokens.count }
            report += String(format: "\n  scanner alone: %.0f MB/s, %d tokens per KB", Double(bytes.count >> 20) / each * 1000, tokens / (bytes.count >> 10))
        }
        for name in order {
            let values = rows[name]!
            report += "\n  " + name.padding(toLength: 16, withPad: " ", startingAt: 0)
                + String(format: "%7.3f / %7.3f   (+%.3f)", values[0], values[1], values[1] - values[0])
        }
        print(report)
    }
}

// MARK: Bold and italic

/// The letters of one row's cells: b, i, 2 (both), u (underlined), . (none).
private func styleRow(_ editor: Editor, _ row: Int) throws -> String {
	let frame = try editor.render()
	var out = ""
	for column in editor.gutterWidth..<frame.columns {
		let style = frame[column, row].style
		out += style.contains([.bold, .italic]) ? "2" : style.contains(.bold) ? "b" : style.contains(.italic) ? "i"
			: style.contains(.underline) ? "u" : "."
	}
	while out.last == "." { out.removeLast() }
	return out
}

@Test func markdownIsBoldAndItalicWithItsSignsInView() throws {
	let editor = makeEditor(
		"**ab** *c* _d_ __e__\n# T **x**\n`**n**` ***z***\n**two\nlines** <u>u</u>\n\n    **code**\n\n```\n*no*\n```\n", columns: 60)
	#expect(try styleRow(editor, 0).isEmpty)
	editor.language = .markdown
	#expect(try styleRow(editor, 0) == "..bb....i...i....b")
	#expect(try styleRow(editor, 1) == "......b")
	#expect(try styleRow(editor, 2) == "...........2")
	#expect(try styleRow(editor, 3) == "..bbb")
	// Markdown has no underlining, and the signs stay where they are.
	#expect(try styleRow(editor, 4) == "bbbbb")
	#expect(try editor.render().text(row: 4).contains("lines** <u>u</u>"))
	#expect(try styleRow(editor, 6).isEmpty)
	#expect(try styleRow(editor, 9).isEmpty)

	// The selection does not hide it, and the colour is there besides.
	try editor.select(0..<6)
	let cell = try editor.render()[editor.gutterWidth + 2, 0]
	#expect(cell.style.isSuperset(of: [.bold, .selected]) && cell.style.token == .function)
}

@Test func theEngineCanUnderline() {
	#expect(CellStyle([.underline, .bold] as CodeTextStyle) == [.underline, .bold])
	#expect(CellStyle(token: .punctuation).union([.bold, .italic]).token == .punctuation)
	#expect(CellStyle([.bold, .italic, .underline, .selected, .match]).union(CellStyle(rawValue: CellStyle.tokenMask)).rawValue < 1 << CellStyle.usedBits)
}

@Test func stylesFollowEditsAndScrolling() throws {
	var rng = SplitMix(23)
	let pieces = ["*", "**", "_", "a", "b ", " ", "\n", "\n\n", "`", "- ", "> ", "word ", "é", "# ", "|", "**"]
	func random(_ count: Int) -> String { (0..<count).map { _ in pieces.randomElement(using: &rng)! }.joined() }
	var styled = 0
	for round in 0..<8 {
		// Long ones are scanned in parts; a fence takes everything after it out.
		let text = random(round % 4 == 0 ? 7000 : 1500) + (round % 4 == 1 ? "\n```\n" + random(200) : "")
		let editor = makeEditor(text, columns: 50, rows: 14)
		editor.language = .markdown
		for step in 0..<20 {
			switch Int.random(in: 0..<6, using: &rng) {
			case 0: try editor.goTo(fraction: Double.random(in: 0...1, using: &rng))
			case 1: try editor.scroll(rows: Int.random(in: -30...60, using: &rng))
			case 2: try editor.move(.pageDown)
			case 3: try prefetchAll(editor)
			case 4: try editor.move(.right)
			default: try editor.insert(text: random(2))
			}
			let frame = try editor.render()
			// What is on screen, against styles made from the whole text at once.
			let bytes = try editor.document.snapshot().bytes(in: 0..<editor.document.count)
			var wanted = [CellStyle](repeating: [], count: bytes.count + 1)
			for one in CodeLanguageKind.markdown.textStyles(in: bytes)!.ranges {
				for index in one.range { wanted[index] = CellStyle(one.style) }
			}
			var wrong = 0
			let rows = try TextLayout.rows(
				editor.document.snapshot(), editor.params, from: editor.topOffset, startsLine: true, maxRows: frame.rows)
			for (index, row) in rows.prefix(frame.rows).enumerated() {
				for column in 0..<min(editor.textWidth, row.cells.count) {
					let style = frame[editor.gutterWidth + column, index].style.intersection([.bold, .italic])
					if style != wanted[row.start + Int(row.offsets[column])] { wrong += 1 }
					if !style.isEmpty { styled += 1 }
				}
			}
			#expect(wrong == 0, "round \(round) step \(step) at \(editor.topOffset)")
		}
	}
	#expect(styled > 1000, "\(styled)")
}
