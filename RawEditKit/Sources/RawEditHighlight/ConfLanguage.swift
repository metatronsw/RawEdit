/// RawEdit: a general scanner for configuration files (not taken over from ThinkNodes, which has none).
///
/// It knows no one format: it colours what the common ones share (INI, systemd units, `key = value` and
/// `key: value` files, YAML and TOML as far as that goes, Apache and nginx style directives, fstab, crontab,
/// ignore files), so a wrong guess is at worst a wrong colour.
///
/// It works line by line and carries nothing from one line to the next, so the first byte of every line
/// that is not white space is a place to take a scan up again (`atTopLevel`).
///
/// At the start of a line (after the indentation):
/// - `#` or `;`: a comment to the end of the line;
/// - `[section]`, `[[table]]`: the brackets are punctuation, the name a type;
/// - `<Tag …>`, `</Tag>`: `<`, `/`, `>` are punctuation, the first word a type;
/// - `key =` or `key:`: the key is a name; also after the `- ` of a YAML list;
/// - `Directive value`: a first word that begins with a letter and is followed by something is a keyword.
///
/// In the rest of the line: strings, numbers (with a unit of up to three letters), `true` / `no` / `null` and
/// their like, `$name` and `${name}`, punctuation, and a comment from a `#` that follows white space
/// (unless it is a colour such as `#ffcc00`). A `;` there is not a comment.
struct ConfLanguage: CodeLanguage {
    let extensions = [
        "conf", "cfg", "ini", "cnf", "properties", "env", "toml", "yaml", "yml", "desktop", "repo", "rules", "cf",
        // systemd units
        "service", "socket", "timer", "mount", "automount", "target", "path", "slice", "scope", "network", "netdev", "link",
    ]

    /// Whole file names (as they are, case matters) that are configuration files whatever their extension.
    static let fileNames = [
        "fstab", "hosts", "hosts.allow", "hosts.deny", "crontab", "sshd_config", "ssh_config", "config", "sudoers",
        "environment", "exports", "services", "protocols", "networks", "shells", "inittab", "modules", "locale.gen",
        "sources.list", "nanorc", ".nanorc", ".gitconfig", ".gitignore", ".gitattributes", ".gitmodules", ".editorconfig",
        ".npmrc", ".curlrc", ".wgetrc", ".inputrc", ".dockerignore", ".env",
    ]
    /// A file name that begins with one of these is a configuration file as well (`.env.local`).
    static let fileNamePrefixes = [".env."]

    /// A key or a directive longer than this is left alone: nothing at the start of a line is decided by
    /// what is further away than this (see `Colouring.margin` in the editor).
    private static let longestKey = 48

    private static let constants: WordSet = ["true", "false", "yes", "no", "on", "off", "null", "none"]

    func scan(_ scanner: inout CodeScanner) {
        while !scanner.atEnd {
            // Indentation and empty lines.
            scanner.skipWhile { $0.isSpace }
            guard !scanner.atEnd else { break }
            scanner.atTopLevel()
            let inTag = lineStart(&scanner)
            value(&scanner, inTag: inTag)
        }
    }

