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

	public var tokenFonts: [TokenClass: LetterFont] = [:] {
		didSet { if tokenFonts != oldValue { loadFont() } }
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

	public var hoveredBlock: Int? {
		didSet { if hoveredBlock != oldValue { needsDisplay = true } }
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
		let main = CoreTextRenderer.font(fontName, fontSize)
		painter.font = main
		if !(tokenFonts.isEmpty && painter.tokenFonts.isEmpty) { painter.tokenFonts = tokenFonts.mapValues { $0.font(main: main) } }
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
		state.hoveredBlock = hoveredBlock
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
		palette.setTints(isDark: isDark)
		palette.blend()
		// A light window has room for a colour there.
		if !isDark { palette.cursorLine = CGColor(srgbRed: 0.925, green: 0.96, blue: 1, alpha: 1) }
		return palette
	}
}
#endif
