// The build for WebAssembly may compile the sources of the two as one module.
#if canImport(RawEditHighlight)
import RawEditHighlight
#endif

/// Writes a `MarkdownDocument` as HTML, byte for byte as `MarkdownHTML.render` has it from cmark: with this one, that is
/// not needed. Raw HTML and dangerous addresses are left out in the same way.
struct MarkdownWriter {
	private typealias Part = MarkdownInlines.Part

	private let document: MarkdownDocument
	private let places: Bool
	private let wanted: MarkdownHTML.Options
	private var html: [UInt8] = []

	/// The parts of all the texts, if they had to be found before the first is written: footnotes are numbered in the
	/// order of the text, but stand at its end.
	private var inlines: [Int: MarkdownInlines] = [:]
	private var budget: Int
	/// What a block of a footnote is there.
	private struct Note { var number = 0, references = 0 }
	private var notes: [Int: Note] = [:]
	private var noteOrder: [Int] = []
	/// Which of the references to its note one is, by its block and its place among the parts there.
	private struct Reference: Hashable { let block, part: Int }
	private var references: [Reference: Int] = [:]
	private var notesWritten = 0
	/// The footnote that has got its way back.
	private var lastWayBack = 0

	private var isInHead = false
	private var hasBody = false

	private var colouredLeft: Int
	private var steps: Int

	init(_ text: [UInt8], places: Bool, options: MarkdownHTML.Options) {
		document = MarkdownDocument(Self.valid(text))
		self.places = places
		wanted = options
		budget = max(100_000, text.count)
		colouredLeft = options.colouredLimit
		steps = CodeHighlight.stepLimit(text.count)
	}

	mutating func write() -> [UInt8] {
		html.reserveCapacity(document.bytes.count + document.bytes.count / 2)
		numberNotes()
		walk(0)
		for note in noteOrder { walk(note) }
		if !noteOrder.isEmpty { add("</ol>\n</section>\n") }
		return html
	}

	/// The same text with U+FFFD in place of what is not UTF-8, and of zeros.
	private static func valid(_ text: [UInt8]) -> [UInt8] {
		func length(_ index: Int, _ stop: Int) -> Int {
			let first = text[index]
			if first < 0x80 { return first == 0 ? -1 : 1 }
			let length = first < 0xC0 || first >= 0xF8 ? 0 : first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4
			if length == 0 { return -1 }
			// (Cut off by the end of the line; a zero is a letter like any other here.)
			var room = stop - index
			if room < length { for at in index..<stop where text[at] == 0 { room += 2 } }
			if length > room { return index - stop }
			for offset in 1..<length where index + offset >= stop || text[index + offset] & 0xC0 != 0x80 { return -offset }
			let second = text[index + 1]
			let isWrong = first < 0xC2 || (first == 0xE0 && second < 0xA0) || (first == 0xED && second >= 0xA0) || (first == 0xF0 && second < 0x90)
				|| first > 0xF4 || (first == 0xF4 && second >= 0x90)
			return isWrong ? -length : length
		}
		var out: [UInt8] = [], index = 0, copied = 0, stop = -1
		while index < text.count {
			if text[index] < 0x80, text[index] != 0 { index += 1; continue }
			if stop < index {
				stop = index
				while stop < text.count, text[stop] != 10, text[stop] != 13 { stop += 1 }
			}
			let length = length(index, stop)
			if length < 0 {
				out += text[copied..<index]
				out += [0xEF, 0xBF, 0xBD]
				copied = index - length
			}
			index += abs(length)
		}
		return copied == 0 ? text : out + text[copied...]
	}

	// MARK: Footnotes

	private mutating func numberNotes() {
		guard document.blocks.contains(where: { $0.kind == .footnote }) else { return }
		for index in document.blocks.indices where document.blocks[index].kind.hasInlines {
			let found = document.inlines(of: index, budget: &budget)
			inlines[index] = found
			visit(found) { writer, part, isEntering, place in
				guard isEntering, let note = found.note(of: part) else { return }
				var one = writer.notes[note] ?? Note()
				if one.number == 0 {
					writer.noteOrder.append(note)
					one.number = writer.noteOrder.count
				}
				one.references += 1
				writer.notes[note] = one
				writer.references[Reference(block: index, part: place.index)] = one.references
			}
		}
	}

	private func addName(of note: Int, to html: inout [UInt8]) {
		guard let line = document.blocks[note].lines.first else { return }
		Self.addAddress(document.bytes[document.lines[line].range], to: &html)
	}

