import Foundation
import RawEditCore
import RawEditEditor
import RawEditSession

/// The place where an `EditorController` shows its grid: a view, a layer, a box on a canvas.
@MainActor
public protocol EditorSurface: AnyObject {
	/// How many whole cells fit (see `GridBox`).
	var gridSize: (columns: Int, rows: Int) { get }
	/// How many rows there is room for, with the part of one that is left at the bottom (see
	/// `GridBox.rowRoom`). A surface that shows whole rows only leaves this out.
	var rowRoom: Double { get }
	/// The editor has the keyboard: the cursor blinks, and the selection is drawn as active.
	var isActive: Bool { get }
	/// For blinking: whether the cursor is drawn at the moment.
	var isCursorVisible: Bool { get set }
	/// Shows this frame from now on.
	func show(_ frame: Frame, cursor: CursorShape, isActive: Bool)
	/// Where the view is in the document, for a scroll bar; nil if there is nothing to scroll.
	func show(scroll: EditorController.Scroll?)
	/// The text that an input method was working on (`EditorController.compose`) went into the
	/// document as it was, because something else was done: tell the input method to let go of it.
	func composingEnded()

	/// Puts text on the system's pasteboard. `raw` are the bytes themselves, to go with it as
	/// `EditorController.rawType`; nil if only text is wanted there.
	func copy(text: String, raw: [UInt8]?)
	/// What the system's pasteboard has of these two.
	func pasteboard() -> (text: String?, raw: [UInt8]?)
}

extension EditorSurface {
	public var rowRoom: Double { Double(gridSize.rows) }
	public func show(scroll: EditorController.Scroll?) {}
	public func composingEnded() {}
}

/// What a controller tells the program around it. Every method has an empty default.
@MainActor
public protocol EditorControllerDelegate: AnyObject {
	/// The grid was drawn anew: the title, a status line and the like can follow.
	/// `text` is what the session has to say at the moment (may be empty).
	func editorController(_ controller: EditorController, didRefresh status: Session.StatusInfo, text: String)
	/// The session began, ended or replaced a question to the user, or some slow work.
	/// Show it in your own way and answer with the session's `answer(prompt:)`,
	/// `answer(choice:)` or `cancelBusy()`, then call the controller's `refresh()`.
	func editorController(_ controller: EditorController, interactionChanged interaction: Session.Interaction)
	/// The content changed: an edit, undo, redo, new content from outside, a reload.
	func editorControllerDidEdit(_ controller: EditorController)
	/// Other lines are at the top of the view now; see `topLine` and `isAtEnd`.
	func editorControllerDidScroll(_ controller: EditorController)
	/// A save that takes long; called on the main thread, which it keeps busy.
	func editorController(_ controller: EditorController, showProgress text: String)
	/// Lets the program carry out a command itself. True: it did, the controller does nothing.
	func editorController(_ controller: EditorController, handles command: Command) -> Bool
}

extension EditorControllerDelegate {
	public func editorController(_ controller: EditorController, didRefresh status: Session.StatusInfo, text: String) {}
	public func editorController(_ controller: EditorController, interactionChanged interaction: Session.Interaction) {}
	public func editorControllerDidEdit(_ controller: EditorController) {}
	public func editorControllerDidScroll(_ controller: EditorController) {}
	public func editorController(_ controller: EditorController, showProgress text: String) {}
	public func editorController(_ controller: EditorController, handles command: Command) -> Bool { false }
}

/// Runs a session on the main thread and keeps what is on the screen in line with it:
/// background work, the timers, the blinking cursor, the pasteboard, and who is told of what
/// in which order. Knows no view, so it is the same on every system; `EditorPanel` is the
/// ready-made one for AppKit.
///
/// Call `start(on:)` once, and `stop()` when it is no longer needed.
@MainActor
public final class EditorController {
	public let session: Session
	public private(set) weak var surface: EditorSurface?
	public weak var delegate: EditorControllerDelegate?
	/// Is told of drawing, edits and scrolling besides the delegate (and before it), but is
	/// asked nothing: for something that goes along with the editor, such as a preview.
	public weak var companion: EditorControllerDelegate?

	/// Copying also puts the bytes themselves on the pasteboard, and pasting prefers
	/// them to the text: right for a file that must keep every byte. Off, only text is
	/// exchanged, so nothing that is invalid in the encoding can get in.
	public var exchangesRawBytes = true
	/// What the pasteboard calls those bytes.
	public nonisolated static let rawType = "com.metatron.rawedit.bytes"

	/// What becomes of the line ends in pasted text.
	public enum PastedLineEnds: Sendable {
		case unchanged
		/// CR LF and CR become LF.
		case lineFeed
		/// LF and CR become CR LF.
		case carriageReturnLineFeed
	}
	public var pastedLineEnds = PastedLineEnds.unchanged

	/// Where a scroll bar stands.
	public struct Scroll: Equatable, Sendable {
		/// 0 = the start, 1 = as far as it goes.
		public var position: Double
		/// How much of the whole is in view.
		public var proportion: Double
	}

