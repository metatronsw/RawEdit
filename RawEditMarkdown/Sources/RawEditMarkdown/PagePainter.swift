import CoreGraphics
import CoreText
import Foundation
import RawEditEditor
import RawEditPage

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Where the letters of a page come from. The lines are broken by the widths in these fonts, without kerning and
/// ligatures: with the same font files every program breaks them at the same places.
public struct MarkdownFonts: Sendable {
	public var font: @Sendable (_ face: PageFace, _ size: CGFloat) -> CTFont
	public init(_ font: @escaping @Sendable (_ face: PageFace, _ size: CGFloat) -> CTFont) { self.font = font }

	/// The fonts of the system.
	public static var system: MarkdownFonts {
		MarkdownFonts { face, size in
			#if canImport(AppKit)
			let font = face.contains(.mono)
				? NSFont.monospacedSystemFont(ofSize: size, weight: face.contains(.bold) ? .semibold : .regular)
				: NSFont.systemFont(ofSize: size, weight: face.contains(.bold) ? .semibold : .regular)
			#else
			let font = face.contains(.mono)
				? UIFont.monospacedSystemFont(ofSize: size, weight: face.contains(.bold) ? .semibold : .regular)
				: UIFont.systemFont(ofSize: size, weight: face.contains(.bold) ? .semibold : .regular)
			#endif
			return face.contains(.italic) ? MarkdownFonts.slanted(font as CTFont) : font as CTFont
		}
	}

	/// By the names of font files or families that the system or the program has.
	public static func named(_ text: String, code: String) -> MarkdownFonts {
		MarkdownFonts { face, size in
			var font = CTFontCreateWithName((face.contains(.mono) ? code : text) as CFString, size, nil)
			if face.contains(.bold) { font = CTFontCreateCopyWithSymbolicTraits(font, 0, nil, .traitBold, .traitBold) ?? font }
			return face.contains(.italic) ? MarkdownFonts.slanted(font) : font
		}
	}

	private static func slanted(_ font: CTFont) -> CTFont {
		if let italic = CTFontCreateCopyWithSymbolicTraits(font, 0, nil, .traitItalic, .traitItalic),
			CTFontGetSymbolicTraits(italic).contains(.traitItalic)
		{ return italic }
		var slant = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
		return CTFontCreateCopyWithAttributes(font, 0, &slant, nil)
	}
}

/// The fonts of one page with their widths.
final class PageFontBook {
	let set: MarkdownFonts
	private var fonts: [PageFace: [CGFloat: CTFont]] = [:]
	private(set) lazy var widths = PageFonts { [unowned self] face, size in
		let font = self.font(face, size)
		return PageFont(
			face: face, size: size, ascent: Double(CTFontGetAscent(font)), descent: Double(CTFontGetDescent(font)),
			widths: { PageFontBook.widths(font, from: $0) },
			measure: { Double(CTLineGetTypographicBounds(PageFontBook.line($0, font), nil, nil, nil)) })
	}

	init(_ set: MarkdownFonts) { self.set = set }

	func font(_ face: PageFace, _ size: Double) -> CTFont {
		if let known = fonts[face]?[CGFloat(size)] { return known }
		let font = set.font(face, CGFloat(size))
		fonts[face, default: [:]][CGFloat(size)] = font
		return font
	}

	private static func widths(_ font: CTFont, from first: UInt32) -> [Float] {
		guard first < 0xD800 || first >= 0xE000 else { return [] }
		var units = (0..<256).map { UniChar(first + $0) }
		var glyphs = [CGGlyph](repeating: 0, count: 256)
		CTFontGetGlyphsForCharacters(font, &units, &glyphs, 256)
		var advances = [CGSize](repeating: .zero, count: 256)
		CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, 256)
		return (0..<256).map { index in
			// Control characters are not drawn.
			if units[index] < 0x20 || (0x7F..<0xA0).contains(units[index]) { return 0 }
			return glyphs[index] == 0 ? -1 : Float(advances[index].width)
		}
	}

	/// A word that the system has to set.
	static func line(_ word: some Sequence<Unicode.Scalar>, _ font: CTFont) -> CTLine {
		var text = String.UnicodeScalarView()
		text.append(contentsOf: word)
		return CTLineCreateWithAttributedString(NSAttributedString(string: String(text), attributes: [
			NSAttributedString.Key(kCTFontAttributeName as String): font,
			NSAttributedString.Key(kCTKernAttributeName as String): 0,
			NSAttributedString.Key(kCTLigatureAttributeName as String): 0,
			NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
		]))
	}
}

