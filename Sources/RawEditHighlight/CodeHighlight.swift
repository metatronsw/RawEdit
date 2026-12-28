/// Syntax colouring: a small scanner of its own, taken over from the ThinkNodes project (ThinkCore/Highlight).
/// What RawEdit does not need (the HTML output) is left out, and the scanner records where a scan can be
/// taken up again (`restarts`); otherwise the sources are the same, with their original comments.
///
/// Kódszínezés: saját, könnyű elemző. Nem nyelvtani elemzés: megjegyzés, szöveg, szám, kulcsszó, név szintjén
/// színez; a tévedés legfeljebb rossz szín, a fájl tartalmát nem érinti.
///
/// A szabványkönyvtáron kívül semmit nem használ (Foundation sincs).
///
/// Új nyelv: egy fájl ebben a mappában (`CodeLanguage`), és egy eset a `CodeLanguageKind` felsorolásban.

/// Színkategóriák.
public enum CodeTokenKind: String, Sendable, CaseIterable {
    case comment = "c"
    case string = "s"
    case number = "n"
    case keyword = "k"
    /// Tulajdonság- vagy kulcsnév (JSON kulcs, CSS tulajdonság).
    case name = "p"
    /// Típus jellegű név (CSS szelektor; később: Swift típus, HTML elem).
    case type = "t"
    case function = "f"
    case punctuation = "o"
}

public struct CodeToken: Equatable, Sendable {
    public var kind: CodeTokenKind
    /// UTF-8 bájtpozíciók a forrásban.
    public var range: Range<Int>

    public init(kind: CodeTokenKind, range: Range<Int>) {
        self.kind = kind
        self.range = range
    }
}

/// Egy nyelv elemzője: a forrás bájtjait olvassa, és a színezett szakaszokat a `scanner`-be írja.
/// Amit nem jelöl meg, az a doboz szövegszínével jelenik meg.
public protocol CodeLanguage: Sendable {
    /// Kisbetűs kiterjesztések, pont nélkül.
    var extensions: [String] { get }
    func scan(_ scanner: inout CodeScanner)
}

/// A nyelvek közös olvasója. Bájtokon dolgozik: a nyelvek minden jele ASCII, a 0x80 fölötti bájt névkarakternek
/// számít, így a szakaszhatárok sosem vágnak ketté UTF-8 karaktert.
public struct CodeScanner {
    public let bytes: [UInt8]
    public var position = 0
    public private(set) var tokens: [CodeToken] = []

    /// Az olvasás vége: a forrás vége, beágyazott nyelvnél (HTML-ben `<script>`, `<style>`) a beágyazott rész vége.
    public private(set) var end: Int

    /// Ennyi bájt olvasható még újra sikertelen próba után (le nem zárt JSX-címke, reguláris kifejezés, kiemelés, link).
    /// Ha elfogyott, a próbák azonnal sikertelenek: a színezés ideje így a forrás hosszával arányos (SECURITY.md H3).
    public private(set) var steps: Int

    /// RawEdit: places where the outermost language stood at the top of its main loop with nothing carried
    /// over from before, so that scanning from there on its own gives the same tokens as going on from here.
    /// At most one per `restartSpacing` bytes, and never on white space (what was scanned before such a place
    /// never looked past it). Only languages whose main loop keeps no state report any (`atTopLevel`).
    public private(set) var restarts: [Int] = []
    public static let restartSpacing = 256
    private var nextRestart = 0
    private var nesting = 0

    /// RawEdit: called by a language at the top of its main loop if that loop keeps no state between rounds.
    @inline(__always) public mutating func atTopLevel() {
        if position >= nextRestart, nesting == 0, position < end, !bytes[position].isSpace {
            restarts.append(position)
            nextRestart = position + CodeScanner.restartSpacing
        }
    }

    public init(_ text: String, steps: Int? = nil) {
        self.init(bytes: Array(text.utf8), steps: steps)
    }

