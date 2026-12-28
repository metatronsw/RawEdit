import AppKit
import RawEditEditor

/// How the cursor is drawn.
enum CursorShape {
    /// Between two characters (inserting).
    case bar
    /// On a character (overwriting).
    case block
}

/// Draws the editor's cell grid.
///
/// The window only talks to this protocol, so the drawing can be exchanged (Core
/// Text now, a Metal grid later) without touching input, scrolling or anything
/// else: a renderer gets a `Frame` and shows it, nothing more.
@MainActor
protocol FrameRenderer: AnyObject {
    /// The view that shows the grid. It takes no events itself.
    var view: NSView { get }
    /// Size of one cell in points, with the current font.
    var cellSize: CGSize { get }
    var fontSize: CGFloat { get set }
    /// For blinking: whether the cursor is drawn at the moment.
    var isCursorVisible: Bool { get set }
    /// Shows this frame from now on. `isActive`: the view has the keyboard.
    func show(_ frame: Frame, cursor: CursorShape, isActive: Bool)
}