    @inline(__always) private func isKeyByte(_ byte: UInt8) -> Bool {
        byte.isWord || byte == UInt8(ascii: "-") || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "/")
    }

    @inline(__always) private func isLineEnd(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") || byte == 0
    }

    /// What a line begins with; leaves the rest of the line to `value`. True if the line is an Apache
    /// style tag, in which `>` is punctuation.
    private func lineStart(_ scanner: inout CodeScanner) -> Bool {
        let start = scanner.position
        switch scanner.current {
        case UInt8(ascii: "#"), UInt8(ascii: ";"):
            scanner.scanLineComment()
            return false
        case UInt8(ascii: "["):
            section(&scanner)
            return false
        case UInt8(ascii: "<"):
            let slash = scanner.peek() == UInt8(ascii: "/") ? 1 : 0
            guard scanner.peek(1 + slash).isLetter else { return false }
            scanner.position += 1 + slash
            scanner.mark(.punctuation, from: start)
            let name = scanner.position
            scanner.skipWhile { $0.isWord || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: ":") }
            scanner.mark(.type, from: name)
            return true
        default:
            break
        }
        // The items of a YAML list: what follows the dash may be a key, but not a directive.
        var directive = true
        while scanner.current == UInt8(ascii: "-"), scanner.peek() == UInt8(ascii: " ") || scanner.peek() == UInt8(ascii: "\t") {
            scanner.position += 1
            scanner.skipWhile { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }
            directive = false
        }
        let word = scanner.position
        var end = word
        while end < scanner.end, end - word <= ConfLanguage.longestKey, isKeyByte(scanner.bytes[end]) { end += 1 }
        guard end > word, end - word <= ConfLanguage.longestKey else { return false }
        var next = end
        while next < scanner.end, scanner.bytes[next] == UInt8(ascii: " ") || scanner.bytes[next] == UInt8(ascii: "\t") { next += 1 }
        let after = next < scanner.end ? scanner.bytes[next] : 0
        // A colon only separates if white space or the end of the line follows (`http://…` is not a key).
        let follows = next + 1 < scanner.end ? scanner.bytes[next + 1] : 0
        if after == UInt8(ascii: "=") || (after == UInt8(ascii: ":") && (follows.isSpace || follows == 0)) {
            scanner.position = end
            scanner.mark(.name, from: word)
            scanner.position = next + 1
            scanner.mark(.punctuation, from: next)
        } else if directive, scanner.bytes[word].isLetter, next > end, !isLineEnd(after) {
            scanner.position = end
            scanner.mark(.keyword, from: word)
        }
        return false
    }

    /// `[section]`, `[[table]]`, `[remote "origin"]`. Something else in brackets (a list, which has commas,
    /// or brackets that do not close on the line) is left to `value`.
    private func section(_ scanner: inout CodeScanner) {
        let start = scanner.position
        let double = scanner.peek() == UInt8(ascii: "[")
        let name = start + (double ? 2 : 1)
        var close = name
        let limit = min(scanner.end, name + ConfLanguage.longestKey)
        while close < limit, scanner.bytes[close] != UInt8(ascii: "]") {
            let byte = scanner.bytes[close]
            if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: ",") || byte == UInt8(ascii: "[") { return }
            close += 1
        }
        guard close < limit, close > name else { return }
        if double, !(close + 1 < scanner.end && scanner.bytes[close + 1] == UInt8(ascii: "]")) { return }
        scanner.position = name
        scanner.mark(.punctuation, from: start)
        while scanner.position < close {
            let from = scanner.position
            if scanner.current == UInt8(ascii: "\"") {
                scanner.position += 1
                while scanner.position < close, scanner.current != UInt8(ascii: "\"") { scanner.position += 1 }
                if scanner.position < close { scanner.position += 1 }
                scanner.mark(.string, from: from)
            } else if scanner.current.isSpace {
                scanner.position += 1
            } else {
                while scanner.position < close, scanner.current != UInt8(ascii: "\""), !scanner.current.isSpace { scanner.position += 1 }
                scanner.mark(.type, from: from)
            }
        }
        scanner.position = close + (double ? 2 : 1)
        scanner.mark(.punctuation, from: close)
    }

    /// The rest of a line, with the line feed that ends it.
    private func value(_ scanner: inout CodeScanner, inTag: Bool) {
        // A number, a constant, a string only begin where a word does.
        var wordStart = true
        while !scanner.atEnd {
            let byte = scanner.current, start = scanner.position
            switch byte {
            case UInt8(ascii: "\n"):
                scanner.position += 1
                return
            case _ where byte.isSpace:
                scanner.position += 1
                wordStart = true
                continue
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                if wordStart { scanner.scanString() } else { scanner.position += 1 }
            case UInt8(ascii: "#"):
                if let length = colourLength(scanner) {
                    scanner.position += 1 + length
                    scanner.mark(.number, from: start)
                } else if start > 0, scanner.bytes[start - 1].isSpace {
                    scanner.scanLineComment()
                } else {
                    scanner.position += 1
                }
            case UInt8(ascii: "$"):
                variable(&scanner)
            case UInt8(ascii: "="), UInt8(ascii: ":"), UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "["), UInt8(ascii: "]"),
                 UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: "("):
                scanner.position += 1
                if byte != UInt8(ascii: "(") { scanner.mark(.punctuation, from: start) }
                wordStart = true
                continue
            case UInt8(ascii: ">") where inTag:
                scanner.position += 1
                scanner.mark(.punctuation, from: start)
            case _ where isKeyByte(byte) || byte == UInt8(ascii: "+"):
                if wordStart, let length = numberLength(scanner) {
                    scanner.position += length
                    scanner.mark(.number, from: start)
                } else {
                    scanner.position += 1
                    scanner.skipWhile { isKeyByte($0) }
                    if wordStart, scanner.position - start <= 5,
                        ConfLanguage.constants.contains(asciiLowercased(scanner.bytes[start..<scanner.position])[...])
                    {
                        scanner.mark(.keyword, from: start)
                    }
                }
            default:
                scanner.position += 1
            }
            wordStart = false
        }
    }

    /// `$name`, `${name}` (to the closing brace on the line).
    private func variable(_ scanner: inout CodeScanner) {
        let start = scanner.position
        scanner.position += 1
        if scanner.current == UInt8(ascii: "{") {
            var close = scanner.position + 1
            while close < scanner.end, scanner.bytes[close] != UInt8(ascii: "}"), scanner.bytes[close] != UInt8(ascii: "\n") { close += 1 }
            guard close < scanner.end, scanner.bytes[close] == UInt8(ascii: "}") else { return }
            scanner.position = close + 1
            scanner.mark(.name, from: start)
        } else if scanner.current.isLetter || scanner.current == UInt8(ascii: "_") {
            scanner.skipWhile { $0.isWord }
            scanner.mark(.name, from: start)
        }
    }

    /// At a `#`: the number of hexadecimal digits after it if they make a colour (3, 4, 6 or 8 of them, then
    /// the end of the word).
    private func colourLength(_ scanner: CodeScanner) -> Int? {
        var index = scanner.position + 1
        while index < scanner.end, index - scanner.position <= 9, scanner.bytes[index].isHexDigit { index += 1 }
        let length = index - scanner.position - 1
        guard length == 3 || length == 4 || length == 6 || length == 8 else { return nil }
        if index < scanner.end, isKeyByte(scanner.bytes[index]) { return nil }
        return length
    }

    /// At the start of a word: its length if all of it is a number. Digits and dots after an optional sign,
    /// then a unit of up to three letters or `%` (`10M`, `30s`, `0644`, `1.2.3`, `127.0.0.1`), or `0x…`.
    private func numberLength(_ scanner: CodeScanner) -> Int? {
        let bytes = scanner.bytes, end = scanner.end
        var index = scanner.position
        if bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") { index += 1 }
        guard index < end, bytes[index].isDigit else { return nil }
        if bytes[index] == UInt8(ascii: "0"), index + 2 < end, bytes[index + 1] | 0x20 == UInt8(ascii: "x"), bytes[index + 2].isHexDigit {
            index += 2
            while index < end, bytes[index].isHexDigit { index += 1 }
        } else {
            while index < end, bytes[index].isDigit || (bytes[index] == UInt8(ascii: ".") && index + 1 < end && bytes[index + 1].isDigit) {
                index += 1
            }
            if index < end, bytes[index] == UInt8(ascii: "%") {
                index += 1
            } else {
                var letters = 0
                while index < end, letters < 3, bytes[index].isLetter {
                    index += 1
                    letters += 1
                }
            }
        }
        // The word must end here; a slash may follow (`10.0.0.0/8`), a colon as well (`127.0.0.1:80`).
        if index < end, bytes[index].isWord || bytes[index] == UInt8(ascii: "-") || bytes[index] == UInt8(ascii: ".") { return nil }
        return index - scanner.position
    }
}
