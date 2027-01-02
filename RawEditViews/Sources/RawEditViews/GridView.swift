#if canImport(AppKit)
import AppKit
import RawEditEditor
import RawEditSession

@MainActor
public protocol GridViewDelegate: AnyObject {
    func gridView(_ view: GridView, perform command: Command)
    /// The number of cells that fit has changed.
    func gridViewDidResize(_ view: GridView)
    /// Having or losing the keyboard changes how the cursor is drawn.
    func gridViewFocusChanged(_ view: GridView)
	/// Files were dropped at a cell.
	func gridView(_ view: GridView, openFiles paths: [String], column: Int, row: Int, withOption: Bool)
	/// Files are over a cell: what shows where they would go.
	func gridView(_ view: GridView, dropMarkAtColumn column: Int, row: Int, withOption: Bool) -> GridView.DropMark
    func gridViewShowHelp(_ view: GridView)
    /// Paste from the system clipboard.
    func gridViewPaste(_ view: GridView)
	/// Show text that an input method is still working on, or take it away (nil); see
	/// `EditorController.compose`. False: it cannot be typed now.
	func gridView(_ view: GridView, compose text: ComposedText?) -> Bool
	/// Put that text into the document as it is.
	func gridViewFinishComposing(_ view: GridView)
}

extension GridViewDelegate {
	public func gridView(_ view: GridView, dropMarkAtColumn column: Int, row: Int, withOption: Bool) -> GridView.DropMark { .none }
	public func gridView(_ view: GridView, compose text: ComposedText?) -> Bool { false }
	public func gridViewFinishComposing(_ view: GridView) {}
}

/// The part of the window that shows the document. It owns keyboard, mouse and
/// scroll wheel and turns them into commands; the drawing is left to a
/// `FrameRenderer`, whose view fills this one.
public final class GridView: NSView {
	/// What shows where dropped files would go.
	public enum DropMark: Equatable, Sendable {
		/// They cannot be dropped now.
		case refused
		case none
		/// At the cursor, if that is in view.
		case cursor
		case cell(column: Int, row: Int)
	}

	/// Which keys the view answers to by itself.
	public enum Keys: Sendable {
		/// The terminal version's keys (Ctrl with letters and arrows, F1, F3, F4, Insert)
		/// besides the Mac's own text keys.
		case terminal
		/// Only the Mac's own text keys, as the system binds them. The function keys and
		/// Insert go on to whoever is next in the responder chain; other commands are for
		/// the program around the view to send.
		case system
	}

    public weak var delegate: GridViewDelegate?
	public var keys = Keys.terminal
	/// Has the first word on every key that is not part of text an input method is working on. True: it was for the
	/// program, and the view does nothing with it.
	public var onKey: ((KeyChord) -> Bool)?
	/// False: keys that would select something in order to delete it do nothing.
	public var isEditable = true
	/// Whether files dropped on the view are taken (and passed to the delegate).
	public var acceptsDroppedFiles = true {
		didSet { if acceptsDroppedFiles { registerForDraggedTypes([.fileURL]) } else { unregisterDraggedTypes() } }
	}

    public var renderer: FrameRenderer {
        didSet {
            oldValue.view.removeFromSuperview()
            install(renderer)
        }
    }

