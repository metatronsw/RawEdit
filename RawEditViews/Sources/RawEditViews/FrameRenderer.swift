#if canImport(AppKit)
import AppKit
import RawEditEditor

/// Draws the editor's cell grid.
///
/// The panel only talks to this protocol, so the drawing can be exchanged (Core Text
/// now, a Metal grid later) without touching input, scrolling or anything else: a
/// renderer gets a `Frame` and shows it, nothing more.
@MainActor
public protocol FrameRenderer: AnyObject {
	/// The view that shows the grid. It takes no events itself.
	var view: NSView { get }
	/// Size of one cell in points, with the current font.
	var cellSize: CGSize { get }
	var fontSize: CGFloat { get set }
	/// The name of a fixed-width font or family; nil for the system's own.
	var fontName: String? { get set }
	/// Other letters for some kinds of text, in the same grid. (A renderer may do without.)
	var tokenFonts: [TokenClass: LetterFont] { get set }
	/// The size of the cells, where the font's own is not wanted.
	var cellShape: CellShape { get set }
	/// Asked for the colours each time something is drawn, with the view's appearance
	/// (light or dark) in effect.
	var palette: (_ isDark: Bool) -> EditorPalette { get set }
	/// For blinking: whether the cursor is drawn at the moment.
	var isCursorVisible: Bool { get set }
	/// The block beside the text that the mouse is over, by its `start`. (A renderer may do without.)
	var hoveredBlock: Int? { get set }
	/// Shows this frame from now on. `isActive`: the view has the keyboard.
	func show(_ frame: Frame, cursor: CursorShape, isActive: Bool)
}

extension FrameRenderer {
	public var tokenFonts: [TokenClass: LetterFont] {
		get { [:] }
		set {}
	}
	public var hoveredBlock: Int? {
		get { nil }
		set {}
	}
}
#endif
