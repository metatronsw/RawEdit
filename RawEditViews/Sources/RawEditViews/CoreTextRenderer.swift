#if canImport(AppKit)
import AppKit
import RawEditEditor

/// Shows the grid in a view, drawn by a `GridPainter`.
public final class CoreTextRenderer: NSView, FrameRenderer {
	public var view: NSView { self }
	public var cellSize: CGSize { painter.cellSize }

	public var fontSize: CGFloat {
		didSet { if fontSize != oldValue { loadFont() } }
	}

	public var fontName: String? {
		didSet { if fontName != oldValue { loadFont() } }
	}

	public var cellShape: CellShape {
		get { painter.cellShape }
		set {
			painter.cellShape = newValue
			needsDisplay = true
		}
	}

	public var palette: (_ isDark: Bool) -> EditorPalette = EditorPalette.system {
		didSet { needsDisplay = true }
	}

	public var isCursorVisible = true {
		didSet { if isCursorVisible != oldValue { needsDisplay = true } }
	}

	private let painter: GridPainter
	private var grid: Frame?
	private var state = GridPainter.State()

	public init(fontSize: CGFloat, fontName: String? = nil) {
		self.fontSize = fontSize
		self.fontName = fontName
		painter = GridPainter(font: CoreTextRenderer.font(fontName, fontSize))
		super.init(frame: .zero)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("not used") }

	public override var isFlipped: Bool { true }
	/// Not with paper that can be seen through: what is behind the view shows then.
	public override var isOpaque: Bool { palette(isDark).paper.alpha >= 1 }
	private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
	/// Events go to the view this one sits in.
	public override func hitTest(_ point: NSPoint) -> NSView? { nil }

	/// The font of that name, or the regular face of that family; the system's
	/// fixed-width font if there is neither.
	private static func font(_ name: String?, _ size: CGFloat) -> NSFont {
		if let name {
			if let font = NSFont(name: name, size: size) { return font }
			if let font = NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size) { return font }
		}
		return .monospacedSystemFont(ofSize: size, weight: .regular)
	}

	private func loadFont() {
		painter.font = CoreTextRenderer.font(fontName, fontSize)
		needsDisplay = true
	}

	public func show(_ frame: Frame, cursor: CursorShape, isActive: Bool) {
		grid = frame
		state.cursor = cursor
		state.isActive = isActive
		needsDisplay = true
	}

	public override func draw(_ dirtyRect: NSRect) {
		guard let context = NSGraphicsContext.current?.cgContext else { return }
		state.isCursorVisible = isCursorVisible
		painter.draw(grid, in: context, dirty: dirtyRect.intersection(bounds), palette: palette(isDark), state: state)
	}
}

extension EditorPalette {
	/// RawEdit's own look: the system's text colours, and for the syntax hues that
	/// read well on either background. Colours are the ones of the appearance in effect.
	public static func system(isDark: Bool) -> EditorPalette {
		let ink = NSColor.textColor.cgColor
		let faint = NSColor.tertiaryLabelColor.cgColor
		var palette = EditorPalette(paper: NSColor.textBackgroundColor.cgColor, ink: ink)
		palette.faint = faint
		palette.control = NSColor.systemRed.cgColor
		palette.selectionPaper = NSColor.selectedTextBackgroundColor.cgColor
		palette.selectionInk = NSColor.selectedTextColor.cgColor
		palette.inactiveSelectionPaper = NSColor.unemphasizedSelectedTextBackgroundColor.cgColor
		palette.matchPaper = NSColor.systemYellow.cgColor
		palette.matchInk = NSColor.black.cgColor
		palette[.comment] = NSColor.secondaryLabelColor.cgColor
		let tints = isDark ? darkTints : lightTints
		for (token, color) in tints { palette[token] = color }
		return palette
	}

	private static let lightTints = tints(isDark: false)
	private static let darkTints = tints(isDark: true)

	/// The hue mixed with a third of the text colour (black or white).
	private static func tints(isDark: Bool) -> [(TokenClass, CGColor)] {
		func tint(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
			func mix(_ value: CGFloat) -> CGFloat { (value * 0.65 + (isDark ? 255 * 0.35 : 0)) / 255 }
			return NSColor(srgbRed: mix(red), green: mix(green), blue: mix(blue), alpha: 1).cgColor
		}
		return [
			(.string, tint(0x2F, 0x9E, 0x44)),  // green
			(.number, tint(0xE8, 0x75, 0x0A)),  // orange
			(.keyword, tint(0xD6, 0x33, 0x6C)),  // pink
			(.name, tint(0x1C, 0x7E, 0xD6)),  // blue
			(.type, tint(0x0C, 0x9A, 0xA6)),  // teal
			(.function, tint(0x79, 0x50, 0xF2)),  // violet
			(.punctuation, NSColor(white: isDark ? 1 : 0, alpha: 0.7).cgColor),
		]
	}
}
#endif