	/// Shows where dropped files would go.
	let dropMark = NSView()
	private var lastDragScroll = Date.distantPast
	/// The keys that are held down while files are over the view. (A test says them itself.)
	var dragKeys: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }

    private var scrollRemainderX: CGFloat = 0
    /// Text an input method is still composing, and what it has selected of it (UTF-16).
    private var markedText = ""
	private var markedSelection = NSRange(location: 0, length: 0)
	/// Of the frame that is shown: how far its first row is above the view, and where the
	/// cursor and the text of an input method are.
	private var topShift = 0.0
	private var cursorCell: (column: Int, row: Int)?
	private var pinnedRows = 0
	private var shown: Frame?
	/// The button went down on one of the lines that stay at the top: dragging on selects nothing.
	private var isOnPinned = false
    private var lastSize = CGSize.zero
	/// What the mouse selects by since its button went down; nil for characters.
	private var dragUnit: Editor.SelectionUnit?
	/// What dragging on does with several cursors (see `Caret`).
	private enum CaretDrag { case one, columns(selects: Bool) }
	private var caretDrag: CaretDrag?
	/// Whether the mouse can put several cursors, with the keys that Xcode has for it: Ctrl-Shift-click one more, or one
	/// less; dragging with Option selects columns. With Ctrl a drag puts a cursor in each line that has text.
	public var putsSeveralCarets = false

    public init(renderer: FrameRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        install(renderer)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func install(_ renderer: FrameRenderer) {
        renderer.view.frame = bounds
        renderer.view.autoresizingMask = [.width, .height]
        addSubview(renderer.view)
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    public override func becomeFirstResponder() -> Bool {
        delegate?.gridViewFocusChanged(self)
        return true
    }

    public override func resignFirstResponder() -> Bool {
		if hasMarkedText() { delegate?.gridViewFinishComposing(self) }
        delegate?.gridViewFocusChanged(self)
        return true
    }

    /// How many whole cells fit.
    public var gridSize: (columns: Int, rows: Int) { (box.columns, box.rows) }
	var box: GridBox { GridBox(size: bounds.size, cellSize: renderer.cellSize) }

	/// What the renderer shows from now on.
	func didShow(_ frame: Frame) {
		topShift = frame.topShift
		pinnedRows = frame.pinnedRows
		shown = frame.blocks.isEmpty ? nil : frame
		if renderer.hoveredBlock != nil, let window { hover(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
		cursorCell = frame.composed.map { ($0.columns.lowerBound, $0.row) } ?? frame.cursor
	}

    public override func layout() {
        super.layout()
        if bounds.size != lastSize {
            lastSize = bounds.size
            delegate?.gridViewDidResize(self)
        }
    }

    private func send(_ command: Command) {
        delegate?.gridView(self, perform: command)
    }

    // MARK: Keyboard

    /// Keys are taken in this order: the terminal version's keys (so that both
    /// versions answer to the same ones), then the Mac's own text keys.
    public override func keyDown(with event: NSEvent) {
		// An input method that is at work has the first word on every key.
		if hasMarkedText() { return interpretKeyEvents([event]) }
		if let onKey, let chord = KeyChord(event), onKey(chord) { return }
		if keys == .system {
			// The function keys (Insert, which arrives as Help, is one) are not text.
			switch event.specialKey {
			case .insert?, .help?: return super.keyDown(with: event)
			case let key? where (0xF704...0xF726).contains(key.rawValue): return super.keyDown(with: event)
			default: return interpretKeyEvents([event])
			}
		}
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let shift = flags.contains(.shift)
        let control = flags.contains(.control)
        let option = flags.contains(.option)
        let command = flags.contains(.command)

        switch event.specialKey {
        // As in the terminal: Ctrl-Up/Down jumps 1%, Alt-Up/Down scrolls without
        // moving the cursor, Ctrl-Left/Right goes by word. (Alt-Left/Right does that
        // through the Mac's own bindings; with Cmd the arrows keep their Mac meaning.)
        case .upArrow? where control && !command: return send(.jump(byFraction: -0.01, extend: shift))
        case .downArrow? where control && !command: return send(.jump(byFraction: 0.01, extend: shift))
        case .upArrow? where option && !command: return send(.scrollRows(-1))
        case .downArrow? where option && !command: return send(.scrollRows(1))
        case .leftArrow? where control && !command: return send(.move(.wordLeft, extend: shift))
        case .rightArrow? where control && !command: return send(.move(.wordRight, extend: shift))
        // Home and End are the line's (the Mac's own bindings would scroll); with Ctrl
        // or Cmd the document's.
        case .home?: return send(.move(control || command ? .documentStart : .lineStart, extend: shift))
        case .end?: return send(.move(control || command ? .documentEnd : .lineEnd, extend: shift))
        // Ctrl (or Alt) with Page Up/Down jumps 10%; Alt-Shift pages with selection.
        case .pageUp?:
            return send(control || (option && !shift) ? .jump(byFraction: -0.10, extend: shift) : .move(.pageUp, extend: shift))
        case .pageDown?:
            return send(control || (option && !shift) ? .jump(byFraction: 0.10, extend: shift) : .move(.pageDown, extend: shift))
        case .f1?:
            delegate?.gridViewShowHelp(self)
            return
        case .f3?: return send(shift ? .findPrevious : .findNext)
        case .f4?: return send(.toggleHex)
        // The Insert key of a PC keyboard arrives as the old Help key.
        case .insert?, .help?: return send(.toggleOverwrite)
        default: break
        }
        if control, !command, !option, controlKey(event) { return }
        // Everything else through the system: typed text (dead keys, input methods)
        // arrives in insertText, the editing keys as the selectors of doCommand.
        interpretKeyEvents([event])
    }

    /// Ctrl with a letter, as in the terminal version. False for a key that has no
    /// meaning there (it keeps what the Mac makes of it).
    private func controlKey(_ event: NSEvent) -> Bool {
        guard let key = event.charactersIgnoringModifiers?.lowercased(), key.count == 1 else { return false }
        switch key {
        case "s": send(.save)
        case "q": send(.quit)
        case "z": send(.undo)
        case "y": send(.redo)
        case "f": send(.find)
        case "r": send(.replace)
        case "n": send(.findNext)
        case "p": send(.findPrevious)
        case "g": send(.goTo)
        case "b": send(.goToByte)
        case "h": send(.toggleHex)
        case "k": send(.toggleInvisibles)
        case "t": send(.toggleLineNumbers)
        case "w": send(.nextWrap)
        case "e": send(.nextEncoding)
        case "o": send(.toggleOverwrite)
        case "a": send(.selectAll)
        case "c": send(.copy)
        case "x": send(.cut)
        case "v": delegate?.gridViewPaste(self)
        case " ": send(.toggleSelecting)
        default: return false
        }
        return true
    }

    public override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(moveLeft(_:)), #selector(moveBackward(_:)): send(.move(.left))
        case #selector(moveRight(_:)), #selector(moveForward(_:)): send(.move(.right))
        case #selector(moveUp(_:)): send(.move(.up))
        case #selector(moveDown(_:)): send(.move(.down))
        case #selector(moveLeftAndModifySelection(_:)), #selector(moveBackwardAndModifySelection(_:)):
            send(.move(.left, extend: true))
        case #selector(moveRightAndModifySelection(_:)), #selector(moveForwardAndModifySelection(_:)):
            send(.move(.right, extend: true))
        case #selector(moveUpAndModifySelection(_:)), #selector(moveParagraphBackwardAndModifySelection(_:)):
            send(.move(.up, extend: true))
        case #selector(moveDownAndModifySelection(_:)), #selector(moveParagraphForwardAndModifySelection(_:)):
            send(.move(.down, extend: true))

        case #selector(moveWordLeft(_:)), #selector(moveWordBackward(_:)): send(.move(.wordLeft))
        case #selector(moveWordRight(_:)), #selector(moveWordForward(_:)): send(.move(.wordRight))
        case #selector(moveWordLeftAndModifySelection(_:)), #selector(moveWordBackwardAndModifySelection(_:)):
            send(.move(.wordLeft, extend: true))
        case #selector(moveWordRightAndModifySelection(_:)), #selector(moveWordForwardAndModifySelection(_:)):
            send(.move(.wordRight, extend: true))

        case #selector(moveToBeginningOfLine(_:)), #selector(moveToLeftEndOfLine(_:)),
            #selector(moveToBeginningOfParagraph(_:)):
            send(.move(.lineStart))
        case #selector(moveToEndOfLine(_:)), #selector(moveToRightEndOfLine(_:)), #selector(moveToEndOfParagraph(_:)):
            send(.move(.lineEnd))
        case #selector(moveToBeginningOfLineAndModifySelection(_:)), #selector(moveToLeftEndOfLineAndModifySelection(_:)),
            #selector(moveToBeginningOfParagraphAndModifySelection(_:)):
            send(.move(.lineStart, extend: true))
        case #selector(moveToEndOfLineAndModifySelection(_:)), #selector(moveToRightEndOfLineAndModifySelection(_:)),
            #selector(moveToEndOfParagraphAndModifySelection(_:)):
            send(.move(.lineEnd, extend: true))

        case #selector(moveToBeginningOfDocument(_:)), #selector(scrollToBeginningOfDocument(_:)):
            send(.move(.documentStart))
        case #selector(moveToEndOfDocument(_:)), #selector(scrollToEndOfDocument(_:)): send(.move(.documentEnd))
        case #selector(moveToBeginningOfDocumentAndModifySelection(_:)): send(.move(.documentStart, extend: true))
        case #selector(moveToEndOfDocumentAndModifySelection(_:)): send(.move(.documentEnd, extend: true))

        case #selector(pageUp(_:)), #selector(scrollPageUp(_:)): send(.move(.pageUp))
        case #selector(pageDown(_:)), #selector(scrollPageDown(_:)): send(.move(.pageDown))
        case #selector(pageUpAndModifySelection(_:)): send(.move(.pageUp, extend: true))
        case #selector(pageDownAndModifySelection(_:)): send(.move(.pageDown, extend: true))

        case #selector(deleteBackward(_:)), #selector(deleteBackwardByDecomposingPreviousCharacter(_:)):
            send(.deleteBackward)
        case #selector(deleteForward(_:)): send(.deleteForward)
        case #selector(deleteWordBackward(_:)):
			guard isEditable else { return }
            send(.move(.wordLeft, extend: true))
            send(.deleteBackward)
        case #selector(deleteWordForward(_:)):
			guard isEditable else { return }
            send(.move(.wordRight, extend: true))
            send(.deleteForward)
        case #selector(deleteToBeginningOfLine(_:)):
			guard isEditable else { return }
            send(.move(.lineStart, extend: true))
            send(.deleteBackward)
        case #selector(deleteToEndOfLine(_:)), #selector(deleteToEndOfParagraph(_:)):
			guard isEditable else { return }
            send(.move(.lineEnd, extend: true))
            send(.deleteForward)

        case #selector(insertNewline(_:)), #selector(insertLineBreak(_:)),
            #selector(insertNewlineIgnoringFieldEditor(_:)):
            send(.newline)
        case #selector(insertTab(_:)), #selector(insertTabIgnoringFieldEditor(_:)):
            send(.tab)
		case #selector(insertBacktab(_:)): send(.backTab)
		case #selector(selectAll(_:)): send(.selectAll)
		case #selector(selectLine(_:)), #selector(selectParagraph(_:)): send(.selectLine)
        case #selector(cancelOperation(_:)): send(.escape)
        default: break
        }
    }

    // MARK: Mouse

    private func cell(at event: NSEvent) -> (column: Int, row: Int) {
		box.cell(at: convert(event.locationInWindow, from: nil), topShift: topShift)
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
		let point = convert(event.locationInWindow, from: nil)
		let pinned = box.cell(at: point).row
		isOnPinned = point.y >= 0 && pinned < pinnedRows
		if isOnPinned { return send(.clickPinned(row: pinned)) }
        let (column, row) = cell(at: event)
		let shift = event.modifierFlags.contains(.shift)
		caretDrag = nil
		if putsSeveralCarets {
			let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
			if flags == [.control, .shift] {
				caretDrag = .one
				// (A double click would take it away again.)
				if event.clickCount == 1 { send(.addCaret(column: max(column, 0), row: max(row, 0))) }
				return
			}
			if flags == .control || (flags == .option && event.clickCount == 1) {
				dragUnit = nil
				caretDrag = .columns(selects: flags == .option)
				return send(.selectColumns(column: max(column, 0), row: max(row, 0), selects: flags == .option))
			}
		}
		dragUnit = shift || event.clickCount < 2 ? nil : event.clickCount == 2 ? .word : .line
		if let dragUnit {
			send(.select(dragUnit, column: max(column, 0), row: max(row, 0)))
		} else {
			send(.click(column: max(column, 0), row: max(row, 0), extend: shift))
		}
    }

	/// The block beside the text at the mouse.
	private func hover(at point: NSPoint) {
		var start: Int?
		if let shown, bounds.contains(point), box.cell(at: point).row >= pinnedRows {
			let cell = box.cell(at: point, topShift: topShift)
			if shown.blockColumns.dropLast().contains(cell.column) { start = shown.block(at: cell.row)?.start }
		}
		renderer.hoveredBlock = start
	}

	public override func updateTrackingAreas() {
		super.updateTrackingAreas()
		guard trackingAreas.isEmpty else { return }
		addTrackingArea(NSTrackingArea(
			rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
	}
	public override func mouseMoved(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil)) }
	public override func mouseExited(with event: NSEvent) { renderer.hoveredBlock = nil }

    public override func mouseDragged(with event: NSEvent) {
		if isOnPinned { return }
        let (column, row) = cell(at: event)
        // Dragging past the top or bottom edge scrolls on.
		let y = convert(event.locationInWindow, from: nil).y
        if y < 0 { send(.scrollRows(-1)) }
        if y >= bounds.height { send(.scrollRows(1)) }
		let last = box.cell(at: CGPoint(x: 0, y: bounds.height - 1), topShift: topShift).row
		let inside = min(max(row, 0), max(last, 0))
		if let caretDrag {
			switch caretDrag {
			case .one: send(.addCaret(column: max(column, 0), row: inside, extend: true))
			case .columns(let selects): send(.selectColumns(column: max(column, 0), row: inside, selects: selects, extend: true))
			}
		} else if let dragUnit {
			send(.select(dragUnit, column: max(column, 0), row: inside, extend: true))
		} else {
			send(.click(column: max(column, 0), row: inside, extend: true))
		}
    }

    public override func scrollWheel(with event: NSEvent) {
        let cell = renderer.cellSize
        var rows = 0
        var columns = 0
        if event.hasPreciseScrollingDeltas {
            // A trackpad reports points. Up and down the view follows them; sideways they
			// are collected until they make a whole cell.
			if event.scrollingDeltaY != 0 { send(.scrollBy(rows: -Double(event.scrollingDeltaY / cell.height))) }
            scrollRemainderX += event.scrollingDeltaX
            columns = Int(scrollRemainderX / cell.width)
            scrollRemainderX -= CGFloat(columns) * cell.width
        } else {
            rows = Int((event.scrollingDeltaY * 3).rounded(.awayFromZero))
            columns = Int((event.scrollingDeltaX * 3).rounded(.awayFromZero))
        }
        if rows != 0 { send(.scrollRows(-rows)) }
        if columns != 0 { send(.scrollColumns(-columns)) }
    }

    // MARK: Files dropped on the window

    private func droppedPaths(_ sender: NSDraggingInfo) -> [String] {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return (urls ?? []).map { $0.path }
    }

	/// The cell under the files. The lines that stay at the top are not what is below them.
	private func dropCell(_ sender: NSDraggingInfo) -> (column: Int, row: Int) {
		let point = convert(sender.draggingLocation, from: nil), (column, row) = box.cell(at: point, topShift: topShift)
		let last = box.cell(at: CGPoint(x: 0, y: bounds.height - 1), topShift: topShift).row
		return (max(column, 0), min(max(row, pinnedRows), max(last, 0)))
	}

	private func follow(_ sender: NSDraggingInfo) -> NSDragOperation {
		guard !droppedPaths(sender).isEmpty else { return [] }
		let option = dragKeys().contains(.option)
		var (column, row) = dropCell(sender)
		var mark = delegate?.gridView(self, dropMarkAtColumn: column, row: row, withOption: option) ?? .none
		// At the top and bottom edge the text goes on. (This is called again and again, without the mouse moving too.)
		if case .cell = mark {
			let y = convert(sender.draggingLocation, from: nil).y, edge = renderer.cellSize.height
			let rows = y < edge * CGFloat(pinnedRows + 1) ? -1 : y >= bounds.height - edge ? 1 : 0
			if rows != 0, Date().timeIntervalSince(lastDragScroll) >= 0.05 {
				lastDragScroll = Date()
				send(.scrollRows(rows))
				(column, row) = dropCell(sender)
				mark = delegate?.gridView(self, dropMarkAtColumn: column, row: row, withOption: option) ?? .none
			}
		}
		show(mark)
		return mark == .refused ? [] : .copy
	}

	private func show(_ mark: DropMark) {
		var cell: (column: Int, row: Int)?
		switch mark {
		case .cell(let column, let row): cell = (column, row)
		case .cursor: cell = cursorCell
		case .none, .refused: break
		}
		guard let cell else { return dropMark.isHidden = true }
		if dropMark.superview == nil {
			dropMark.wantsLayer = true
			addSubview(dropMark)
		}
		dropMark.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
		var place = box.rect(column: cell.column, row: cell.row, topShift: topShift)
		place.size.width = 3
		place.origin.x = max(place.minX - 1, 0)
		dropMark.frame = place
		dropMark.isHidden = false
	}

	public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { follow(sender) }
	public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { follow(sender) }
	public override func draggingExited(_ sender: NSDraggingInfo?) { show(.none) }
	public override func draggingEnded(_ sender: NSDraggingInfo) { show(.none) }

	public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
		show(.none)
		let paths = droppedPaths(sender), option = dragKeys().contains(.option), (column, row) = dropCell(sender)
		guard !paths.isEmpty,
			delegate?.gridView(self, dropMarkAtColumn: column, row: row, withOption: option) != .refused
		else { return false }
		delegate?.gridView(self, openFiles: paths, column: column, row: row, withOption: option)
		return true
	}
}

