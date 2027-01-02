import Foundation

/// Places that an HTML text and its page have in common: where the body begins and ends, and the elements with an `id`.
/// What lies between two of them is taken as even.
struct HTMLMarks: Equatable, Sendable {
	/// Lines from 1. `end` is the first one after the body.
	var start = 1
	var end = 2
	var names: [(name: String, line: Int)] = []
	/// The bytes of each `rel` of a `<link>` that is not plainly harmless; see `withoutConnections`.
	private(set) var connections: [Range<Int>] = []

	/// Something would run: a `<script>` that is not only data, `onclick="…"` and the like, a `javascript:` link.
	private(set) var hasScripts = false

	static let most = 2000

	static func == (a: HTMLMarks, b: HTMLMarks) -> Bool {
		a.start == b.start && a.end == b.end && a.names.elementsEqual(b.names, by: ==)
	}

	/// One way through the text; comments, scripts and styles are passed over.
	init(_ text: [UInt8]) {
		var line = 1, at = 0
		var hasStart = false, bodyEnd: Int?
		let count = text.count

		/// Goes on to `to`, counting the lines.
		func move(_ to: Int) {
			let to = min(to, count)
			while at < to {
				if text[at] == 10 { line += 1 }
				at += 1
			}
		}
		/// `word` in small letters is at this place.
		func stands(_ word: StaticString, _ place: Int) -> Bool {
			guard place + word.utf8CodeUnitCount <= count else { return false }
			for index in 0..<word.utf8CodeUnitCount {
				let byte = text[place + index]
				if (byte >= 65 && byte <= 90 ? byte | 0x20 : byte) != word.utf8Start[index] { return false }
			}
			return true
		}
		func isName(_ place: Int) -> Bool {
			guard place < count else { return false }
			let byte = text[place] | 0x20
			return byte >= 97 && byte <= 122 || text[place] >= 48 && text[place] <= 57 || text[place] == 45
		}
		func isSpace(_ place: Int) -> Bool { place < count && (text[place] == 32 || (9...13).contains(text[place])) }
		func skip(past word: StaticString) {
			while at < count, !stands(word, at) { move(at + 1) }
			move(at + word.utf8CodeUnitCount)
		}

		while at < count {
			guard text[at] == 60 else { move(at + 1); continue }
			if stands("<!--", at) {
				// `<!-->` and `<!--->` are whole.
				move(at + 2)
				skip(past: "-->")
				continue
			}
			if stands("</body", at) { bodyEnd = line; move(at + 6); continue }
			guard isName(at + 1) else { move(at + 1); continue }
			let isBody = stands("<body", at) && !isName(at + 5)
			let isScript = stands("<script", at) && !isName(at + 7), isStyle = stands("<style", at) && !isName(at + 6)
			let isLink = stands("<link", at) && !isName(at + 5), from = line
			var hasSource = false, isData = false
			move(at + 1)
			while isName(at) { move(at + 1) }
			// The attributes.
			while at < count, text[at] != 62 {
				guard !isSpace(at), text[at] != 47 else { move(at + 1); continue }
				let isID = stands("id", at) && !isName(at + 2), isRel = isLink && stands("rel", at) && !isName(at + 3)
				let isHandler = stands("on", at) && (2...4).allSatisfy { isName(at + $0) }, isAddress = stands("href", at) && !isName(at + 4)
				let isSource = isScript && stands("src", at) && !isName(at + 3), isType = isScript && stands("type", at) && !isName(at + 4)
				while at < count, text[at] != 61, text[at] != 62, text[at] != 47, !isSpace(at) { move(at + 1) }
				while isSpace(at) { move(at + 1) }
				guard at < count, text[at] == 61 else { continue }
				move(at + 1)
				while isSpace(at) { move(at + 1) }
				guard at < count, text[at] != 62 else { continue }
				let quote = text[at] == 34 || text[at] == 39 ? text[at] : 0
				if quote != 0 { move(at + 1) }
				let value = at
				while at < count, quote != 0 ? text[at] != quote : !isSpace(at) && text[at] != 62 { move(at + 1) }
				if isID, at > value, at - value <= 200, names.count < HTMLMarks.most {
					names.append((String(decoding: text[value..<at], as: UTF8.self), from))
				}
				if isRel, (value..<at).contains(where: { text[$0] == 38 || stands("preconnect", $0) || stands("dns-prefetch", $0) }) {
					connections.append(value..<at)
				}
				if at > value {
					if isHandler || isAddress && stands("javascript:", value) { hasScripts = true }
					if isSource { hasSource = true }
					// "module", "text/javascript", "application/ecmascript"; any other kind is not run.
					if isType { isData = !stands("module", value) && !(value..<at).contains { stands("javascript", $0) || stands("ecmascript", $0) } }
				}
				if quote != 0 { move(at + 1) }
			}
			move(at + 1)
			if isBody, !hasStart { start = from; hasStart = true }
			if isScript {
				let inside = at
				skip(past: "</script")
				let isEmpty = !(inside..<at).contains { !isSpace($0) && $0 < at - 8 }
				if !isData, hasSource || !isEmpty { hasScripts = true }
			} else if isStyle { skip(past: "</style") }
		}
		end = max(bodyEnd ?? line + 1, start + 1)
	}

	/// The same text, as long as before, without `<link rel="preconnect">` and `dns-prefetch`: WebKit obeys them even where
	/// everything that could be loaded is blocked. (Text in `&` signs there is taken for one of them.)
	static func withoutConnections(_ data: Data) -> Data {
		let marks = HTMLMarks(Array(data))
		guard !marks.connections.isEmpty else { return data }
		var data = Data(data)
		for range in marks.connections { for index in range { data[data.startIndex + index] = 45 } }
		return data
	}
}
