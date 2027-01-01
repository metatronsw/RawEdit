// Random work with the editor, the same steps for the same seed. Compiled natively and for
// WebAssembly, only from what the package offers to everybody (see check.sh).
struct Dice {
	var state: UInt64
	mutating func next() -> UInt64 {
		state &+= 0x9E37_79B9_7F4A_7C15
		var z = state
		z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
		z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
		return z ^ (z >> 31)
	}
	mutating func roll(_ n: Int) -> Int { n <= 0 ? 0 : Int(next() % UInt64(n)) }
}
struct Mark {
	var value: UInt64 = 0xCBF2_9CE4_8422_2325
	mutating func add(_ x: Int) { value = (value ^ UInt64(bitPattern: Int64(x))) &* 0x100_0000_01B3; value ^= value >> 29 }
}

public final class Trial {
	let document: TextBuffer
	public let editor: Editor
	var dice: Dice
	/// Of everything seen so far: any difference stays in it.
	var mark = Mark()
	public private(set) var frame: Frame
	/// Searches, undos, jobs done (to see that they were tried).
	public var counts = [0, 0, 0, 0, 0, 0, 0]
	/// What somebody has who only gets the changes, and sends some of their own.
	private var mirror: [UInt8]
	let words = ["a", " ", "\n", "}", "\"", "ű", "é", "日本", "e\u{301}", "\t", "🟢", "❤\u{FE0F}", "word ", "a-b? ", "// ", "**x**", "<b>", "'"]

	/// `wraps`: 0 not, 1 at words, 2 at any character, 3 at words by the rules of browsers.
	public init(_ bytes: [UInt8], path: String, wraps: Int, columns: Int, rows: Int, seed: Int) throws {
		document = TextBuffer(bytes: bytes)
		editor = Editor(document: document, columns: columns, rows: rows)
		editor.wrap = wraps == 0 ? .none : wraps == 2 ? .character : .word
		if wraps == 3 { editor.gridRules = .browser }
		document.collectsChanges = true
		mirror = bytes
		editor.chooseLanguage(forPath: path)
		dice = Dice(state: UInt64(seed))
		frame = try editor.render()
	}

	public func draw() throws { frame = try editor.render() }

	public func key(_ text: String) throws {
		try editor.insert(text: text)
		frame = try editor.render()
	}
	public func go(to offset: Int) throws {
		try editor.goTo(offset: min(offset, document.count))
		frame = try editor.render()
	}
	/// The jobs that run beside the editor in the app. Returns whether there was one.
	public func work() throws -> Bool {
		if let job = editor.columnJob() { _ = editor.apply(try job.run()); counts[0] += 1; return true }
		if dice.roll(2) == 0, let job = editor.blockJob() { _ = editor.apply(try job.run()); counts[1] += 1; return true }
		if let job = editor.prefetchJob() { editor.apply(try job.run()); counts[1] += 1; return true }
		return false
	}

	func piece() -> String {
		var text = ""
		for _ in 0...dice.roll(4) { text += words[dice.roll(words.count)] }
		return text
	}

	/// One random change (or a move and a change), then what is on the screen goes into the mark.
	public func step() throws {
		var count = document.count
		if dice.roll(6) == 0 { try editor.goTo(offset: dice.roll(count + 1)) }
		if dice.roll(3) == 0 {
			let moves: [Editor.Movement] = [.left, .right, .up, .down, .lineStart, .lineEnd, .pageUp, .pageDown, .wordLeft, .wordRight]
			try editor.move(moves[dice.roll(moves.count)], extend: dice.roll(3) == 0)
		}
		// Any command of a menu, by its id; the hex view and other encodings only for a moment.
		if dice.roll(8) == 0 {
			let listed = Command.list[dice.roll(Command.list.count)]
			if let command = Command(id: listed.id) {
				let state = editor.state(of: command)
				mark.add((state.isAvailable ? 1 : 0) + (state.isOn == true ? 2 : 0))
				mark.add(try editor.perform(command) ? 1 : 0)
				if let notice = editor.notice { for byte in notice.code.rawValue.utf8 { mark.add(Int(byte)) } }
				editor.notice = nil
				frame = try editor.render()
				try look()
				if editor.mode == .hex { try editor.perform(.toggleHex) }
				editor.encoding = .utf8
			}
		}
		count = document.count
		// Long stretches selected and typed over would soon leave nothing to try.
		if let selected = editor.selection, selected.count > min(3000, count / 50) { editor.clearSelection() }
		switch dice.roll(20) {
		case 0...6: try editor.insert(text: piece())
		case 7, 8: try editor.deleteBackward()
		case 9: try editor.deleteForward()
		case 10:
			let from = dice.roll(count + 1)
			try editor.select(from..<min(from + dice.roll(min(300, count / 50)), count))
			try editor.insert(text: piece())
		case 11:
			let from = dice.roll(count + 1), other = dice.roll(count + 1)
			let bytes = try document.bytes(in: from..<min(from + dice.roll(400), count))
			document.replace(other..<min(other + dice.roll(200), count), with: bytes)
		case 12, 13, 14: if try editor.undo() { counts[2] += 1 }
		case 15, 16: if try editor.redo() { counts[3] += 1 }
		case 17: try editor.scroll(rows: dice.roll(90) - 45); try editor.scroll(toFraction: Double(dice.roll(1000)) / 1000)
		case 18:
			let pattern = words[dice.roll(words.count)]
			if try editor.find(Array(pattern.utf8), backward: dice.roll(2) == 0) { counts[4] += 1; try editor.insert(text: piece()) }
		default:
			if dice.roll(4) == 0, let pattern = try editor.searchPattern(for: "[a-zé]+[0-9]?\\b", syntax: .regularExpression) {
				let job = editor.searchJob(pattern: pattern)
				if let found = try job.run(), try editor.show(match: found, version: job.version) { counts[5] += 1; try editor.deleteBackward() }
			} else { try editor.insert(bytes: Array(piece().utf8)) }
		}
		if dice.roll(3) == 0 { _ = try work() }
		if dice.roll(8) == 0 { try exchange() }
		frame = try editor.render()
		try look()
	}

