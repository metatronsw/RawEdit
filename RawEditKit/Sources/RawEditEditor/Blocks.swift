#if canImport(RawEditText)
import RawEditText
#endif

extension Editor {
	/// How much is read after the cursor for the end of a block. (Before it: `autoIndentReach`.)
	static let blockReach = 8 << 20

	/// Selects what is between the `{` and the `}` around the cursor. Right beside one of them it is that block. If all of
	/// it is selected already, or the selection reaches out of it, the next one around it. Brackets in strings and comments
	/// do not count, where the kind of text is known. The view stays where it is. False if there is no such block.
	@discardableResult
	public func selectBlock() throws -> Bool {
		sync()
		guard mode == .text else { return false }
		guard let block = try part(around: selection ?? cursor..<cursor, isUnit: false) else {
			notice = CodedText(.noBlock)
			return false
		}
		setSelection(anchor: block.lowerBound, cursor: block.upperBound)
		return true
	}

	/// What is inside of the innermost `{ }` around `range` that has more in it; or that unit itself.
	func part(around range: Range<Int>, isUnit: Bool) throws -> Range<Int>? {
		let snapshot = document.snapshot()
		let isPlace = range.isEmpty
		func holds(_ open: Int, _ close: Int) -> Bool {
			guard close > open + 1 else { return false }
			if isPlace { return open <= range.lowerBound && range.lowerBound <= close + 1 }
			return open < range.lowerBound && range.upperBound <= close && range != open + 1..<close
		}

		func holds(_ unit: Range<Int>, _ range: Range<Int>) -> Bool {
			guard unit.lowerBound <= range.lowerBound, range.upperBound <= unit.upperBound, unit != range else { return false }
			// Right behind it is the next line, or the end of the text.
			return !isPlace || range.lowerBound < unit.upperBound || unit.upperBound == snapshot.count
		}

		// From where nothing is open, if that is near enough.
		let from = try startOfScan(for: range.lowerBound, in: snapshot)
		var rules = IndentRules()
		rules.hasOnlyBrackets = true
		let limit = min(range.upperBound + Editor.blockReach, snapshot.count)
		var bytes: [UInt8] = []
		// Most blocks end soon. If this one does not, once more with more of the text: a whole file can be a single line,
		// which cannot be taken up in the middle.
		var reach = 64 << 10
		while true {
			let end = min(range.upperBound + reach, limit)
			bytes += try snapshot.bytes(in: from + bytes.count..<end)
			var scanner = IndentScanner(indentRules ?? rules, step: 1)
			scanner.notesPairs = true
			var start = 0
			while start < bytes.count {
				let feed = bytes[start...].firstIndex(of: 0x0A) ?? bytes.count
				var text = start
				while text < feed, bytes[text] == 0x20 || bytes[text] == 0x09 { text += 1 }
				let stop = feed > text && bytes[feed - 1] == 0x0D ? feed - 1 : feed
				scanner.read(bytes[text..<stop], column: text - start, isKnown: false)
				for pair in scanner.pairs {
					if isUnit {
						if from + pair.close + Editor.unitMargin < range.upperBound { continue }
						if let unit = try unit(of: pair, in: bytes, from: from, snapshot: snapshot), holds(unit, range) { return unit }
					} else if pair.kind != .element, holds(from + pair.open, from + pair.close) {
						return from + pair.open + 1..<from + pair.close
					}
				}
				scanner.pairs.removeAll(keepingCapacity: true)
				start = feed + 1
			}
			// What is not open yet at the cursor will not be later either.
			if end == limit || !scanner.isOpen(before: range.lowerBound - from + 1) { return nil }
			reach *= 8
		}
	}

	/// Where to begin reading so that what is open at `place` is known: at the start if that is near, else at the
	/// outermost line that `place` is part of, or some way before it. Then what is open from further back stays unknown.
	/// `reach`: how much before it is read where no line tells.
	func startOfScan(for place: Int, in snapshot: TextSnapshot, reach: Int = Editor.autoIndentReach) throws -> Int {
		guard place > Editor.autoIndentReach else { return 0 }
		let from = place - reach
		if case .found(let feed) = try snapshot.lineFeed(before: place), feed >= from {
			if let header = try headers(of: feed + 1).first, header >= from { return header }
			if case .found(let first) = try snapshot.lineFeed(atOrAfter: from) { return min(first, feed) + 1 }
			return feed + 1
		}
		// In the middle of a very long line, perhaps of a string: most often it is JSON, where a `{"` after one of these
		// signs is none.
		let bytes = try snapshot.bytes(in: from..<min(from + (64 << 10), place))
		var at = 1
		while at + 1 < bytes.count {
			if bytes[at] == 0x7B, bytes[at + 1] == 0x22, [0x2C, 0x3A, 0x5B, 0x20].contains(bytes[at - 1]) { return from + at }
			at += 1
		}
		return from
	}
}
