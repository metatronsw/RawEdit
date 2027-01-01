#if canImport(RawEditEditor)
import RawEditEditor
#endif

/// A part of a text that looks the same all along.
public struct PageRun: Sendable {
	public struct Flags: OptionSet, Sendable {
		public let rawValue: UInt8
		public init(rawValue: UInt8) { self.rawValue = rawValue }
		public static let strike = Flags(rawValue: 1 << 0)
		/// Code within a text: it has a paper of its own.
		public static let code = Flags(rawValue: 1 << 1)
		/// Fainter than the rest.
		public static let quiet = Flags(rawValue: 1 << 2)
		/// The number of a footnote, above the line.
		public static let raised = Flags(rawValue: 1 << 3)
		/// The first and the last of its code, with a little room before and after.
		public static let opens = Flags(rawValue: 1 << 4)
		public static let closes = Flags(rawValue: 1 << 5)
	}
	/// In `PageText.scalars`.
	public internal(set) var range: Range<Int>
	public var face: PageFace
	public var size: Double
	public var flags: Flags = []
	public var token: TokenClass = .none
	/// Indices in `PageText.links` and `PageText.images`; -1: none.
	public var link: Int32 = -1
	public var image: Int32 = -1

	init(from: Int, face: PageFace, size: Double) {
		range = from..<from
		self.face = face
		self.size = size
	}
}

public struct PageLine: Sendable {
	/// In `PageText.scalars`; the spaces and the line end that it closes with are in it.
	public internal(set) var range: Range<Int>
	/// In the text.
	public internal(set) var left = 0.0
	public internal(set) var top = 0.0
	public internal(set) var height = 0.0
	/// From the top of the line down to where the letters stand.
	public internal(set) var baseline = 0.0
	/// Without the spaces at its end.
	public internal(set) var width = 0.0
}

public struct PageImage: Sendable {
	/// As the text has it.
	public let address: [UInt8]
	public internal(set) var width: Double
	public internal(set) var height: Double
}

/// Text broken into lines: a paragraph, a cell of a table, some lines of code.
public final class PageText {
	public internal(set) var scalars: [Unicode.Scalar] = []
	/// One after the other, all of `scalars`.
	public internal(set) var runs: [PageRun] = []
	/// Addresses.
	public internal(set) var links: [[UInt8]] = []
	public internal(set) var images: [PageImage] = []

	public private(set) var lines: [PageLine] = []
	/// Where each character is in its line, and how wide it is; less than 0 for one that is drawn with
	/// the one before it.
	public private(set) var places: [Float] = []
	public private(set) var widths: [Float] = []
	/// Words that are drawn as a whole, in the order of the text.
	public private(set) var words: [Range<Int>] = []

	/// Where it is in its box.
	public internal(set) var left = 0.0
	public internal(set) var top = 0.0
	public private(set) var width = 0.0
	public private(set) var height = 0.0
	/// For whoever draws it, to keep what it made of it.
	public var art: AnyObject?
	/// The place of its first character in its box (see `PageBox.length`).
	public internal(set) var start = 0

	init() {}

	enum Alignment { case left, center, right }

	struct Measures {
		var fonts: PageFonts
		/// The font of the text as a whole, which gives the lines their height.
		var size: Double
		var lineHeight: Double
		/// Code: only its own line ends break it, and tabs go to every eighth column.
		var isCode = false
		var alignment = Alignment.left
	}

	/// Breaks it anew. The lines are `available` wide at most, but for what cannot be divided.
	func breakLines(_ available: Double, _ measures: Measures) {
		measureAll(measures, available)
		lines.removeAll(keepingCapacity: true)
		let count = scalars.count
		let limit = Float(available) + 0.01
		var starts = [0]

		// The place of the last chance to break the line; none yet if it is not after its start.
		var chance = 0
		var x: Float = 0
		var index = 0
		var run = 0
		while index < count {
			let scalar = scalars[index]
			let end = next(index)
			while runs[run].range.upperBound <= index { run += 1 }
			while runs[run].range.lowerBound > index { run -= 1 }
			if scalar == "\n" {
				starts.append(end)
				index = end
				chance = end
				x = 0
				continue
			}
			let width = room(index, end, run)
			let start = starts[starts.count - 1]
			if scalar == " " || scalar == "\t" {
				// Spaces hang over the edge.
				x += width
				index = end
				if !measures.isCode { chance = end }
				continue
			}
			if x + width > limit, index > start, !measures.isCode {
				let from = chance > start ? chance : index
				starts.append(from)
				chance = from
				index = from
				x = 0
				continue
			}
			x += width
			if !measures.isCode, end < count, mayBreak(index, end) { chance = end }
			index = end
		}
		// (The end of the text ends its last line.)
		for (line, start) in starts.enumerated() {
			lines.append(PageLine(range: start..<(line + 1 < starts.count ? starts[line + 1] : count)))
		}
		place(measures, available)
	}

