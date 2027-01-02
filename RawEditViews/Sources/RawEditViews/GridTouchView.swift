#if canImport(UIKit)
import RawEditCore
import RawEditEditor
import RawEditSession
#if compiler(>=6.0)
@preconcurrency import UIKit
#else
import UIKit
#endif

/// The grid of an `EditorPanel`: draws it, has the keyboard, and takes taps and selections. The system's keyboards see the
/// text around the cursor, as far as the line goes, and not the whole document: it may be of any size.
public final class GridTouchView: UIView, TouchSelectionHost {
	weak var owner: EditorPanel?
	let painter = GridPainter(font: UIFont.monospacedSystemFont(ofSize: 14, weight: .regular))
	var margins = GridMargins(top: 4, left: 6, bottom: 4, right: 6) { didSet { setNeedsDisplay() } }
	var palette: (_ isDark: Bool) -> EditorPalette = EditorPalette.system { didSet { setNeedsDisplay() } }
	private(set) var selecting: TouchSelection!
	private var grid: Frame?
	private var state = GridPainter.State()
	public var isEditable = true {
		didSet { if isEditable != oldValue, isFirstResponder { reloadInputViews() } }
	}

	/// The text that an input method is working on.
	private var marked: (text: String, selection: NSRange)?
	private var nearby: Nearby?
	private var floating: (from: CGPoint, caret: CGPoint)?
	/// The change that is under way was asked for by the keyboard, which knows of it.
	private var isTyping = false
	private var known: (cursor: Int, selection: Range<Int>?, version: Int)?
	public weak var inputDelegate: UITextInputDelegate?
	public lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
	public var selectionAffinity: UITextStorageDirection = .forward
	public var markedTextStyle: [NSAttributedString.Key: Any]?

	var box: GridBox { painter.box(size: bounds.size, margins: margins) }
	private var editor: Editor? { owner?.session.editor }

	init() {
		super.init(frame: .zero)
		contentMode = .redraw
		isOpaque = false
		selecting = TouchSelection(self)
		addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
		addInteraction(UIPointerInteraction(delegate: self))
	}
	@available(*, unavailable)
	public required init?(coder: NSCoder) { fatalError("not used") }

	// MARK: Drawing

	func show(_ frame: Frame, cursor: CursorShape, isActive: Bool) {
		grid = frame
		state.cursor = cursor
		state.isActive = isActive
		nearby = nil
		setNeedsDisplay()
		selecting?.update()
		guard let editor, let owner else { return }
		let now = (cursor: editor.cursor, selection: editor.selection, version: owner.session.document.contentVersion)
		let isSame = known.map { $0.cursor == now.cursor && $0.selection == now.selection && $0.version == now.version } ?? false
		known = now
		if !isSame, !isTyping, isFirstResponder {
			inputDelegate?.textWillChange(self)
			inputDelegate?.selectionWillChange(self)
			inputDelegate?.selectionDidChange(self)
			inputDelegate?.textDidChange(self)
		}
	}

	var isCursorVisible: Bool {
		get { state.isCursorVisible }
		set {
			guard newValue != state.isCursorVisible else { return }
			state.isCursorVisible = newValue
			// Two cells: it may be a wide character.
			if let cell = grid?.cursor {
				setNeedsDisplay(box.rect(column: cell.column, row: cell.row, columns: 2, topShift: topShift).insetBy(dx: -2, dy: -1))
			}
		}
	}
	private var topShift: Double { grid?.topShift ?? 0 }

	/// The whole cursor is in view.
	var cursorIsShown: Bool {
		guard let cell = grid?.cursor else { return false }
		let rect = box.rect(column: cell.column, row: cell.row, topShift: topShift)
		return rect.minY >= -0.5 && rect.maxY <= bounds.height + 0.5
	}

	public override func draw(_ rect: CGRect) {
		guard let context = UIGraphicsGetCurrentContext() else { return }
		let palette = palette(traitCollection.userInterfaceStyle == .dark)
		context.setFillColor(palette.paper)
		context.fill(rect)
		painter.draw(grid, in: context, box: box, dirty: rect, palette: palette, state: state)
	}
	public override func traitCollectionDidChange(_ previous: UITraitCollection?) {
		super.traitCollectionDidChange(previous)
		setNeedsDisplay()
	}

	// MARK: Touches

	private func perform(_ command: Command) { owner?.perform(command) }