	/// Both sides changed the text without knowing of each other; the other one was first.
	func exchange() throws {
		let batch = document.takeChanges()
		var theirs: [TextChange] = []
		var end = mirror.count
		for _ in 0..<dice.roll(4) {
			func whole(_ offset: Int) -> Int {
				var offset = offset
				while offset < mirror.count, mirror[offset] & 0xC0 == 0x80 { offset += 1 }
				return offset
			}
			let from = whole(dice.roll(end + 1)), to = whole(min(from + dice.roll(12), end))
			guard from <= end, to <= end else { break }
			theirs.append(TextChange(offset: from, removed: to - from, inserted: Array(piece().utf8)))
			end = from
		}
		mirror = try TextChange.apply(theirs, to: mirror)
		try editor.apply(theirs)
		if let batch {
			mirror = try TextChange.apply(TextChange.moved(batch.changes, over: theirs, othersFirst: true), to: mirror)
			document.acknowledge(upTo: batch.number)
		}
		counts[6] += 1
	}

	func look() throws {
		for cell in frame.cells { mark.add(Int(cell.scalar.value)); mark.add(Int(cell.style.rawValue)) }
		mark.add(frame.cursor.map { $0.column << 16 | $0.row } ?? -1)
		let status = try editor.status()
		mark.add(status.count); mark.add(status.line ?? -1); mark.add(status.column ?? -1)
		mark.add(status.columnCount ?? -1); mark.add(status.lineCount ?? -1); mark.add(document.pieceCount)
		let offset = dice.roll(document.count + 1)
		let line = try document.line(at: offset) ?? -1
		mark.add(line)
		mark.add(try document.offset(ofLine: line) ?? -1)
	}

	/// Every byte, and where every line starts.
	public func all() throws -> UInt64 {
		var whole = mark
		let bytes = try document.bytes(in: 0..<document.count)
		for byte in bytes { whole.add(Int(byte)) }
		var line = 0
		while let start = try document.offset(ofLine: line) { whole.add(start); line += 1 }
		whole.add(line)
		try exchange()
		whole.add(try document.bytes(in: 0..<document.count) == mirror ? 1 : 0)
		if try document.bytes(in: 0..<document.count) != mirror { fatalError("the two sides differ") }
		return whole.value
	}
	public var pieces: Int { document.pieceCount }
	public var size: Int { document.count }
}

/// Where every letter and line of a formatted page is, at three widths. The letters are half as wide as
/// high, some a little less: what counts is that both builds do the same sums.
public func pageMark(_ bytes: [UInt8]) -> UInt64 {
	var mark = Mark()
	let content = PageContent(bytes)
	let fonts = PageFonts { face, size in
		let letter = Float(size) * (face.contains(.bold) ? 0.55 : 0.5)
		return PageFont(face: face, size: size, ascent: size, descent: size * 0.25) { first in
			var widths: [Float] = []
			for index in 0..<256 { widths.append(first < 0x2500 ? letter - Float(index % 7) * 0.125 : -1) }
			return widths
		} measure: { Double($0.count) * size * 0.6 }
	}
	for width in [320.0, 555.5, 900] {
		let page = PageLayout(content, style: PageStyle(), width: width, fonts: fonts)
		for item in 0..<content.items.count {
			let box = page.box(item)
			mark.add(Int((page.top(of: item) * 64).rounded(.down)))
			for text in box.texts {
				for line in text.lines {
					mark.add(line.range.upperBound)
					mark.add(Int((line.top * 64).rounded(.down))); mark.add(Int((line.width * 64).rounded(.down)))
				}
				for place in text.places { mark.add(Int((place * 64).rounded(.down))) }
				for scalar in text.scalars { mark.add(Int(scalar.value)) }
			}
		}
		mark.add(Int((page.height * 64).rounded(.down)))
		mark.add(content.items.count)
	}
	return mark.value
}

/// The colours of a text as one number: the checksum of highlight.json (`k:true` for each token).
public func colourSum(_ bytes: [UInt8], ext: [UInt8]) -> UInt32 {
	var sum: UInt32 = 0x811C_9DC5
	for token in CodeHighlight.tokens(bytes: bytes, ext: ext) ?? [] {
		for byte in Array((token.kind.rawValue + ":").utf8) + Array(bytes[token.range]) { sum = (sum ^ UInt32(byte)) &* 0x0100_0193 }
		sum = (sum ^ 1) &* 0x0100_0193
	}
	return sum
}
