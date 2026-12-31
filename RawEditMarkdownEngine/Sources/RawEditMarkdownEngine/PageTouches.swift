/// Changes to finished HTML from cmark. They count on its way of writing: attributes always in
/// `"`, and never a bare `<` or `>` in a text or an attribute.
enum PageTouches {
	private static let pictures = Array(" class=\"md-images\"".utf8)
	private static let spaces = Array("<span class=\"md-sp\">".utf8)
	private static let spacesEnd = Array("</span>".utf8)

	/// Paragraphs that hold only pictures, links with one picture, white space and line breaks
	/// get a class.
	static func markedPictures(_ html: [UInt8]) -> [UInt8] {
		var out: [UInt8] = []
		out.reserveCapacity(html.count + 256)
		var position = 0, copied = 0
		while position < html.count {
			guard html[position] == UInt8(ascii: "<"), starts(html, with: "<p", at: position) else {
				position += 1
				continue
			}
			let name = position + 2
			// Whatever was read here has no other paragraph in it: no byte is read three times.
			if let end = endOfPictures(html, tagFrom: name) {
				out += html[copied..<name]
				out += pictures
				copied = name
				position = end
			} else {
				position = name
			}
		}
		out += html[copied...]
		return out
	}

	/// Where the paragraph ends whose tag goes on at `start`, if it is only pictures.
	private static func endOfPictures(_ html: [UInt8], tagFrom start: Int) -> Int? {
		guard start < html.count,
			html[start] == UInt8(ascii: ">") || starts(html, with: " data-sourcepos=\"", at: start),
			var position = endOfTag(html, from: start)
		else { return nil }
		position = endOfSpace(html, from: position)
		var hasPicture = false
		while true {
			if hasPicture, starts(html, with: "</p>", at: position) { return position + 4 }
			let isLink = starts(html, with: "<a ", at: position)
			if isLink {
				guard let end = endOfTag(html, from: position) else { return nil }
				position = end
			}
			guard starts(html, with: "<img ", at: position), let end = endOfTag(html, from: position) else { return nil }
			position = end
			hasPicture = true
			if isLink {
				guard starts(html, with: "</a>", at: position) else { return nil }
				position += 4
			}
			position = endOfSpace(html, from: position)
			if starts(html, with: "<br />", at: position) { position = endOfSpace(html, from: position + 6) }
		}
	}

	/// Runs of spaces outside tags and code blocks get an element of their own.
	static func keptSpaces(_ html: [UInt8]) -> [UInt8] {
		var out: [UInt8] = []
		out.reserveCapacity(html.count + 256)
		var position = 0, isInCode = false
		while position < html.count {
			let start = position
			if html[position] == UInt8(ascii: "<") {
				if starts(html, with: "<pre", at: position) { isInCode = true }
				if starts(html, with: "</pre", at: position) { isInCode = false }
				position = endOfTag(html, from: position) ?? html.count
				out += html[start..<position]
			} else if html[position] == 0x20, !isInCode {
				while position < html.count, html[position] == 0x20 { position += 1 }
				let isRun = position - start > 1
				if isRun { out += spaces }
				out += html[start..<position]
				if isRun { out += spacesEnd }
			} else {
				out.append(html[position])
				position += 1
			}
		}
		return out
	}

	private static func starts(_ html: [UInt8], with text: StaticString, at position: Int) -> Bool {
		guard position + text.utf8CodeUnitCount <= html.count else { return false }
		return text.withUTF8Buffer { wanted in
			for offset in 0..<wanted.count where html[position + offset] != wanted[offset] { return false }
			return true
		}
	}

	private static func endOfTag(_ html: [UInt8], from start: Int) -> Int? {
		var position = start
		while position < html.count {
			position += 1
			if html[position - 1] == UInt8(ascii: ">") { return position }
		}
		return nil
	}

	/// White space of ASCII and of Unicode (U+00A0, 1680, 2000–200A, 2028, 2029, 202F, 205F, 3000).
	private static func endOfSpace(_ html: [UInt8], from start: Int) -> Int {
		var position = start
		while position < html.count {
			let byte = html[position]
			if byte == 0x20 || (0x09...0x0D).contains(byte) {
				position += 1
			} else if byte == 0xC2, position + 1 < html.count, html[position + 1] == 0xA0 {
				position += 2
			} else if (0xE1...0xE3).contains(byte), position + 2 < html.count {
				switch (byte, html[position + 1], html[position + 2]) {
				case (0xE1, 0x9A, 0x80), (0xE2, 0x80, 0x80...0x8A), (0xE2, 0x80, 0xA8...0xA9), (0xE2, 0x80, 0xAF),
					(0xE2, 0x81, 0x9F), (0xE3, 0x80, 0x80):
					position += 3
				default: return position
				}
			} else {
				return position
			}
		}
		return position
	}
}
