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

	/// The grid's font first, then the fonts found for characters it does not have.
	private var fonts: [CTFont] = []
	private var ascent: CGFloat = 12
	/// For each character seen so far: which font draws it and with which glyph (0 = none does).
	private var glyphs: [UInt32: (font: Int, glyph: CGGlyph)] = [:]

	public init(font: CTFont) {
		self.font = font
		loadFont()
	}

	private func loadFont() {
		fonts = [font]
		glyphs = [:]
		let up = CTFontGetAscent(font).rounded(.up)
		let down = CTFontGetDescent(font).rounded(.up)
		let gap = CTFontGetLeading(font).rounded(.up)
		ascent = up
		var letter: [UniChar] = [0x4D]
		var glyph: [CGGlyph] = [0]
		CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1)
		let advance = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
		// Whole half points, so that cells meet without seams on any screen.
		cellSize = CGSize(width: max((advance * 2).rounded(.up) / 2, 1), height: max(up + down + gap, 1))
	}

	private func glyph(for value: UInt32) -> (font: Int, glyph: CGGlyph)? {
		if let known = glyphs[value] { return known.glyph == 0 ? nil : known }
		var found: (font: Int, glyph: CGGlyph)?
		if let scalar = Unicode.Scalar(value) {
			let text = String(scalar)
			let units = Array(text.utf16)
			var out = [CGGlyph](repeating: 0, count: units.count)
			if CTFontGetGlyphsForCharacters(fonts[0], units, &out, units.count), out[0] != 0 {
				found = (0, out[0])
			} else {
				let other = CTFontCreateForString(fonts[0], text as CFString, CFRange(location: 0, length: units.count))
				if CTFontGetGlyphsForCharacters(other, units, &out, units.count), out[0] != 0 {
					let name = CTFontCopyPostScriptName(other)
					var index = fonts.firstIndex { CFEqual(CTFontCopyPostScriptName($0), name) }
					if index == nil {
						fonts.append(other)
						index = fonts.count - 1
					}
					found = (index!, out[0])
				}
			}
		}
		glyphs[value] = found ?? (0, 0)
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

	/// Draws the part of `grid` that lies in `dirty`. The context's y must grow
	/// downwards (as in a flipped view), with the grid's top left corner at 0, 0.
	public func draw(
		_ grid: Frame?, in context: CGContext, dirty: CGRect, palette: EditorPalette, state: State = State()
	) {
		context.setFillColor(palette.paper)
		context.fill(dirty)
		guard let grid, grid.columns > 0, grid.rows > 0 else { return }

		let width = cellSize.width
		let height = cellSize.height
		let isActive = state.isActive
		let foregrounds: [CGColor] = [
			palette.ink, palette.faint, palette.control, palette.matchInk,
			isActive ? palette.selectionInk : palette.inactiveSelectionInk,
		] + palette.tokens
		let backgrounds: [CGColor?] = [
			nil, isActive ? palette.selectionPaper : palette.inactiveSelectionPaper, palette.matchPaper,
		]

		let firstRow = max(Int(dirty.minY / height), 0)
		let lastRow = min(Int(dirty.maxY / height), grid.rows - 1)
		guard firstRow <= lastRow else { return }
		// y grows downwards; without this the glyphs would be upside down. Glyph
		// positions go through the same matrix, so their y is given negated.
		context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

		var batch: [CGGlyph] = []
		var places: [CGPoint] = []
		var batchFont = 0
		var batchColor = 0
		func flush() {
			guard !batch.isEmpty else { return }
			context.setFillColor(foregrounds[batchColor])
			CTFontDrawGlyphs(fonts[batchFont], batch, places, batch.count, context)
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
				guard value > 0x20, let (font, glyph) = glyph(for: value) else { continue }
				if font != batchFont || color != batchColor {
					flush()
					batchFont = font
					batchColor = color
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
	}
}
