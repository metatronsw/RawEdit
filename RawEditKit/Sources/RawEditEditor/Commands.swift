#if canImport(RawEditText)
import RawEditText
#endif

/// Something the user asked for. Front ends turn keys, menu items and mouse
/// events into commands; what a command does is the same everywhere.
public enum Command: Equatable, Sendable {
    // Cursor and view
    case move(Editor.Movement, extend: Bool = false)
    /// Moves by a fraction of the document's size (0.01 = 1%).
    case jump(byFraction: Double, extend: Bool = false)
    case scrollRows(Int)
    case scrollColumns(Int)
	/// Scrolls by any part of a row, for views that move by pixels.
	case scrollBy(rows: Double)
    /// Puts the view at this byte offset (scroll bar).
    case scrollTo(offset: Int)
    /// A click (or, with `extend`, a drag or shift-click) at a cell of the editor's frame.
    case click(column: Int, row: Int, extend: Bool = false)
	/// A double or triple click there: the whole word or line. `extend` drags on by such.
	case select(Editor.SelectionUnit, column: Int, row: Int, extend: Bool = false)

    // Editing
    case insert(text: String)
    /// Text from outside (the system clipboard, a terminal paste). In the hex column
    /// of the hex view it is read as hex digits.
    case paste(bytes: [UInt8])
    /// Bytes to put in exactly as they are.
    case pasteRaw(bytes: [UInt8])
    case newline
    case tab
	/// Shift-Tab: `outdent` in the text view, the other column in the hex view.
	case backTab
	/// The lines that the selection (or the cursor) touches, one level in or out (text
	/// view only); see `Editor.indentText`.
	case indent
	case outdent
    case deleteBackward
    case deleteForward
	/// Deletes what is selected; does nothing if nothing is.
	case deleteSelection
    case toggleOverwrite
    case escape
    case undo
    case redo
    case selectAll
	/// The whole lines that the selection (or the cursor) touches.
	case selectLine
    case copy
    case cut
    /// Inserts what `copy` or `cut` last took (the editor's own clipboard).
    case pasteClipboard
    /// Selecting with plain movement keys (for terminals that do not report Shift).
    case toggleSelecting

    // File
    case save
	/// Another encoding than the document's: the text is written in that one, and the document goes on with it.
	case saveAs(path: String, encoding: TextEncoding? = nil)
    /// Close this document; asks first if there are unsaved changes.
    case quit

    // Search
    case find
    case replace
    case findNext
    case findPrevious
	/// Whether finding tells upper from lower case.
	case toggleIgnoreCase
	/// Whether what is searched for is read as a regular expression.
	case toggleRegex

    // Go to
    case goTo
    case goToByte
    case goToLine
    case goToColumn
    case goToPercent

    // View
    case toggleHex
    case toggleInvisibles
    /// The column of line numbers in the text view, on or off.
    case toggleLineNumbers
	/// The `~` in front of rows past the end of the document, on or off.
	case toggleEndMarks
    case nextWrap
    case setWrap(WrapMode)
    case nextEncoding
    case setEncoding(TextEncoding)

    // Options (what the command line can also set)
    /// Asks for the column to wrap at (nothing = the window's width).
    case wrapColumn
    /// Asks how many screens of text to keep ready around the view.
    case bufferScreens
    /// The exclusive lock on the file, taken or given up.
    case toggleLock
    /// Whether saves that have to move data write a new copy instead.
    case toggleSafeSave
    /// Every file is read into memory, or back to deciding by size.
    case toggleMemoryAlways
    /// No file is read into memory, or back to deciding by size.
    case toggleMemoryNever
    /// Asks for the largest file that is read into memory.
    case memoryLimit
    /// Syntax colours in the text view, on or off.
    case toggleSyntaxColours
    /// The edit journal (every edit written beside the file at once), on or off.
    case toggleJournal
}

/// A command as a menu can offer it.
public struct ListedCommand: Equatable, Sendable {
	public enum Group: String, CaseIterable, Sendable {
		case file, edit, find, go, view, wrap, encoding, options
	}

