/// RawEdit: shell scripts (sh, bash, zsh, ksh; not taken over from ThinkNodes, which has no such scanner).
///
/// Comments, strings (with the expansions inside double quotes), `$name` and `${…}`, command substitution,
/// here-documents, assignments, reserved words and built-in commands where a command is expected, function
/// names, numbers that stand alone, and the operators.
///
/// The main loop goes token by token. What it remembers lasts for one line at most: whether a command is
/// expected, whether a word begins here, and the here-documents that begin after this line. So the first
/// byte that is not white space of a line the loop reached through a plain line feed (not one after a
/// backslash, not one inside a string or a here-document) is a place to take a scan up again (`atTopLevel`).
/// `$(` and a backquote outside strings only mark the place: what is inside is scanned by the same loop.
/// Inside double quotes they are scanned by a loop of their own (the quotes inside them are other strings).
struct ShellLanguage: CodeLanguage {
    let extensions = ["sh", "bash", "zsh", "ksh", "dash", "ash", "bats", "command"]

    /// Whole file names (as they are, case matters) that are shell scripts.
    static let fileNames = [
        ".bashrc", ".bash_profile", ".bash_login", ".bash_logout", ".bash_aliases", ".profile", ".zshrc", ".zshenv",
        ".zprofile", ".zlogin", ".zlogout", ".kshrc", ".xinitrc", ".xprofile", ".xsession", ".envrc", "bashrc", "profile",
        "zshrc", "zshenv", "zprofile", "PKGBUILD", "APKBUILD",
    ]

    /// The interpreters of a `#!` line that mean a shell script.
    static let interpreters: WordSet = ["sh", "bash", "zsh", "ksh", "ksh93", "mksh", "pdksh", "dash", "ash"]

    private static let reserved: WordSet = [
        "if", "then", "elif", "else", "fi", "for", "while", "until", "do", "done", "case", "esac", "select", "function", "time",
    ]
    /// Reserved words after which a command is expected again.
    private static let opening: WordSet = ["if", "then", "elif", "else", "while", "until", "do", "time"]
    private static let builtins: WordSet = [
        "alias", "bg", "bind", "break", "builtin", "cd", "command", "compgen", "complete", "continue", "declare", "dirs",
        "disown", "echo", "enable", "eval", "exec", "exit", "export", "false", "fc", "fg", "getopts", "hash", "help", "history",
        "jobs", "kill", "let", "local", "logout", "mapfile", "popd", "printf", "pushd", "pwd", "read", "readarray", "readonly",
        "return", "set", "shift", "shopt", "source", "suspend", "test", "times", "trap", "true", "type", "typeset", "ulimit",
        "umask", "unalias", "unset", "wait", ".", ":", "[",
    ]

    /// How deep command substitutions inside double quotes are followed; deeper ones are left as string.
    private static let depthLimit = 8
    /// Here-documents that may begin on one line.
    private static let pendingLimit = 8

    private struct HereDocument {
        var delimiter: ArraySlice<UInt8>
        /// `<<-`: leading tabs of the lines do not count.
        var stripsTabs: Bool
        /// The delimiter was quoted: nothing is expanded in the body.
        var literal: Bool
    }

    /// What the main loop knows about the line it is in. All of it is as in `init` at the start of a line.
    private struct Line {
        /// A command is expected here (so a reserved word, a built-in, an assignment may come).
        var command = true
        /// A word begins here (so a `#` begins a comment).
        var wordStart = true
        /// After `NAME=`: what follows up to the next white space is the value, and a command is still expected after it.
        var assigning = false
        /// Right after the `=` of an assignment (a number may stand here).
        var valueStart = false
        /// Words to go until an `in` is a reserved word (after `for`, `case`, `select`: the third word).
        var untilIn = 0
        /// The second word of that command is a command substitution: the count is set aside until it closes.
        var held: (count: Int, depth: Int)?
        /// After `function`: the next word is a name.
        var naming = false

        /// Something that is a word, or part of one, has been scanned.
        mutating func wordPart() {
            if wordStart, untilIn > 0 { untilIn -= 1 }
            if !assigning { command = false }
            wordStart = false
            valueStart = false
            naming = false
        }

        /// After an operator that a command follows.
        mutating func commandFollows() {
            command = true
            wordStart = true
            assigning = false
            valueStart = false
            untilIn = 0
            naming = false
        }