// MARK: Keys

extension KeyChord {
	private static func name(of key: NSEvent.SpecialKey) -> String? {
		switch key {
		case .upArrow: return "up"
		case .downArrow: return "down"
		case .leftArrow: return "left"
		case .rightArrow: return "right"
		case .home: return "home"
		case .end: return "end"
		case .pageUp: return "pageup"
		case .pageDown: return "pagedown"
		case .insert, .help: return "insert"
		case .deleteForward: return "delete"
		case .delete, .backspace: return "backspace"
		case .tab, .backTab: return "tab"
		case .carriageReturn, .newline, .enter: return "return"
		default: return nil
		}
	}
	/// The character that stands for a key in a menu.
	private static let menuKeys: [String: Int] = [
		"up": NSUpArrowFunctionKey, "down": NSDownArrowFunctionKey, "left": NSLeftArrowFunctionKey, "right": NSRightArrowFunctionKey,
		"home": NSHomeFunctionKey, "end": NSEndFunctionKey, "pageup": NSPageUpFunctionKey, "pagedown": NSPageDownFunctionKey,
		"insert": NSInsertFunctionKey, "delete": NSDeleteFunctionKey, "backspace": 8, "tab": 9, "return": 13, "escape": 27, "space": 32,
		"plus": 0x2B,
	]
	private static let flags: [(Modifiers, NSEvent.ModifierFlags)] = [
		(.control, .control), (.option, .option), (.shift, .shift), (.command, .command),
	]