	/// What the command is called; also in `Texts/en.json`, to be translated.
	public let title: TextCode
	public let group: Group
	public let command: Command

	/// The name of the command for programs. Does not change from version to version.
	public var id: String { String(title.rawValue.dropFirst("command.".count)) }

	init(_ title: TextCode, _ group: Group, _ command: Command) {
		self.title = title
		self.group = group
		self.command = command
	}
}

/// What a menu shows of a command at the moment.
public struct CommandState: Equatable, Sendable {
	/// False: it would do nothing, so its item is grey.
	public var isAvailable: Bool
	/// Whether what it switches is on; nil for a command that switches nothing.
	public var isOn: Bool?

	public init(isAvailable: Bool = true, isOn: Bool? = nil) {
		self.isAvailable = isAvailable
		self.isOn = isOn
	}
}

extension Command {
	/// The commands to build menus from, in the order in which a menu would have them. Left out
	/// is what only a key or the mouse asks for (moving, typing), and what needs a value from
	/// elsewhere (a path, bytes, a place).
	public static let list: [ListedCommand] = [
		// file
		ListedCommand(.commandSave, .file, .save),
		ListedCommand(.commandClose, .file, .quit),
		// edit
		ListedCommand(.commandUndo, .edit, .undo),
		ListedCommand(.commandRedo, .edit, .redo),
		ListedCommand(.commandCut, .edit, .cut),
		ListedCommand(.commandCopy, .edit, .copy),
		ListedCommand(.commandPaste, .edit, .pasteClipboard),
		ListedCommand(.commandDelete, .edit, .deleteSelection),
		ListedCommand(.commandSelectAll, .edit, .selectAll),
		ListedCommand(.commandSelectLine, .edit, .selectLine),
		ListedCommand(.commandIndent, .edit, .indent),
		ListedCommand(.commandOutdent, .edit, .outdent),
		ListedCommand(.commandOverwrite, .edit, .toggleOverwrite),
		// find
		ListedCommand(.commandFind, .find, .find),
		ListedCommand(.commandReplace, .find, .replace),
		ListedCommand(.commandFindNext, .find, .findNext),
		ListedCommand(.commandFindPrevious, .find, .findPrevious),
		ListedCommand(.commandIgnoreCase, .find, .toggleIgnoreCase),
		ListedCommand(.commandRegex, .find, .toggleRegex),
		// go
		ListedCommand(.commandGoTo, .go, .goTo),
		ListedCommand(.commandGoToByte, .go, .goToByte),
		ListedCommand(.commandGoToLine, .go, .goToLine),
		ListedCommand(.commandGoToColumn, .go, .goToColumn),
		ListedCommand(.commandGoToPercent, .go, .goToPercent),
		ListedCommand(.commandBack1, .go, .jump(byFraction: -0.01)),
		ListedCommand(.commandForward1, .go, .jump(byFraction: 0.01)),
		ListedCommand(.commandBack10, .go, .jump(byFraction: -0.10)),
		ListedCommand(.commandForward10, .go, .jump(byFraction: 0.10)),
		// view
		ListedCommand(.commandHex, .view, .toggleHex),
		ListedCommand(.commandInvisibles, .view, .toggleInvisibles),
		ListedCommand(.commandLineNumbers, .view, .toggleLineNumbers),
		ListedCommand(.commandEndMarks, .view, .toggleEndMarks),
		ListedCommand(.commandSyntaxColours, .view, .toggleSyntaxColours),
		// wrap
		ListedCommand(.commandWrapWords, .wrap, .setWrap(.word)),
		ListedCommand(.commandWrapCharacters, .wrap, .setWrap(.character)),
		ListedCommand(.commandWrapOff, .wrap, .setWrap(.none)),
		ListedCommand(.commandWrapColumn, .wrap, .wrapColumn),
		// encoding
		ListedCommand(.commandUtf8, .encoding, .setEncoding(.utf8)),
		ListedCommand(.commandLatin1, .encoding, .setEncoding(.latin1)),
		ListedCommand(.commandLatin2, .encoding, .setEncoding(.latin2)),
		ListedCommand(.commandWindows1250, .encoding, .setEncoding(.windows1250)),
		ListedCommand(.commandWindows1252, .encoding, .setEncoding(.windows1252)),
		// options
		ListedCommand(.commandLock, .options, .toggleLock),
		ListedCommand(.commandSafeSave, .options, .toggleSafeSave),
		ListedCommand(.commandBufferScreens, .options, .bufferScreens),
		ListedCommand(.commandMemoryAlways, .options, .toggleMemoryAlways),
		ListedCommand(.commandMemoryNever, .options, .toggleMemoryNever),
		ListedCommand(.commandMemoryLimit, .options, .memoryLimit),
		ListedCommand(.commandJournal, .options, .toggleJournal),
	]

