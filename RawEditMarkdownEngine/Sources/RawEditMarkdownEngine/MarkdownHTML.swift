import CMarkGFM
// The build for WebAssembly may compile the sources of the two as one module.
#if canImport(RawEditHighlight)
import RawEditHighlight
#endif

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Markdown to HTML by the rules of GitHub's file view: tables, task lists, strikethrough,
/// bare links and footnotes. Raw HTML in the text is left out, and so are links that would
/// run something.
public enum MarkdownHTML {
	/// What a program may want differently. As it is, it suits the preview of RawEdit.
	public struct Options: Sendable {
		/// Two or more spaces next to each other, which a browser would draw as one, stand in
		/// `<span class="md-sp">`: for a page where the text itself is edited. Not in code blocks.
		public var keepsSpaces = false
		/// A paragraph of nothing but pictures (they may be links) is `<p class="md-images">`.
		public var marksPictures = false
		/// Bytes of one code block that are coloured; the rest of the block stays plain.
		public var colouredBlockLimit = 1 << 20
		/// Bytes of code that are coloured in one document. A block that does not fit in what
		/// the blocks before it have left stays plain.
		public var colouredLimit = 1 << 20

		public init() {}
	}

	/// The body of a page. Every block tells the lines it was made from:
	/// `data-sourcepos="line:column-line:column"`, from 1. Code blocks in a language that
	/// RawEdit colours have `<span class="hl-…">` in them, with the letter of the
	/// `CodeTokenKind`.
	///
	/// The time it takes grows only with the length of the text, whatever is in it.
	public static func render(_ text: String, places: Bool = true, options: Options = Options()) -> String {
		var text = text
		return String(decoding: text.withUTF8 { render(utf8: $0, places: places, options: options) }, as: UTF8.self)
	}

	/// The same from the bytes of a text to the bytes of the HTML. This one compiles in Embedded
	/// Swift too: no Foundation, and nothing that needs the tables of Unicode.
	public static func render(
		utf8 text: UnsafeBufferPointer<UInt8>, places: Bool = true, options wanted: Options = Options()
	) -> [UInt8] {
		cmark_gfm_core_extensions_ensure_registered()
		// Bytes that are not UTF-8 become U+FFFD.
		let options = CMARK_OPT_DEFAULT | CMARK_OPT_FOOTNOTES | CMARK_OPT_VALIDATE_UTF8 | (places ? CMARK_OPT_SOURCEPOS : 0)
		guard let parser = cmark_parser_new(options) else { return [] }
		defer { cmark_parser_free(parser) }
		let extensions: [StaticString] = ["table", "strikethrough", "autolink", "tagfilter", "tasklist"]
		for name in extensions {
			let one = name.withUTF8Buffer { bytes in
				// A StaticString has a zero after its last byte.
				bytes.withMemoryRebound(to: CChar.self) { cmark_find_syntax_extension($0.baseAddress) }
			}
			if let one { cmark_parser_attach_syntax_extension(parser, one) }
		}
		// Shared by all the blocks, so that many of them cannot be slow together either.
		var steps = CodeHighlight.stepLimit(text.count)
		if let start = text.baseAddress {
			start.withMemoryRebound(to: CChar.self, capacity: text.count) { cmark_parser_feed(parser, $0, text.count) }
		}
		guard let document = cmark_parser_finish(parser) else { return [] }
		defer { cmark_node_free(document) }
		colourCode(in: document, places: places, wanted, steps: &steps)
		guard let html = cmark_render_html(document, options, cmark_parser_get_syntax_extensions(parser)) else { return [] }
		var bytes = self.bytes(of: html)
		cmark_get_default_mem_allocator().pointee.free(html)
		if wanted.marksPictures { bytes = PageTouches.markedPictures(bytes) }
		if wanted.keepsSpaces { bytes = PageTouches.keptSpaces(bytes) }
		return bytes
	}

	/// The same page from the parser of RawEdit itself, without cmark. RawEdit does not use it yet: the tests compare
	/// the two, byte for byte.
	public static func write(
		utf8 text: [UInt8], places: Bool = true, options wanted: Options = Options()
	) -> [UInt8] {
		var writer = MarkdownWriter(text, places: places, options: wanted)
		var bytes = writer.write()
		if wanted.marksPictures { bytes = PageTouches.markedPictures(bytes) }
		if wanted.keepsSpaces { bytes = PageTouches.keptSpaces(bytes) }
		return bytes
	}

