import Foundation

// Everything RawEdit has to say, in one place: each text has a code, an English
// template, and values that are put where the template has {name}. The English is part
// of the program, so that it needs no files to run. Other languages are JSON files,
// one for each language, with the codes as keys; RawEditKit/Texts/en.json is the one
// to translate (a test keeps it the same as what is here).

extension TextCode {
	/// The English template.
	public var english: String {
		switch self {
		// Errors
		case .errorIO: return "{operation} failed for {path}: {reason}"
		case .errorUnexpectedEnd: return "unexpected end of file: {path}"
		case .errorNoPath: return "the document has no file path yet"
		case .errorHasFile: return "the document has a file: save it instead"
		case .errorChangedOnDisk: return "the file was changed by another program: {path}"
		case .errorLocked: return "the file is locked by another program (or locking is not supported here): {path}"
		case .errorNotProtected: return "this save is not protected against being interrupted: {reason}"
		case .errorChangeDoesNotFit: return "A change from outside does not fit the text"

		// What is wrong with a regular expression
		case .regexOpenGroup: return "the ( at character {position} is not closed"
		case .regexStrayClose: return "the ) at character {position} closes nothing"
		case .regexOpenClass: return "the [ at character {position} is not closed"
		case .regexNothingToRepeat: return "there is nothing to repeat for {text} at character {position}"
		case .regexBadEscape: return "{text} at character {position} has no meaning"
		case .regexBadRange: return "{text} at character {position} is not a range"
		case .regexUnsupported: return "{text} at character {position} is not supported"
		case .regexTooComplex: return "the expression is too long"
		case .regexNoGroup: return "the expression has no group {text}"
		case .regexReplacementTooLong: return "the replacements are too long to be held in memory"

		// The edit journal: why it cannot be written, or cannot be used
		case .journalTaken: return "a journal of this file exists already ({path}): is the file open in another RawEdit?"
		case .journalNotWritable: return "the edit journal cannot be written"
		case .journalWriteFailed: return "the edit journal cannot be written: {error}"
		case .journalCannotOpen: return "a journal of this file exists ({path}) but cannot be opened"
		case .journalFileOpenElsewhere: return "this file is open in another RawEdit: edits made here are not journaled"
		case .journalSaveInterrupted: return "the last save was interrupted ({error}): save again, or open the file again to finish it"
		case .journalNone: return "there is no edit journal"
		case .journalDamaged: return "it is damaged, or was written by another version of RawEdit"
		case .journalOfOtherFile: return "it belongs to another file ({path})"
		case .journalFileReplaced: return "the file was replaced by another one since"
		case .journalFileChanged: return "the file has changed since those edits were made"
		case .journalContentChanged: return "the text has changed since those edits were made"
		case .journalNothingToRestore: return "there are no journaled edits to restore"
		case .journalAlreadyEdited: return "edits can only be restored into a document that was not edited"
		case .journalNoSaveToFinish: return "there is no interrupted save to finish"
		case .journalDoesNotMatch: return "the journal does not match the save it was written for"
		case .journalHalfWritten: return "an earlier save left the file half-written; open the file again to finish that save"

		// What the editor refuses
		case .editApproximateColumn: return "This line is not measured that far yet: the column is approximate for now"
		case .editOnlyHexDigits: return "Only hex digits can be typed here (Tab switches to the text column)"
		case .editOverwriteKeepsLength: return "Overwrite mode cannot change the length (Insert key switches mode)"
		case .editTooLargeToCopy: return "Selection is too large to copy ({bytes} bytes)"
		case .editReadOnly: return "This document is read-only"
		case .editTooLargeToIndent: return "Selection is too large to indent ({bytes} bytes)"

		// Questions about an edit journal that was found
		case .askRestoreOne: return "Not closed properly last time: 1 unsaved edit."
		case .askRestoreMany: return "Not closed properly last time: {count} unsaved edits."
		case .askRestoreOneFrom: return "Not closed properly last time: 1 unsaved edit from {time}."
		case .askRestoreManyFrom: return "Not closed properly last time: {count} unsaved edits from {time}."
		case .answerRestore: return "restore"
		case .answerDiscard: return "discard"
		case .answerClose: return "close"
		case .askFinishSave: return "A save of this file was interrupted."
		case .answerFinishSave: return "finish it from the journal"
		case .askDeleteJournal: return "The edit journal found cannot be used: {reason}."
		case .answerDeleteJournal: return "delete it"

		// Questions
		case .askReplaceThis: return "Replace this one?"
		case .answerYes: return "yes"
		case .answerSkip: return "skip"
		case .answerAllInFile: return "all in file"
		case .answerStop: return "stop"
		case .askMoveProtected: return "Saving moves {size} inside the file (protected by the journal)."
		case .askMoveUnprotected: return "Saving moves {size} inside the file; interrupting it damages the file."
		case .answerGo: return "go"
		case .answerSafeCopy: return "safe copy (needs {size} free)"
		case .answerCancel: return "cancel"
		case .askRewrite: return "Saving writes a new {size} copy of the file."
		case .askFileExists: return "{path} already exists."
		case .answerOverwrite: return "overwrite it"
		case .askChangedOnDisk: return "Another program changed the file."
		case .answerReload: return "reload from disk (lose my edits)"
		case .askNotProtected: return "This save cannot be protected ({reason}); interrupting it would damage the file."
		case .answerSaveAnyway: return "save anyway"
		case .askUnsaved: return "There are unsaved changes."
		case .askLost: return "{count} characters do not exist in {name}: each would be saved as a ?."
		case .answerSaveAndQuit: return "save and quit"

		// Labels where a line of text is asked for
		case .askFind: return "Find: "
		case .askFindHex: return "Find (hex bytes): "
		case .askFindRegex: return "Find (regular expression): "
		case .askReplaceWith: return "Replace with: "
		case .askReplaceWithHex: return "Replace with (hex bytes): "
		case .askGoTo: return "Go to (line, 0xOFFSET, @offset, 50%, $ = end): "
		case .askGoToByte: return "Go to byte (123 = decimal; 0x7B, 7Bh or any A-F digit = hex): "
		case .askGoToPercent: return "Go to percent (0-100): "
		case .askGoToLine: return "Go to line: "
		case .askGoToColumn: return "Go to column (character in this line): "
		case .askSaveAs: return "Save as: "
		case .askMemoryLimit: return "Largest file read into memory (bytes, or with K, M, G; 0 = none): "
		case .askWrapColumn: return "Wrap at column (a number; nothing = the window's width): "
		case .askBufferScreens: return "Screens of text kept ready around the view (0-1000): "

		// Messages
		case .error: return "Error: {error}"
		case .notUnderstood: return "Did not understand \"{text}\""
		case .cancelled: return "Cancelled"
		case .restored: return "Restored {count} unsaved edits (undo takes them back; the file is not saved yet)"
		case .restoredPartly: return "The journal was damaged at its end: restored the {count} edits before that"
		case .restoreFailed: return "Could not restore: {error}"
		case .editsDiscarded: return "The unsaved edits of the earlier run were discarded"
		case .saveFinished: return "The interrupted save was finished: the file is as it was saved"
		case .finishFailed: return "Could not finish the save: {error}"
		case .journalDeleted: return "The journal was deleted"
		case .notJournaled: return "Warning: edits are not journaled: {reason}"
		case .waitingForLine: return "Line {line}: waiting for the line index ({percent}%); any key cancels"
		case .lineNotIndexed: return "Line {line} is not indexed yet ({percent}% done)"
		case .noSuchLine: return "There is no line {line} (the file has {count} lines)"
		case .thisLineNotIndexed: return "This line is not indexed yet"
		case .fileEndsAt: return "The file ends at byte {offset}"
		case .nothingToSearch: return "Nothing to search for yet"
		case .searching: return "Searching… (Esc cancels)"
		case .findingAll: return "Finding all occurrences… (Esc cancels)"
		case .noMore: return "No more occurrences"
		case .notFound: return "Not found"
		case .replaced: return "Replaced {count} occurrences (undo takes all of them back)"
		case .changedMeanwhile: return "The document changed meanwhile; nothing replaced"
		case .fileRemoved: return "Warning: this file was removed from disk (saving writes it again)"
		case .fileChanged: return "Warning: another program changed this file on disk"
		case .fileGrew: return "File grew on disk: reloaded"
		case .fileReloaded: return "File changed on disk: reloaded"
		case .reloaded: return "Reloaded from disk"
		case .reloadFailed: return "Reload failed: {error}"
		case .nothingToUndo: return "Nothing to undo"
		case .nothingToRedo: return "Nothing to redo"
		case .copied: return "Copied {bytes} bytes"
		case .selecting: return "Selecting: move the cursor, Esc ends"
		case .nothingToSave: return "No changes to save"
		case .savedInPlace: return "Saved: wrote {size} in place, the rest of the file was not touched"
		case .savedMoving: return "Saved: moved and wrote {size} in place"
		case .savedCopy: return "Saved: wrote a new copy ({size})"
		case .undoCleared: return " (undo history cleared)"
		case .savedAs: return "Saved {size} to {path}"
		case .savedConverted: return "Saved {size} to {path} in {name} (undo history cleared)"
		case .converting: return "Writing in {name}… {percent}% (Esc cancels)"
		case .saveFailed: return "Save failed: {error}"
		case .saving: return "Saving… {percent}% of {size}"

		// Settings
		case .signsShown: return "Hex view: control characters shown as signs"
		case .dotsShown: return "Hex view: control characters shown as dots"
		case .lineNumbersOn: return "Line numbers: on"
		case .lineNumbersOff: return "Line numbers: off"
		case .endMarksOn: return "Tildes past the end: on"
		case .endMarksOff: return "Tildes past the end: off"
		case .ignoreCaseOn: return "Finding ignores upper and lower case"
		case .ignoreCaseOff: return "Finding tells upper from lower case"
		case .regexOn: return "Finding reads regular expressions"
		case .regexOff: return "Finding looks for the text as typed"
		case .coloursOn: return "Syntax colours: on"
		case .coloursOff: return "Syntax colours: off"
		case .wrapMode: return "Wrap: {mode}"
		case .wrapAtWindow: return "Wrap: at the window's width"
		case .wrapAtColumn: return "Wrap: at column {column}"
		case .encoding: return "Encoding: {name}"
		case .bufferScreens: return "Keeping {count} screens of text ready before and after the view"
		case .locked: return "The file is locked while it is open"
		case .unlocked: return "The file is no longer locked"
		case .cannotLock: return "Cannot lock: {error}"
		case .safeSaveOn: return "Saves that have to move data write a new copy of the file"
		case .safeSaveOff: return "Saves that have to move data shift it inside the file"
		case .memoryAlways: return "Memory: every file is read into memory, from the next one opened or reloaded (this one stays as it is)"
		case .memoryNever: return "Memory: no file is read into memory, from the next one opened or reloaded (this one stays as it is)"
		case .memoryUpTo: return "Memory: files up to {size} are read into memory, from the next one opened or reloaded (this one stays as it is)"
		case .journalOn: return "Edit journal: on (unsaved edits survive a crash; an interrupted save can be finished)"
		case .journalOff: return "Edit journal: off (a crash loses unsaved edits; an interrupted save in place damages the file)"

		// What commands are called in a menu
		case .commandSave: return "Save"
		case .commandClose: return "Close"
		case .commandUndo: return "Undo"
		case .commandRedo: return "Redo"
		case .commandCut: return "Cut"
		case .commandCopy: return "Copy"
		case .commandPaste: return "Paste"
		case .commandDelete: return "Delete"
		case .commandSelectAll: return "Select All"
		case .commandSelectLine: return "Select Line"
		case .commandSelectBlock: return "Select Inside { }"
		case .commandAddCaretAbove: return "Add Cursor Above"
		case .commandAddCaretBelow: return "Add Cursor Below"
		case .commandSplitSelection: return "Split Selection By Lines"
		case .commandSelectUnit: return "Select Function or Class"
		case .commandIndent: return "Indent Lines"
		case .commandOutdent: return "Outdent Lines"
		case .commandAutoIndent: return "Auto Indent"
		case .commandPlainNewline: return "Plain New Line"
		case .commandIndentedNewline: return "Indented New Line"
		case .commandKeepIndentation: return "Keep Indentation on Return"
		case .commandClosingBrackets: return "Close Brackets Automatically"
		case .commandOverwrite: return "Overwrite Mode"
		case .commandFind: return "Find…"
		case .commandReplace: return "Replace…"
		case .commandFindNext: return "Find Next"
		case .commandFindPrevious: return "Find Previous"
		case .commandIgnoreCase: return "Ignore Case When Finding"
		case .commandRegex: return "Find by Regular Expressions"
		case .commandGoTo: return "Go To…"
		case .commandGoToByte: return "Go to Byte…"
		case .commandGoToLine: return "Go to Line…"
		case .commandGoToColumn: return "Go to Column…"
		case .commandGoToPercent: return "Go to Percent…"
		case .commandBack1: return "Back 1%"
		case .commandForward1: return "Forward 1%"
		case .commandBack10: return "Back 10%"
		case .commandForward10: return "Forward 10%"
		case .commandHex: return "Hex View"
		case .commandInvisibles: return "Control Characters as Signs"
		case .commandLineNumbers: return "Line Numbers"
		case .commandEndMarks: return "Tildes Past the End"
		case .commandCursorLine: return "Line of the Cursor"
		case .commandSameWords: return "Same Words as at the Cursor"
		case .commandSyntaxColours: return "Syntax Colours"
		case .commandWrapWords: return "At Words"
		case .commandWrapCharacters: return "At Any Character"
		case .commandWrapOff: return "Off"
		case .commandWrapColumn: return "Wrap at Column…"
		case .commandUtf8: return "UTF-8"
		case .commandLatin1: return "Latin-1"
		case .commandLatin2: return "Latin-2"
		case .commandWindows1250: return "CP1250"
		case .commandWindows1252: return "CP1252"
		case .commandLock: return "Lock File While Open"
		case .commandSafeSave: return "Safe Save (Write a New Copy)"
		case .commandBufferScreens: return "Screens Kept Ready…"
		case .commandMemoryAlways: return "Read Every File into Memory"
		case .commandMemoryNever: return "Read No File into Memory"
		case .commandMemoryLimit: return "Largest File Read into Memory…"
		case .commandJournal: return "Edit Journal (Recover After a Crash)"

		// Lines, folding, settings, and what their commands are called
		case .editTooLargeToChange: return "That is too much to change at once ({bytes} bytes)"
		case .tooLargeToFold: return "That part is too large to fold"
		case .nothingToFold: return "There is nothing to fold here"
		case .noEmptyLines: return "No empty line found"
		case .noDocumentationComment: return "This language has no /// comments"
		case .commentInside: return "There is a comment inside: these lines cannot be made one"
		case .foldingOn: return "Folding signs: on"
		case .foldingOff: return "Folding signs: off"
		case .pinnedLinesOn: return "Enclosing lines at the top: on"
		case .pinnedLinesOff: return "Enclosing lines at the top: off"
		case .tooManyCarets: return "No more than {count} cursors"
		case .noUnit: return "No function, class or the like found around the cursor"
		case .noBlock: return "No { } found around the cursor"
		case .noAutoIndent: return "Lines of this kind of text cannot be indented automatically"
		case .keepingIndentationOn: return "Return keeps the indentation: on"
		case .keepingIndentationOff: return "Return keeps the indentation: off"
		case .closingBracketsOn: return "Closing brackets come along: on"
		case .closingBracketsOff: return "Closing brackets come along: off"
		case .cursorLineOn: return "The line of the cursor is marked"
		case .cursorLineOff: return "The line of the cursor is not marked"
		case .sameWordsOn: return "Same words as at the cursor: on"
		case .sameWordsOff: return "Same words as at the cursor: off"
		case .askSplit: return "Split at (nothing = at spaces): "
		case .autosaveFailed: return "Not saved by itself: {error}"
		case .settingsUnreadable: return "The settings in {path} cannot be read: {error}"
		case .commandDeleteLine: return "Delete Line"
		case .commandCopyLine: return "Copy Line"
		case .commandCutLine: return "Cut Line"
		case .commandPasteLine: return "Paste as Line Below"
		case .commandOverwriteLine: return "Overwrite Line with Clipboard"
		case .commandDuplicateLine: return "Duplicate Line"
		case .commandMoveLineUp: return "Move Line Up"
		case .commandMoveLineDown: return "Move Line Down"
		case .commandInsertLineAbove: return "Insert Line Above"
		case .commandInsertLineBelow: return "Insert Line Below"
		case .commandJoinLines: return "Join Lines"
		case .commandSplitLines: return "Split Lines…"
		case .commandRemoveEmptyLines: return "Remove Empty Lines in Selection"
		case .commandRemoveAllEmptyLines: return "Remove Empty Lines in Document"
		case .commandComment: return "Comment or Uncomment"
		case .commandDocumentationComment: return "Documentation Comment (///)"
		case .commandUpperCase: return "UPPERCASE"
		case .commandLowerCase: return "lowercase"
		case .commandCapitalize: return "Capitalized"
		case .commandCamelCase: return "camelCase"
		case .commandPascalCase: return "PascalCase"
		case .commandSnakeCase: return "snake_case"
		case .commandSortLines: return "Sort Lines"
		case .commandSortLinesDescending: return "Sort Lines, Last First"
		case .commandNextEmptyLine: return "Next Empty Line"
		case .commandPreviousEmptyLine: return "Previous Empty Line"
		case .commandFold: return "Fold or Unfold"
		case .commandFoldAll: return "Fold All"
		case .commandUnfoldAll: return "Unfold All"
		case .commandFoldingSigns: return "Folding Signs"
		case .commandPinnedLines: return "Enclosing Lines at the Top"
		case .commandWordLeft: return "Word Left"
		case .commandWordRight: return "Word Right"
		case .commandLineStart: return "Start of Line"
		case .commandLineEnd: return "End of Line"
		case .commandPageUp: return "Page Up"
		case .commandPageDown: return "Page Down"
		case .commandDocumentStart: return "Start of Document"
		case .commandDocumentEnd: return "End of Document"
		case .commandSelectWordLeft: return "Select Word Left"
		case .commandSelectWordRight: return "Select Word Right"
		case .commandSelectLineStart: return "Select to Start of Line"
		case .commandSelectLineEnd: return "Select to End of Line"
		case .commandSelectPageUp: return "Select Page Up"
		case .commandSelectPageDown: return "Select Page Down"
		case .commandSelectDocumentStart: return "Select to Start of Document"
		case .commandSelectDocumentEnd: return "Select to End of Document"
		case .commandScrollUp: return "Scroll Up"
		case .commandScrollDown: return "Scroll Down"
		case .commandDeleteWordLeft: return "Delete Word Left"
		case .commandDeleteWordRight: return "Delete Word Right"
		case .commandDeleteToLineStart: return "Delete to Start of Line"
		case .commandDeleteToLineEnd: return "Delete to End of Line"
		case .commandSelecting: return "Select with Plain Movement"
		case .commandNextWrap: return "Next Wrap Mode"
		case .commandNextEncoding: return "Next Encoding"
		}
	}
}