/// Letters ready to be drawn, for some lines of a text.
private final class TextArt {
	/// Lines are taken together by so many.
	static let step = 16
	struct Glyphs {
		let font: CTFont
		let run: PageRun
		var glyphs: [CGGlyph] = []
		var places: [CGPoint] = []
	}
	struct Word {
		let line: CTLine
		let run: PageRun
		let place: CGPoint
	}
	struct Part {
		var glyphs: [Glyphs] = []
		var words: [Word] = []
	}
	private var parts: [Int: Part] = [:]

	/// `y` grows upwards in it, with 0 at the top of the text.
	func part(_ number: Int, _ text: PageText, _ book: PageFontBook) -> Part {
		if let known = parts[number] { return known }
		// (A very long text keeps only what is near.)
		if parts.count > 24 { parts = parts.filter { abs($0.key - number) < 8 } }
		var part = Part()
		let lines = text.lines[number * TextArt.step..<min((number + 1) * TextArt.step, text.lines.count)]
		let range = (lines.first?.range.lowerBound ?? 0)..<(lines.last?.range.upperBound ?? 0)
		var units: [UniChar] = []
		var line = lines.startIndex
		for run in text.runs where run.range.lowerBound < range.upperBound && run.range.upperBound > range.lowerBound && run.image < 0 {
			let font = book.font(run.face, run.size)
			var glyphs = Glyphs(font: font, run: run)
			units.removeAll(keepingCapacity: true)
			var index = max(run.range.lowerBound, range.lowerBound)
			let end = min(run.range.upperBound, range.upperBound)
			while index < end {
				while line < lines.endIndex - 1, lines[line].range.upperBound <= index { line += 1 }
				while line > lines.startIndex, lines[line].range.lowerBound > index { line -= 1 }
				var to = index + 1
				while to < end, text.widths[to] < 0 { to += 1 }
				let scalar = text.scalars[index]
				defer { index = to }
				guard scalar != " ", scalar != "\n", scalar != "\t" else { continue }
				var place = CGPoint(
					x: lines[line].left + Double(text.places[index]), y: -(lines[line].top + lines[line].baseline))
				if run.flags.contains(.raised) { place.y += run.size * 0.45 }
				if to == index + 1, scalar.value < 0x10000 {
					units.append(UniChar(scalar.value))
					glyphs.places.append(place)
				} else {
					part.words.append(word(text.scalars[index..<to], font, run, place, Double(text.widths[index])))
				}
			}
			guard !units.isEmpty else { continue }
			glyphs.glyphs = [CGGlyph](repeating: 0, count: units.count)
			if !CTFontGetGlyphsForCharacters(font, units, &glyphs.glyphs, units.count) {
				// What the font lacks comes from another one.
				var kept = Glyphs(font: font, run: run)
				for (at, glyph) in glyphs.glyphs.enumerated() {
					if glyph != 0 {
						kept.glyphs.append(glyph)
						kept.places.append(glyphs.places[at])
					} else if units[at] >= 0x20, !(0x7F..<0xA0).contains(units[at]), let scalar = Unicode.Scalar(units[at]) {
						part.words.append(word([scalar], font, run, glyphs.places[at], nil))
					}
				}
				glyphs = kept
			}
			if !glyphs.glyphs.isEmpty { part.glyphs.append(glyphs) }
		}
		parts[number] = part
		return part
	}

	/// In the middle of its room, if that is given.
	private func word(_ letters: some Collection<Unicode.Scalar>, _ font: CTFont, _ run: PageRun, _ place: CGPoint, _ room: Double?) -> Word {
		var line = PageFontBook.line(letters, font)
		var place = place
		let isWide = letters.first.map { gridWidth(of: $0) == 2 } ?? false
		if room != nil || isWide {
			let room = room ?? run.size
			var width = Double(CTLineGetTypographicBounds(line, nil, nil, nil))
			// The system's emoji are larger than the letters beside them; a part of that is empty.
			let most = room * 1.12
			if width > most, room > 0 {
				line = PageFontBook.line(letters, CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * most / width, nil, nil))
				width = Double(CTLineGetTypographicBounds(line, nil, nil, nil))
			}
			place.x += (room - width) / 2
		}
		return Word(line: line, run: run, place: place)
	}
}