	private mutating func addWayBack(_ note: Int) -> Bool {
		guard lastWayBack < notesWritten else { return false }
		lastWayBack = notesWritten
		for count in 1...max(1, notes[note]?.references ?? 1) {
			add(count > 1 ? " <a href=\"#fnref-" : "<a href=\"#fnref-")
			addName(of: note, to: &html)
			if count > 1 { add("-"); add(count) }
			add("\" class=\"footnote-backref\" data-footnote-backref data-footnote-backref-idx=\"")
			add(notesWritten)
			if count > 1 { add("-"); add(count) }
			add("\" aria-label=\"Back to reference ")
			add(notesWritten)
			if count > 1 { add("-"); add(count) }
			add("\">↩")
			if count > 1 { add("<sup class=\"footnote-ref\">"); add(count); add("</sup>") }
			add("</a>")
		}
		return true
	}

	// MARK: Blocks

	/// A block and what is in it. Footnotes have their own turn.
	private mutating func walk(_ top: Int) {
		func live(_ index: Int?) -> Int? {
			var index = index
			while let one = index, document.blocks[one].kind == .footnote { index = document.blocks[one].next }
			return index
		}
		var index = top
		while true {
			enter(index)
			if document.blocks[index].hasChildren, let child = live(index + 1) { index = child; continue }
			leave(index, isLast: live(document.blocks[index].next) == nil)
			while true {
				if index == top { return }
				if let next = live(document.blocks[index].next) { index = next; break }
				guard let parent = document.blocks[index].parent else { return }
				index = parent
				leave(index, isLast: live(document.blocks[index].next) == nil)
			}
		}
	}

	private func isTight(_ index: Int) -> Bool {
		guard let parent = document.blocks[index].parent, let list = document.blocks[parent].parent else { return false }
		return document.blocks[list].kind == .list && document.blocks[list].flags.contains(.tight)
	}

	private mutating func enter(_ index: Int) {
		let block = document.blocks[index]
		switch block.kind {
		case .document: break
		case .quote:
			begin("<blockquote", block)
			add("\n")
		case .list:
			if block.isNumbered {
				if block.firstNumber == 1 {
					begin("<ol", block)
				} else {
					newLine()
					add("<ol start=\"")
					add(block.firstNumber)
					add("\"")
					addPlace(block)
					add(">")
				}
			} else {
				begin("<ul", block)
			}
			add("\n")
		case .item:
			begin("<li", block)
			if block.flags.contains(.task) {
				add(block.flags.contains(.checked) ? "<input type=\"checkbox\" checked=\"\" disabled=\"\" /> " : "<input type=\"checkbox\" disabled=\"\" /> ")
			}
		case .footnote:
			if notesWritten == 0 { add("<section class=\"footnotes\" data-footnotes>\n<ol>\n") }
			notesWritten += 1
			add("<li id=\"fn-")
			addName(of: index, to: &html)
			add("\">\n")
		case .paragraph:
			if !isTight(index) { begin("<p", block) }
			addInlines(index)
		case .heading:
			newLine()
			add("<h")
			add(block.level)
			addPlace(block)
			add(">")
			addInlines(index)
		case .code: addCode(block)
		case .html:
			newLine()
			add("<!-- raw HTML omitted -->\n")
		case .rule:
			newLine()
			add("<hr")
			addPlace(block)
			add(" />\n")
		case .table:
			begin("<table", block)
			hasBody = false
		case .row:
			newLine()
			if block.flags.contains(.head) {
				isInHead = true
				add("<thead>\n")
			} else if !hasBody {
				add("<tbody>\n")
				hasBody = true
			}
			begin("<tr", block)
		case .cell:
			newLine()
			add(isInHead ? "<th" : "<td")
			switch block.alignment {
			case .none: break
			case .left: add(" align=\"left\"")
			case .center: add(" align=\"center\"")
			case .right: add(" align=\"right\"")
			}
			addPlace(block)
			add(">")
			addInlines(index)
		}
	}