extension CodedText: CustomStringConvertible {
	/// In English.
	public var description: String { TextTable.english.string(self) }
}

extension CodedText.Value {
	/// RawEdit's own errors have codes; what the system says stays as it is.
	public static func error(_ error: Error) -> Self {
		if let error = error as? RawEditError { return .text(error.text) }
		return .plain("\(error)")
	}
}

/// The texts of one language. What it does not have comes out in English.
public struct TextTable: Sendable {
	public static let english = TextTable(templates: [:])

	private let templates: [String: String]

	private init(templates: [String: String]) { self.templates = templates }

	/// Reads a language file: one JSON object, codes to templates. Codes that are not
	/// known here are ignored.
	public init(json: Data) throws {
		templates = try JSONDecoder().decode([String: String].self, from: json)
	}

	public func template(_ code: TextCode) -> String { templates[code.rawValue] ?? code.english }

	public func string(_ text: CodedText) -> String {
		var rest = Substring(template(text.code))
		guard !text.values.isEmpty else { return String(rest) }
		var out = ""
		// Values are put in as they are: a brace in a file name is not looked at again.
		while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
			out += rest[..<open]
			switch text.values[String(rest[rest.index(after: open)..<close])] {
			case .plain(let value)?: out += value
			case .text(let inner)?: out += string(inner)
			case nil: out += rest[open...close]
			}
			rest = rest[rest.index(after: close)...]
		}
		return out + rest
	}

	/// What is wrong with this translation: texts that are missing, and ones that do
	/// not use the same values as the English. Empty if nothing is. (For tests.)
	public func problems() -> [String] {
		func names(_ template: String) -> Set<String> {
			Set(template.split(separator: "{").dropFirst().compactMap { $0.split(separator: "}").first.map(String.init) })
		}
		var found: [String] = []
		for code in TextCode.allCases {
			guard let own = templates[code.rawValue] else {
				found.append("\(code.rawValue): missing")
				continue
			}
			if names(own) != names(code.english) { found.append("\(code.rawValue): other values than the English") }
		}
		let known = Set(TextCode.allCases.map(\.rawValue))
		for code in templates.keys.sorted() where !known.contains(code) { found.append("\(code): unknown code") }
		return found
	}
}
