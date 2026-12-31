#if canImport(AppKit)
import AppKit
import RawEditCore
import RawEditEditor
import RawEditSession

/// What a panel tells the program around it. Every method has an empty default.
@MainActor
public protocol EditorPanelDelegate: AnyObject {
	/// The panel was drawn anew: the title, a status line and the like can follow.
	/// `text` is what the session has to say at the moment (may be empty).
	func editorPanel(_ panel: EditorPanel, didRefresh status: Session.StatusInfo, text: String)
	/// The session began, ended or replaced a question to the user, or some slow work.
	/// Show it in your own way and answer with the session's `answer(prompt:)`,
	/// `answer(choice:)` or `cancelBusy()`, then call the panel's `refresh()`.
	func editorPanel(_ panel: EditorPanel, interactionChanged interaction: Session.Interaction)
	/// The content changed: an edit, undo, redo, new content from outside, a reload.
	func editorPanelDidEdit(_ panel: EditorPanel)
	/// Other lines are at the top of the view now; see `topLine` and `isAtEnd`.
	func editorPanelDidScroll(_ panel: EditorPanel)
	/// A save that takes long; called on the main thread, which it keeps busy.
	func editorPanel(_ panel: EditorPanel, showProgress text: String)
	func editorPanel(_ panel: EditorPanel, droppedFiles paths: [String])
	func editorPanelShowHelp(_ panel: EditorPanel)
	/// Lets the program carry out a command itself. True: it did, the panel does nothing.
	func editorPanel(_ panel: EditorPanel, handles command: Command) -> Bool
}

extension EditorPanelDelegate {
	public func editorPanel(_ panel: EditorPanel, didRefresh status: Session.StatusInfo, text: String) {}
	public func editorPanel(_ panel: EditorPanel, interactionChanged interaction: Session.Interaction) {}
	public func editorPanelDidEdit(_ panel: EditorPanel) {}
	public func editorPanelDidScroll(_ panel: EditorPanel) {}
	public func editorPanel(_ panel: EditorPanel, showProgress text: String) {}
	public func editorPanel(_ panel: EditorPanel, droppedFiles paths: [String]) {}
	public func editorPanelShowHelp(_ panel: EditorPanel) {}
	public func editorPanel(_ panel: EditorPanel, handles command: Command) -> Bool { false }
}

/// An editor to put into any window: an `EditorController` with AppKit around it: the grid with
/// its scroll bar, keyboard, mouse and pasteboard. Windows, menus, dialogs, a status line and
/// settings are up to the program around it (see `EditorPanelDelegate`).
///
/// Call `stop()` when it is no longer needed.
public final class EditorPanel: NSView, EditorSurface, EditorControllerDelegate, GridViewDelegate, NSMenuItemValidation {
	/// What the panel does that has nothing to do with AppKit.
	public let controller: EditorController
	public let gridView: GridView
	public weak var delegate: EditorPanelDelegate?
	/// Is told of drawing, edits and scrolling besides the delegate (and before it), but is
	/// asked nothing: for a view that goes along with this one, such as a preview.
	public weak var companion: EditorPanelDelegate?

	public var session: Session { controller.session }

	/// See `EditorController.exchangesRawBytes`.
	public var exchangesRawBytes: Bool {
		get { controller.exchangesRawBytes }
		set { controller.exchangesRawBytes = newValue }
	}

	public typealias PastedLineEnds = EditorController.PastedLineEnds
	/// What becomes of the line ends in pasted text.
	public var pastedLineEnds: PastedLineEnds {
		get { controller.pastedLineEnds }
		set { controller.pastedLineEnds = newValue }
	}