	private static func bytes(of text: UnsafePointer<CChar>) -> [UInt8] {
		#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
		let count = strlen(text)
		#else
		var count = 0
		while text[count] != 0 { count += 1 }
		#endif
		return [UInt8](UnsafeRawBufferPointer(start: text, count: count))
	}

	/// Exchanges the code blocks of a known language for the finished HTML.
	private static func colourCode(
		in document: UnsafeMutablePointer<cmark_node>, places: Bool, _ wanted: Options, steps: inout Int
	) {
		var blocks: [UnsafeMutablePointer<cmark_node>] = []
		guard let iterator = cmark_iter_new(document) else { return }
		while true {
			let event = cmark_iter_next(iterator)
			if event == CMARK_EVENT_DONE { break }
			if event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator),
				cmark_node_get_type(node) == CMARK_NODE_CODE_BLOCK
			{
				blocks.append(node)
			}
		}
		cmark_iter_free(iterator)

		var left = wanted.colouredLimit
		for block in blocks {
			guard let info = cmark_node_get_fence_info(block), let literal = cmark_node_get_literal(block) else { continue }
			let words = bytes(of: info)
			guard let language = language(named: words) else { continue }
			let code = bytes(of: literal)
			guard code.count <= left, let new = cmark_node_new(CMARK_NODE_CUSTOM_BLOCK) else { continue }
			left -= code.count
			var html = Array("<pre".utf8)
			if places {
				html += " data-sourcepos=\"\(cmark_node_get_start_line(block)):\(cmark_node_get_start_column(block))".utf8
				html += "-\(cmark_node_get_end_line(block)):\(cmark_node_get_end_column(block))\"".utf8
			}
			html += "><code class=\"language-".utf8
			// The first word after the fence, as cmark writes it in the class of a plain block.
			for byte in words {
				if byte == 0x20 || (0x09...0x0D).contains(byte) { break }
				if byte == UInt8(ascii: "\"") { html += "&quot;".utf8 } else { add(byte, to: &html) }
			}
			html += "\">".utf8
			addColoured(code, language, limit: wanted.colouredBlockLimit, steps: &steps, to: &html)
			html += "</code></pre>".utf8
			html.append(0)
			html.withUnsafeBufferPointer { bytes in
				_ = bytes.withMemoryRebound(to: CChar.self) { cmark_node_set_on_enter(new, $0.baseAddress) }
			}
			if cmark_node_replace(block, new) != 0 { cmark_node_free(block) } else { cmark_node_free(new) }
		}
	}

	/// What stands after the fence: a file extension, or the usual name of a language.
	static func language(named info: [UInt8]) -> CodeLanguageKind? {
		var word: [UInt8] = []
		for byte in info {
			if byte == 0x20 || byte == 0x09 || byte == UInt8(ascii: "{") || byte == UInt8(ascii: ",") { break }
			word.append((0x41...0x5A).contains(byte) ? byte | 0x20 : byte)
		}
		guard !word.isEmpty else { return nil }
		let names: [(StaticString, StaticString)] = [
			("javascript", "js"), ("markdown", "md"), ("shell", "sh"), ("console", "sh"), ("zsh", "sh"),
		]
		for (name, fileExtension) in names where name.withUTF8Buffer({ $0.elementsEqual(word) }) {
			word = fileExtension.withUTF8Buffer { Array($0) }
			break
		}
		return CodeHighlight.language(forExtension: word)
	}

	private static func add(_ byte: UInt8, to html: inout [UInt8]) {
		switch byte {
		case UInt8(ascii: "<"): html += "&lt;".utf8
		case UInt8(ascii: ">"): html += "&gt;".utf8
		case UInt8(ascii: "&"): html += "&amp;".utf8
		default: html.append(byte)
		}
	}

	static func addColoured(
		_ code: [UInt8], _ language: CodeLanguageKind, limit: Int, steps: inout Int, to html: inout [UInt8]
	) {
		var scanner = CodeScanner(bytes: code, steps: steps)
		language.scan(&scanner)
		steps = scanner.steps
		html.reserveCapacity(html.count + code.count * 2)
		var position = 0
		for token in scanner.tokens where token.range.lowerBound >= position && token.range.upperBound <= code.count {
			if token.range.lowerBound >= limit { break }
			for byte in code[position..<token.range.lowerBound] { add(byte, to: &html) }
			html += "<span class=\"hl-".utf8
			html += token.kind.rawValue.utf8
			html += "\">".utf8
			for byte in code[token.range] { add(byte, to: &html) }
			html += "</span>".utf8
			position = token.range.upperBound
		}
		for byte in code[position...] { add(byte, to: &html) }
	}
}
