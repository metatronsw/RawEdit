#if canImport(RawEditText)
import RawEditText
import RawEditHighlight
#endif

/// How a language marks a comment.
public struct CommentStyle: Sendable, Equatable {
	/// In front of a line: `//`, `#`, `--`. Nil if the language has none.
	public var line: String?
	/// The one that documents what follows, `///`.
	public var documentation: String?
	/// Around a comment, where there is none for lines: `/* */`, `<!-- -->`.
	public var open = ""
	public var close = ""

	public init(line: String, documentation: String? = nil) {
		self.line = line
		self.documentation = documentation
	}
	public init(open: String, close: String) {
		self.open = open
		self.close = close
	}

	public static let slashes = CommentStyle(line: "//", documentation: "///")
	public static let hash = CommentStyle(line: "#")

	private static let byExtension: [(CommentStyle, [String])] = [
		(slashes, [
			"swift", "c", "h", "cc", "cpp", "cxx", "hpp", "hh", "m", "mm", "metal", "js", "mjs", "cjs", "jsx", "ts", "tsx", "java", "kt",
			"kts", "gradle", "groovy", "scala", "go", "rs", "cs", "dart", "php", "zig", "json", "jsonc", "json5", "scss", "less", "glsl",
			"hlsl", "wgsl", "proto", "v", "sv", "d", "fs", "fsx",
		]),
		(hash, [
			"sh", "bash", "zsh", "ksh", "fish", "py", "pyw", "rb", "pl", "pm", "r", "yaml", "yml", "toml", "conf", "cfg", "cnf",
			"properties", "env", "mk", "make", "cmake", "dockerfile", "tcl", "awk", "sed", "ps1", "nim", "jl", "ex", "exs", "tf",
			"gitignore", "service", "desktop", "graphql", "nix",
		]),
		(CommentStyle(line: "--"), ["sql", "lua", "hs", "elm", "ada", "adb", "ads", "vhd", "vhdl", "applescript"]),
		(CommentStyle(line: ";"), ["ini", "asm", "s", "lisp", "lsp", "cl", "el", "clj", "cljs", "scm", "rkt", "reg"]),
		(CommentStyle(line: "%"), ["tex", "sty", "cls", "bib", "erl", "hrl", "matlab"]),
		(CommentStyle(line: "'"), ["vb", "vbs", "bas"]),
		(CommentStyle(line: "\""), ["vim"]),
		(CommentStyle(line: "REM"), ["bat", "cmd"]),
		(CommentStyle(open: "/*", close: "*/"), ["css"]),
		(CommentStyle(open: "<!--", close: "-->"), [
			"html", "htm", "xhtml", "xml", "svg", "plist", "xsd", "xsl", "xslt", "storyboard", "xib", "vue", "md", "markdown", "mdown",
			"entitlements", "csproj", "xaml",
		]),
	]
	private static let hashNames = [
		"Makefile", "makefile", "GNUmakefile", "Dockerfile", "Containerfile", "Gemfile", "Rakefile", "Podfile", "Fastfile", "Brewfile",
		"Vagrantfile", "Justfile",
	]

	/// By the name of the file, or what colours it; nil if neither tells.
	static func of(path: String?, language: CodeLanguageKind?) -> CommentStyle? {
		if let path {
			var name = Array(path.utf8)
			if let slash = name.lastIndex(of: 0x2F) { name.removeSubrange(...slash) }
			if hashNames.contains(where: { Array($0.utf8) == name }) { return hash }
			if let dot = name.lastIndex(of: 0x2E) {
				let ending = name[(dot + 1)...].map { (0x41...0x5A).contains($0) ? $0 | 0x20 : $0 }
				for (style, endings) in byExtension where endings.contains(where: { Array($0.utf8) == ending }) { return style }
			}
		}
		switch language {
		case .json?, .swift?, .javaScript?, .jsx?: return slashes
		case .css?: return CommentStyle(open: "/*", close: "*/")
		case .html?, .xml?, .markdown?: return CommentStyle(open: "<!--", close: "-->")
		case .conf?, .shell?: return hash
		default: return nil
		}
	}
}