	/// Where the next character begins that is drawn by itself.
	private func next(_ index: Int) -> Int {
		var end = index + 1
		while end < scalars.count, widths[end] < 0 { end += 1 }
		return end
	}

	/// The room around code within a text.
	private func before(_ run: PageRun) -> Float { run.flags.contains(.opens) ? Float(run.size * 0.4) : 0 }

	private func room(_ index: Int, _ end: Int, _ run: Int) -> Float {
		var width = widths[index]
		if runs[run].flags.contains(.code) {
			if index == runs[run].range.lowerBound { width += before(runs[run]) }
			if end == runs[run].range.upperBound, runs[run].flags.contains(.closes) { width += Float(runs[run].size * 0.4) }
		}
		return width
	}

	/// Whether a new line may begin at `next`, after the character at `index`; spaces apart.
	private func mayBreak(_ index: Int, _ next: Int) -> Bool {
		let one = scalars[index], other = scalars[next]
		if one == "\u{FFFC}" || other == "\u{FFFC}" { return other != " " }
		if PageScript.isWide(one) || PageScript.isWide(other) {
			return !PageScript.isClosing(other.value) && !PageScript.isOpening(one.value) && !Self.closes(other) && !Self.opens(one)
				&& other != " " && one != "\u{A0}" && other != "\u{A0}"
		}
		switch one {
		// In `a-b`, but not before a number or at the start of a word (`-x`).
		case "-", "\u{2010}", "\u{2013}", "\u{2014}", "/", "?":
			guard index > 0, Self.isLetter(other) else { return false }
			let before = scalars[index - 1]
			return before != " " && before != "\n" && (one == "/" || Self.isLetter(before) || ("0"..."9").contains(before))
		case "\u{200B}": return true
		default: return false
		}
	}

	private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
		("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || (scalar.value >= 0xC0 && scalar.value < 0x2000)
	}
	private static func closes(_ scalar: Unicode.Scalar) -> Bool {
		switch scalar {
		case ".", ",", ";", ":", "!", "?", ")", "]", "}", "\u{201D}", "\u{2019}", "\u{BB}", "%": return true
		default: return false
		}
	}
	private static func opens(_ scalar: Unicode.Scalar) -> Bool {
		switch scalar {
		case "(", "[", "{", "\u{201C}", "\u{2018}", "\u{201E}", "\u{AB}": return true
		default: return false
		}
	}

	// MARK: Widths

	private func measureAll(_ measures: Measures, _ available: Double) {
		widths = [Float](repeating: -1, count: scalars.count)
		words.removeAll()
		var column = 0
		for run in runs {
			let font = measures.fonts.font(run.face, run.size)
			var index = run.range.lowerBound
			while index < run.range.upperBound {
				let scalar = scalars[index]
				if run.image >= 0 {
					widths[index] = Float(images[Int(run.image)].width)
					index += 1
					continue
				}
				if scalar == "\n" { widths[index] = 0; index += 1; column = 0; continue }
				if scalar == "\t" {
					let columns = 8 - column % 8
					widths[index] = max(font.width(of: " "), 0) * Float(columns)
					column += columns
					index += 1
					continue
				}
				let known = font.width(of: scalar)
				if scalar.value < 0x300, known >= 0 {
					widths[index] = scalar.value == 0xAD ? 0 : known
					// (The sign that makes a key of a figure.)
					if index + 2 < run.range.upperBound, scalars[index + 1].value == 0xFE0F, scalars[index + 2].value == 0x20E3 {
						widths[index] = Float(run.size)
					}
					column += 1
					index = joined(index + 1, run.range.upperBound)
					continue
				}
				if PageScript.isShaped(scalar) {
					var end = index + 1
					while end < run.range.upperBound,
						PageScript.isShaped(scalars[end]) || scalars[end].value == 0x200C || scalars[end].value == 0x200D
							|| PageScript.isJoined(scalars[end])
					{ end += 1 }
					addWords(index..<end, font, available)
					column += end - index
					index = end
					continue
				}
				let end = joined(index + 1, run.range.upperBound)
				let isFlag = end > index + 1 && (0x1F1E6...0x1F1FF).contains(scalar.value)
				let isEmoji = isFlag || end > index + 1 && scalars[index + 1].value == 0xFE0F && Cell(scalar).isEmojiForm(before: .continuation)
				if isEmoji || (known < 0 && PageScript.isWide(scalar)) {
					// Every font that has them makes them about as wide as they are high.
					widths[index] = Float(run.size)
					column += 2
				} else if known >= 0 {
					widths[index] = PageScript.isJoined(scalar) ? 0 : known
					column += 1
				} else {
					addWords(index..<end, font, available)
					column += 1
				}
				index = end
			}
		}
	}

