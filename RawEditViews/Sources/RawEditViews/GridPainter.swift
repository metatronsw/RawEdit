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
		didSet { if cellShape != oldValue { measure() } }
	}

	/// What is drawn besides the cells.
	public struct State {
		public var cursor: CursorShape
		public var isCursorVisible: Bool
		/// The editor has the keyboard.
		public var isActive: Bool

		public init(cursor: CursorShape = .bar, isCursorVisible: Bool = true, isActive: Bool = true) {
			self.cursor = cursor
			self.isCursorVisible = isCursorVisible
			self.isActive = isActive
		}
	}

	/// The grid's font first, then its bold, italic and bold italic faces, then the fonts
	/// found for characters that these do not have.
	private var fonts: [CTFont] = []
	/// From the top of a row to where the letters stand.
	private var ascent: CGFloat = 12
	/// For each character seen so far, with its face in the bits above it (and one more bit for
	/// its form as an emoji): which font draws it and with which glyph (0 = none does).
	private var glyphs: [UInt32: (font: Int, glyph: CGGlyph)] = [:]
	/// The font family has no bold face: its letters are drawn twice, a little apart.
	private var makesBold = false

	public init(font: CTFont) {
		self.font = font
		loadFont()
	}

	private func loadFont() {
		fonts = [font]
		glyphs = [:]
		loadFaces(measure())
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
		makesBold = bold == nil
		let italic = face(.traitItalic) ?? slanted(regular)
		let both = bold == nil ? italic : face([.traitBold, .traitItalic]) ?? slanted(bold ?? regular)
		fonts += [bold ?? regular, italic, both]
	}

	/// Which of the first four `fonts` a cell wants.
	private static func face(_ style: CellStyle) -> Int {
		(style.contains(.bold) ? 1 : 0) + (style.contains(.italic) ? 2 : 0)
	}

	private func glyph(for value: UInt32, face: Int, asEmoji: Bool = false) -> (font: Int, glyph: CGGlyph)? {
		let key = value | UInt32(face) << 24 | (asEmoji ? 1 << 26 : 0)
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

		for row in firstRow...lastRow {
			let top = CGFloat(row) * height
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
				let color = GridPainter.foregroundKind(cell.style)
				if cell.style.contains(.underline) {
					flush()
					context.setFillColor(foregrounds[color == 1 ? 0 : color])
					context.fill(CGRect(x: CGFloat(column) * width, y: top + ascent + 2, width: width, height: 1))
				}
				let value = cell.scalar.value
				let face = GridPainter.face(cell.style)
				guard value > 0x20 else { continue }
				let isEmoji = column + 1 < grid.columns && cell.isEmojiForm(before: grid[column + 1, row])
				guard let (font, glyph) = glyph(for: value, face: face, asEmoji: isEmoji) else { continue }
				let isTwice = makesBold && face & 1 != 0
				if font != batchFont || color != batchColor || isTwice != batchIsTwice {
					flush()
					batchFont = font
					batchColor = color
					batchIsTwice = isTwice
				}
				batch.append(glyph)
				places.append(CGPoint(x: CGFloat(column) * width, y: -(top + ascent)))
			}
			flush()
		}

		if state.isCursorVisible, let cursor = grid.cursor {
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
		top.composed = nil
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