extension Editor {
	/// What the document's language uses. Where neither its name nor its language tells, what the lines of its first
	/// part begin with.
	var commentStyle: CommentStyle {
		if let style = CommentStyle.of(path: path, language: fixedLanguage ?? language) { return style }
		if let style = comments { return style }
		var counts = [0, 0, 0]
		let styles = [CommentStyle.slashes, .hash, CommentStyle(line: "--")]
		let head = (try? document.bytes(in: 0..<min(document.count, 64 << 10))) ?? []
		for line in Editor.lines(in: head) {
			let text = head[line].drop { $0 == 0x20 || $0 == 0x09 }
			for (index, style) in styles.enumerated() where text.starts(with: Array((style.line ?? "").utf8)) { counts[index] += 1 }
		}
		guard let most = counts.max(), most > 0, let index = counts.firstIndex(of: most) else { return .slashes }
		return styles[index]
	}

	/// Makes comments of the touched lines, or, if they all are, makes them lines again.
	///
	/// - The marks stand below each other, at the least indentation of the lines. Empty lines get none.
	/// - Code that has comments in it can be taken out and put back: one mark is added to them, and one goes.
	/// - `documentation`: with `///`. An ordinary comment becomes one that documents, and the other way round nothing
	///   is lost either: of lines that all document something, the mark goes.
	@discardableResult
	public func toggleComment(documentation: Bool = false) throws -> Bool {
		guard let touched = try touchedLines() else { return false }
		guard touched.count <= indentLimit else {
			notice = CodedText(.editTooLargeToChange, ["bytes": .number(touched.count)])
			return false
		}
		let style = commentStyle
		if documentation, style.documentation == nil {
			notice = CodedText(.noDocumentationComment)
			return false
		}
		let bytes = try document.bytes(in: touched)
		let lines = Editor.lines(in: bytes)
		/// Where the text of each line begins; nil for an empty line.
		let starts = lines.map { line -> Int? in
			Editor.isBlank(bytes[line]) ? nil : bytes[line].firstIndex { $0 != 0x20 && $0 != 0x09 }
		}
		var edits: [(at: Int, removed: Int, new: [UInt8])] = []
		/// How long the mark is that a line begins with, and the space after it.
		func length(of mark: [UInt8], at start: Int, in line: Range<Int>) -> Int? {
			guard bytes[start..<line.upperBound].starts(with: mark) else { return nil }
			let after = start + mark.count
			return mark.count + (after < line.upperBound && bytes[after] == 0x20 ? 1 : 0)
		}

		if let mark = style.line.map({ Array($0.utf8) }) {
			let document = style.documentation.map { Array($0.utf8) }
			// Longest first. (`//!` documents too, in some languages.)
			let known = [document, document == nil ? nil : mark + [0x21], mark].compactMap { $0 }
			var found: [(line: Int, start: Int, length: Int, isDocumentation: Bool)] = []
			var count = 0
			for (index, line) in lines.enumerated() {
				guard let start = starts[index] else { continue }
				count += 1
				for (kind, one) in known.enumerated() {
					guard let length = length(of: one, at: start, in: line) else { continue }
					found.append((index, start, length, known.count > 1 && kind == 0))
					break
				}
			}
			let wanted = documentation ? document ?? mark : mark
			let isDone = count > 0 && found.count == count && (!documentation || found.allSatisfy { $0.isDocumentation })
			if isDone {
				for one in found { edits.append((one.start, one.length, [])) }
			} else if documentation, count > 0, found.count == count {
				// Comments already: only the mark changes.
				for one in found where !one.isDocumentation { edits.append((one.start, one.length, wanted + [0x20])) }
			} else {
				let column = column(of: starts, lines, bytes)
				for (index, line) in lines.enumerated() where starts[index] != nil || (count == 0 && index == 0) {
					edits.append((place(ofColumn: column, in: line, bytes), 0, wanted + [0x20]))
				}
				if lines.isEmpty { edits.append((0, 0, wanted + [0x20])) }
			}
		} else {
			// One pair of marks around all of it.
			guard let first = starts.firstIndex(where: { $0 != nil }), let last = starts.lastIndex(where: { $0 != nil }),
				let start = starts[first] else { return false }
			var end = lines[last].upperBound
			while end > start, bytes[end - 1] == 0x20 || bytes[end - 1] == 0x09 { end -= 1 }
			let open = Array(style.open.utf8), close = Array(style.close.utf8)
			if end - start >= open.count + close.count, bytes[start..<end].starts(with: open), bytes[start..<end].suffix(close.count).elementsEqual(close) {
				let hasSpace = bytes[start + open.count] == 0x20
				let before = end - close.count - 1
				let hasSpaceBefore = before > start + open.count && bytes[before] == 0x20
				edits.append((start, open.count + (hasSpace ? 1 : 0), []))
				edits.append((end - close.count - (hasSpaceBefore ? 1 : 0), close.count + (hasSpaceBefore ? 1 : 0), []))
			} else if bytes[start..<end].indices.contains(where: { bytes[$0..<end].starts(with: close) }) {
				// A comment inside would end this one.
				notice = CodedText(.commentInside)
				return false
			} else {
				edits.append((start, 0, open + [0x20]))
				edits.append((end, 0, [0x20] + close))
			}
		}
		guard !edits.isEmpty else { return false }

		var new: [UInt8] = []
		var from = 0
		for edit in edits {
			new += bytes[from..<edit.at]
			new += edit.new
			from = edit.at + edit.removed
		}
		let used = from
		func moved(_ place: Int, staysBefore: Bool) -> Int {
			let place = place - touched.lowerBound
			var result = place
			for edit in edits where edit.at < place || (edit.at == place && !staysBefore) {
				result += edit.new.count - min(edit.removed, place - edit.at)
			}
			return result + touched.lowerBound
		}
		let old = selection
		let lower = moved(old?.lowerBound ?? cursor, staysBefore: old != nil), upper = moved(old?.upperBound ?? cursor, staysBefore: false)
		let backwards = old != nil && cursor == old?.lowerBound
		let kept = folds.all.filter { touched.contains($0.lowerBound - 1) }
		replaceLines(
			touched.lowerBound..<touched.lowerBound + used, with: new, anchor: old == nil ? nil : backwards ? upper : lower,
			cursor: old == nil || !backwards ? upper : lower)
		// What was folded stays so.
		for fold in kept where !folds.all.contains(where: { $0.lowerBound == moved(fold.lowerBound, staysBefore: true) }) {
			folds.add(moved(fold.lowerBound, staysBefore: true)..<moved(fold.upperBound, staysBefore: true))
		}
		try reveal()
		return true
	}

	/// The least indentation of the lines that have text, as a column.
	private func column(of starts: [Int?], _ lines: [Range<Int>], _ bytes: [UInt8]) -> Int {
		var least: Int?
		for (index, line) in lines.enumerated() {
			guard let start = starts[index] else { continue }
			var column = 0
			for byte in bytes[line.lowerBound..<start] { column += byte == 0x09 ? max(tabWidth, 1) - column % max(tabWidth, 1) : 1 }
			least = min(least ?? column, column)
		}
		return least ?? 0
	}

	/// The place in a line before the character that reaches past that column.
	private func place(ofColumn wanted: Int, in line: Range<Int>, _ bytes: [UInt8]) -> Int {
		var column = 0
		var at = line.lowerBound
		while at < line.upperBound, column < wanted, bytes[at] == 0x20 || bytes[at] == 0x09 {
			column += bytes[at] == 0x09 ? max(tabWidth, 1) - column % max(tabWidth, 1) : 1
			if column > wanted { break }
			at += 1
		}
		return at
	}
}