	/// The cell at a point. `isEdge`: the nearest line between two letters, for the ends of a selection.
	private func cell(at point: CGPoint, isEdge: Bool = false) -> (column: Int, row: Int) {
		let isText = editor?.mode == .text
		let half = isEdge && isText ? painter.cellSize.width / 2 : 0
		let cell = box.cell(at: CGPoint(x: point.x + half, y: min(max(point.y, 0), bounds.height - 1)), topShift: topShift)
		return (max(cell.column, 0), max(cell.row, 0))
	}

	@objc private func tapped(_ gesture: UITapGestureRecognizer) {
		let point = gesture.location(in: self), cell = cell(at: point, isEdge: true)
		let wasActive = isFirstResponder
		if !wasActive { becomeFirstResponder() }
		let before = editor?.cursor, hadSelection = editor?.selection != nil
		let extends = gesture.modifierFlags.contains(.shift)
		perform(.click(column: cell.column, row: cell.row, extend: extends))
		// A tap on the cursor asks for the menu, as everywhere.
		if wasActive, !hadSelection, !extends, before == editor?.cursor, gesture.buttonMask != .primary || UIDevice.current.userInterfaceIdiom == .phone {
			selecting.showMenu(at: point)
		} else {
			selecting.hideMenu()
		}
	}

	// MARK: Selecting

	public var selectionEdges: (start: CGRect, end: CGRect)? {
		guard let editor, let grid, let selection = editor.selection, !selection.isEmpty, marked == nil else { return nil }
		// The part of it that is in view: the ends are where its marks begin and end.
		var first: (column: Int, row: Int)?, last: (column: Int, row: Int)?
		for row in 0..<grid.rows {
			for column in 0..<grid.columns where grid[column, row].style.contains(.selected) {
				if first == nil { first = (column, row) }
				last = (column, row)
			}
		}
		let away = CGRect(x: 0, y: -1000, width: 0, height: 20)
		let below = away.offsetBy(dx: 0, dy: 2000 + bounds.height)
		guard let first, let last else {
			let isAbove = selection.upperBound <= editor.topOffset
			return isAbove ? (away, away) : selection.lowerBound >= editor.visibleEnd ? (below, below) : nil
		}
		func edge(_ cell: (column: Int, row: Int), _ isEnd: Bool) -> CGRect {
			let rect = box.rect(column: cell.column, row: cell.row, topShift: topShift)
			return CGRect(x: isEnd ? rect.maxX : rect.minX, y: rect.minY, width: 0, height: rect.height)
		}
		let isCut = grid.rows > 0 && last.row == grid.rows - 1 && selection.upperBound > editor.visibleEnd
		return (selection.lowerBound < editor.topOffset ? away : edge(first, false), isCut ? below : edge(last, true))
	}

	public func selectWord(at point: CGPoint) {
		if !isFirstResponder { becomeFirstResponder() }
		let cell = cell(at: point)
		perform(.select(.word, column: cell.column, row: cell.row))
	}
	public func beginSelection(at point: CGPoint) {
		if !isFirstResponder { becomeFirstResponder() }
		let cell = cell(at: point, isEdge: true)
		perform(.click(column: cell.column, row: cell.row))
	}
	public func moveSelection(isStart: Bool, to point: CGPoint) -> Bool {
		guard let editor, let owner else { return false }
		let cell = cell(at: point, isEdge: true)
		guard let old = editor.selection, !old.isEmpty else {
			perform(.click(column: cell.column, row: cell.row, extend: true))
			return (editor.anchor ?? 0) > editor.cursor && !isStart
		}
		let other = isStart ? old.upperBound : old.lowerBound
		if (editor.cursor == old.lowerBound) != isStart { try? editor.select(old, cursorAtStart: isStart) }
		perform(.click(column: cell.column, row: cell.row, extend: true))
		// Something stays selected.
		if editor.cursor == other {
			try? editor.select(old, cursorAtStart: isStart)
			owner.refresh()
			return false
		}
		return isStart ? editor.cursor > other : editor.cursor < other
	}
	public func scrollSelection(by points: CGFloat) { perform(.scrollBy(rows: Double(points / painter.cellSize.height))) }

	/// The system's own items: only with those does Paste not ask for permission first.
	public func selectionMenu(_ suggested: [UIMenuElement]) -> [UIMenuElement] { suggested }

	// MARK: Commands of the system