    /// A forrás UTF-8 bájtjaiból (a böngészős határfelület így adja át, szöveg létrehozása nélkül).
    public init(bytes: [UInt8], steps: Int? = nil) {
        self.bytes = bytes
        end = bytes.count
        self.steps = steps ?? CodeHighlight.stepLimit(bytes.count)
    }

    /// Van-e még keret előreolvasó próbára.
    public var mayTry: Bool { steps > 0 }
    /// Sikertelen próba: `count` bájtot újra kell olvasni.
    public mutating func spend(_ count: Int) { steps -= max(1, count) }

    /// Beágyazott nyelv: a `limit` pozícióig a másik nyelv elemzője olvas, utána az olvasó ott folytatja.
    public mutating func scan<Language: CodeLanguage>(_ language: Language, until limit: Int) {
        let outer = end
        end = max(position, min(limit, outer))
        nesting += 1
        language.scan(&self)
        nesting -= 1
        position = end
        end = outer
    }

    /// A következő nem szóköz bájt az aktuális pozíciótól (0 a végén).
    public var nextSignificant: UInt8 {
        var index = position
        while index < end, bytes[index].isSpace { index += 1 }
        return index < end ? bytes[index] : 0
    }

    public var atEnd: Bool { position >= end }
    /// Az aktuális bájt, a végén 0.
    public var current: UInt8 { position < end ? bytes[position] : 0 }
    public func peek(_ offset: Int = 1) -> UInt8 {
        let index = position + offset
        return index >= 0 && index < end ? bytes[index] : 0
    }

    public func starts(with text: StaticString, at index: Int? = nil) -> Bool {
        let start = index ?? position
        guard start + text.utf8CodeUnitCount <= end else { return false }
        return text.withUTF8Buffer { buffer in
            for offset in 0..<buffer.count where bytes[start + offset] != buffer[offset] { return false }
            return true
        }
    }

    /// Szakasz megjelölése `start`-tól az aktuális pozícióig; az azonos fajtájú szomszédok összeolvadnak.
    public mutating func mark(_ kind: CodeTokenKind, from start: Int) {
        guard start < position else { return }
        if let last = tokens.last, last.kind == kind, last.range.upperBound == start {
            tokens[tokens.count - 1].range = last.range.lowerBound..<position
        } else {
            tokens.append(CodeToken(kind: kind, range: start..<position))
        }
    }

    /// Visszaállítási pont (próbaolvasás, pl. JSX-elem): a hely, a szakaszok száma és az utolsó vége (a `mark` összevonhat).
    public struct Checkpoint { let position: Int, count: Int, end: Int }
    public func checkpoint() -> Checkpoint { Checkpoint(position: position, count: tokens.count, end: tokens.last?.range.upperBound ?? 0) }
    public mutating func restore(_ saved: Checkpoint) {
        position = saved.position
        tokens.removeLast(tokens.count - saved.count)
        if saved.count > 0 { tokens[saved.count - 1].range = tokens[saved.count - 1].range.lowerBound..<saved.end }
    }

    /// Az utoljára megjelölt, `start`-nál kezdődő szakasz átsorolása (pl. a szövegről utólag derül ki, hogy kulcs).
    public mutating func relabelLast(_ kind: CodeTokenKind, from start: Int) {
        guard let last = tokens.last, last.range.upperBound == position, last.range.lowerBound <= start else { return }
        tokens.removeLast()
        if last.range.lowerBound < start { tokens.append(CodeToken(kind: last.kind, range: last.range.lowerBound..<start)) }
        tokens.append(CodeToken(kind: kind, range: start..<position))
    }

    public mutating func skipWhile(_ matches: (UInt8) -> Bool) {
        while position < end, matches(bytes[position]) { position += 1 }
    }

    /// Idézőjeles szöveg a záró jelig (vagy a sor végéig, ha nincs lezárva); `\` a következő bájtot védi.
    public mutating func scanString(as kind: CodeTokenKind = .string) {
        let start = position, quote = current
        position += 1
        while position < end {
            let byte = bytes[position]
            if byte == UInt8(ascii: "\\"), position + 1 < end, bytes[position + 1] != UInt8(ascii: "\n") { position += 2; continue }
            if byte == UInt8(ascii: "\n") { break }
            position += 1
            if byte == quote { break }
        }
        mark(kind, from: start)
    }