	/// The end of what belongs to the character before `index`: marks, and what makes one emoji of several.
	private func joined(_ index: Int, _ end: Int) -> Int {
		var index = index
		if index < end, (0x1F1E6...0x1F1FF).contains(scalars[index - 1].value), (0x1F1E6...0x1F1FF).contains(scalars[index].value) {
			index += 1
		}
		while index < end {
			let value = scalars[index].value
			if value == 0x200D, index + 1 < end, PageScript.isWide(scalars[index - 1]) || scalars[index - 1].value == 0xFE0F {
				index += 2
			} else if value >= 0x300, PageScript.isJoined(scalars[index]) && !PageScript.isShaped(scalars[index]) || (0x1F3FB...0x1F3FF).contains(value) {
				index += 1
			} else {
				break
			}
		}
		return min(index, end)
	}

	/// One word, or, if no line is wide enough for it, as many letters at a time as fit. (Some scripts have no
	/// spaces; where their words end would take a dictionary to tell.)
	private func addWords(_ range: Range<Int>, _ font: PageFont, _ available: Double) {
		var from = range.lowerBound
		while from < range.upperBound {
			var to = range.upperBound
			var width = font.width(ofWord: scalars[from..<to])
			if width > available, available > 0, to - from > 1 {
				var low = from + 1, high = to
				while low < high {
					let middle = (low + high + 1) / 2
					if font.width(ofWord: scalars[from..<middle]) <= available { low = middle } else { high = middle - 1 }
				}
				to = low
				while to > from + 1, PageScript.isJoined(scalars[to]) { to -= 1 }
				width = font.width(ofWord: scalars[from..<to])
			}
			words.append(from..<to)
			widths[from] = Float(width)
			from = to
		}
	}

	// MARK: Places

	private func place(_ measures: Measures, _ available: Double) {
		places = [Float](repeating: 0, count: scalars.count)
		let base = measures.fonts.font([], measures.size)
		let lineHeight = toWhole(measures.size * measures.lineHeight * 64) / 64
		let above = (lineHeight - base.ascent - base.descent) / 2 + base.ascent
		var top = 0.0
		var run = 0
		width = 0
		for number in lines.indices {
			let range = lines[number].range
			var x: Float = 0, visible: Float = 0, tallest = 0.0
			var hasRightToLeft = false
			var index = range.lowerBound
			while index < range.upperBound {
				while runs[run].range.upperBound <= index { run += 1 }
				let end = next(index), one = runs[run]
				let whole = room(index, end, run)
				places[index] = x + (index == one.range.lowerBound ? before(one) : 0)
				for other in index + 1..<max(end, index + 1) { places[other] = places[index] }
				x += whole
				let scalar = scalars[index]
				if scalar != " ", scalar != "\n", scalar != "\t" { visible = x }
				if one.image >= 0 { tallest = max(tallest, images[Int(one.image)].height) }
				if PageScript.isRightToLeft(scalar) { hasRightToLeft = true }
				index = end
			}
			if hasRightToLeft { turn(range) }
			lines[number].width = Double(visible)
			lines[number].top = top
			// A picture stands on the line like a letter.
			lines[number].baseline = max(above, tallest)
			lines[number].height = lineHeight + max(tallest - above, 0)
			top += lines[number].height
			width = max(width, Double(visible))
		}
		height = top
		align(measures.alignment, available)
	}

	private func align(_ alignment: Alignment, _ available: Double) {
		guard alignment != .left, available < 1e6 else { return }
		for number in lines.indices {
			let rest = max(available - lines[number].width, 0)
			lines[number].left = alignment == .center ? rest / 2 : rest
		}
	}

	/// Words from right to left that stand next to each other change places. (Not the whole of the
	/// rules for mixed texts: a paragraph always begins on the left.)
	private func turn(_ range: Range<Int>) {
		var index = range.lowerBound
		while index < range.upperBound {
			guard PageScript.isRightToLeft(scalars[index]) else { index = next(index); continue }
			// Up to the last such word that only spaces and signs separate from this one.
			var end = next(index), at = end
			while at < range.upperBound {
				let scalar = scalars[at]
				if PageScript.isRightToLeft(scalar) { end = next(at) } else if Self.isLetter(scalar) || scalar == "\n" || widths[at] < 0 { break }
				at = next(at)
			}
			let left = places[index]
			var right = left
			for one in index..<end where widths[one] >= 0 { right = max(right, places[one] + widths[one]) }
			var one = index
			while one < end {
				let after = next(one)
				let new = left + right - places[one] - widths[one]
				for other in one..<after { places[other] = new }
				one = after
			}
			index = end
		}
	}