	public override func copy(_ sender: Any?) { perform(.copy) }
	public override func cut(_ sender: Any?) { perform(.cut) }
	public override func paste(_ sender: Any?) { owner?.controller.pasteFromPasteboard() }
	public override func delete(_ sender: Any?) { perform(.deleteSelection) }
	public override func selectAll(_ sender: Any?) {
		perform(.selectAll)
		if sender is UIMenuController || sender is UICommand { selecting.showMenu() }
	}
	public override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
		guard let session = owner?.session, session.interaction.id == nil else { return false }
		switch action {
		case #selector(copy(_:)): return session.state(of: .copy).isAvailable && editor?.selection != nil
		case #selector(cut(_:)): return session.state(of: .cut).isAvailable && editor?.selection != nil
		case #selector(paste(_:)): return isEditable && UIPasteboard.general.hasStrings
		case #selector(selectAll(_:)): return session.document.count > 0
		case #selector(key(_:)): return true
		default: return false
		}
	}

	// MARK: The keyboard

	public override var canBecomeFirstResponder: Bool { true }
	@discardableResult
	public override func becomeFirstResponder() -> Bool {
		guard super.becomeFirstResponder() else { return false }
		owner?.refresh()
		return true
	}
	@discardableResult
	public override func resignFirstResponder() -> Bool {
		owner?.controller.finishComposing()
		guard super.resignFirstResponder() else { return false }
		owner?.refresh()
		return true
	}
	/// Nothing to type into: no keyboard on the screen, but a real one still moves and copies.
	public override var inputView: UIView? { isEditable ? nil : UIView() }

	// It is code, or text that nobody should touch.
	public var autocorrectionType: UITextAutocorrectionType = .no
	public var autocapitalizationType: UITextAutocapitalizationType = .none
	public var spellCheckingType: UITextSpellCheckingType = .no
	public var smartQuotesType: UITextSmartQuotesType = .no
	public var smartDashesType: UITextSmartDashesType = .no
	public var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
	public var keyboardType: UIKeyboardType = .default
	/// Undoing is the editor's own; the system's gestures for it would find nothing to undo.
	public override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

	private static let keys: [UIKeyCommand] = {
		var keys: [(String, UIKeyModifierFlags)] = []
		let with: [UIKeyModifierFlags] = [[], .alternate, .command]
		for arrow in [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow] {
			for flags in with { keys += [(arrow, flags), (arrow, flags.union(.shift))] }
		}
		for key in [UIKeyCommand.inputHome, UIKeyCommand.inputEnd, UIKeyCommand.inputPageUp, UIKeyCommand.inputPageDown] {
			for flags in [[], .shift] as [UIKeyModifierFlags] { keys.append((key, flags)) }
		}
		let others: [(String, UIKeyModifierFlags)] = [
			("\t", []), ("\t", .shift), (UIKeyCommand.inputEscape, []), (UIKeyCommand.inputDelete, []),
			("\u{8}", .alternate), ("\u{8}", .command), ("z", .command), ("z", [.command, .shift]),
		]
		keys += others
		return keys.map {
			let key = UIKeyCommand(input: $0.0, modifierFlags: $0.1, action: #selector(key(_:)))
			key.wantsPriorityOverSystemBehavior = true
			return key
		}
	}()
	/// While text is being composed, the arrows and Esc belong to the input method.
	public override var keyCommands: [UIKeyCommand]? { marked == nil ? GridTouchView.keys : nil }

	@objc private func key(_ key: UIKeyCommand) {
		for command in GridTouchView.commands(input: key.input ?? "", key.modifierFlags, isEditable: isEditable) { perform(command) }
	}

	/// What a key of a real keyboard does: the same as on a Mac.
	static func commands(input: String, _ flags: UIKeyModifierFlags, isEditable: Bool) -> [Command] {
		let extend = flags.contains(.shift), byWord = flags.contains(.alternate), far = flags.contains(.command)
		switch input {
		case UIKeyCommand.inputLeftArrow: return [.move(far ? .lineStart : byWord ? .wordLeft : .left, extend: extend)]
		case UIKeyCommand.inputRightArrow: return [.move(far ? .lineEnd : byWord ? .wordRight : .right, extend: extend)]
		case UIKeyCommand.inputUpArrow: return [.move(far ? .documentStart : .up, extend: extend)]
		case UIKeyCommand.inputDownArrow: return [.move(far ? .documentEnd : .down, extend: extend)]
		case UIKeyCommand.inputHome: return [.move(.documentStart, extend: extend)]
		case UIKeyCommand.inputEnd: return [.move(.documentEnd, extend: extend)]
		case UIKeyCommand.inputPageUp: return [.move(.pageUp, extend: extend)]
		case UIKeyCommand.inputPageDown: return [.move(.pageDown, extend: extend)]
		case UIKeyCommand.inputEscape: return [.escape]
		case "\t": return [extend ? .backTab : .tab]
		case "z": return [extend ? .redo : .undo]
		case UIKeyCommand.inputDelete: return [.deleteForward]
		case "\u{8}" where isEditable: return [.move(far ? .lineStart : .wordLeft, extend: true), .deleteBackward]
		default: return []
		}
	}

	private func typing(_ work: () -> Void) {
		isTyping = true
		work()
		isTyping = false
	}

	public var hasText: Bool { (owner?.session.document.count ?? 0) > 0 }
	public func insertText(_ text: String) {
		marked = nil
		typing {
			switch text {
			case "": _ = owner?.controller.compose(nil)
			case "\n": perform(.newline)
			case "\t": perform(.tab)
			default: perform(.insert(text: text))
			}
		}
	}
	public func deleteBackward() { typing { perform(.deleteBackward) } }

	/// The text went into the document, not by the input method.
	func composingEnded() {
		guard marked != nil else { return }
		marked = nil
		nearby = nil
		inputDelegate?.textWillChange(self)
		inputDelegate?.textDidChange(self)
	}

	// MARK: For those who do not see it

	public override var isAccessibilityElement: Bool { get { true } set {} }
	public override var accessibilityTraits: UIAccessibilityTraits { get { onMain { [] } } set {} }
	public override var accessibilityValue: String? { get { onMain { pageText } } set {} }

	/// The text of a row, without line numbers.
	private func text(ofRow row: Int) -> String? {
		guard let grid, let editor, row >= 0, row < grid.rows else { return nil }
		var text = String.UnicodeScalarView()
		for column in (editor.mode == .text ? editor.gutterWidth : 0)..<grid.columns where !grid[column, row].isContinuation {
			text.append(grid[column, row].scalar)
		}
		while text.last == " " { text.removeLast() }
		return String(text)
	}
	private var pageText: String { (0..<(grid?.rows ?? 0)).compactMap { text(ofRow: $0) }.joined(separator: "\n") }
	public func accessibilityPageContent() -> String? { pageText }
	public func accessibilityLineNumber(for point: CGPoint) -> Int { cell(at: convert(point, from: nil)).row }
	public func accessibilityContent(forLineNumber line: Int) -> String? { text(ofRow: line) }
	public func accessibilityFrame(forLineNumber line: Int) -> CGRect {
		let rect = box.rect(column: 0, row: line, columns: box.columns, topShift: topShift)
		return UIAccessibility.convertToScreenCoordinates(rect, in: self)
	}
	public override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
		onMain {
			switch direction {
			case .up, .previous: perform(.scrollRows(box.rows - 1))
			case .down, .next: perform(.scrollRows(1 - box.rows))
			default: return false
			}
			UIAccessibility.post(notification: .pageScrolled, argument: nil)
			return true
		}
	}
}