/// Draws a page into a graphics context, with letters placed by the layout. Knows nothing of views.
final class PagePainter {
	struct State {
		/// Of the items in view: what to mark, in each. (`isCurrent`: the match it is at.)
		var selection: (_ item: Int) -> Range<Int>? = { _ in nil }
		var matches: (_ item: Int) -> [(range: Range<Int>, isCurrent: Bool)] = { _ in [] }
		var isActive = true
		/// A link under the mouse.
		var hovered: (item: Int, range: Range<Int>)?
		/// How far a table or some code is moved to the left, by its block.
		var asides: [Int32: Double] = [:]
		var picture: (_ address: [UInt8]) -> CGImage? = { _ in nil }
		init() {}
	}

	let book: PageFontBook
	init(_ book: PageFontBook) { self.book = book }

	/// The context's y must grow downwards, with the top left corner of the view at 0, 0. `scale`: pixels in a point.
	func draw(
		_ layout: PageLayout, from position: PagePosition, size: CGSize, in context: CGContext, scale: CGFloat, palette: PagePalette,
		state: State, until end: PagePosition? = nil
	) {
		context.saveGState()
		defer { context.restoreGState() }
		context.setFillColor(palette.paper)
		context.fill(CGRect(origin: .zero, size: size))
		context.clip(to: CGRect(origin: .zero, size: size))
		context.setShouldSmoothFonts(false)
		for (box, y) in layout.visible(from: position, view: size.height) {
			if let end, box.item > end.item || (box.item == end.item && end.offset <= 0) { break }
			context.saveGState()
			// Every item begins at a whole pixel, so that moving the page never changes how a letter looks.
			context.translateBy(x: 0, y: (y * scale).rounded() / scale)
			let top = -y - 40, bottom = size.height - y + 40
			draw(box, layout, in: context, visible: top..<max(bottom, top), scale: scale, palette: palette, state: state)
			context.restoreGState()
		}
	}

	private func draw(
		_ box: PageBox, _ layout: PageLayout, in context: CGContext, visible: Range<Double>, scale: CGFloat, palette: PagePalette, state: State
	) {
		let hair = 1 / scale
		let block = layout.block(movedWith: box.item)
		let aside = block.flatMap { state.asides[$0] } ?? 0
		func colour(_ colour: CGColor) -> CGColor { box.isQuiet ? colour.copy(alpha: colour.alpha * palette.quiet) ?? colour : colour }

		for bar in box.bars {
			context.setFillColor(palette.line)
			let above = bar.goesOn ? layout.gap(box.item) : 0
			context.fill(CGRect(x: bar.x, y: -above, width: bar.width, height: box.height + above))
		}

		context.saveGState()
		switch box.kind {
		case .rule:
			context.setFillColor(palette.line)
			context.fill(CGRect(x: box.left, y: 0, width: box.room, height: box.height))
		case .heading where box.level < 3:
			context.setFillColor(palette.line)
			context.fill(CGRect(x: box.left, y: box.height - 1, width: box.room, height: 1))
		case .code:
			let round = 6 * layout.style.scale
			let paper = CGRect(
				x: box.left, y: box.isFirst ? 0 : -round * 2, width: box.room, height: box.height + (box.isFirst ? 0 : round * 2) + (box.isLast ? 0 : round * 2))
			context.clip(to: CGRect(x: box.left, y: 0, width: box.room, height: box.height))
			context.setFillColor(palette.soft)
			context.addPath(CGPath(roundedRect: paper, cornerWidth: round, cornerHeight: round, transform: nil))
			context.fillPath()
		case .row:
			let edges = box.edges
			guard let first = edges.first, let last = edges.last else { break }
			if box.movesSideways { context.clip(to: CGRect(x: box.left, y: 0, width: box.room, height: box.height + 1)) }
			let left = first - aside, width = last - first
			if box.isStriped {
				context.setFillColor(palette.soft)
				context.fill(CGRect(x: left, y: 0, width: width, height: box.height))
			}
			context.setFillColor(palette.line)
			context.fill(CGRect(x: left, y: 0, width: width, height: 1))
			if box.isLast { context.fill(CGRect(x: left, y: box.height, width: width, height: 1)) }
			for edge in edges {
				context.fill(CGRect(x: min(edge, last - 1) - aside, y: 1, width: 1, height: box.height - 1))
			}
		default: break
		}

		// Marks go under the letters.
		for (range, isCurrent) in state.matches(box.item) {
			context.setFillColor(isCurrent ? palette.currentMatch : palette.match)
			for rect in box.rects(range, aside: aside) { context.fill(CGRect(rect)) }
		}
		if let range = state.selection(box.item) {
			context.setFillColor(state.isActive ? palette.selection : palette.inactiveSelection)
			for rect in box.rects(range, aside: aside) { context.fill(CGRect(rect)) }
		}

		for text in box.texts {
			context.saveGState()
			context.translateBy(x: text.left - (box.movesSideways ? aside : 0), y: text.top)
			drawUnder(text, box, in: context, visible: visible, hair: hair, palette: palette, state: state, colour: colour)
			drawLetters(text, box, in: context, visible: visible, palette: palette, colour: colour)
			context.restoreGState()
		}
		if box.kind == .code, box.isLast, box.movesSideways {
			// Shows that there is more, and where this is.
			let part = box.room / box.width, room = box.room - 8
			context.setFillColor(palette.line)
			let bar = CGRect(x: box.left + 4 + room * aside / box.width, y: box.height - 7, width: room * part, height: 4)
			context.addPath(CGPath(roundedRect: bar, cornerWidth: 2, cornerHeight: 2, transform: nil))
			context.fillPath()
		}
		context.restoreGState()
		for sign in box.signs { draw(sign, in: context, palette: palette, colour: colour) }
	}

