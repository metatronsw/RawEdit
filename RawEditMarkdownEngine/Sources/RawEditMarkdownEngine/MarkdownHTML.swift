import CMarkGFM
import RawEditHighlight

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
	public static func render(_ text: String, places: Bool = true, options wanted: Options = Options()) -> String {
		cmark_gfm_core_extensions_ensure_registered()
		let options = CMARK_OPT_DEFAULT | CMARK_OPT_FOOTNOTES | (places ? CMARK_OPT_SOURCEPOS : 0)
		guard let parser = cmark_parser_new(options) else { return "" }
		defer { cmark_parser_free(parser) }
		for name in ["table", "strikethrough", "autolink", "tagfilter", "tasklist"] {
			if let one = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, one) }
		}
		var text = text
		// Shared by all the blocks, so that many of them cannot be slow together either.
		var steps = CodeHighlight.stepLimit(text.utf8.count)
		text.withUTF8 { bytes in
			bytes.withMemoryRebound(to: CChar.self) { cmark_parser_feed(parser, $0.baseAddress, $0.count) }
		}
		guard let document = cmark_parser_finish(parser) else { return "" }
		defer { cmark_node_free(document) }
		colourCode(in: document, places: places, wanted, steps: &steps)
		guard let html = cmark_render_html(document, options, cmark_parser_get_syntax_extensions(parser)) else { return "" }
		defer { free(html) }
		guard wanted.keepsSpaces || wanted.marksPictures else { return String(cString: html) }
		var bytes = [UInt8](UnsafeRawBufferPointer(start: html, count: strlen(html)))
		if wanted.marksPictures { bytes = PageTouches.markedPictures(bytes) }
		if wanted.keepsSpaces { bytes = PageTouches.keptSpaces(bytes) }
		return String(decoding: bytes, as: UTF8.self)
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
			guard let info = cmark_node_get_fence_info(block), let literal = cmark_node_get_literal(block),
				let language = language(named: String(cString: info))
			else { continue }
			let code = Array(UnsafeBufferPointer(start: literal, count: strlen(literal))).map { UInt8(bitPattern: $0) }
			guard code.count <= left, let new = cmark_node_new(CMARK_NODE_CUSTOM_BLOCK) else { continue }
			left -= code.count
			var place = ""
			if places {
				place = " data-sourcepos=\"\(cmark_node_get_start_line(block)):\(cmark_node_get_start_column(block))"
					+ "-\(cmark_node_get_end_line(block)):\(cmark_node_get_end_column(block))\""
			}
			cmark_node_set_on_enter(new, "<pre\(place)><code class=\"language-\(name(in: info))\">"
				+ coloured(code, language, limit: wanted.colouredBlockLimit, steps: &steps) + "</code></pre>")
			if cmark_node_replace(block, new) != 0 { cmark_node_free(block) } else { cmark_node_free(new) }
		}
	}

	/// What stands after the fence: a file extension, or the usual name of a language.
	private static func language(named info: String) -> CodeLanguageKind? {
		let word = info.prefix { $0 != " " && $0 != "\t" && $0 != "{" && $0 != "," }.lowercased()
		let names = ["javascript": "js", "markdown": "md", "shell": "sh", "console": "sh", "zsh": "sh"]
		return word.isEmpty ? nil : CodeHighlight.language(for: names[word] ?? word)
	}

	/// The first word after the fence, as cmark writes it in the class of a plain block.
	private static func name(in info: UnsafePointer<CChar>) -> String {
		var word: [UInt8] = []
		for byte in UnsafeRawBufferPointer(start: info, count: strlen(info)) {
			if byte == 0x20 || (0x09...0x0D).contains(byte) { break }
			switch byte {
			case UInt8(ascii: "<"): word += "&lt;".utf8
			case UInt8(ascii: ">"): word += "&gt;".utf8
			case UInt8(ascii: "&"): word += "&amp;".utf8
			case UInt8(ascii: "\""): word += "&quot;".utf8
			default: word.append(byte)
			}
		}
		return String(decoding: word, as: UTF8.self)
	}

	private static func coloured(_ code: [UInt8], _ language: CodeLanguageKind, limit: Int, steps: inout Int) -> String {
		var scanner = CodeScanner(bytes: code, steps: steps)
		language.scan(&scanner)
		steps = scanner.steps
		var out: [UInt8] = []
		out.reserveCapacity(code.count * 2)
		func add(_ range: Range<Int>) {
			for byte in code[range] {
				switch byte {
				case UInt8(ascii: "<"): out += Array("&lt;".utf8)
				case UInt8(ascii: ">"): out += Array("&gt;".utf8)
				case UInt8(ascii: "&"): out += Array("&amp;".utf8)
				default: out.append(byte)
				}
			}
		}
		var position = 0
		for token in scanner.tokens where token.range.lowerBound >= position && token.range.upperBound <= code.count {
			if token.range.lowerBound >= limit { break }
			add(position..<token.range.lowerBound)
			out += Array("<span class=\"hl-\(token.kind.rawValue)\">".utf8)
			add(token.range)
			out += Array("</span>".utf8)
			position = token.range.upperBound
		}
		add(position..<code.count)
		return String(decoding: out, as: UTF8.self)
	}
}