// MARK: The text around the cursor, for the keyboards

/// A place in that text, counted as Foundation does.
final class NearbyPosition: UITextPosition {
	let offset: Int
	init(_ offset: Int) { self.offset = offset }
}
final class NearbyRange: UITextRange {
	let range: NSRange
	init(_ range: NSRange) { self.range = range }
	override var start: UITextPosition { NearbyPosition(range.location) }
	override var end: UITextPosition { NearbyPosition(range.location + range.length) }
	override var isEmpty: Bool { range.length == 0 }
}

/// What is in the line before the cursor and after it, at most half a KiB each way.
struct Nearby {
	static let reach = 512
	private(set) var text: NSString = ""
	/// In `text`; what is selected, or an empty range where the cursor is.
	private(set) var selection = NSRange(location: 0, length: 0)
	private var before = "", selected = "", after = ""
	private var place = 0..<0
	private var encoding = TextEncoding.utf8

	@MainActor
	init(_ editor: Editor) {
		place = editor.selection ?? editor.cursor..<editor.cursor
		encoding = editor.encoding
		guard editor.mode == .text else { return }
		let document = editor.document
		// Only what goes there and back unharmed: the keyboard gives places in this text, and they are looked up in the document.
		func string(_ bytes: [UInt8]) -> String? {
			let text = encoding.string(from: bytes)
			return encoding.encode(text) == bytes ? text : nil
		}
		if var bytes = try? document.bytes(in: max(place.lowerBound - Nearby.reach, 0)..<place.lowerBound) {
			if let end = bytes.lastIndex(of: 0x0A) { bytes.removeFirst(end + 1) }
			if encoding == .utf8, bytes.count == Nearby.reach { while let first = bytes.first, first & 0xC0 == 0x80 { bytes.removeFirst() } }
			before = string(bytes) ?? ""
		}
		if var bytes = try? document.bytes(in: place.upperBound..<min(place.upperBound + Nearby.reach, document.count)) {
			if let end = bytes.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) { bytes.removeLast(bytes.count - end) }
			if encoding == .utf8, bytes.count == Nearby.reach {
				while let last = bytes.last, last & 0xC0 == 0x80 { bytes.removeLast() }
				if let last = bytes.last, last >= 0xC0 { bytes.removeLast() }
			}
			after = string(bytes) ?? ""
		}
		if !place.isEmpty {
			// Too much of it, or not text: that there is something is enough.
			selected = (place.count <= 4096 ? (try? document.bytes(in: place)).flatMap(string) : nil) ?? "\u{FFFC}"
		}
		text = (before + selected + after) as NSString
		selection = NSRange(location: before.utf16.count, length: selected.utf16.count)
	}

	/// The same with text that is not in the document yet in the place of the selection.
	mutating func put(marked: String) -> NSRange {
		text = (before + marked + after) as NSString
		return NSRange(location: before.utf16.count, length: marked.utf16.count)
	}

	/// Where in the document that is.
	func bytes(_ range: NSRange) -> Range<Int> {
		func offset(_ index: Int) -> Int {
			let first = before.utf16.count, end = first + selected.utf16.count
			if index < first { return place.lowerBound - encoding.encode((before as NSString).substring(from: index)).count }
			if index == first { return place.lowerBound }
			if index >= end { return place.upperBound + encoding.encode((after as NSString).substring(to: min(index - end, after.utf16.count))).count }
			return min(place.lowerBound + encoding.encode((selected as NSString).substring(to: index - first)).count, place.upperBound)
		}
		let from = offset(range.location)
		return from..<max(from, offset(range.location + range.length))
	}
}

