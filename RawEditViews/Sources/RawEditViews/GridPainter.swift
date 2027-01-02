import CoreGraphics
import CoreText
import Foundation
import RawEditEditor

/// How the cursor is drawn.
public enum CursorShape: Sendable {
	/// Between two characters (inserting).
	case bar
	/// On a character (overwriting).
	case block
}

/// The size of the cells, where it should not come from the font alone.
public struct CellShape: Equatable, Sendable {
	/// The width as a part of the font size (1 = as wide as the font is high). With the same
	/// value every program has the same columns, whatever its font is and however far it is
	/// zoomed. Nil: as wide as the font's characters, made up to half a point.
	public var width: CGFloat?
	/// The height of a row in points; nil for the font's own.
	public var height: CGFloat?
	/// From the top of a row down to where the letters stand; nil puts them in the middle.
	public var baseline: CGFloat?

	public init(width: CGFloat? = nil, height: CGFloat? = nil, baseline: CGFloat? = nil) {
		self.width = width
		self.height = height
		self.baseline = baseline
	}
}

/// Draws a grid of cells into a graphics context with Core Text: every cell at its own
/// place, glyph by glyph, in a fixed-width font (and whatever font has a character
/// that one lacks). Knows nothing of views, so any system with Core Graphics can use it.
public final class GridPainter {
	/// Size of one cell in points.
	public private(set) var cellSize = CGSize(width: 8, height: 16)

	/// The font of the grid; a fixed-width one, or characters will overlap.
	public var font: CTFont {
		didSet { loadFont() }
	}

	/// The size of the cells, where the font's own is not wanted.
	public var cellShape = CellShape() {
		didSet { if cellShape != oldValue { loadFont() } }
	}

	/// Other letters for some kinds of text. They stand in the same cells: wider ones are made smaller until they fit,
	/// narrower ones are in the middle.
	public var tokenFonts: [TokenClass: CTFont] = [:] {
		didSet { loadFont() }
	}

	/// What is drawn besides the cells.
	public struct State {
		public var cursor: CursorShape
		public var isCursorVisible: Bool
		/// The editor has the keyboard.
		public var isActive: Bool
		/// The block beside the text that stands out, by its `start`.
		public var hoveredBlock: Int?

		public init(cursor: CursorShape = .bar, isCursorVisible: Bool = true, isActive: Bool = true) {
			self.cursor = cursor
			self.isCursorVisible = isCursorVisible
			self.isActive = isActive
		}
	}

	/// The grid's font first, then its bold, italic and bold italic faces, then the fonts
	/// found for characters that these do not have.
	private var fonts: [CTFont] = []
	/// How far to the right in its cell each of them stands.
	private var insets: [CGFloat] = []
	/// By the kind of token times four, and 1 for bold, 2 for italic: which font, and whether it is drawn twice.
	private var faces: [(font: Int, isTwice: Bool)] = []
	/// From the top of a row to where the letters stand.
	private var ascent: CGFloat = 12
	/// For each character seen so far, with its face in the bits above it (and one more bit for
	/// its form as an emoji): which font draws it and with which glyph (0 = none does).
	private var glyphs: [UInt32: (font: Int, glyph: CGGlyph)] = [:]

	public init(font: CTFont) {
		self.font = font
		loadFont()
	}

	private func loadFont() {
		fonts = [font]
		glyphs = [:]
		loadFaces(measure())
		insets = [CGFloat](repeating: 0, count: fonts.count)
		for token in TokenClass.allCases {
			if let font = tokenFonts[token] { loadFaces(of: font) } else if token != .none { faces += faces[0..<4] }
		}
	}