        /// `$(` or `(`.
        mutating func opened() {
            if held != nil {
                held!.depth += 1
            } else if untilIn > 0 {
                held = (wordStart ? untilIn - 1 : untilIn, 1)
            }
            commandFollows()
        }

        /// `)`.
        mutating func closed() {
            commandFollows()
            guard let was = held else { return }
            if was.depth > 1 {
                held!.depth -= 1
            } else {
                untilIn = was.count
                held = nil
            }
        }
    }

    func scan(_ scanner: inout CodeScanner) {
        code(&scanner, closing: 0, depth: 0)
    }

    @inline(__always) private func isBlank(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "\r") || byte == 12
    }

    /// A byte that ends a word (0: the end of the source; a backquote, because it most often closes a command).
    @inline(__always) private func endsWord(_ byte: UInt8) -> Bool {
        switch byte {
        case 0, UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"), 12, UInt8(ascii: "\n"), UInt8(ascii: ";"), UInt8(ascii: "|"),
             UInt8(ascii: "&"), UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "`"):
            true
        default: false
        }
    }

    /// A byte at which the plain part of a word stops: the end of the word, or something scanned on its own.
    @inline(__always) private func endsPlain(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "'"), UInt8(ascii: "\""), UInt8(ascii: "$"), UInt8(ascii: "\\"), UInt8(ascii: "{"), UInt8(ascii: "}"):
            true
        default: endsWord(byte)
        }
    }

    /// What may follow a `$` to make an expansion.
    @inline(__always) private func expands(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "{"), UInt8(ascii: "("), UInt8(ascii: "_"), UInt8(ascii: "@"), UInt8(ascii: "*"), UInt8(ascii: "#"),
             UInt8(ascii: "?"), UInt8(ascii: "$"), UInt8(ascii: "!"), UInt8(ascii: "-"):
            true
        default: byte.isLetter || byte.isDigit
        }
    }

    /// The main loop. `closing` is 0 at the top; inside double quotes it is the byte that ends the command
    /// substitution being scanned (`)` or a backquote), which is left for the caller.
    private func code(_ scanner: inout CodeScanner, closing: UInt8, depth: Int) {
        var line = Line()
        var pending: [HereDocument] = []
        // Open parentheses inside a command substitution (to find the one that ends it).
        var parentheses = 0
        // The line was reached through a plain line feed and nothing but white space has been seen in it.
        var fresh = depth == 0

        while !scanner.atEnd {
            let byte = scanner.current, start = scanner.position
            if fresh {
                scanner.atTopLevel()
                if !byte.isSpace { fresh = false }
            }
            switch byte {
            case UInt8(ascii: "\n"):
                scanner.position += 1
                if !pending.isEmpty {
                    for document in pending { hereDocument(&scanner, document) }
                    pending.removeAll()
                }
                line = Line()
                fresh = depth == 0
            case _ where isBlank(byte):
                scanner.position += 1
                line.wordStart = true
                line.assigning = false
                line.valueStart = false
            case UInt8(ascii: "\\"):
                if scanner.peek() == UInt8(ascii: "\n") {
                    // The line goes on: nothing changes.
                    scanner.position += 2
                } else {
                    scanner.position = min(scanner.position + 2, scanner.end)
                    line.wordPart()
                }
            case UInt8(ascii: "#") where line.wordStart:
                scanner.scanLineComment()
            case UInt8(ascii: "'"):
                scanner.position += 1
                scanner.skipWhile { $0 != UInt8(ascii: "'") }
                if !scanner.atEnd { scanner.position += 1 }
                scanner.mark(.string, from: start)
                line.wordPart()
            case UInt8(ascii: "\""):
                doubleQuoted(&scanner, depth: depth)
                line.wordPart()
            case UInt8(ascii: "`"):
                if closing == byte { return }
                scanner.position += 1
                scanner.mark(.punctuation, from: start)
                line.commandFollows()
            case UInt8(ascii: "$"):
                let next = scanner.peek()
                if next == UInt8(ascii: "("), scanner.peek(2) != UInt8(ascii: "(") {
                    scanner.position += 2
                    scanner.mark(.punctuation, from: start)
                    if closing != 0 { parentheses += 1 }
                    line.opened()
                } else if next == UInt8(ascii: "'") {
                    // `$'…'`: a string with backslash escapes.
                    scanner.position += 2
                    while !scanner.atEnd, scanner.current != UInt8(ascii: "'") {
                        scanner.position += scanner.current == UInt8(ascii: "\\") ? 2 : 1
                    }
                    scanner.position = min(scanner.position + 1, scanner.end)
                    scanner.mark(.string, from: start)
                    line.wordPart()
                } else if next == UInt8(ascii: "\"") {
                    scanner.position += 1
                    scanner.mark(.string, from: start)
                    doubleQuoted(&scanner, depth: depth)
                    line.wordPart()
                } else {
                    expansion(&scanner)
                    line.wordPart()
                }
            case UInt8(ascii: "("):
                if scanner.peek() == UInt8(ascii: "(") {
                    scanner.position += 2
                    scanner.mark(.punctuation, from: start)
                    arithmetic(&scanner)
                    line.wordPart()
                } else {
                    scanner.position += 1
                    scanner.mark(.punctuation, from: start)
                    if closing != 0 { parentheses += 1 }
                    line.opened()
                }
            case UInt8(ascii: ")"):
                if closing == byte {
                    if parentheses == 0 { return }
                    parentheses -= 1
                }
                scanner.position += 1
                scanner.mark(.punctuation, from: start)
                line.closed()
            case UInt8(ascii: ";"), UInt8(ascii: "|"):
                scanner.position += 1
                scanner.mark(.punctuation, from: start)
                line.commandFollows()
            case UInt8(ascii: "&"):
                scanner.position += 1
                if scanner.current == UInt8(ascii: ">") {
                    // `&>`, `&>>`: a redirection.
                    scanner.skipWhile { $0 == UInt8(ascii: ">") }
                    scanner.mark(.punctuation, from: start)
                    line.wordStart = true
                } else {
                    scanner.mark(.punctuation, from: start)
                    line.commandFollows()
                }
            case UInt8(ascii: "<"), UInt8(ascii: ">"):
                redirection(&scanner, &pending)
                if scanner.current == UInt8(ascii: "("), scanner.position == start + 1 {
                    // `<(…)`, `>(…)`: a command.
                    scanner.position += 1
                    scanner.mark(.punctuation, from: start + 1)
                    if closing != 0 { parentheses += 1 }
                    line.opened()
                } else {
                    line.wordStart = true
                    line.valueStart = false
                }
            case UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "!"):
                scanner.position += 1
                if line.command, line.wordStart, !line.assigning, endsWord(scanner.current) {
                    // Reserved words; a command is expected after `{` and `!`.
                    scanner.mark(.keyword, from: start)
                    if byte == UInt8(ascii: "}") { line.wordPart() } else { line.wordStart = true }
                } else {
                    if byte != UInt8(ascii: "!") { scanner.mark(.punctuation, from: start) }
                    line.wordPart()
                }
            default:
                word(&scanner, &line)
            }
        }
    }

    /// The plain part of a word, from the current byte to something that ends a word or is scanned on its own.
    private func word(_ scanner: inout CodeScanner, _ line: inout Line) {
        let start = scanner.position
        let begins = line.wordStart
        let asValue = line.valueStart
        let third = begins && line.untilIn == 1
        let naming = line.naming

        // `NAME=`, `NAME+=`, `NAME[…]=` where a command is expected.
        if begins, line.command, scanner.current.isLetter || scanner.current == UInt8(ascii: "_") {
            var index = start
            while index < scanner.end, scanner.bytes[index].isWord { index += 1 }
            let name = index
            if index < scanner.end, scanner.bytes[index] == UInt8(ascii: "[") {
                // An index, on this line and not too long.
                var close = index + 1
                while close < scanner.end, close - index < 48, scanner.bytes[close] != UInt8(ascii: "]"), scanner.bytes[close] != UInt8(ascii: "\n") {
                    close += 1
                }
                if close < scanner.end, scanner.bytes[close] == UInt8(ascii: "]") { index = close + 1 }
            }
            if index < scanner.end, scanner.bytes[index] == UInt8(ascii: "+") { index += 1 }
            if index < scanner.end, scanner.bytes[index] == UInt8(ascii: "=") {
                scanner.position = name
                scanner.mark(.name, from: start)
                scanner.position = index + 1
                line.wordPart()
                line.command = true
                line.assigning = true
                line.valueStart = true
                return
            }
        }

        let wasCommand = line.command && !line.assigning
        scanner.position += 1
        scanner.skipWhile { !endsPlain($0) }
        line.wordPart()
        // Only a word that is all plain is looked at as a whole.
        guard begins || asValue, endsWord(scanner.current) else { return }
        let text = scanner.bytes[start..<scanner.position]
        if asValue {
            if isNumber(text) { scanner.mark(.number, from: start) }
        } else if naming {
            scanner.mark(.function, from: start)
            // Its body follows (`function name {`).
            line.command = true
        } else if third, text.elementsEqual("in".utf8) {
            scanner.mark(.keyword, from: start)
        } else if wasCommand {
            if text.elementsEqual("[[".utf8) {
                scanner.mark(.keyword, from: start)
            } else if ShellLanguage.reserved.contains(text) {
                scanner.mark(.keyword, from: start)
                if ShellLanguage.opening.contains(text) {
                    line.command = true
                    line.wordStart = true
                }
                if text.elementsEqual("for".utf8) || text.elementsEqual("case".utf8) || text.elementsEqual("select".utf8) { line.untilIn = 2 }
                if text.elementsEqual("function".utf8) { line.naming = true }
            } else if definesFunction(scanner) || ShellLanguage.builtins.contains(text) {
                scanner.mark(.function, from: start)
            }
        } else if text.elementsEqual("]]".utf8) {
            scanner.mark(.keyword, from: start)
        } else if isNumber(text) {
            scanner.mark(.number, from: start)
        }
    }

    /// After a word: `()` follows on the line, so the word is the name of a function.
    private func definesFunction(_ scanner: CodeScanner) -> Bool {
        var index = scanner.position
        while index < scanner.end, scanner.bytes[index] == UInt8(ascii: " ") || scanner.bytes[index] == UInt8(ascii: "\t") { index += 1 }
        guard index < scanner.end, scanner.bytes[index] == UInt8(ascii: "(") else { return false }
        index += 1
        while index < scanner.end, scanner.bytes[index] == UInt8(ascii: " ") || scanner.bytes[index] == UInt8(ascii: "\t") { index += 1 }
        return index < scanner.end && scanner.bytes[index] == UInt8(ascii: ")")
    }

    /// Digits with an optional sign and fraction, or `0x…`.
    private func isNumber(_ text: ArraySlice<UInt8>) -> Bool {
        var index = text.startIndex
        let end = text.endIndex
        if index < end, text[index] == UInt8(ascii: "-") || text[index] == UInt8(ascii: "+") { index += 1 }
        guard index < end, text[index].isDigit else { return false }
        if text[index] == UInt8(ascii: "0"), index + 2 < end, text[index + 1] | 0x20 == UInt8(ascii: "x") {
            return text[(index + 2)...].allSatisfy { $0.isHexDigit }
        }
        while index < end, text[index].isDigit { index += 1 }
        if index + 1 < end, text[index] == UInt8(ascii: "."), text[index + 1].isDigit {
            index += 1
            while index < end, text[index].isDigit { index += 1 }
        }
        return index == end
    }

    /// `"…"`, over lines; the expansions and command substitutions in it are not string.
    private func doubleQuoted(_ scanner: inout CodeScanner, depth: Int) {
        var segment = scanner.position
        scanner.position += 1
        while !scanner.atEnd {
            let byte = scanner.current
            if byte == UInt8(ascii: "\"") {
                scanner.position += 1
                break
            } else if byte == UInt8(ascii: "\\") {
                scanner.position = min(scanner.position + 2, scanner.end)
            } else if byte == UInt8(ascii: "$"), expands(scanner.peek()) {
                scanner.mark(.string, from: segment)
                if scanner.peek() == UInt8(ascii: "("), scanner.peek(2) != UInt8(ascii: "(") {
                    let open = scanner.position
                    scanner.position += 2
                    scanner.mark(.punctuation, from: open)
                    substitution(&scanner, closing: UInt8(ascii: ")"), depth: depth)
                } else {
                    expansion(&scanner)
                }
                segment = scanner.position
            } else if byte == UInt8(ascii: "`") {
                scanner.mark(.string, from: segment)
                let open = scanner.position
                scanner.position += 1
                scanner.mark(.punctuation, from: open)
                substitution(&scanner, closing: byte, depth: depth)
                segment = scanner.position
            } else {
                scanner.position += 1
            }
        }
        scanner.mark(.string, from: segment)
    }

    /// The inside of a command substitution in a string, with the byte that closes it.
    private func substitution(_ scanner: inout CodeScanner, closing: UInt8, depth: Int) {
        guard depth < ShellLanguage.depthLimit else { return }
        code(&scanner, closing: closing, depth: depth + 1)
        if scanner.current == closing {
            let close = scanner.position
            scanner.position += 1
            scanner.mark(.punctuation, from: close)
        }
    }

    /// At a `$` that is not a command substitution: `$name`, `$1`, `$@`, `${…}` (to its closing brace on the
    /// line), `$((…))`.
    private func expansion(_ scanner: inout CodeScanner) {
        let start = scanner.position
        let next = scanner.peek()
        if next == UInt8(ascii: "{") {
            scanner.position += 2
            var depth = 1
            while !scanner.atEnd, depth > 0, scanner.current != UInt8(ascii: "\n") {
                let byte = scanner.current
                if byte == UInt8(ascii: "\\") {
                    scanner.position = min(scanner.position + 2, scanner.end)
                    continue
                }
                if byte == UInt8(ascii: "{") { depth += 1 }
                if byte == UInt8(ascii: "}") { depth -= 1 }
                scanner.position += 1
            }
            scanner.mark(.name, from: start)
        } else if next == UInt8(ascii: "("), scanner.peek(2) == UInt8(ascii: "(") {
            scanner.position += 3
            scanner.mark(.punctuation, from: start)
            arithmetic(&scanner)
        } else if next.isLetter || next == UInt8(ascii: "_") {
            scanner.position += 1
            scanner.skipWhile { $0.isWord }
            scanner.mark(.name, from: start)
        } else if expands(next), next != UInt8(ascii: "(") {
            scanner.position += 2
            scanner.mark(.name, from: start)
        } else {
            scanner.position += 1
        }
    }

    /// After `((`: an arithmetic expression to its `))`. It ends with the line or at a quote at the latest
    /// (so one that is not closed, or was not arithmetic at all, does not go far). `<<` is a shift here.
    private func arithmetic(_ scanner: inout CodeScanner) {
        var depth = 0
        while !scanner.atEnd {
            let byte = scanner.current, start = scanner.position
            switch byte {
            case UInt8(ascii: "\n"), UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: "`"):
                return
            case UInt8(ascii: ")"):
                if depth == 0 {
                    scanner.position += scanner.peek() == byte ? 2 : 1
                    scanner.mark(.punctuation, from: start)
                    return
                }
                depth -= 1
                scanner.position += 1
                scanner.mark(.punctuation, from: start)
            case UInt8(ascii: "("):
                depth += 1
                scanner.position += 1
                scanner.mark(.punctuation, from: start)
            case UInt8(ascii: "$"):
                // (A command substitution in here is not followed: its parentheses are counted.)
                if scanner.peek() == UInt8(ascii: "(") { scanner.position += 1 } else { expansion(&scanner) }
            case UInt8(ascii: "\\"):
                scanner.position = min(scanner.position + 2, scanner.end)
            case _ where byte.isDigit:
                scanner.skipWhile { $0.isWord || $0 == UInt8(ascii: "#") || $0 == UInt8(ascii: ".") }
                scanner.mark(.number, from: start)
            case _ where byte.isWord:
                scanner.skipWhile { $0.isWord }
            case UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "/"), UInt8(ascii: "%"), UInt8(ascii: "<"),
                 UInt8(ascii: ">"), UInt8(ascii: "="), UInt8(ascii: "!"), UInt8(ascii: "&"), UInt8(ascii: "|"), UInt8(ascii: "^"),
                 UInt8(ascii: "~"), UInt8(ascii: "?"), UInt8(ascii: ":"), UInt8(ascii: ","), UInt8(ascii: ";"):
                scanner.position += 1
                scanner.mark(.punctuation, from: start)
            default:
                scanner.position += 1
            }
        }
    }

    /// At `<` or `>`: a redirection operator. `<<WORD` and `<<-WORD` begin a here-document after this line.
    private func redirection(_ scanner: inout CodeScanner, _ pending: inout [HereDocument]) {
        let start = scanner.position, byte = scanner.current
        scanner.position += 1
        guard byte == UInt8(ascii: "<"), scanner.current == byte else {
            // `>>`, `>&`, `>|`, `<&`, `<>`
            let next = scanner.current
            if next == UInt8(ascii: "&") || (byte == UInt8(ascii: ">") && (next == byte || next == UInt8(ascii: "|")))
                || (byte == UInt8(ascii: "<") && next == UInt8(ascii: ">"))
            {
                scanner.position += 1
            }
            scanner.mark(.punctuation, from: start)
            return
        }
        scanner.position += 1
        if scanner.current == byte {
            // `<<<`: a here-string, the word after it is an ordinary one.
            scanner.position += 1
            scanner.mark(.punctuation, from: start)
            return
        }
        let stripsTabs = scanner.current == UInt8(ascii: "-")
        if stripsTabs { scanner.position += 1 }
        scanner.mark(.punctuation, from: start)

        // The delimiter: 'WORD', "WORD", \WORD or WORD (which cannot begin with a digit: `1 << 2`).
        var index = scanner.position
        while index < scanner.end, scanner.bytes[index] == UInt8(ascii: " ") || scanner.bytes[index] == UInt8(ascii: "\t") { index += 1 }
        guard index < scanner.end else { return }
        let from = index
        let first = scanner.bytes[index]
        var delimiter = scanner.bytes[index..<index]
        var literal = true
        if first == UInt8(ascii: "'") || first == UInt8(ascii: "\"") {
            index += 1
            while index < scanner.end, scanner.bytes[index] != first, scanner.bytes[index] != UInt8(ascii: "\n") { index += 1 }
            guard index < scanner.end, scanner.bytes[index] == first else { return }
            delimiter = scanner.bytes[(from + 1)..<index]
            index += 1
        } else {
            if first == UInt8(ascii: "\\") { index += 1 } else { literal = false }
            let word = index
            while index < scanner.end, !endsPlain(scanner.bytes[index]) { index += 1 }
            delimiter = scanner.bytes[word..<index]
            guard let begin = delimiter.first, !begin.isDigit else { return }
        }
        guard !delimiter.isEmpty, pending.count < ShellLanguage.pendingLimit else { return }
        scanner.position = index
        scanner.mark(.string, from: from)
        pending.append(HereDocument(delimiter: delimiter, stripsTabs: stripsTabs, literal: literal))
    }

    /// The body of a here-document, from the start of its first line to the line that is the delimiter alone
    /// (with its line feed), or to the end. All of it is string, but for `$name` and `${…}` if the delimiter
    /// was not quoted.
    private func hereDocument(_ scanner: inout CodeScanner, _ document: HereDocument) {
        var segment = scanner.position
        while !scanner.atEnd {
            var text = scanner.position
            if document.stripsTabs {
                while text < scanner.end, scanner.bytes[text] == UInt8(ascii: "\t") { text += 1 }
            }
            var lineEnd = text
            while lineEnd < scanner.end, scanner.bytes[lineEnd] != UInt8(ascii: "\n") { lineEnd += 1 }
            // (A carriage return before the line feed does not count.)
            let last = lineEnd > text && scanner.bytes[lineEnd - 1] == UInt8(ascii: "\r") ? lineEnd - 1 : lineEnd
            if scanner.bytes[text..<last].elementsEqual(document.delimiter) {
                scanner.position = lineEnd
                scanner.mark(.string, from: segment)
                if !scanner.atEnd { scanner.position += 1 }
                return
            }
            if !document.literal {
                scanner.position = text
                while scanner.position < lineEnd {
                    let byte = scanner.current
                    if byte == UInt8(ascii: "\\") {
                        scanner.position = min(scanner.position + 2, lineEnd)
                    } else if byte == UInt8(ascii: "$"), scanner.peek() == UInt8(ascii: "{") || scanner.peek() == UInt8(ascii: "_") || scanner.peek().isLetter {
                        scanner.mark(.string, from: segment)
                        expansion(&scanner)
                        segment = scanner.position
                    } else {
                        scanner.position += 1
                    }
                }
            }
            scanner.position = min(lineEnd + 1, scanner.end)
        }
        scanner.mark(.string, from: segment)
    }
}