extension GridTouchView {
	private var around: Nearby {
		if let nearby { return nearby }
		guard let editor else { return Nearby(Editor(document: Document())) }
		var new = Nearby(editor)
		if let marked { _ = new.put(marked: marked.text) }
		nearby = new
		return new
	}
	private func clamp(_ offset: Int) -> Int { min(max(offset, 0), around.text.length) }
	private func clamp(_ range: UITextRange) -> NSRange {
		guard let range = (range as? NearbyRange)?.range else { return NSRange(location: 0, length: 0) }
		let start = clamp(range.location)
		return NSRange(location: start, length: max(clamp(range.location + range.length) - start, 0))
	}

	public func text(in range: UITextRange) -> String? { around.text.substring(with: clamp(range)) }

	public func replace(_ range: UITextRange, withText text: String) {
		let wanted = clamp(range), around = around
		guard marked == nil, isEditable, let editor else { return insertText(text) }
		typing {
			if wanted != around.selection { try? editor.select(around.bytes(wanted)) }
			if text.isEmpty { perform(.deleteSelection) } else { perform(.insert(text: text)) }
		}
	}

	public var selectedTextRange: UITextRange? {
		get {
			if let marked {
				return NearbyRange(NSRange(location: around.selection.location + marked.selection.location, length: marked.selection.length))
			}
			return NearbyRange(around.selection)
		}
		set {
			guard let newValue, marked == nil, let editor, let owner else { return }
			let wanted = clamp(newValue)
			guard wanted != around.selection else { return }
			let bytes = around.bytes(wanted)
			typing {
				if bytes.isEmpty { try? editor.goTo(offset: bytes.lowerBound) } else { try? editor.select(bytes) }
				owner.refresh()
			}
		}
	}

	public var markedTextRange: UITextRange? {
		marked.map { NearbyRange(NSRange(location: around.selection.location, length: $0.text.utf16.count)) }
	}