	/// The listed command of that id; nil if there is none.
	public init?(id: String) {
		guard let found = Command.list.first(where: { $0.id == id }) else { return nil }
		self = found.command
	}

	/// Whether it would change the text, in a view of that mode.
	public func changesContent(in mode: Editor.Mode) -> Bool {
		switch self {
		case .insert, .paste, .pasteRaw, .deleteBackward, .deleteForward, .deleteSelection, .undo, .redo, .cut,
			.pasteClipboard, .replace, .toggleOverwrite:
			return true
		// In the hex view these two only move.
		case .newline, .tab, .backTab, .indent, .outdent: return mode == .text
		default: return false
		}
	}
}

extension Editor {
	/// Carries out a command that needs nothing but the text and its view; what there is to say
	/// is in `notice`. False, and nothing done, for one that belongs to the program around the
	/// editor: questions, searching, files and their options.
	///
	/// `cut` and `copy` fill `clipboard`, which `pasteClipboard` reads.
	@discardableResult
	public func perform(_ command: Command) throws -> Bool {
		switch command {
		case .move(let movement, let extend):
			try move(movement, extend: extend || isSelecting)
		case .jump(let fraction, let extend):
			try jump(byFraction: fraction, extend: extend || isSelecting)
		case .scrollRows(let rows):
			try scroll(rows: rows)
		case .scrollColumns(let columns):
			scroll(columns: columns)
		case .scrollBy(let rows):
			try scroll(byRows: rows)
		case .scrollTo(let offset):
			try scroll(toOffset: offset)
		case .click(let column, let row, let extend):
			try click(column: column, row: row, extend: extend)
		case .select(let unit, let column, let row, let extend):
			try select(unit, column: column, row: row, extend: extend)

		case .insert(let text):
			isSelecting = false
			try insert(text: text)
		case .paste(let bytes):
			if mode == .hex, hexPane == .hex {
				try insert(text: String(decoding: bytes, as: UTF8.self).filter { !$0.isWhitespace })
			} else {
				try insert(bytes: bytes)
			}
		case .pasteRaw(let bytes):
			try insert(bytes: bytes)
		case .newline:
			isSelecting = false
			if mode == .text { try insert(text: "\n") } else { try move(.down) }
		case .tab:
			if mode == .hex {
				hexPane = hexPane == .hex ? .ascii : .hex
			} else {
				try insert(text: "\t")
			}
		case .backTab:
			if mode == .hex {
				hexPane = hexPane == .hex ? .ascii : .hex
			} else {
				try shiftLines(outwards: true)
			}
		case .indent: try shiftLines(outwards: false)
		case .outdent: try shiftLines(outwards: true)
		case .deleteBackward:
			isSelecting = false
			try deleteBackward()
		case .deleteForward:
			isSelecting = false
			try deleteForward()
		case .deleteSelection:
			isSelecting = false
			try deleteSelection()
		case .toggleOverwrite:
			overwrite.toggle()
		case .escape:
			isSelecting = false
			clearSelection()
		case .undo:
			if try !undo() { say(.nothingToUndo) }
		case .redo:
			if try !redo() { say(.nothingToRedo) }
		case .selectAll:
			selectAll()
		case .selectLine:
			if try !selectLines() { say(.thisLineNotIndexed) }
		case .copy:
			if let bytes = try copy() { say(.copied, ["bytes": .number(bytes.count)]) }
		case .cut:
			if try copy() != nil { try cut() }
		case .pasteClipboard:
			try paste()
		case .toggleSelecting:
			isSelecting.toggle()
			if isSelecting { say(.selecting) } else { clearSelection() }

		case .toggleHex:
			try setMode(mode == .text ? .hex : .text)
			// Hex editing starts in overwrite mode so the file length is not changed by accident.
			overwrite = mode == .hex
		case .toggleInvisibles:
			showInvisibles.toggle()
			say(showInvisibles ? .signsShown : .dotsShown)
		case .toggleLineNumbers:
			showLineNumbers.toggle()
			try reveal()
			say(showLineNumbers ? .lineNumbersOn : .lineNumbersOff)
		case .toggleEndMarks:
			showEndMarks.toggle()
			say(showEndMarks ? .endMarksOn : .endMarksOff)
		case .nextWrap:
			let modes = WrapMode.allCases
			try change(wrap: modes[(modes.firstIndex(of: wrap)! + 1) % modes.count])
		case .setWrap(let mode): try change(wrap: mode)
		case .nextEncoding:
			let all = TextEncoding.allCases
			try change(encoding: all[(all.firstIndex(of: encoding)! + 1) % all.count])
		case .setEncoding(let encoding): try change(encoding: encoding)

		case .toggleSyntaxColours:
			usesSyntaxColours.toggle()
			if fixedLanguage != nil { chooseLanguage(forPath: nil) }
			say(usesSyntaxColours ? .coloursOn : .coloursOff)

		case .save, .saveAs, .quit, .find, .replace, .findNext, .findPrevious, .toggleIgnoreCase, .toggleRegex,
			.goTo, .goToByte, .goToLine, .goToColumn, .goToPercent, .wrapColumn, .bufferScreens, .toggleLock,
			.toggleSafeSave, .toggleMemoryAlways, .toggleMemoryNever, .memoryLimit, .toggleJournal:
			return false
		}
		return true
	}