	/// How long the cursor stands still before the word at it is lit up (with `Editor.marksWords`).
	public var wordDelay = 0.5
	private var wordTimer: Timer?
	/// Where the cursor was when that began.
	private var wordPlace: (cursor: Int, anchor: Int?, version: Int)?

	private var tickTimer: Timer?
	private var blinkTimer: Timer?
	/// The interaction the delegate was last told about (0 = none).
	private var shownInteraction = 0
	private var shownTop = 0.0
	private var isStopped = false
	private var editor: Editor { session.editor }

	/// For a session that has not been started yet.
	public init(session: Session) {
		self.session = session
	}

	/// Starts the session and its timers. The surface is not kept alive.
	public func start(on surface: EditorSurface) {
		guard tickTimer == nil, !isStopped else { return }
		self.surface = surface
		session.wake = { [weak self] in
			Task { @MainActor [weak self] in self?.backgroundWorkArrived() }
		}
		session.copyToSystemClipboard = { [weak self] bytes in
			guard let self else { return }
			self.surface?.copy(text: self.editor.encoding.string(from: bytes), raw: self.exchangesRawBytes ? bytes : nil)
		}
		session.showProgress = { [weak self] text in
			guard let self else { return }
			self.delegate?.editorController(self, showProgress: text)
		}
		session.contentChanged = { [weak self] in
			guard let self else { return }
			self.companion?.editorControllerDidEdit(self)
			self.delegate?.editorControllerDidEdit(self)
		}
		session.start()
		tickTimer = repeating(1) { $0.tick() }
		blinkTimer = repeating(0.55) { $0.blink() }
	}