	private static func advance(_ font: CTFont) -> CGFloat {
		var letter: [UniChar] = [0x4D]
		var glyph: [CGGlyph] = [0]
		CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1)
		return CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
	}

	/// The same four of another font, made to fit the cells. What it lacks is made from it.
	private func loadFaces(of font: CTFont) {
		func fitted(_ font: CTFont) -> CTFont {
			let wide = GridPainter.advance(font), high = CTFontGetAscent(font) + CTFontGetDescent(font)
			// (Rows are closer than some fonts would like; only what reaches far into the next ones is made smaller.)
			let scale = min(1, wide > 0 ? cellSize.width / wide : 1, high > 0 ? cellSize.height * 1.25 / high : 1)
			guard scale < 0.999 else { return font }
			var matrix = CTFontGetMatrix(font)
			return CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * scale, &matrix, nil)
		}
		let style: CTFontSymbolicTraits = [.traitBold, .traitItalic]
		let own = CTFontGetSymbolicTraits(font).intersection(style)
		for bits in 0..<4 {
			var wanted = own, face = font, isTwice = false
			if bits & 1 != 0 { wanted.insert(.traitBold) }
			if bits & 2 != 0 { wanted.insert(.traitItalic) }
			if wanted != own {
				if let found = CTFontCreateCopyWithSymbolicTraits(font, 0, nil, wanted, style),
					CTFontGetSymbolicTraits(found).intersection(style) == wanted
				{
					face = found
				} else {
					isTwice = wanted.contains(.traitBold) && !own.contains(.traitBold)
					if wanted.contains(.traitItalic), !own.contains(.traitItalic) {
						var slant = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
						face = CTFontCreateCopyWithAttributes(font, 0, &slant, nil)
					}
				}
			}
			face = fitted(face)
			faces.append((fonts.count, isTwice))
			fonts.append(face)
			insets.append(max((cellSize.width - GridPainter.advance(face)) / 2, 0))
		}
	}

	/// Works out the cells, and returns how wide the font's characters are.
	@discardableResult
	private func measure() -> CGFloat {
		let up = CTFontGetAscent(font).rounded(.up)
		let down = CTFontGetDescent(font).rounded(.up)
		let gap = CTFontGetLeading(font).rounded(.up)
		var letter: [UniChar] = [0x4D]
		var glyph: [CGGlyph] = [0]
		CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1)
		let advance = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
		// Whole half points, so that cells meet without seams on any screen.
		let width = cellShape.width.map { $0 * CTFontGetSize(font) } ?? (advance * 2).rounded(.up) / 2
		let height = cellShape.height ?? up + down + gap
		cellSize = CGSize(width: max(width, 1), height: max(height, 1))
		ascent = cellShape.baseline ?? (cellShape.height == nil ? up : (height - up - down) / 2 + up)
		return advance
	}

	/// The faces have to be as wide as the regular one; what the family lacks is made from it.
	private func loadFaces(_ advance: CGFloat) {
		let regular = font
		func face(_ traits: CTFontSymbolicTraits) -> CTFont? {
			guard let found = CTFontCreateCopyWithSymbolicTraits(regular, 0, nil, traits, [.traitBold, .traitItalic]),
				CTFontGetSymbolicTraits(found).intersection([.traitBold, .traitItalic]) == traits
			else { return nil }
			var letter: [UniChar] = [0x4D]
			var glyph: [CGGlyph] = [0]
			CTFontGetGlyphsForCharacters(found, &letter, &glyph, 1)
			return abs(CTFontGetAdvancesForGlyphs(found, .horizontal, &glyph, nil, 1) - advance) < 0.05 ? found : nil
		}
		func slanted(_ font: CTFont) -> CTFont {
			var slant = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
			return CTFontCreateCopyWithAttributes(font, 0, &slant, nil)
		}
		let bold = CTFontGetSymbolicTraits(regular).contains(.traitBold) ? regular : face(.traitBold)
		let italic = face(.traitItalic) ?? slanted(regular)
		let both = bold == nil ? italic : face([.traitBold, .traitItalic]) ?? slanted(bold ?? regular)
		fonts += [bold ?? regular, italic, both]
		faces = [(0, false), (1, bold == nil), (2, false), (3, bold == nil)]
	}

	/// Which of `faces` a cell wants.
	private static func face(_ style: CellStyle) -> Int {
		Int(style.token.rawValue) * 4 + (style.contains(.bold) ? 1 : 0) + (style.contains(.italic) ? 2 : 0)
	}

	/// `face` is the number of a font.
	private func glyph(for value: UInt32, face: Int, asEmoji: Bool = false) -> (font: Int, glyph: CGGlyph)? {
		let key = value | UInt32(face) << 24 | (asEmoji ? 1 << 30 : 0)
		if let known = glyphs[key] { return known.glyph == 0 ? nil : known }
		let wanted = fonts[face]
		var found: (font: Int, glyph: CGGlyph)?
		if let scalar = Unicode.Scalar(value) {
			// A character that has both forms gets the one whose width it has in the grid.
			let hasBoth = Cell(scalar).isEmojiForm(before: .continuation)
			let text = asEmoji ? "\(scalar)\u{FE0F}" : hasBoth ? "\(scalar)\u{FE0E}" : String(scalar)
			let units = Array(text.utf16)
			var out = [CGGlyph](repeating: 0, count: units.count)
			if !asEmoji, CTFontGetGlyphsForCharacters(wanted, units, &out, units.count) || hasBoth, out[0] != 0 {
				found = (face, out[0])
			} else {
				let other = CTFontCreateForString(wanted, text as CFString, CFRange(location: 0, length: units.count))
				// (Fonts have no glyph for the sign that chooses the form: only the first one counts.)
				if CTFontGetGlyphsForCharacters(other, units, &out, units.count) || asEmoji || hasBoth, out[0] != 0 {
					var index = fonts.firstIndex { CFEqual($0, other) }
					if index == nil {
						fonts.append(other)
						insets.append(0)
						index = fonts.count - 1
					}
					found = (index!, out[0])
				}
			}
		}
		glyphs[key] = found ?? (0, 0)
		return found
	}

	/// 0 = none, 1 = selection, 2 = search hit.
	private static func backgroundKind(_ style: CellStyle) -> Int {
		style.contains(.match) ? 2 : style.contains(.selected) ? 1 : 0
	}

	/// 0 = text, 1 = dim, 2 = control character, 3 = on a search hit, 4 = selected;
	/// from 5 on the syntax classes, which only show where nothing else marks the cell.
	private static func foregroundKind(_ style: CellStyle) -> Int {
		if style.contains(.match) { return 3 }
		if style.contains(.selected) { return 4 }
		if style.contains(.control) { return 2 }
		if style.contains(.gutter) || style.contains(.dim) { return 1 }
		let token = style.token
		return token == .none ? 0 : 4 + Int(token.rawValue)
	}

	/// Draws the grid of a box: `box` begins at 0, 0 of the context, whose y must grow
	/// downwards. Nothing is drawn in the margins.
	public func draw(
		_ grid: Frame?, in context: CGContext, box: GridBox, dirty: CGRect = .infinite, palette: EditorPalette,
		state: State = State(), clears: Bool = false
	) {
		let area = box.content.intersection(dirty)
		guard !area.isEmpty else { return }
		context.saveGState()
		defer { context.restoreGState() }
		context.translateBy(x: box.margins.left, y: box.margins.top)
		draw(
			grid, in: context, dirty: area.offsetBy(dx: -box.margins.left, dy: -box.margins.top), palette: palette,
			state: state, clears: clears)
	}

	/// The box for this font, with so much room.
	public func box(size: CGSize, margins: GridMargins = GridMargins()) -> GridBox {
		GridBox(size: size, margins: margins, cellSize: cellSize)
	}

	/// Draws the part of `grid` that lies in `dirty`, made up to whole pixels. The context's y
	/// must grow downwards (as in a flipped view), with the grid's top left corner at 0, 0; it
	/// may be zoomed and moved by any amount. The same frame always gives the same pixels,
	/// drawn at once or in parts.
	///
	/// Paper that can be seen through is laid over what the context has there. `clears` wipes
	/// that first: for drawing a part anew in a layer that belongs to the grid alone.
	public func draw(
		_ grid: Frame?, in context: CGContext, dirty: CGRect, palette: EditorPalette, state: State = State(),
		clears: Bool = false
	) {
		context.saveGState()
		defer { context.restoreGState() }
		// Half a pixel would be painted over once more each time. (The little that is taken off
		// is for areas that miss a whole number by the last digits.)
		let pixels = context.convertToDeviceSpace(dirty).insetBy(dx: 0.001, dy: 0.001).integral
		let dirty = context.convertToUserSpace(pixels)
		context.clip(to: dirty)
		if clears { context.clear(dirty) }
		if palette.paper.alpha > 0 {
			context.setFillColor(palette.paper)
			context.fill(dirty)
		}
		guard let grid, grid.columns > 0, grid.rows > 0 else { return }

		let width = cellSize.width
		let height = cellSize.height
		// The part of the first row that is above the grid, in whole pixels: letters that stand
		// between two would be blurred.
		var shift = CGFloat(grid.topShift) * height
		let pixel = abs(context.convertToDeviceSpace(CGSize(width: 0, height: 1)).height)
		if pixel > 0 { shift = (shift * pixel).rounded() / pixel }
		context.translateBy(x: 0, y: -shift)
		let rowsArea = dirty.offsetBy(dx: 0, dy: shift)
		let isActive = state.isActive
		let foregrounds: [CGColor] = [
			palette.ink, palette.faint, palette.control, palette.matchInk,
			isActive ? palette.selectionInk : palette.inactiveSelectionInk,
		] + palette.tokens
		let backgrounds: [CGColor?] = [
			nil, isActive ? palette.selectionPaper : palette.inactiveSelectionPaper, palette.matchPaper,
		]

		// Letters reach into the rows above and below theirs: one more on either side.
		let firstRow = max(Int(rowsArea.minY / height) - 1, 0)
		let lastRow = min(Int(rowsArea.maxY / height) + 1, grid.rows - 1)
		guard firstRow <= lastRow else { return }
		// y grows downwards; without this the glyphs would be upside down. Glyph
		// positions go through the same matrix, so their y is given negated.
		context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

		var batch: [CGGlyph] = []
		var places: [CGPoint] = []
		var batchFont = 0
		var batchColor = 0
		var batchIsTwice = false
		func flush() {
			guard !batch.isEmpty else { return }
			context.setFillColor(foregrounds[batchColor])
			CTFontDrawGlyphs(fonts[batchFont], batch, places, batch.count, context)
			if batchIsTwice {
				for index in places.indices { places[index].x += 0.5 }
				CTFontDrawGlyphs(fonts[batchFont], batch, places, batch.count, context)
			}
			batch.removeAll(keepingCapacity: true)
			places.removeAll(keepingCapacity: true)
		}

		// What lies under the text. As wide as the view, which can be wider than its cells.
		let left = min(dirty.minX, 0), right = max(dirty.maxX, CGFloat(grid.columns) * width)
		func band(_ rows: Range<Int>) {
			let rows = rows.clamped(to: firstRow..<lastRow + 1)
			guard !rows.isEmpty else { return }
			context.setFillColor(palette.cursorLine)
			context.fill(CGRect(x: left, y: CGFloat(rows.lowerBound) * height, width: right - left, height: CGFloat(rows.count) * height))
		}
		if let line = grid.cursorLine { band(line) }
		if !grid.blocks.isEmpty {
			drawRibbon(grid, in: context, rows: firstRow..<lastRow + 1, palette: palette, hovered: state.hoveredBlock)
		}
		if !grid.words.isEmpty {
			context.setFillColor(palette.words)
			for word in grid.words where word.row >= firstRow && word.row <= lastRow {
				let area = CGRect(
					x: CGFloat(word.columns.lowerBound) * width - 1, y: CGFloat(word.row) * height + 0.5,
					width: CGFloat(word.columns.count) * width + 2, height: height - 1)
				fill(area, radius: 3, in: context)
			}
		}
		for mark in grid.foldMarks where mark.row >= firstRow && mark.row <= lastRow {
			context.setFillColor(palette.ribbon.copy(alpha: palette.ribbon.alpha * 0.35) ?? palette.ribbon)
			let area = CGRect(
				x: (CGFloat(mark.columns.lowerBound) - 0.4) * width, y: CGFloat(mark.row) * height + height * 0.2,
				width: 1.8 * width, height: height * 0.62)
			fill(area, radius: area.height / 2, in: context)
		}

		for row in firstRow...lastRow {
			let top = CGFloat(row) * height
			let isCursorRow = grid.cursorLine?.contains(row) ?? false
			// Backgrounds, as runs of cells of the same kind.
			var column = 0
			while column < grid.columns {
				let kind = GridPainter.backgroundKind(grid[column, row].style)
				var end = column + 1
				while end < grid.columns, GridPainter.backgroundKind(grid[end, row].style) == kind { end += 1 }
				if let color = backgrounds[kind] {
					context.setFillColor(color)
					context.fill(CGRect(
						x: CGFloat(column) * width, y: top, width: CGFloat(end - column) * width, height: height))
				}
				column = end
			}
			// Characters, drawn together as long as font and colour stay the same.
			for column in 0..<grid.columns {
				let cell = grid[column, row]
				var color = GridPainter.foregroundKind(cell.style)
				// The number of the cursor's line is as strong as the text.
				if isCursorRow, cell.style.contains(.gutter), !cell.style.contains(.dim) { color = 0 }
				if cell.style.contains(.underline) {
					flush()
					context.setFillColor(foregrounds[color == 1 ? 0 : color])
					context.fill(CGRect(x: CGFloat(column) * width, y: top + ascent + 2, width: width, height: 1))
				}
				let value = cell.scalar.value
				let (face, isTwice) = faces[GridPainter.face(cell.style)]
				guard value > 0x20 else { continue }
				let isEmoji = column + 1 < grid.columns && cell.isEmojiForm(before: grid[column + 1, row])
				guard let (font, glyph) = glyph(for: value, face: face, asEmoji: isEmoji) else { continue }
				if font != batchFont || color != batchColor || isTwice != batchIsTwice {
					flush()
					batchFont = font
					batchColor = color
					batchIsTwice = isTwice
				}
				batch.append(glyph)
				places.append(CGPoint(x: CGFloat(column) * width + insets[font], y: -(top + ascent)))
			}
			flush()
		}

		for cursor in state.isCursorVisible ? (grid.cursor.map { [$0] } ?? []) + grid.otherCursors : [] {
			let cell = CGRect(
				x: CGFloat(cursor.column) * width, y: CGFloat(cursor.row) * height, width: width, height: height)
			if !isActive {
				context.setStrokeColor(palette.faint)
				context.stroke(cell.insetBy(dx: 0.5, dy: 0.5), width: 1)
			} else if state.cursor == .bar {
				context.setFillColor(palette.cursor)
				context.fill(CGRect(x: cell.minX, y: cell.minY, width: 2, height: height))
			} else {
				context.setFillColor(palette.cursor.copy(alpha: 0.4) ?? palette.cursor)
				context.fill(cell)
			}
		}
		context.translateBy(x: 0, y: shift)
		drawPinned(grid, in: context, dirty: dirty, palette: palette, state: state)
	}

	private func fill(_ area: CGRect, radius: CGFloat, in context: CGContext) {
		let radius = min(radius, area.width / 2, area.height / 2)
		context.addPath(CGPath(roundedRect: area, cornerWidth: radius, cornerHeight: radius, transform: nil))
		context.fillPath()
	}

	/// The blocks beside the text, as Xcode has them: bars with round ends, those inside of others on top of them, each a bit
	/// stronger. The one under the mouse is nearly as the paper, with a thin line around it and arrows at its ends, and the
	/// shades of what is inside of it begin anew.
	private func drawRibbon(_ grid: Frame, in context: CGContext, rows: Range<Int>, palette: EditorPalette, hovered: Int?) {
		let height = cellSize.height
		let width = (cellSize.width * 1.35).rounded()
		// On whole pixels, so that its sides are sharp.
		var x = (CGFloat(grid.blockColumns.lowerBound) + 0.75) * cellSize.width
		let pixel = abs(context.convertToDeviceSpace(CGSize(width: 1, height: 0)).width)
		if pixel > 0 { x = (x * pixel).rounded() / pixel }
		// The shades are mixed beforehand and laid on once: many thin layers would come out a little different each time
		// that a part is drawn. Over paper that can be seen through there is a thin layer for each block.
		let isSolid = palette.paper.alpha >= 1
		let levels = isSolid ? RibbonShades(palette, count: min((grid.blocks.map(\.level).max() ?? 0) + 1, 8)) : nil
		let sign = isSolid ? palette.ribbon.mixed(with: palette.ink, 0.15) : palette.ribbon

		/// An arrow in the middle of a row, drawn as two lines.
		func arrow(row: CGFloat, _ dx: CGFloat, _ dy: CGFloat, _ colour: CGColor) {
			let middle = CGPoint(x: x + width / 2, y: row)
			let long = width * 0.33, short = width * 0.16
			context.setStrokeColor(colour)
			context.setLineWidth(width * 0.18)
			context.setLineCap(.round)
			context.setLineJoin(.round)
			// Its tip lies to where (dx, dy) points.
			context.move(to: CGPoint(x: middle.x - dx * short - dy * long, y: middle.y - dy * short - dx * long))
			context.addLine(to: CGPoint(x: middle.x + dx * short, y: middle.y + dy * short))
			context.addLine(to: CGPoint(x: middle.x - dx * short + dy * long, y: middle.y - dy * short + dx * long))
			context.strokePath()
		}
		func area(_ block: Frame.Block, inset: CGFloat) -> CGRect {
			let top = block.beginsAbove ? CGFloat(block.rows.lowerBound - 1) * height : CGFloat(block.rows.lowerBound) * height + inset
			let bottom = block.endsBelow ? CGFloat(block.rows.upperBound + 1) * height : CGFloat(block.rows.upperBound) * height - inset
			return CGRect(x: x, y: top, width: width, height: bottom - top)
		}
		/// `level`: counted from the one under the mouse for what is inside of that.
		func bar(_ block: Frame.Block, level: Int) {
			guard block.rows.overlaps(rows) else { return }
			let area = area(block, inset: 1)
			if let levels {
				let level = min(level, levels.fills.count - 1)
				// It covers what it lies on with a thin edge.
				if block.level > 0 {
					context.setFillColor(levels.edges[level])
					fill(area.insetBy(dx: 0, dy: -1), radius: width / 2 + 1, in: context)
				}
				context.setFillColor(levels.fills[level])
			} else {
				context.setFillColor(palette.ribbon.copy(alpha: palette.ribbon.alpha * 0.2) ?? palette.ribbon)
			}
			fill(area, radius: width / 2, in: context)
		}

		let chosen = hovered.flatMap { start in grid.blocks.last { $0.start == start } }
		func isInside(_ block: Frame.Block) -> Bool {
			guard let chosen else { return false }
			return block.level > chosen.level && chosen.rows.contains(block.rows.lowerBound)
		}
		for block in grid.blocks where block != chosen && !isInside(block) { bar(block, level: block.level) }
		if let chosen, chosen.rows.overlaps(rows) {
			let line = pixel > 0 ? 1 / pixel : 1
			let outer = area(chosen, inset: 0).insetBy(dx: -1, dy: 0), inner = outer.insetBy(dx: line, dy: line)
			// Two areas and no stroke: drawn in parts, a stroke that is half on a pixel does not come out the same.
			if isSolid {
				context.setFillColor(palette.paper.mixed(with: palette.ribbon, 0.7))
				fill(outer, radius: outer.width / 2, in: context)
				context.setFillColor(palette.paper.mixed(with: palette.ribbon, 0.035))
				fill(inner, radius: inner.width / 2, in: context)
			} else {
				context.setFillColor(palette.ribbon)
				for area in [outer, inner] {
					let radius = min(area.width, area.height) / 2
					context.addPath(CGPath(roundedRect: area, cornerWidth: radius, cornerHeight: radius, transform: nil))
				}
				context.fillPath(using: .evenOdd)
			}
			for block in grid.blocks where isInside(block) { bar(block, level: block.level - chosen.level - 1) }
		}

		for block in grid.blocks where block.isFolded && rows.contains(block.rows.lowerBound) {
			arrow(row: (CGFloat(block.rows.lowerBound) + 0.5) * height, 1, 0, block == chosen ? sign : palette.ink)
		}
		if let chosen, !chosen.isFolded, chosen.rows.overlaps(rows) {
			if !chosen.beginsAbove { arrow(row: (CGFloat(chosen.rows.lowerBound) + 0.55) * height, 0, 1, sign) }
			if !chosen.endsBelow, chosen.rows.count > 1 { arrow(row: (CGFloat(chosen.rows.upperBound) - 0.55) * height, 0, -1, sign) }
		}
	}

	/// What the blocks of each level are filled with, and the edge around them.
	private struct RibbonShades {
		var fills: [CGColor] = []
		var edges: [CGColor] = []

		init(_ palette: EditorPalette, count: Int) {
			for level in 0..<count {
				edges.append((fills.last ?? palette.paper).mixed(with: palette.paper, 0.55))
				fills.append(palette.paper.mixed(with: palette.ribbon, 1 - pow(0.805, CGFloat(min(level, 5) + 1))))
			}
		}
	}

	/// The lines that stay at the top, over what is there, with a thin line under them.
	private func drawPinned(_ grid: Frame, in context: CGContext, dirty: CGRect, palette: EditorPalette, state: State) {
		let rows = grid.pinnedRows
		guard rows > 0 else { return }
		var top = grid
		top.cells = grid.pinned
		top.rows = rows
		top.pinned = []
		top.topShift = 0
		top.cursor = nil
		top.otherCursors = []
		top.composed = nil
		top.cursorLine = nil
		top.words = []
		top.foldMarks = []
		top.blocks = grid.pinnedBlocks
		let height = CGFloat(rows) * cellSize.height
		let pixel = abs(context.convertToDeviceSpace(CGSize(width: 0, height: 1)).height)
		let edge = pixel > 0 ? (height * pixel).rounded() / pixel : height
		// As wide as the view, which can be wider than its cells.
		let left = min(dirty.minX, 0), right = max(dirty.maxX, CGFloat(grid.columns) * cellSize.width)
		let area = CGRect(x: left, y: 0, width: right - left, height: edge)
		let seen = area.intersection(dirty)
		if !seen.isEmpty {
			context.saveGState()
			context.clip(to: area)
			draw(top, in: context, dirty: seen, palette: palette, state: state, clears: palette.paper.alpha < 1)
			context.restoreGState()
		}
		context.setFillColor(palette.faint)
		context.fill(CGRect(x: left, y: edge, width: right - left, height: 1))
	}
}