	/// How a menu shows a command, as far as the editor knows.
	public func state(of command: Command) -> CommandState {
		switch command {
		case .undo: return CommandState(isAvailable: document.canUndo)
		case .redo: return CommandState(isAvailable: document.canRedo)
		case .cut, .copy, .deleteSelection: return CommandState(isAvailable: selection != nil)
		case .indent, .outdent, .goToLine, .goToColumn: return CommandState(isAvailable: mode == .text)
		case .toggleOverwrite: return CommandState(isOn: overwrite)
		case .toggleSelecting: return CommandState(isOn: isSelecting)
		case .toggleHex: return CommandState(isOn: mode == .hex)
		case .toggleInvisibles: return CommandState(isOn: showInvisibles)
		case .toggleLineNumbers: return CommandState(isOn: showLineNumbers)
		case .toggleEndMarks: return CommandState(isOn: showEndMarks)
		case .toggleSyntaxColours: return CommandState(isOn: usesSyntaxColours)
		case .setWrap(let one): return CommandState(isOn: one == wrap)
		case .setEncoding(let one): return CommandState(isOn: one == encoding)
		case .wrapColumn: return CommandState(isAvailable: mode == .text, isOn: wrapColumn != nil)
		default: return CommandState()
		}
	}

	private func change(wrap mode: WrapMode) throws {
		wrap = mode
		try reveal()
		say(.wrapMode, ["mode": .plain(mode.rawValue)])
	}

	private func change(encoding new: TextEncoding) throws {
		encoding = new
		try reveal()
		say(.encoding, ["name": .plain(new.displayName)])
	}

	private func say(_ code: TextCode, _ values: [String: CodedText.Value] = [:]) {
		notice = CodedText(code, values)
	}
}

