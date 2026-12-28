import Foundation
import RawEditCore
import RawEditEditor

/// What was asked for when starting: files and options. The same for every front end.
public struct LaunchOptions {
    public var paths: [String] = []
    public var startLine: Int?
    public var startHex = false
    public var showInvisibles = true
    public var lock = false
    public var saveMode = SaveMode.inPlace
    public var encoding = TextEncoding.utf8
    public var wrap = WrapMode.word
    public var wrapColumn: Int?
    public var bufferScreens: Int?
    /// Syntax colouring, by the file's extension.
    public var syntaxColors = true

    public init() {}

    public enum Outcome {
        case run(LaunchOptions)
        /// --help was asked for.
        case help
        case failure(String)
    }

    public static let usage = """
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
          --no-color         no syntax colours (otherwise by file extension: JSON,
                             XML, HTML, CSS; JavaScript, Swift, Markdown up to 256 KB)
          --help

        """

    /// Reads command-line arguments (without the program name). With `lenient`,
    /// options that are not ours are skipped instead of refused (a graphical app
    /// is handed some by the system).
    public static func parse(_ arguments: [String], lenient: Bool = false) -> Outcome {
        var options = LaunchOptions()
        var rest = arguments
        while !rest.isEmpty {
            let argument = rest.removeFirst()
            var missing = false
            func value() -> String {
                guard !rest.isEmpty else {
                    missing = true
                    return ""
                }
                return rest.removeFirst()
            }
            switch argument {
            case "--help", "-h":
                return .help
            case "--hex": options.startHex = true
            case "--hide-invisibles": options.showInvisibles = false
            case "--lock": options.lock = true
            case "--safe-save": options.saveMode = .safeRewrite
            case "--no-color": options.syntaxColors = false
            case "--encoding":
                let name = value()
                guard !missing else { return .failure("\(argument) needs a value") }
                guard let chosen = TextEncoding(rawValue: name.lowercased()) else { return .failure("unknown encoding \(name)") }
                options.encoding = chosen
            case "--wrap":
                let name = value()
                guard !missing else { return .failure("\(argument) needs a value") }
                guard let chosen = WrapMode(rawValue: name.lowercased()) else { return .failure("unknown wrap mode \(name)") }
                options.wrap = chosen
            case "--wrap-column":
                guard let column = Int(value()), column > 0 else { return .failure("--wrap-column needs a positive number") }
                options.wrapColumn = column
            case "--buffer":
                guard let screens = Int(value()), (0...1000).contains(screens) else {
                    return .failure("--buffer needs a number from 0 to 1000")
                }
                options.bufferScreens = screens
            default:
                if argument.hasPrefix("+"), let line = Int(argument.dropFirst()) {
                    options.startLine = line
                } else if argument.hasPrefix("--") {
                    if !lenient { return .failure("unknown option \(argument)\n\n" + usage) }
                } else if argument.hasPrefix("-"), lenient {
                    // "-Name value" pairs that the system passes to graphical apps.
                    if !rest.isEmpty { rest.removeFirst() }
                } else {
                    options.paths.append(argument)
                }
            }
        }
        return .run(options)
    }

    /// Opens `path` (an existing file, or a new one that is created on its first
    /// save; nil for an unnamed document) with these options.
    public func makeSession(path: String?) throws -> Session {
        let document: Document
        if let path, FileManager.default.fileExists(atPath: path) {
            document = try Document(path: path, options: .init(lock: lock))
        } else if let path {
            document = Document(newFileAt: path)
        } else {
            document = Document()
        }
        let editor = Editor(document: document)
        editor.encoding = encoding
        editor.wrap = wrap
        editor.wrapColumn = wrapColumn
        if let bufferScreens { editor.bufferScreens = bufferScreens }
        editor.showInvisibles = showInvisibles
        editor.usesSyntaxColours = syntaxColors
        editor.chooseLanguage(forPath: path)
        if startHex {
            try editor.setMode(.hex)
            editor.overwrite = true
        }
        return Session(document: document, editor: editor, saveMode: saveMode, startLine: startLine)
    }
}