	private mutating func leave(_ index: Int, isLast: Bool) {
		let block = document.blocks[index]
		switch block.kind {
		case .document, .code, .html, .rule: break
		case .quote:
			newLine()
			add("</blockquote>\n")
		case .list: add(block.isNumbered ? "</ol>\n" : "</ul>\n")
		case .item: add("</li>\n")
		case .footnote:
			if addWayBack(index) { add("\n") }
			add("</li>\n")
		case .paragraph:
			guard !isTight(index) else { return }
			if isLast, let parent = block.parent, document.blocks[parent].kind == .footnote {
				add(" ")
				_ = addWayBack(parent)
			}
			add("</p>\n")
		case .heading:
			add("</h")
			add(block.level)
			add(">\n")
		case .table:
			if hasBody {
				newLine()
				add("</tbody>")
			}
			hasBody = false
			newLine()
			add("</table>\n")
		case .row:
			newLine()
			add("</tr>")
			if block.flags.contains(.head) {
				add("\n</thead>")
				isInHead = false
			}
		case .cell: add(isInHead ? "</th>" : "</td>")
		}
	}

	private mutating func addCode(_ block: MarkdownBlock) {
		var lines = document.lines[block.lines], words: [UInt8] = []
		if block.flags.contains(.fenced), let first = lines.popFirst() { words = MarkdownDocument.info(document.bytes[first.range]) }
		newLine()
		add("<pre")
		addPlace(block)
		add("><code")
		if !words.isEmpty {
			add(" class=\"language-")
			Self.addLetters(words.prefix { $0 != 32 && $0 != 9 && $0 != 10 && $0 != 13 }, to: &html)
			add("\"")
		}
		add(">")
		var code: [UInt8] = []
		if let first = lines.first, let last = lines.last { code.reserveCapacity(last.range.upperBound - first.range.lowerBound + lines.count) }
		for line in lines {
			for _ in 0..<line.spaces { code.append(32) }
			code += document.bytes[line.range]
			code.append(10)
		}
		if let language = MarkdownHTML.language(named: words), code.count <= colouredLeft {
			colouredLeft -= code.count
			MarkdownHTML.addColoured(code, language, limit: wanted.colouredBlockLimit, steps: &steps, to: &html)
		} else {
			Self.addLetters(code[...], to: &html)
		}
		add("</code></pre>\n")
	}

	// MARK: Text

	private mutating func addInlines(_ index: Int) {
		guard document.blocks[index].lines.count > 0 else { return }
		let found = inlines[index] ?? document.inlines(of: index, budget: &budget)
		// A picture has only the letters of what is in it.
		var picture: Int?
		visit(found) { writer, part, isEntering, place in
			if picture == place.index { picture = nil }
			if picture != nil {
				guard isEntering else { return }
				switch part.kind {
				case .text, .code, .html: writer.addText(part, found)
				case .softBreak, .lineBreak: writer.add(" ")
				default: break
				}
				return
			}
			switch part.kind {
			case .none, .attributes: break
			case .text: if isEntering { writer.addText(part, found) }
			case .softBreak: if isEntering { writer.add("\n") }
			case .lineBreak: if isEntering { writer.add("<br />\n") }
			case .html: if isEntering { writer.add("<!-- raw HTML omitted -->") }
			case .code:
				guard isEntering else { return }
				writer.add("<code>")
				writer.addText(part, found)
				writer.add("</code>")
			case .emphasis: writer.add(isEntering ? "<em>" : "</em>")
			case .strong: if !place.isInStrong { writer.add(isEntering ? "<strong>" : "</strong>") }
			case .strike: writer.add(isEntering ? "<del>" : "</del>")
			case .link:
				guard isEntering else { return writer.add("</a>") }
				writer.add("<a href=\"")
				writer.addTarget(found.address(of: part))
				writer.addTitle(found.title(of: part))
				writer.add("\">")
			case .image:
				if isEntering {
					writer.add("<img src=\"")
					writer.addTarget(found.address(of: part))
					writer.add("\" alt=\"")
					picture = place.index
				} else {
					writer.addTitle(found.title(of: part))
					writer.add("\" />")
				}
			case .note:
				guard isEntering, let note = found.note(of: part) else { return }
				let count = writer.references[Reference(block: index, part: place.index)] ?? 1
				writer.add("<sup class=\"footnote-ref\"><a href=\"#fn-")
				writer.addName(of: note, to: &writer.html)
				writer.add("\" id=\"fnref-")
				writer.addName(of: note, to: &writer.html)
				if count > 1 { writer.add("-"); writer.add(count) }
				writer.add("\" data-footnote-ref>")
				writer.add(writer.notes[note]?.number ?? 0)
				writer.add("</a></sup>")
			}
		}
	}