    /// `/* … */` megjegyzés; lezáratlanul a fájl végéig tart.
    public mutating func scanBlockComment() {
        let start = position
        position += 2
        while position < end, !(bytes[position] == UInt8(ascii: "*") && peek() == UInt8(ascii: "/")) { position += 1 }
        position = min(position + 2, end)
        mark(.comment, from: start)
    }

    /// `// …` megjegyzés a sor végéig.
    public mutating func scanLineComment() {
        let start = position
        skipWhile { $0 != UInt8(ascii: "\n") }
        mark(.comment, from: start)
    }
}

public extension UInt8 {
    var isDigit: Bool { self >= 48 && self <= 57 }
    var isLetter: Bool { (self | 0x20) >= 97 && (self | 0x20) <= 122 }
    var isHexDigit: Bool { isDigit || ((self | 0x20) >= 97 && (self | 0x20) <= 102) }
    var isSpace: Bool { self == 32 || self == 9 || self == 10 || self == 13 || self == 12 }
    /// Névkarakter: betű, szám, `_`, vagy nem ASCII bájt.
    var isWord: Bool { isLetter || isDigit || self == 95 || self >= 0x80 }
}

/// ASCII-kisbetűs másolat (a nem ASCII bájt változatlan): a címke-, attribútum- és nyelvnevek, a kiterjesztés összevetéséhez.
/// Ezek a nevek ASCII-k; a Unicode-kisbetűsítés (és a hozzá tartozó karaktertáblák) a magban nem kell.
func asciiLowercased<Bytes: Sequence>(_ bytes: Bytes) -> [UInt8] where Bytes.Element == UInt8 {
    bytes.map { $0 >= 65 && $0 <= 90 ? $0 | 0x20 : $0 }
}

extension Array where Element == UInt8 {
    /// A bájtok pontosan a megadott (ASCII) szöveget adják-e.
    func equals(_ text: StaticString) -> Bool {
        count == text.utf8CodeUnitCount && hasPrefix(text)
    }
    func hasPrefix(_ text: StaticString) -> Bool {
        guard count >= text.utf8CodeUnitCount else { return false }
        return text.withUTF8Buffer { buffer in
            for offset in 0..<buffer.count where self[offset] != buffer[offset] { return false }
            return true
        }
    }
    /// Előfordul-e bennük a megadott (ASCII) szöveg.
    func contains(_ text: StaticString) -> Bool {
        let length = text.utf8CodeUnitCount
        guard length > 0, count >= length else { return length == 0 }
        return text.withUTF8Buffer { buffer in
            for start in 0...(count - length) {
                var matches = true
                for offset in 0..<length where self[start + offset] != buffer[offset] { matches = false; break }
                if matches { return true }
            }
            return false
        }
    }
}

/// Szavak (kulcsszavak) halmaza bájtokon: a keresés a forrás bájtszeletével megy, szöveg létrehozása és
/// Unicode-összevetés nélkül. A szavak ASCII-k, így a bájtonkénti egyezés ugyanazt adja, mint a szövegek egyezése.
struct WordSet: ExpressibleByArrayLiteral, Sendable {
    private var words: [[UInt8]] = []
    /// Nyílt címzésű tábla: a szó sorszáma + 1; 0: üres hely. (A hash 32 bites: a hely a maszkolás után válik egésszé,
    /// mert a 32 bites WebAssemblyben a teljes érték nem fér előjeles egészbe.)
    private var slots: [Int32]
    private let mask: Int

    init(arrayLiteral elements: StaticString...) {
        var size = 8
        while size < elements.count * 4 { size <<= 1 }
        slots = [Int32](repeating: 0, count: size)
        mask = size - 1
        for element in elements {
            let word = element.withUTF8Buffer { Array($0) }
            words.append(word)
            var slot = Int(Self.hash(word[...]) & UInt32(mask))
            while slots[slot] != 0 { slot = (slot + 1) & mask }
            slots[slot] = Int32(words.count)
        }
    }

