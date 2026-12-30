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

/// An editor to put into any window: a session's grid with its scroll bar, keyboard,
/// mouse, pasteboard and timers. Windows, menus, dialogs, a status line and settings
/// are up to the program around it (see `EditorPanelDelegate`).
///
/// Call `stop()` when it is no longer needed.
public final class EditorPanel: NSView, GridViewDelegate, NSMenuItemValidation {
	public let session: Session
	public let gridView: GridView
	public weak var delegate: EditorPanelDelegate?
	/// Is told of drawing, edits and scrolling besides the delegate (and before it), but is
	/// asked nothing: for a view that goes along with this one, such as a preview.
	public weak var companion: EditorPanelDelegate?

	/// Copying also puts the bytes themselves on the pasteboard, and pasting prefers
	/// them to the text: right for a file that must keep every byte. Off, only text is
	/// exchanged, so nothing that is invalid in the encoding can get in.
	public var exchangesRawBytes = true

	/// What becomes of the line ends in pasted text.
	public enum PastedLineEnds: Sendable {
		case unchanged
		/// CR LF and CR become LF.
		case lineFeed
		/// LF and CR become CR LF.
		case carriageReturnLineFeed
	}
	public var pastedLineEnds = PastedLineEnds.unchanged

	private static let rawType = NSPasteboard.PasteboardType("org.rawedit.bytes")
	private let scroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 16, height: 200))
	private var tickTimer: Timer?
	private var blinkTimer: Timer?
	/// The interaction the delegate was last told about (0 = none).
	private var shownInteraction = 0
	private var shownTop = 0
	private var isStopped = false

	private var editor: Editor { session.editor }

	/// Shows `session`, which must not have been started yet. The renderer is Core
	/// Text's unless another one is given.
	public init(session: Session, fontSize: CGFloat = 13, renderer: FrameRenderer? = nil) {
		self.session = session
		gridView = GridView(renderer: renderer ?? CoreTextRenderer(fontSize: fontSize))
		super.init(frame: .zero)

		scroller.scrollerStyle = .legacy
		scroller.target = self
		scroller.action = #selector(scrolled(_:))
		for view in [gridView, scroller] as [NSView] {
			view.translatesAutoresizingMaskIntoConstraints = false
			addSubview(view)
		}
		// A panel that has no room yet is no reason to complain about these.
		let across = gridView.trailingAnchor.constraint(equalTo: scroller.leadingAnchor)
		let down = gridView.bottomAnchor.constraint(equalTo: bottomAnchor)
		across.priority = .defaultHigh
		down.priority = .defaultHigh
		NSLayoutConstraint.activate([
			scroller.trailingAnchor.constraint(equalTo: trailingAnchor),
			scroller.topAnchor.constraint(equalTo: topAnchor),
			scroller.bottomAnchor.constraint(equalTo: bottomAnchor),
			scroller.widthAnchor.constraint(
				equalToConstant: NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)),
			gridView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
			gridView.topAnchor.constraint(equalTo: topAnchor, constant: 2),
			across, down,
		])
		gridView.delegate = self

		session.wake = { [weak self] in
			Task { @MainActor [weak self] in self?.backgroundWorkArrived() }
		}
		session.copyToSystemClipboard = { [weak self] bytes in self?.copyToPasteboard(bytes) }
		session.showProgress = { [weak self] text in
			guard let self else { return }
			self.delegate?.editorPanel(self, showProgress: text)
		}
		session.contentChanged = { [weak self] in
			guard let self else { return }
			self.companion?.editorPanelDidEdit(self)
			self.delegate?.editorPanelDidEdit(self)
		}
		session.start()

		tickTimer = repeating(1) { $0.tick() }
		blinkTimer = repeating(0.55) { $0.blink() }
	}

	@available(*, unavailable)
	public required init?(coder: NSCoder) { fatalError("not used") }

	private func repeating(_ interval: TimeInterval, _ body: @escaping @MainActor (EditorPanel) -> Void) -> Timer {
		let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
			// The panel is gone without having been stopped.
			if self == nil { timer.invalidate() }
			onMainThread { if let self { body(self) } }
		}
		RunLoop.main.add(timer, forMode: .common)
		return timer
	}

	/// Ends the timers and lets go of the session. The panel shows nothing new after this.
	public func stop() {
		guard !isStopped else { return }
		isStopped = true
		tickTimer?.invalidate()
		blinkTimer?.invalidate()
		session.wake = {}
		session.contentChanged = {}
		session.copyToSystemClipboard = { _ in }
		session.showProgress = { _ in }
	}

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

	/// Asked for the colours each time something is drawn, with the view's appearance
	/// in effect. Assign it again (or call `refresh()`) when the colours change.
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
	public var topLine: Int? { editor.topLine }

	/// The same with the part of a wrapped line that has gone past the top (12.5).
	public var topLinePosition: Double? { editor.topLinePosition }

	/// The end of the text is in view.
	public var isAtEnd: Bool { editor.visibleEnd >= session.document.count }

	/// Brings everything on screen in line with the session. Call it after using the
	/// session or its editor directly.
	public func refresh() { refresh(syncScroller: true) }

	private func refresh(syncScroller: Bool) {
		guard !isStopped else { return }
		gridView.isEditable = !session.isReadOnly
		let size = gridView.gridSize
		editor.resize(columns: size.columns, rows: size.rows)
		// The status first: counting the line's characters can settle an estimate that
		// the view is positioned by.
		let status = session.statusInfo()
		do {
			let frame = try editor.render()
			renderer.isCursorVisible = true
			renderer.show(frame, cursor: editor.overwrite ? .block : .bar, isActive: isActive)
		} catch {
			session.report(error)
		}
		if syncScroller { updateScroller() }
		var text = session.message
		if case .busy(_, let busy) = session.interaction { text = busy }
		companion?.editorPanel(self, didRefresh: status, text: text)
		delegate?.editorPanel(self, didRefresh: status, text: text)

		let interaction = session.interaction
		let id = interaction.id ?? 0
		if id != shownInteraction {
			shownInteraction = id
			delegate?.editorPanel(self, interactionChanged: interaction)
		}
		if editor.topOffset != shownTop {
			shownTop = editor.topOffset
			companion?.editorPanelDidScroll(self)
			delegate?.editorPanelDidScroll(self)
		}
		if !isStopped { session.scheduleBackgroundWork() }
	}

	private func updateScroller() {
		guard let extent = try? editor.scrollExtent(), extent.lastTop > 0 else {
			scroller.isEnabled = false
			scroller.knobProportion = 1
			scroller.doubleValue = 0
			return
		}
		scroller.isEnabled = true
		// Not smaller than can be taken hold of, however big the file is.
		scroller.knobProportion = CGFloat(max(Double(extent.visible) / Double(extent.lastTop + extent.visible), 0.05))
		scroller.doubleValue = min(Double(editor.topOffset) / Double(extent.lastTop), 1)
	}

	@objc private func scrolled(_ sender: NSScroller) {
		let rows = max(gridView.gridSize.rows - 1, 1)
		switch sender.hitPart {
		case .knob, .knobSlot:
			let lastTop = (try? editor.scrollExtent().lastTop) ?? 0
			session.perform(.scrollTo(offset: Int((sender.doubleValue * Double(lastTop)).rounded())))
			// The knob stays where the user holds it.
			refresh(syncScroller: false)
		case .decrementPage: perform(.scrollRows(-rows))
		case .incrementPage: perform(.scrollRows(rows))
		case .decrementLine: perform(.scrollRows(-1))
		case .incrementLine: perform(.scrollRows(1))
		default: break
		}
	}

	// MARK: Events

	/// Carries out a command, from a key or from the program's own menus, and shows the result.
	public func perform(_ command: Command) {
		if delegate?.editorPanel(self, handles: command) == true { return }
		if case .busy = session.interaction {
			// Only Esc gets through while something slow is running.
			if case .escape = command { session.cancelBusy() }
		} else {
			session.perform(command)
		}
		refresh()
	}

	private func backgroundWorkArrived() {
		guard !isStopped else { return }
		if session.drain() {
			refresh()
		} else {
			session.scheduleBackgroundWork()
		}
	}

	private func tick() {
		guard !isStopped else { return }
		if session.tick() { refresh() }
	}

	private func blink() {
		guard !isStopped, isActive else { return }
		renderer.isCursorVisible.toggle()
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
	public func gridViewPaste(_ view: GridView) { pasteFromPasteboard() }

	// MARK: Pasteboard

	private func copyToPasteboard(_ bytes: [UInt8]) {
		let pasteboard = NSPasteboard.general
		pasteboard.clearContents()
		pasteboard.setString(editor.encoding.string(from: bytes), forType: .string)
		if exchangesRawBytes { pasteboard.setData(Data(bytes), forType: EditorPanel.rawType) }
	}

	/// Pastes what is on the system's pasteboard.
	public func pasteFromPasteboard() {
		let pasteboard = NSPasteboard.general
		let text = pasteboard.string(forType: .string)
		if exchangesRawBytes, let raw = pasteboard.data(forType: EditorPanel.rawType) {
			// Copied in this app: the bytes themselves, whatever the encoding makes of them.
			// (Except into the hex column, where text is read as hex digits.)
			if editor.mode == .hex, editor.hexPane == .hex, let text, editor.pattern(from: text) != nil,
				text.unicodeScalars.allSatisfy({ $0 == " " || $0.properties.isASCIIHexDigit })
			{
				perform(.paste(bytes: Array(text.utf8)))
			} else {
				perform(.pasteRaw(bytes: [UInt8](raw)))
			}
		} else if let text {
			if editor.mode == .hex, editor.hexPane == .hex {
				perform(.paste(bytes: Array(text.utf8)))
			} else {
				perform(.paste(bytes: editor.encoding.encode(pastedLineEnds.applied(to: text))))
			}
		}
	}

	// MARK: The Edit menu's standard items

	@objc public func undo(_ sender: Any?) { perform(.undo) }
	@objc public func redo(_ sender: Any?) { perform(.redo) }
	@objc public func cut(_ sender: Any?) { perform(.cut) }
	@objc public func copy(_ sender: Any?) { perform(.copy) }
	@objc public func paste(_ sender: Any?) { pasteFromPasteboard() }
	public override func selectAll(_ sender: Any?) { perform(.selectAll) }
	public override func selectLine(_ sender: Any?) { perform(.selectLine) }
	/// Deletes the selection.
	@objc public func delete(_ sender: Any?) { perform(.deleteSelection) }

	public func validateMenuItem(_ item: NSMenuItem) -> Bool {
		switch item.action {
		case #selector(undo(_:)): return session.document.canUndo && !session.isReadOnly
		case #selector(redo(_:)): return session.document.canRedo && !session.isReadOnly
		case #selector(cut(_:)), #selector(delete(_:)): return editor.selection != nil && !session.isReadOnly
		case #selector(copy(_:)): return editor.selection != nil
		case #selector(paste(_:)): return !session.isReadOnly
		default: return true
		}
	}
}

extension EditorPanel.PastedLineEnds {
	func applied(to text: String) -> String {
		guard self != .unchanged, text.utf8.contains(where: { $0 == 0x0D || $0 == 0x0A }) else { return text }
		var out = String.UnicodeScalarView()
		var afterReturn = false
		for scalar in text.unicodeScalars {
			defer { afterReturn = scalar == "\r" }
			guard scalar == "\r" || scalar == "\n" else {
				out.append(scalar)
				continue
			}
			if scalar == "\n", afterReturn { continue }  // the second half of a pair
			if self == .carriageReturnLineFeed { out.append("\r") }
			out.append("\n")
		}
		return String(out)
	}
}
#endif