	/// What was pressed; nil for a dead key and the like.
	@MainActor
	public init?(_ event: NSEvent) {
		var modifiers: Modifiers = []
		for (one, flag) in KeyChord.flags where event.modifierFlags.contains(flag) { modifiers.insert(one) }
		if let key = event.specialKey {
			if let name = KeyChord.name(of: key) {
				self.init(key: name, modifiers)
			} else if (NSF1FunctionKey...NSF24FunctionKey).contains(key.rawValue) {
				self.init(key: "f\(key.rawValue - NSF1FunctionKey + 1)", modifiers)
			} else {
				return nil
			}
			return
		}
		guard let text = event.charactersIgnoringModifiers, text.count == 1 else { return nil }
		self.init(key: text == "\u{1B}" ? "escape" : text, modifiers)
	}

	/// What a menu item shows, and answers to.
	public var menuKey: (key: String, modifiers: NSEvent.ModifierFlags) {
		var modifiers: NSEvent.ModifierFlags = []
		for (one, flag) in KeyChord.flags where self.modifiers.contains(one) { modifiers.insert(flag) }
		let code = KeyChord.menuKeys[key] ?? (key.count > 1 ? Int(key.dropFirst()).map { NSF1FunctionKey + $0 - 1 } : nil)
		return (code.flatMap { Unicode.Scalar(UInt32($0)) }.map { String(Character($0)) } ?? key, modifiers)
	}

