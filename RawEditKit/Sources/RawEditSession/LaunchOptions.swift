import Foundation
import RawEditCore
import RawEditEditor

/// What was asked for when starting: files and options. The same for every front end.
public struct LaunchOptions {
    public var paths: [String] = []
    public var startLine: Int?
    public var startHex = false
    public var showInvisibles = true
    public var lineNumbers = true
	/// Rows past the end of the document are marked with a `~`.
	public var tildes = true
    public var lock = false
    public var saveMode = SaveMode.inPlace
    /// Whether the file is read into memory: by its size, always, or never.
    public var memory = Document.Options.Memory.automatic
    /// The largest file, in bytes, that is read into memory when its size decides.
    public var memoryLimit = Document.defaultMemoryLimit
    public var encoding = TextEncoding.utf8
    public var wrap = WrapMode.word
    public var wrapColumn: Int?
    public var bufferScreens: Int?
    /// Syntax colouring, by the file's extension.
    public var syntaxColors = true
    /// Every edit is written at once to a journal beside the file.
    public var journal = true

	/// Finding does not tell upper from lower case.
	public var ignoreCase = false
	/// What is searched for is read as a regular expression.
	public var regex = false

	// From the settings; no option of the command line sets these.
	public var tabWidth = 4
	public var indentsWithSpaces = false
	public var autosave = Session.Autosave()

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
          --no-line-numbers  text view without the column of line numbers
                             (Ctrl-T switches)
          --no-tildes        no ~ in front of the empty rows past the end
          --lock             hold an exclusive lock on the file while it is open
          --safe-save        saves that must move data write a new copy instead of
                             shifting it inside the file (needs free disk space)
          --memory           read the whole file into memory, whatever its size
          --no-memory        never read the whole file into memory
          --memory-limit SIZE
                             read files up to SIZE into memory (default 10M).
                             SIZE is in bytes, or with K, M or G: 64M; 0 means
                             none. MEM in the status line marks a file that is
                             in memory. Of these three options the last one
                             given counts.
          --encoding NAME    utf8 (default), latin1, latin2, windows1250, windows1252
          --wrap MODE        word (default), character, none
          --wrap-column N    wrap at column N instead of the window edge
          --buffer N         keep N screens of text ready before and after the
                             visible part (default 3)
          --ignore-case      find text in upper or lower case alike
          --regex            find by regular expressions; when replacing, $1 is what
                             the first ( ) matched (Alt-R switches)
          --no-color         no syntax colours (otherwise by file extension, name
                             or #! line: JSON, XML, HTML, CSS, Markdown, shell
                             scripts, configuration files; JavaScript, Swift up
                             to 256 KB)
          --no-journal       do not keep an edit journal. With it (the default)
                             every edit is written at once to NAME.rawedit-journal
                             beside the file: after a crash the unsaved edits can
                             be brought back, and a save that was interrupted is
                             finished. It is removed on saving and on closing.
          --help

        What holds without options is read from ~/.config/rawedit/config.json (or the
        file that $RAWEDIT_CONFIG names), if there is one: tab width, memory, saving by
        itself, keys and more. The macOS app writes it.

        """

    /// Reads command-line arguments (without the program name). With `lenient`,
    /// options that are not ours are skipped instead of refused (a graphical app
    /// is handed some by the system). `settings` is what holds where no option says otherwise.
    public static func parse(_ arguments: [String], lenient: Bool = false, settings: Settings = Settings()) -> Outcome {
        var options = LaunchOptions(settings)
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
            case "--no-line-numbers": options.lineNumbers = false
			case "--no-tildes": options.tildes = false
            case "--lock": options.lock = true
            case "--safe-save": options.saveMode = .safeRewrite
            // Each of these three says all there is to say about memory: the last one counts.
            case "--memory": options.memory = .always
            case "--no-memory": options.memory = .never
            case "--memory-limit":
                let text = value()
                guard !missing else { return .failure("\(argument) needs a value") }
                guard let size = byteSize(text) else {
                    return .failure("--memory-limit needs a size in bytes, or with K, M or G (as in 64M), not \(text)")
                }
                options.memory = size == 0 ? .never : .automatic
                if size > 0 { options.memoryLimit = size }
			case "--ignore-case": options.ignoreCase = true
			case "--regex": options.regex = true
            case "--no-color": options.syntaxColors = false
            case "--no-journal": options.journal = false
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

    /// A size as typed for an option: a number of bytes, or one followed by K, M or G
    /// (times 1024, 1024², 1024³; in either case, "KB" and "KiB" mean the same as "K").
    /// Fractions are allowed with a unit ("1.5G"). Nil if it is not a size.
    public static func byteSize(_ text: String) -> Int? {
        var digits = text.trimmingCharacters(in: .whitespaces).lowercased()
        var factor = 1.0
        for (unit, power) in [("k", 1.0), ("m", 2.0), ("g", 3.0)] {
            for suffix in [unit + "ib", unit + "b", unit] where digits.hasSuffix(suffix) && factor == 1 {
                digits.removeLast(suffix.count)
                factor = pow(1024, power)
            }
        }
        // Only plain digits, with one point at most: no sign, no exponent, no "inf".
        let parts = digits.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= (factor == 1 ? 1 : 2),
            parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } }),
            let number = Double(digits)
        else { return nil }
        let bytes = number * factor
        guard bytes < 0x1p62 else { return nil }
        return Int(bytes)
    }

    /// A size the way `byteSize` reads it: "10M", "64K", or plain bytes.
    public static func sizeText(_ bytes: Int) -> String {
        for (unit, shift) in [("G", 30), ("M", 20), ("K", 10)] where bytes >= 1 << shift && bytes % (1 << shift) == 0 {
            return "\(bytes >> shift)\(unit)"
        }
        return "\(bytes)"
    }

    /// Opens `path` (an existing file, or a new one that is created on its first
    /// save; nil for an unnamed document) with these options.
    public func makeSession(path: String?) throws -> Session {
        let document: Document
        let how = Document.Options(lock: lock, memory: memory, memoryLimit: memoryLimit, journal: journal)
        if let path, FileManager.default.fileExists(atPath: path) {
            document = try Document(path: path, options: how)
        } else if let path {
            document = Document(newFileAt: path, options: how)
        } else {
            document = Document(options: how)
        }
        let editor = Editor(document: document)
        editor.encoding = encoding
        editor.wrap = wrap
        editor.wrapColumn = wrapColumn
        if let bufferScreens { editor.bufferScreens = bufferScreens }
        editor.showInvisibles = showInvisibles
        editor.showLineNumbers = lineNumbers
		editor.showEndMarks = tildes
        editor.usesSyntaxColours = syntaxColors
		editor.setIndentation(width: tabWidth, spaces: indentsWithSpaces)
        editor.chooseLanguage(forPath: path)
        if startHex {
            try editor.setMode(.hex)
            editor.overwrite = true
        }
		let session = Session(document: document, editor: editor, saveMode: saveMode, startLine: startLine)
		session.ignoresCase = ignoreCase
		session.autosave = autosave
		if regex { session.searchSyntax = .regularExpression }
		return session
    }
}