	private static let rawType = NSPasteboard.PasteboardType(EditorController.rawType)
	private let scroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 16, height: 200))
	private var scrollerWidth = NSLayoutConstraint()
	private var top = NSLayoutConstraint(), left = NSLayoutConstraint()
	private var bottom = NSLayoutConstraint(), right = NSLayoutConstraint()

	private var editor: Editor { session.editor }

	/// Shows `session`, which must not have been started yet. The renderer is Core
	/// Text's unless another one is given.
	public init(session: Session, fontSize: CGFloat = 13, renderer: FrameRenderer? = nil) {
		controller = EditorController(session: session)
		gridView = GridView(renderer: renderer ?? CoreTextRenderer(fontSize: fontSize))
		super.init(frame: .zero)

		scroller.scrollerStyle = .legacy
		scroller.target = self
		scroller.action = #selector(scrolled(_:))
		for view in [gridView, scroller] as [NSView] {
			view.translatesAutoresizingMaskIntoConstraints = false
			addSubview(view)
		}
		right = scroller.leadingAnchor.constraint(equalTo: gridView.trailingAnchor)
		bottom = bottomAnchor.constraint(equalTo: gridView.bottomAnchor)
		left = gridView.leadingAnchor.constraint(equalTo: leadingAnchor)
		top = gridView.topAnchor.constraint(equalTo: topAnchor)
		// A panel that has no room yet is no reason to complain about these.
		right.priority = .defaultHigh
		bottom.priority = .defaultHigh
		scrollerWidth = scroller.widthAnchor.constraint(equalToConstant: 0)
		NSLayoutConstraint.activate([
			scroller.trailingAnchor.constraint(equalTo: trailingAnchor),
			scroller.topAnchor.constraint(equalTo: topAnchor),
			scroller.bottomAnchor.constraint(equalTo: bottomAnchor),
			scrollerWidth, top, left, bottom, right,
		])
		placeScroller()
		placeGrid()
		gridView.delegate = self
		controller.delegate = self
		controller.start(on: self)
	}

	@available(*, unavailable)
	public required init?(coder: NSCoder) { fatalError("not used") }

	/// Ends the timers and lets go of the session. The panel shows nothing new after this.
	public func stop() { controller.stop() }

	// MARK: Look

	public var fontSize: CGFloat {
		get { gridView.renderer.fontSize }
		set {
			gridView.renderer.fontSize = newValue
			refresh()
		}
	}

	/// The name of a fixed-width font or family; nil for the system's own.
	public var fontName: String? {
		get { gridView.renderer.fontName }
		set {
			gridView.renderer.fontName = newValue
			refresh()
		}
	}

	/// The size of the cells, where the font's own is not wanted.
	public var cellShape: CellShape {
		get { gridView.renderer.cellShape }
		set {
			gridView.renderer.cellShape = newValue
			refresh()
		}
	}

	/// Room around the grid. Nothing is drawn there; a click there counts for the nearest cell.
	public var margins = GridMargins(top: 2, left: 4) {
		didSet { if margins != oldValue { placeGrid() } }
	}

	private func placeGrid() {
		top.constant = margins.top
		left.constant = margins.left
		bottom.constant = margins.bottom
		right.constant = margins.right
	}

	/// Off for a box that has a scroll bar of its own, or none.
	public var showsScroller = true {
		didSet { if showsScroller != oldValue { placeScroller() } }
	}

	private func placeScroller() {
		scroller.isHidden = !showsScroller
		scrollerWidth.constant = showsScroller ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
	}

	/// Asked for the colours each time something is drawn, with the view's appearance
	/// in effect. Assign it again (or call `refresh()`) when the colours change. With paper
	/// that can be seen through, what is behind the panel shows.
	public var palette: (_ isDark: Bool) -> EditorPalette {
		get { gridView.renderer.palette }
		set { gridView.renderer.palette = newValue }
	}

	/// What draws the grid (for another `FrameRenderer`, such as a Metal one).
	public var renderer: FrameRenderer {
		get { gridView.renderer }
		set {
			gridView.renderer = newValue
			refresh()
		}
	}

	// MARK: Showing the document

	/// The editor has the keyboard.
	public var isActive: Bool {
		guard let window else { return false }
		return window.isKeyWindow && window.firstResponder === gridView
	}

	/// 1-based number of the line at the top of the view; nil while the line index of
	/// a big file has not got there.
	public var topLine: Int? { controller.topLine }

	/// The same with the part of a wrapped line that has gone past the top (12.5).
	public var topLinePosition: Double? { controller.topLinePosition }

	/// The end of the text is in view.
	public var isAtEnd: Bool { controller.isAtEnd }

	/// Brings everything on screen in line with the session. Call it after using the
	/// session or its editor directly.
	public func refresh() { controller.refresh() }

	public var gridSize: (columns: Int, rows: Int) { gridView.gridSize }

	public var isCursorVisible: Bool {
		get { renderer.isCursorVisible }
		set { renderer.isCursorVisible = newValue }
	}

	public func show(_ frame: Frame, cursor: CursorShape, isActive: Bool) {
		renderer.show(frame, cursor: cursor, isActive: isActive)
	}

	public func show(scroll: EditorController.Scroll?) {
		scroller.isEnabled = scroll != nil
		// Not smaller than can be taken hold of, however big the file is.
		scroller.knobProportion = CGFloat(max(scroll?.proportion ?? 1, 0.05))
		scroller.doubleValue = scroll?.position ?? 0
	}

	@objc private func scrolled(_ sender: NSScroller) {
		let rows = max(gridView.gridSize.rows - 1, 1)
		switch sender.hitPart {
		// The knob stays where the user holds it.
		case .knob, .knobSlot: controller.scroll(to: sender.doubleValue)
		case .decrementPage: perform(.scrollRows(-rows))
		case .incrementPage: perform(.scrollRows(rows))
		case .decrementLine: perform(.scrollRows(-1))
		case .incrementLine: perform(.scrollRows(1))
		default: break
		}
	}

	// MARK: What the controller tells

	public func editorController(_ controller: EditorController, didRefresh status: Session.StatusInfo, text: String) {
		gridView.isEditable = !session.isReadOnly
		companion?.editorPanel(self, didRefresh: status, text: text)
		delegate?.editorPanel(self, didRefresh: status, text: text)
	}
	public func editorController(_ controller: EditorController, interactionChanged interaction: Session.Interaction) {
		delegate?.editorPanel(self, interactionChanged: interaction)
	}
	public func editorControllerDidEdit(_ controller: EditorController) {
		companion?.editorPanelDidEdit(self)
		delegate?.editorPanelDidEdit(self)
	}
	public func editorControllerDidScroll(_ controller: EditorController) {
		companion?.editorPanelDidScroll(self)
		delegate?.editorPanelDidScroll(self)
	}
	public func editorController(_ controller: EditorController, showProgress text: String) {
		delegate?.editorPanel(self, showProgress: text)
	}
	public func editorController(_ controller: EditorController, handles command: Command) -> Bool {
		delegate?.editorPanel(self, handles: command) ?? false
	}

	// MARK: Events

	/// Carries out a command, from a key or from the program's own menus, and shows the result.
	/// `pasteClipboard` pastes what the system's pasteboard has.
	public func perform(_ command: Command) { controller.perform(command) }

	/// The margins belong to the grid.
	public override func hitTest(_ point: NSPoint) -> NSView? {
		let hit = super.hitTest(point)
		return hit === self ? gridView : hit
	}

	/// The keyboard goes to the grid.
	public override var acceptsFirstResponder: Bool { true }
	public override func becomeFirstResponder() -> Bool {
		// Not from in here: the window is in the middle of changing it.
		Task { @MainActor [weak self] in
			guard let self, self.window?.firstResponder === self else { return }
			self.window?.makeFirstResponder(self.gridView)
		}
		return true
	}

	/// The cursor looks different in a window that does not have the keyboard.
	public override func viewWillMove(toWindow new: NSWindow?) {
		super.viewWillMove(toWindow: new)
		let center = NotificationCenter.default
		for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
			if let window { center.removeObserver(self, name: name, object: window) }
			if let new { center.addObserver(self, selector: #selector(keyWindowChanged(_:)), name: name, object: new) }
		}
	}

	@objc private func keyWindowChanged(_ notification: Notification) { refresh() }

	public func gridView(_ view: GridView, perform command: Command) { perform(command) }
	public func gridViewDidResize(_ view: GridView) { refresh() }
	public func gridViewFocusChanged(_ view: GridView) {
		// Asked while the first responder is changing: look again when it has.
		Task { @MainActor [weak self] in self?.refresh() }
	}
	public func gridView(_ view: GridView, openFiles paths: [String]) {
		delegate?.editorPanel(self, droppedFiles: paths)
	}
	public func gridViewShowHelp(_ view: GridView) { delegate?.editorPanelShowHelp(self) }
	public func gridViewPaste(_ view: GridView) { controller.pasteFromPasteboard() }

	// MARK: Pasteboard

	public func copy(text: String, raw: [UInt8]?) {
		let pasteboard = NSPasteboard.general
		pasteboard.clearContents()
		pasteboard.setString(text, forType: .string)
		if let raw { pasteboard.setData(Data(raw), forType: EditorPanel.rawType) }
	}

	public func pasteboard() -> (text: String?, raw: [UInt8]?) {
		let pasteboard = NSPasteboard.general
		return (pasteboard.string(forType: .string), pasteboard.data(forType: EditorPanel.rawType).map { [UInt8]($0) })
	}

	/// Pastes what is on the system's pasteboard.
	public func pasteFromPasteboard() { controller.pasteFromPasteboard() }

	// MARK: The Edit menu's standard items

	@objc public func undo(_ sender: Any?) { perform(.undo) }
	@objc public func redo(_ sender: Any?) { perform(.redo) }
	@objc public func cut(_ sender: Any?) { perform(.cut) }
	@objc public func copy(_ sender: Any?) { perform(.copy) }
	@objc public func paste(_ sender: Any?) { controller.pasteFromPasteboard() }
	public override func selectAll(_ sender: Any?) { perform(.selectAll) }
	public override func selectLine(_ sender: Any?) { perform(.selectLine) }
	/// Deletes the selection.
	@objc public func delete(_ sender: Any?) { perform(.deleteSelection) }

	public func validateMenuItem(_ item: NSMenuItem) -> Bool {
		switch item.action {
		case #selector(undo(_:)): return session.state(of: .undo).isAvailable
		case #selector(redo(_:)): return session.state(of: .redo).isAvailable
		case #selector(cut(_:)): return session.state(of: .cut).isAvailable
		case #selector(copy(_:) as (Any?) -> Void): return session.state(of: .copy).isAvailable
		case #selector(paste(_:)): return session.state(of: .pasteClipboard).isAvailable
		case #selector(delete(_:)): return session.state(of: .deleteSelection).isAvailable
		default: return true
		}
	}
}
#endif