	public init?(menuKey key: String, modifiers flags: NSEvent.ModifierFlags) {
		guard let first = key.unicodeScalars.first else { return nil }
		var modifiers: Modifiers = []
		for (one, flag) in KeyChord.flags where flags.contains(flag) { modifiers.insert(one) }
		let code = Int(first.value)
		if let name = KeyChord.menuKeys.first(where: { $0.value == code })?.key {
			self.init(key: name, modifiers)
		} else if (NSF1FunctionKey...NSF24FunctionKey).contains(code) {
			self.init(key: "f\(code - NSF1FunctionKey + 1)", modifiers)
		} else {
			self.init(key: key, modifiers)
		}
	}
}

// MARK: Text input

/// The least the system needs to deliver typed text, including what dead keys and
/// input methods produce. Text that is still being composed is shown at the cursor
/// (`Editor.compose`); it arrives in `insertText` when it is finished.
extension GridView {
    public func insertText(_ string: Any, replacementRange: NSRange) {
        markedText = ""
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
		if text.isEmpty { _ = delegate?.gridView(self, compose: nil) } else { send(.insert(text: text)) }
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
		let units = text.utf16.count
		let from = min(max(selectedRange.location, 0), units)
		let to = min(from + min(max(selectedRange.length, 0), units), units)
		func scalars(_ count: Int) -> Int { (text as NSString).substring(to: count).unicodeScalars.count }
		let composed = text.isEmpty ? nil : ComposedText(text, selection: scalars(from)..<scalars(to))
		guard isEditable, delegate?.gridView(self, compose: composed) == true else {
			markedText = ""
			inputContext?.discardMarkedText()
			return
		}
		markedText = text
		markedSelection = NSRange(location: from, length: to - from)
    }

