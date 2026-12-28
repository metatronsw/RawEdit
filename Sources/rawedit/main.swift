import Foundation
import RawEditCore
import RawEditEditor

let usage = """
    rawedit: text and hex editor for files of any size

    Usage: rawedit [options] [file] [+LINE]

      --hex              start in hex view
      --hide-invisibles  hex view: show line feeds, tabs and other control
                         characters as dots, not as signs (Ctrl-K switches)
      --lock             hold an exclusive lock on the file while it is open
      --safe-save        saves that must move data write a new copy instead of
                         shifting it inside the file (needs free disk space)
      --encoding NAME    utf8 (default), latin1, latin2, windows1250, windows1252
      --wrap MODE        word (default), character, none
      --wrap-column N    wrap at column N instead of the window edge
      --buffer N         keep N screens of text ready before and after the
                         visible part (default 3)
      --help

    """

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

var path: String?
var startLine: Int?
var startHex = false
var showInvisibles = true
var lock = false
var saveMode = SaveMode.inPlace
var encoding = TextEncoding.utf8
var wrap = WrapMode.word
var wrapColumn: Int?
var bufferScreens: Int?

var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    func value() -> String {
        guard !arguments.isEmpty else { fail("\(argument) needs a value") }
        return arguments.removeFirst()
    }
    switch argument {
    case "--help", "-h":
        print(usage)
        exit(0)
    case "--hex": startHex = true
    case "--hide-invisibles": showInvisibles = false
    case "--lock": lock = true
    case "--safe-save": saveMode = .safeRewrite
    case "--encoding":
        let name = value()
        guard let chosen = TextEncoding(rawValue: name.lowercased()) else { fail("unknown encoding \(name)") }
        encoding = chosen
    case "--wrap":
        let name = value()
        guard let chosen = WrapMode(rawValue: name.lowercased()) else { fail("unknown wrap mode \(name)") }
        wrap = chosen
    case "--wrap-column":
        guard let column = Int(value()), column > 0 else { fail("--wrap-column needs a positive number") }
        wrapColumn = column
    case "--buffer":
        guard let screens = Int(value()), (0...1000).contains(screens) else { fail("--buffer needs a number from 0 to 1000") }
        bufferScreens = screens
    default:
        if argument.hasPrefix("+"), let line = Int(argument.dropFirst()) {
            startLine = line
        } else if argument.hasPrefix("--") {
            fail("unknown option \(argument)\n\n" + usage)
        } else if path == nil {
            path = argument
        } else {
            fail("only one file can be opened")
        }
    }
}

#if os(Windows)
fail("The terminal interface is not available on Windows yet.")
#else
let document: Document
do {
    if let path, FileManager.default.fileExists(atPath: path) {
        document = try Document(path: path, options: .init(lock: lock))
    } else if let path {
        // New file: created on first save.
        document = Document(newFileAt: path)
    } else {
        document = Document()
    }
} catch {
    fail("rawedit: \(error)")
}

let editor = Editor(document: document)
editor.encoding = encoding
editor.wrap = wrap
editor.wrapColumn = wrapColumn
if let bufferScreens { editor.bufferScreens = bufferScreens }
editor.showInvisibles = showInvisibles

let terminal: Terminal
do {
    terminal = try Terminal()
} catch {
    fail("rawedit: \(error)")
}

do {
    if startHex {
        try editor.setMode(.hex)
        editor.overwrite = true
    }
    if let startLine {
        // The requested line may not be indexed yet in a huge file; index up to it first.
        try document.lineIndexer.run()
        _ = try editor.goTo(line: startLine)
    }
} catch {
    terminal.restore()
    fail("rawedit: \(error)")
}

App(terminal: terminal, document: document, editor: editor, saveMode: saveMode).run()
terminal.restore()
#endif