    /// FNV-1a a szó bájtjain.
    @inline(__always) private static func hash(_ word: ArraySlice<UInt8>) -> UInt32 {
        var value: UInt32 = 0x811C_9DC5
        for byte in word { value = (value ^ UInt32(byte)) &* 0x0100_0193 }
        return value
    }

    func contains(_ word: ArraySlice<UInt8>) -> Bool {
        if word.isEmpty { return false }
        var slot = Int(Self.hash(word) & UInt32(mask))
        while slots[slot] != 0 {
            if words[Int(slots[slot]) - 1].elementsEqual(word) { return true }
            slot = (slot + 1) & mask
        }
        return false
    }
}

/// A színezett nyelvek zárt listája. A beágyazott nyelv is ilyen érték (HTML `<script>` / `<style>` és attribútumok,
/// Markdown-kerítés). Új nyelv felvétele: egy új eset, a kiterjesztései és az elemzője.
public enum CodeLanguageKind: CodeLanguage, CaseIterable, Sendable {
    case json, css, javaScript, jsx, swift, html, xml, markdown
    /// RawEdit: languages of its own (configuration files, shell scripts).
    case conf, shell

    /// RawEdit: the language's scanner reports places to take a scan up again (`CodeScanner.restarts`), so a
    /// part of a file can be scanned without what comes before it. The others only work from the start of the file.
    public var isRestartable: Bool {
        switch self {
        case .json, .css, .html, .xml, .conf, .shell: true
        case .javaScript, .jsx, .swift, .markdown: false
        }
    }

    public var extensions: [String] {
        switch self {
        case .json: JSONLanguage().extensions
        case .css: CSSLanguage().extensions
        case .javaScript: JavaScriptLanguage().extensions
        case .jsx: JavaScriptLanguage.jsx.extensions
        case .swift: SwiftLanguage().extensions
        case .html: HTMLLanguage().extensions
        case .xml: HTMLLanguage.xml.extensions
        case .markdown: MarkdownLanguage().extensions
        case .conf: ConfLanguage().extensions
        case .shell: ShellLanguage().extensions
        }
    }

    /// RawEdit: whole file names (as they are, case matters) that tell the language whatever the extension.
    public var fileNames: [String] {
        switch self {
        case .conf: ConfLanguage.fileNames
        case .shell: ShellLanguage.fileNames
        default: []
        }
    }

    /// RawEdit: a file whose name begins with one of these is in this language as well.
    public var fileNamePrefixes: [String] {
        switch self {
        case .conf: ConfLanguage.fileNamePrefixes
        default: []
        }
    }

    public func scan(_ scanner: inout CodeScanner) {
        switch self {
        case .json: JSONLanguage().scan(&scanner)
        case .css: CSSLanguage().scan(&scanner)
        case .javaScript: JavaScriptLanguage().scan(&scanner)
        case .jsx: JavaScriptLanguage.jsx.scan(&scanner)
        case .swift: SwiftLanguage().scan(&scanner)
        case .html: HTMLLanguage().scan(&scanner)
        case .xml: HTMLLanguage.xml.scan(&scanner)
        case .markdown: MarkdownLanguage().scan(&scanner)
        case .conf: ConfLanguage().scan(&scanner)
        case .shell: ShellLanguage().scan(&scanner)
        }
    }
}

public enum CodeHighlight {
    /// A kiterjesztések (kisbetűs bájtok) és a nyelvük.
    private static let byExtension: [(ext: [UInt8], language: CodeLanguageKind)] =
        CodeLanguageKind.allCases.flatMap { language in language.extensions.map { (Array($0.utf8), language) } }

    /// A kiterjesztés nyelve (kis- és nagybetűtől függetlenül), vagy nil.
    public static func language(for ext: String) -> CodeLanguageKind? { language(forExtension: Array(ext.utf8)) }
    public static func language(forExtension ext: [UInt8]) -> CodeLanguageKind? {
        let wanted = asciiLowercased(ext)
        return byExtension.first { $0.ext == wanted }?.language
    }