	/// The system is done with it: it stays as it is.
    public func unmarkText() {
		guard hasMarkedText() else { return }
		markedText = ""
		delegate?.gridViewFinishComposing(self)
	}

	/// The text went into the document, not by the input method.
	func composingEnded() {
		guard hasMarkedText() else { return }
		markedText = ""
		inputContext?.discardMarkedText()
	}
    public func hasMarkedText() -> Bool { !markedText.isEmpty }
    public func markedRange() -> NSRange {
        markedText.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: markedText.utf16.count)
    }
    public func selectedRange() -> NSRange {
		hasMarkedText() ? markedSelection : NSRange(location: NSNotFound, length: 0)
	}
    public func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    public func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    public func characterIndex(for point: NSPoint) -> Int { 0 }

    /// Where an input method puts its window: at the text it is working on, or the cursor.
    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
		let cell = cursorCell ?? (0, 0)
		let local = box.rect(column: cell.column, row: cell.row, topShift: topShift)
        return window?.convertToScreen(convert(local, to: nil)) ?? .zero
    }
}
#endif

// Not inside the condition above: where that is false, Swift 5.9 would read this syntax
// of Swift 6 and stop.
#if canImport(AppKit) && compiler(>=6.0)
extension GridView: @preconcurrency NSTextInputClient {}
#elseif canImport(AppKit)
extension GridView: NSTextInputClient {}
#endif