	/// Every part twice: before the ones in it, and after them.
	private mutating func visit(
		_ inlines: MarkdownInlines, _ body: (inout MarkdownWriter, Part, Bool, (index: Int, isInStrong: Bool)) -> Void
	) {
		guard var index = inlines.first else { return }
		var path: [Int] = []
		func place() -> (index: Int, isInStrong: Bool) { (index, path.last.map { inlines.parts[$0].kind == .strong } ?? false) }
		while true {
			let part = inlines.parts[index]
			body(&self, part, true, place())
			if let child = part.firstChild {
				path.append(index)
				index = child
				continue
			}
			body(&self, part, false, place())
			while inlines.parts[index].next == nil {
				guard let parent = path.popLast() else { return }
				index = parent
				body(&self, inlines.parts[index], false, place())
			}
			index = inlines.parts[index].next!
		}
	}

	private mutating func addText(_ part: Part, _ inlines: MarkdownInlines) {
		if part.kind == .code { return Self.addLetters(inlines.code(of: part)[...], to: &html) }
		if let letters = inlines.literal(of: part) { return Self.addLetters(letters[...], to: &html) }
		Self.addLetters(inlines.text[part.content], to: &html)
	}

	private mutating func addTarget(_ address: [UInt8]) {
		if !Self.isDangerous(address) { Self.addAddress(address[...], to: &html) }
	}

	private mutating func addTitle(_ title: [UInt8]) {
		guard !title.isEmpty else { return }
		add("\" title=\"")
		Self.addLetters(title[...], to: &html)
	}

	/// Addresses that run something, or read files.
	private static func isDangerous(_ address: [UInt8]) -> Bool {
		func begins(_ text: StaticString) -> Bool {
			address.count >= text.utf8CodeUnitCount && text.withUTF8Buffer { wanted in
				for index in 0..<wanted.count {
					let byte = address[index]
					if (byte >= 65 && byte <= 90 ? byte | 0x20 : byte) != wanted[index] { return false }
				}
				return true
			}
		}
		if begins("data:") {
			return !(begins("data:image/png") || begins("data:image/gif") || begins("data:image/jpeg") || begins("data:image/webp"))
		}
		return begins("javascript:") || begins("vbscript:") || begins("file:")
	}

	// MARK: Bytes

	private mutating func newLine() { if let last = html.last, last != 10 { html.append(10) } }

	private mutating func add(_ text: StaticString) { text.withUTF8Buffer { html += $0 } }

	private mutating func add(_ number: Int) {
		if number >= 10 { add(number / 10) }
		html.append(48 + UInt8(number % 10))
	}

	private mutating func begin(_ tag: StaticString, _ block: MarkdownBlock) {
		newLine()
		add(tag)
		addPlace(block)
		html.append(UInt8(ascii: ">"))
	}

	private mutating func addPlace(_ block: MarkdownBlock) {
		guard places else { return }
		add(" data-sourcepos=\"")
		add(Int(block.startLine))
		add(":")
		add(Int(block.startColumn))
		add("-")
		add(Int(block.endLine))
		add(":")
		add(Int(block.endColumn))
		add("\"")
	}

	private static func addLetters(_ text: ArraySlice<UInt8>, to html: inout [UInt8]) {
		text.withUnsafeBufferPointer { text in
			var copied = 0
			for index in 0..<text.count {
				let byte = text[index]
				guard byte <= 62, byte == 34 || byte == 38 || byte == 60 || byte == 62 else { continue }
				html += text[copied..<index]
				copied = index + 1
				switch byte {
				case 34: html += "&quot;".utf8
				case 38: html += "&amp;".utf8
				case 60: html += "&lt;".utf8
				default: html += "&gt;".utf8
				}
			}
			html += text[copied...]
		}
	}

	private static func addAddress(_ text: ArraySlice<UInt8>, to html: inout [UInt8]) {
		func digit(_ value: UInt8) -> UInt8 { value < 10 ? 48 + value : 55 + value }
		for byte in text {
			switch byte {
			case _ where byte.isLetter || byte.isDigit: html.append(byte)
			case UInt8(ascii: "!"), UInt8(ascii: "#")...UInt8(ascii: "%"), UInt8(ascii: "(")...UInt8(ascii: "/"), UInt8(ascii: ":"), UInt8(ascii: ";"),
				UInt8(ascii: "="), UInt8(ascii: "?"), UInt8(ascii: "@"), UInt8(ascii: "_"), UInt8(ascii: "~"):
				html.append(byte)
			case UInt8(ascii: "&"): html += "&amp;".utf8
			case UInt8(ascii: "'"): html += "&#x27;".utf8
			default: html += [UInt8(ascii: "%"), digit(byte >> 4), digit(byte & 15)]
			}
		}
	}
}