	// MARK: Where is what

	/// The line at this height, or the nearest one.
	func line(at y: Double) -> Int {
		var low = 0, high = lines.count - 1
		while low < high {
			let middle = (low + high + 1) / 2
			if lines[middle].top <= y { low = middle } else { high = middle - 1 }
		}
		return low
	}

	/// The line that this character is in.
	func line(of offset: Int) -> Int {
		var low = 0, high = lines.count - 1
		while low < high {
			let middle = (low + high + 1) / 2
			if lines[middle].range.lowerBound <= offset { low = middle } else { high = middle - 1 }
		}
		return low
	}

	/// The place between two characters that is nearest to this point of the text; `isOn`: the character
	/// that is there, if any.
	func offset(x: Double, y: Double) -> (offset: Int, isOn: Int?) {
		guard !lines.isEmpty else { return (0, nil) }
		let line = lines[line(at: y)]
		let x = Float(x - line.left)
		var best = line.range.lowerBound, distance = Float.infinity, on: Int?
		var index = line.range.lowerBound
		while index < line.range.upperBound {
			let end = next(index)
			let scalar = scalars[index]
			if scalar == "\n" { break }
			let from = places[index], to = from + widths[index]
			let isTurned = PageScript.isRightToLeft(scalar)
			// Within a word the letters are taken to be even.
			for (place, at) in [(isTurned ? to : from, index), (isTurned ? from : to, end)] where abs(x - place) < distance {
				distance = abs(x - place)
				best = at
			}
			if x >= from, x < to {
				on = index
				best = (x - from < to - x) != isTurned ? index : end
				if end - index > 1, PageScript.isShaped(scalar) {
					let part = (isTurned ? to - x : x - from) / max(to - from, 0.01)
					best = index + Int(toWhole(Double(part * Float(end - index))))
				}
				break
			}
			index = end
		}
		// After the space that the line was broken at is the next line already.
		if best == line.range.upperBound, best > line.range.lowerBound, line.range.upperBound < scalars.count { best -= 1 }
		return (best, y >= line.top && y < line.top + line.height ? on : nil)
	}

	/// What to mark for some characters, in the text; one after the other in a line are one.
	func rects(_ range: Range<Int>) -> [PageRect] {
		var rects: [PageRect] = []
		guard !range.isEmpty, !lines.isEmpty else { return rects }
		var number = line(of: range.lowerBound)
		while number < lines.count, lines[number].range.lowerBound < range.upperBound {
			let line = lines[number]
			number += 1
			var last: (from: Float, to: Float)?
			func close() {
				guard let one = last, one.to > one.from else { return }
				rects.append(PageRect(x: line.left + Double(one.from), y: line.top, width: Double(one.to - one.from), height: line.height))
			}
			for index in max(line.range.lowerBound, range.lowerBound)..<max(min(line.range.upperBound, range.upperBound), line.range.lowerBound)
			where index >= range.lowerBound {
				var from = places[index], to = from + max(widths[index], 0)
				if let word = word(at: index), word.count > 1 {
					let one = (widths[word.lowerBound]) / Float(word.count)
					let place = Float(PageScript.isRightToLeft(scalars[word.lowerBound]) ? word.upperBound - 1 - index : index - word.lowerBound)
					from = places[word.lowerBound] + place * one
					to = from + one
				}
				if let known = last, from <= known.to + 8, to >= known.from - 8 {
					last = (min(known.from, from), max(known.to, to))
				} else {
					close()
					last = (from, to)
				}
			}
			close()
		}
		return rects
	}

	private func word(at index: Int) -> Range<Int>? {
		guard !words.isEmpty else { return nil }
		var low = 0, high = words.count - 1
		while low < high {
			let middle = (low + high + 1) / 2
			if words[middle].lowerBound <= index { low = middle } else { high = middle - 1 }
		}
		return words[low].contains(index) ? words[low] : nil
	}

	/// The run that this character is in.
	func run(at offset: Int) -> PageRun? {
		var low = 0, high = runs.count - 1
		guard high >= 0, scalars.indices.contains(offset) else { return nil }
		while low < high {
			let middle = (low + high + 1) / 2
			if runs[middle].range.lowerBound <= offset { low = middle } else { high = middle - 1 }
		}
		return runs[low]
	}
}

/// To the nearest whole number, for what is not negative. (`rounded()` needs a function of the C library, which
/// a browser does not have.)
@inline(__always)
func toWhole(_ number: Double) -> Double { (number + 0.5).rounded(.down) }

public struct PageRect: Equatable, Sendable {
	public var x: Double
	public var y: Double
	public var width: Double
	public var height: Double

	public init(x: Double, y: Double, width: Double, height: Double) {
		self.x = x
		self.y = y
		self.width = width
		self.height = height
	}
}