    /// RawEdit: the whole file names and the beginnings of file names that tell a language.
    private static let byName: [(name: [UInt8], language: CodeLanguageKind)] =
        CodeLanguageKind.allCases.flatMap { language in language.fileNames.map { (Array($0.utf8), language) } }
    private static let byNamePrefix: [(prefix: [UInt8], language: CodeLanguageKind)] =
        CodeLanguageKind.allCases.flatMap { language in language.fileNamePrefixes.map { (Array($0.utf8), language) } }

    /// RawEdit: the language of a file by its name: by the extension (what follows the last dot of the last
    /// path component; `.json` alone is a hidden file without one), or else by the whole name (`fstab`,
    /// `.bashrc`) or its beginning (`.env.local`). Nil if none of these is a known one.
    public static func language(forPath path: String) -> CodeLanguageKind? {
        let bytes = Array(path.utf8)
        var nameStart = bytes.count
        while nameStart > 0, bytes[nameStart - 1] != UInt8(ascii: "/"), bytes[nameStart - 1] != UInt8(ascii: "\\") { nameStart -= 1 }
        let name = Array(bytes[nameStart...])
        if let dot = name.lastIndex(of: UInt8(ascii: ".")), dot > 0, dot + 1 < name.count,
            let language = language(forExtension: Array(name[(dot + 1)...]))
        {
            return language
        }
        if let known = byName.first(where: { $0.name == name }) { return known.language }
        return byNamePrefix.first { name.count > $0.prefix.count && name.starts(with: $0.prefix) }?.language
    }

    /// RawEdit: the language named by the `#!` line that `bytes` (the beginning of a file) start with: the
    /// last component of the interpreter's path, or after `env` the first word that is neither an option
    /// nor `NAME=value`. Nil if there is no such line or it names something that is not a known shell.
    public static func language(forShebang bytes: [UInt8]) -> CodeLanguageKind? {
        guard bytes.count > 2, bytes[0] == UInt8(ascii: "#"), bytes[1] == UInt8(ascii: "!") else { return nil }
        var words: [ArraySlice<UInt8>] = []
        var index = 2
        while index < bytes.count, bytes[index] != UInt8(ascii: "\n"), bytes[index] != UInt8(ascii: "\r") {
            if bytes[index] <= 0x20 {
                index += 1
                continue
            }
            let start = index
            while index < bytes.count, bytes[index] > 0x20 { index += 1 }
            words.append(bytes[start..<index])
        }
        func baseName(_ word: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
            word[((word.lastIndex(of: UInt8(ascii: "/")) ?? word.startIndex - 1) + 1)...]
        }
        guard let first = words.first else { return nil }
        var interpreter = baseName(first)
        if interpreter.elementsEqual("env".utf8) {
            guard let word = words.dropFirst().first(where: { $0.first != UInt8(ascii: "-") && !$0.contains(UInt8(ascii: "=")) }) else {
                return nil
            }
            interpreter = baseName(word)
        }
        return ShellLanguage.interpreters.contains(interpreter) ? .shell : nil
    }

    /// Az újraolvasás kerete (CodeScanner.steps) egy `length` bájtos forráshoz; valódi kód ennek töredékét használja.
    public static func stepLimit(_ length: Int) -> Int { 65_536 + 16 * length }

    public static func supports(_ ext: String) -> Bool { language(for: ext) != nil }

    public static func tokens(_ text: String, ext: String) -> [CodeToken]? {
        tokens(bytes: Array(text.utf8), ext: Array(ext.utf8))
    }

    /// A forrás UTF-8 bájtjaiból a szakaszok; `nil`, ha a kiterjesztéshez (UTF-8 bájtok) nincs nyelv.
    public static func tokens(bytes: [UInt8], ext: [UInt8]) -> [CodeToken]? {
        guard let language = language(forExtension: ext) else { return nil }
        var scanner = CodeScanner(bytes: bytes)
        language.scan(&scanner)
        return scanner.tokens
    }

    public static func supports(ext: [UInt8]) -> Bool { language(forExtension: ext) != nil }
}