	public func setMarkedText(_ text: String?, selectedRange: NSRange) {
		let text = text ?? ""
		let units = text.utf16.count
		let from = min(max(selectedRange.location, 0), units), to = min(from + max(selectedRange.length, 0), units)
		func scalars(_ count: Int) -> Int { (text as NSString).substring(to: count).unicodeScalars.count }
		marked = text.isEmpty ? nil : (text, NSRange(location: from, length: to - from))
		nearby = nil
		typing {
			let composed = text.isEmpty ? nil : ComposedText(text, selection: scalars(from)..<scalars(to))
			if owner?.controller.compose(composed) != true { marked = nil }
		}
	}
	public func unmarkText() {
		guard marked != nil else { return }
		marked = nil
		nearby = nil
		typing { owner?.controller.finishComposing() }
	}

	public var beginningOfDocument: UITextPosition { NearbyPosition(0) }
	public var endOfDocument: UITextPosition { NearbyPosition(around.text.length) }
	private func offset(_ position: UITextPosition) -> Int { (position as? NearbyPosition)?.offset ?? 0 }

	public func textRange(from: UITextPosition, to: UITextPosition) -> UITextRange? {
		let a = offset(from), b = offset(to)
		return NearbyRange(NSRange(location: min(a, b), length: abs(a - b)))
	}
	public func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
		let place = self.offset(position) + offset
		return place >= 0 && place <= around.text.length ? NearbyPosition(place) : nil
	}
	public func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
		self.position(from: position, offset: direction == .left || direction == .up ? -offset : offset)
	}
	public func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
		let a = offset(position), b = offset(other)
		return a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
	}
	public func offset(from: UITextPosition, to: UITextPosition) -> Int { offset(to) - offset(from) }

	public func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
		direction == .left || direction == .up ? range.start : range.end
	}
	public func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
		let place = offset(position), isBack = direction == .left || direction == .up
		return NearbyRange(isBack ? NSRange(location: 0, length: place) : NSRange(location: place, length: max(around.text.length - place, 0)))
	}
	public func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection { .leftToRight }
	public func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

	// Where the system puts its own things, such as the list of an input method: at the cursor.
	public func caretRect(for position: UITextPosition) -> CGRect {
		let cell = grid?.composed.map { ($0.columns.lowerBound, $0.row) } ?? grid?.cursor.map { ($0.column, $0.row) } ?? (0, 0)
		var rect = box.rect(column: cell.0, row: cell.1, topShift: topShift)
		rect.size.width = 2
		return rect
	}
	public func firstRect(for range: UITextRange) -> CGRect {
		guard let composed = grid?.composed else { return caretRect(for: range.start) }
		return box.rect(column: composed.columns.lowerBound, row: composed.row, columns: composed.columns.count, topShift: topShift)
	}
	/// Drawn with the grid.
	public func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }
	public func closestPosition(to point: CGPoint) -> UITextPosition? { selectedTextRange?.end }
	public func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { range.end }
	public func characterRange(at point: CGPoint) -> UITextRange? { nil }

	// Moving the cursor by a finger held on the space bar.
	public func beginFloatingCursor(at point: CGPoint) {
		floating = (point, caretRect(for: beginningOfDocument).origin)
	}
	public func updateFloatingCursor(at point: CGPoint) {
		guard let floating else { return }
		let height = painter.cellSize.height
		let place = CGPoint(x: floating.caret.x + point.x - floating.from.x, y: floating.caret.y + point.y - floating.from.y + height / 2)
		if place.y < 0 { perform(.scrollRows(-1)) }
		if place.y > bounds.height { perform(.scrollRows(1)) }
		let cell = cell(at: place, isEdge: true)
		typing { perform(.click(column: cell.column, row: cell.row)) }
	}
	public func endFloatingCursor() { floating = nil }
}

/// For calls of the system's that older SDKs do not say are made on the main thread.
private func onMain<Result>(_ body: @MainActor () -> Result) -> Result {
	let box = Kept<Result>()
	onMainThread { box.value = body() }
	return box.value!
}
private final class Kept<Value>: @unchecked Sendable { var value: Value? }

extension GridTouchView: UITextInput, UIPointerInteractionDelegate {
	public func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
		UIPointerStyle(shape: .verticalBeam(length: painter.cellSize.height))
	}
}
#endif

// The SDKs before Swift 6.1 do not say that this is only called on the main thread. (See `GridView`.)
#if canImport(UIKit) && compiler(>=6.0) && !compiler(>=6.1)
extension GridTouchView: @preconcurrency UIAccessibilityReadingContent {}
#elseif canImport(UIKit)
extension GridTouchView: UIAccessibilityReadingContent {}
#endif