	/// The first and the last line that are in view.
	private func lines(_ text: PageText, _ visible: Range<Double>) -> Range<Int> {
		var from = 0, to = text.lines.count
		func first(_ y: Double) -> Int {
			var low = 0, high = text.lines.count
			while low < high {
				let middle = (low + high) / 2
				if text.lines[middle].top + text.lines[middle].height <= y { low = middle + 1 } else { high = middle }
			}
			return low
		}
		from = first(visible.lowerBound - text.top)
		to = min(first(visible.upperBound - text.top) + 1, to)
		return from..<max(from, to)
	}

	/// Paper of code, pictures, and lines through or under some letters.
	private func drawUnder(
		_ text: PageText, _ box: PageBox, in context: CGContext, visible: Range<Double>, hair: CGFloat, palette: PagePalette, state: State,
		colour: (CGColor) -> CGColor
	) {
		let hovered = state.hovered.flatMap { $0.item == box.item ? $0.range : nil }
		guard box.kind != .code, hovered != nil || text.runs.contains(where: { $0.image >= 0 || !$0.flags.isDisjoint(with: [.code, .strike]) })
		else { return }
		let lines = lines(text, visible)
		guard let first = lines.first, let last = lines.last else { return }
		let shown = text.lines[first].range.lowerBound..<text.lines[last].range.upperBound
		for run in text.runs where run.range.overlaps(shown) {
			let isHovered = hovered.map { $0.overlaps(run.range.lowerBound + text.start..<run.range.upperBound + text.start) } ?? false
			guard run.image >= 0 || run.flags.contains(.code) || run.flags.contains(.strike) || isHovered else { continue }
			for line in text.lines[lines] where line.range.overlaps(run.range) {
				let part = line.range.clamped(to: run.range)
				var left = Double.infinity, right = -Double.infinity
				for index in part where text.widths[index] >= 0 && text.scalars[index] != "\n" {
					left = min(left, line.left + Double(text.places[index]))
					right = max(right, line.left + Double(text.places[index] + text.widths[index]))
				}
				guard right > left else { continue }
				let base = line.top + line.baseline
				if run.image >= 0 {
					let image = text.images[Int(run.image)]
					guard let picture = state.picture(image.address) else { continue }
					context.saveGState()
					context.translateBy(x: left, y: base)
					context.scaleBy(x: 1, y: -1)
					context.interpolationQuality = .high
					if box.isQuiet { context.setAlpha(palette.quiet) }
					context.draw(picture, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
					context.restoreGState()
					continue
				}
				if run.flags.contains(.code) {
					let side = run.size * 0.4
					let from = part.lowerBound == run.range.lowerBound && run.flags.contains(.opens)
					let to = part.upperBound == run.range.upperBound && run.flags.contains(.closes)
					let rect = CGRect(
						x: left - (from ? side : 0), y: base - run.size * 1.15, width: right - left + (from ? side : 0) + (to ? side : 0),
						height: run.size * 1.6)
					context.setFillColor(palette.soft)
					let round = min(6 * run.size / 12, rect.width / 2, rect.height / 2)
					context.addPath(CGPath(roundedRect: rect, cornerWidth: round, cornerHeight: round, transform: nil))
					context.fillPath()
				}
				context.setFillColor(colour(self.colour(run, palette)))
				let thick = max((run.size / 14).rounded(), hair)
				if run.flags.contains(.strike) { context.fill(CGRect(x: left, y: base - run.size * 0.3, width: right - left, height: thick)) }
				if isHovered { context.fill(CGRect(x: left, y: base + run.size * 0.12, width: right - left, height: thick)) }
			}
		}
	}

	private func colour(_ run: PageRun, _ palette: PagePalette) -> CGColor {
		var colour = palette.ink
		if run.token != .none, palette.tokens.indices.contains(Int(run.token.rawValue)) { colour = palette.tokens[Int(run.token.rawValue)] }
		if run.link >= 0 { colour = palette.link }
		if run.flags.contains(.quiet) || run.flags.contains(.strike) { colour = colour.copy(alpha: colour.alpha * palette.quiet) ?? colour }
		return colour
	}

	private func drawLetters(
		_ text: PageText, _ box: PageBox, in context: CGContext, visible: Range<Double>, palette: PagePalette, colour: (CGColor) -> CGColor
	) {
		let lines = lines(text, visible)
		guard !lines.isEmpty, !text.scalars.isEmpty else { return }
		let art = text.art as? TextArt ?? TextArt()
		text.art = art
		context.scaleBy(x: 1, y: -1)
		context.textMatrix = .identity
		for number in lines.lowerBound / TextArt.step...(lines.upperBound - 1) / TextArt.step {
			let part = art.part(number, text, book)
			for one in part.glyphs {
				context.setFillColor(colour(fill(one.run, box, palette)))
				CTFontDrawGlyphs(one.font, one.glyphs, one.places, one.glyphs.count, context)
			}
			for word in part.words {
				context.setFillColor(colour(fill(word.run, box, palette)))
				context.textPosition = word.place
				CTLineDraw(word.line, context)
			}
		}
	}

	private func fill(_ run: PageRun, _ box: PageBox, _ palette: PagePalette) -> CGColor {
		let colour = colour(run, palette)
		return box.level == 6 ? colour.copy(alpha: colour.alpha * palette.quiet) ?? colour : colour
	}

	private func draw(_ sign: PageSign, in context: CGContext, palette: PagePalette, colour: (CGColor) -> CGColor) {
		let size = sign.size
		context.setFillColor(colour(palette.ink))
		context.setStrokeColor(colour(palette.ink))
		let middle = sign.baseline - size * 0.34
		switch sign.kind {
		case .bullet(let depth):
			let wide = size * 0.36
			let dot = CGRect(x: sign.right - size * 0.95, y: middle - wide / 2, width: wide, height: wide)
			if depth == 1 {
				context.fillEllipse(in: dot)
			} else if depth == 2 {
				context.setLineWidth(size / 14)
				context.strokeEllipse(in: dot.insetBy(dx: size / 28, dy: size / 28))
			} else {
				context.fill(dot.insetBy(dx: size / 56, dy: size / 56))
			}
		case .number(let digits):
			let line = PageFontBook.line(digits, book.font([], size))
			let width = CTLineGetTypographicBounds(line, nil, nil, nil)
			context.saveGState()
			context.translateBy(x: sign.right - size * 0.45 - width, y: sign.baseline)
			context.scaleBy(x: 1, y: -1)
			context.textMatrix = .identity
			context.textPosition = .zero
			CTLineDraw(line, context)
			context.restoreGState()
		case .box(let isChecked):
			let wide = size * 0.93
			let rect = CGRect(x: sign.right - size * 1.4, y: middle - wide / 2, width: wide, height: wide)
			let path = CGPath(roundedRect: rect.insetBy(dx: size / 28, dy: size / 28), cornerWidth: size * 0.2, cornerHeight: size * 0.2, transform: nil)
			context.addPath(path)
			if isChecked {
				context.setFillColor(palette.link)
				context.fillPath()
				context.setStrokeColor(palette.paper)
				context.setLineWidth(size / 8)
				context.setLineCap(.round)
				context.setLineJoin(.round)
				context.move(to: CGPoint(x: rect.minX + wide * 0.26, y: rect.minY + wide * 0.53))
				context.addLine(to: CGPoint(x: rect.minX + wide * 0.43, y: rect.minY + wide * 0.70))
				context.addLine(to: CGPoint(x: rect.minX + wide * 0.75, y: rect.minY + wide * 0.32))
			} else {
				context.setStrokeColor(colour(palette.ink).copy(alpha: 0.45) ?? palette.line)
				context.setLineWidth(size / 14)
			}
			context.strokePath()
		}
	}
}

extension CGRect {
	init(_ rect: PageRect) { self.init(x: rect.x, y: rect.y, width: rect.width, height: rect.height) }
}