	private func repeating(_ interval: TimeInterval, _ body: @escaping @MainActor (EditorController) -> Void) -> Timer {
		let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
			// The controller is gone without having been stopped.
			if self == nil { timer.invalidate() }
			onMainThread { if let self { body(self) } }
		}
		RunLoop.main.add(timer, forMode: .common)
		return timer
	}

	/// Ends the timers and lets go of the session. Nothing new is shown after this.
	public func stop() {
		guard !isStopped else { return }
		isStopped = true
		tickTimer?.invalidate()
		blinkTimer?.invalidate()
		wordTimer?.invalidate()
		session.wake = {}
		session.contentChanged = {}
		session.copyToSystemClipboard = { _ in }
		session.showProgress = { _ in }
	}

	/// The app goes to the background: text that is being composed goes in, every edit goes to
	/// disk. `goOn()` when it is back.
	public func rest() {
		guard !isStopped else { return }
		finishComposing()
		session.rest()
	}
	public func goOn() {
		guard !isStopped else { return }
		_ = session.goOn()
		refresh()
	}

	// MARK: Showing the document

	/// 1-based number of the line at the top of the view; nil while the line index of
	/// a big file has not got there.
	public var topLine: Int? { editor.topLine }

	/// The same with the part of a wrapped line that has gone past the top (12.5).
	public var topLinePosition: Double? { editor.topLinePosition }

	/// The end of the text is in view.
	public var isAtEnd: Bool { editor.visibleEnd >= session.document.count }

	/// Brings everything on screen in line with the session. Call it after using the
	/// session or its editor directly, and when the surface has another size.
	public func refresh() { refresh(showsScroll: true) }

	private func refresh(showsScroll: Bool) {
		guard !isStopped, let surface else { return }
		let size = surface.gridSize
		editor.resize(columns: size.columns, rows: size.rows)
		// The status first: counting the line's characters can settle an estimate that
		// the view is positioned by.
		let status = session.statusInfo()
		do {
			// Whatever is partly in view, at the bottom and because of the row that is partly above.
			let shown = Int((editor.topShift + surface.rowRoom - 1e-6).rounded(.up))
			let frame = try editor.render(extraRows: max(shown - size.rows, 0))
			surface.isCursorVisible = true
			surface.show(frame, cursor: editor.overwrite ? .block : .bar, isActive: surface.isActive)
		} catch {
			session.report(error)
		}
		if showsScroll { surface.show(scroll: scroll) }
		var text = session.message
		if case .busy(_, let busy) = session.interaction { text = busy }
		companion?.editorController(self, didRefresh: status, text: text)
		delegate?.editorController(self, didRefresh: status, text: text)

		let interaction = session.interaction
		let id = interaction.id ?? 0
		if id != shownInteraction {
			shownInteraction = id
			delegate?.editorController(self, interactionChanged: interaction)
		}
		if editor.topPosition != shownTop {
			shownTop = editor.topPosition
			companion?.editorControllerDidScroll(self)
			delegate?.editorControllerDidScroll(self)
		}
		if !isStopped {
			followWord()
			session.scheduleBackgroundWork()
		}
	}

	/// Waits for the cursor to stand still.
	private func followWord() {
		guard editor.marksWords, editor.mode == .text else {
			wordTimer?.invalidate()
			wordTimer = nil
			wordPlace = nil
			return
		}
		let place = (cursor: editor.cursor, anchor: editor.anchor, version: session.document.contentVersion)
		if let old = wordPlace, old == place { return }
		wordPlace = place
		wordTimer?.invalidate()
		let timer = Timer(timeInterval: max(wordDelay, 0), repeats: false) { [weak self] _ in
			onMainThread {
				guard let self, !self.isStopped, self.editor.marksWords else { return }
				if (try? self.editor.markWord()) == true { self.refresh() }
			}
		}
		RunLoop.main.add(timer, forMode: .common)
		wordTimer = timer
	}

	private var scroll: Scroll? {
		guard let extent = try? editor.scrollExtent(), extent.lastTop > 0 else { return nil }
		return Scroll(
			position: min(editor.topPosition / Double(extent.lastTop), 1),
			proportion: Double(extent.visible) / Double(extent.lastTop + extent.visible))
	}

	/// Follows a scroll bar that the user holds: goes there, without telling the surface where
	/// the bar should be.
	public func scroll(to position: Double) {
		let lastTop = (try? editor.scrollExtent().lastTop) ?? 0
		session.perform(.scrollTo(offset: Int((min(max(position, 0), 1) * Double(lastTop)).rounded())))
		refresh(showsScroll: false)
	}

	// MARK: Events

	/// Carries out a command, from a key or from the program's own menus, and shows the result.
	/// `pasteClipboard` pastes what the system's pasteboard has.
	public func perform(_ command: Command) {
		if isComposing {
			switch command {
			case .scrollRows, .scrollColumns, .scrollBy, .scrollTo: break
			// It comes in place of what was being composed.
			case .insert: try? editor.compose(nil)
			default: finishComposing()
			}
		}
		if delegate?.editorController(self, handles: command) == true { return }
		switch command {
		case .pasteClipboard: return pasteFromPasteboard()
		// What another program copied is for these too.
		case .pasteLines, .overwriteLines:
			if let (text, raw) = surface?.pasteboard() {
				if exchangesRawBytes, let raw {
					editor.clipboard = raw
				} else if let text {
					editor.clipboard = editor.encoding.encode(pastedLineEnds.applied(to: text))
				}
			}
		default: break
		}
		if case .busy = session.interaction {
			// Only Esc gets through while something slow is running.
			if case .escape = command { session.cancelBusy() }
		} else {
			session.perform(command)
		}
		refresh()
	}

	/// Whether something can be put into the document now.
	public var takesContent: Bool {
		if case .none = session.interaction { return !session.isReadOnly }
		return false
	}

	/// Puts the content of files at the cursor as if it was pasted, or at `offset` (see `Session.content(ofFiles:)`): one
	/// step to undo. Returns how many characters the document's encoding does not have.
	@discardableResult
	public func insertFiles(_ paths: [String], at offset: Int? = nil) throws -> Int {
		guard takesContent else { return 0 }
		let (bytes, lost) = try session.content(ofFiles: paths)
		guard !bytes.isEmpty else { return 0 }
		finishComposing()
		if let offset { editor.placeCursor(at: offset) }
		perform(.pasteRaw(bytes: bytes))
		return lost
	}

	// MARK: Input methods

	/// An input method is working on text that the document does not have yet.
	public var isComposing: Bool { editor.composed != nil }

	/// Shows such text at the cursor, or takes it away again (nil). When it is finished, perform
	/// `.insert` with the result. False: nothing can be typed at the moment.
	@discardableResult
	public func compose(_ text: ComposedText?) -> Bool {
		if text != nil {
			guard !isStopped, !session.isReadOnly, session.interaction.id == nil else { return false }
		}
		do { try editor.compose(text) } catch { session.report(error) }
		refresh()
		return true
	}

	/// Puts the text into the document as it is.
	public func finishComposing() {
		guard let text = editor.composed else { return }
		try? editor.compose(nil)
		surface?.composingEnded()
		var string = String.UnicodeScalarView()
		string.append(contentsOf: text.scalars)
		perform(.insert(text: String(string)))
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
		guard !isStopped, let surface, surface.isActive else { return }
		surface.isCursorVisible.toggle()
	}

	/// Pastes what is on the system's pasteboard.
	public func pasteFromPasteboard() {
		guard let (text, raw) = surface?.pasteboard() else { return }
		let isHexColumn = editor.mode == .hex && editor.hexPane == .hex
		if exchangesRawBytes, let raw {
			// Copied by RawEdit: the bytes themselves, whatever the encoding makes of them.
			// (Except into the hex column, where text is read as hex digits.)
			if isHexColumn, let text, editor.pattern(from: text) != nil,
				text.unicodeScalars.allSatisfy({ $0 == " " || $0.properties.isASCIIHexDigit })
			{
				perform(.paste(bytes: Array(text.utf8)))
			} else {
				perform(.pasteRaw(bytes: raw))
			}
		} else if let text {
			perform(.paste(bytes: isHexColumn ? Array(text.utf8) : editor.encoding.encode(pastedLineEnds.applied(to: text))))
		}
	}
}

extension EditorController.PastedLineEnds {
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
