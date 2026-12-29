import Foundation

// Everything RawEdit has to say, in one place: each text has a code, an English
// template, and values that are put where the template has {name}. The English is part
// of the program, so that it needs no files to run. Other languages are JSON files,
// one for each language, with the codes as keys; RawEditKit/Texts/en.json is the one
// to translate (a test keeps it the same as what is here).

public enum TextCode: String, CaseIterable, Sendable {
	// Errors
	case errorIO = "error.io"
	case errorUnexpectedEnd = "error.unexpectedEnd"
	case errorNoPath = "error.noPath"
	case errorHasFile = "error.hasFile"
	case errorChangedOnDisk = "error.changedOnDisk"
	case errorLocked = "error.locked"
	case errorNotProtected = "error.notProtected"
	case regexOpenGroup = "regex.openGroup"
	case regexStrayClose = "regex.strayClose"
	case regexOpenClass = "regex.openClass"
	case regexNothingToRepeat = "regex.nothingToRepeat"
	case regexBadEscape = "regex.badEscape"
	case regexBadRange = "regex.badRange"
	case regexUnsupported = "regex.unsupported"
	case regexTooComplex = "regex.tooComplex"
	case regexNoGroup = "regex.noGroup"
	case regexReplacementTooLong = "regex.replacementTooLong"

	// The edit journal: why it cannot be written, or cannot be used
	case journalTaken = "journal.taken"
	case journalNotWritable = "journal.notWritable"
	case journalWriteFailed = "journal.writeFailed"
	case journalCannotOpen = "journal.cannotOpen"
	case journalFileOpenElsewhere = "journal.fileOpenElsewhere"
	case journalSaveInterrupted = "journal.saveInterrupted"
	case journalNone = "journal.none"
	case journalDamaged = "journal.damaged"
	case journalOfOtherFile = "journal.ofOtherFile"
	case journalFileReplaced = "journal.fileReplaced"
	case journalFileChanged = "journal.fileChanged"
	case journalContentChanged = "journal.contentChanged"
	case journalNothingToRestore = "journal.nothingToRestore"
	case journalAlreadyEdited = "journal.alreadyEdited"
	case journalNoSaveToFinish = "journal.noSaveToFinish"
	case journalDoesNotMatch = "journal.doesNotMatch"
	case journalHalfWritten = "journal.halfWritten"

	// What the editor refuses
	case editApproximateColumn = "edit.approximateColumn"
	case editOnlyHexDigits = "edit.onlyHexDigits"
	case editOverwriteKeepsLength = "edit.overwriteKeepsLength"
	case editTooLargeToCopy = "edit.tooLargeToCopy"
	case editReadOnly = "edit.readOnly"
	case editTooLargeToIndent = "edit.tooLargeToIndent"

	// Questions about an edit journal that was found
	case askRestoreOne = "ask.restoreOne"
	case askRestoreMany = "ask.restoreMany"
	case askRestoreOneFrom = "ask.restoreOneFrom"
	case askRestoreManyFrom = "ask.restoreManyFrom"
	case answerRestore = "answer.restore"
	case answerDiscard = "answer.discard"
	case answerClose = "answer.close"
	case askFinishSave = "ask.finishSave"
	case answerFinishSave = "answer.finishSave"
	case askDeleteJournal = "ask.deleteJournal"
	case answerDeleteJournal = "answer.deleteJournal"

	// Questions
	case askReplaceThis = "ask.replaceThis"
	case answerYes = "answer.yes"
	case answerSkip = "answer.skip"
	case answerAllInFile = "answer.allInFile"
	case answerStop = "answer.stop"
	case askMoveProtected = "ask.moveProtected"
	case askMoveUnprotected = "ask.moveUnprotected"
	case answerGo = "answer.go"
	case answerSafeCopy = "answer.safeCopy"
	case answerCancel = "answer.cancel"
	case askRewrite = "ask.rewrite"
	case askFileExists = "ask.fileExists"
	case answerOverwrite = "answer.overwrite"
	case askChangedOnDisk = "ask.changedOnDisk"
	case answerReload = "answer.reload"
	case askNotProtected = "ask.notProtected"
	case answerSaveAnyway = "answer.saveAnyway"
	case askUnsaved = "ask.unsaved"
	case answerSaveAndQuit = "answer.saveAndQuit"

	// Labels where a line of text is asked for
	case askFind = "ask.find"
	case askFindHex = "ask.findHex"
	case askFindRegex = "ask.findRegex"
	case askReplaceWith = "ask.replaceWith"
	case askReplaceWithHex = "ask.replaceWithHex"
	case askGoTo = "ask.goTo"
	case askGoToByte = "ask.goToByte"
	case askGoToPercent = "ask.goToPercent"
	case askGoToLine = "ask.goToLine"
	case askGoToColumn = "ask.goToColumn"
	case askSaveAs = "ask.saveAs"
	case askMemoryLimit = "ask.memoryLimit"
	case askWrapColumn = "ask.wrapColumn"
	case askBufferScreens = "ask.bufferScreens"

	// Messages
	case error = "message.error"
	case notUnderstood = "message.notUnderstood"
	case cancelled = "message.cancelled"
	case restored = "message.restored"
	case restoredPartly = "message.restoredPartly"
	case restoreFailed = "message.restoreFailed"
	case editsDiscarded = "message.editsDiscarded"
	case saveFinished = "message.saveFinished"
	case finishFailed = "message.finishFailed"
	case journalDeleted = "message.journalDeleted"
	case notJournaled = "message.notJournaled"
	case waitingForLine = "message.waitingForLine"
	case lineNotIndexed = "message.lineNotIndexed"
	case noSuchLine = "message.noSuchLine"
	case thisLineNotIndexed = "message.thisLineNotIndexed"
	case fileEndsAt = "message.fileEndsAt"
	case nothingToSearch = "message.nothingToSearch"
	case searching = "message.searching"
	case findingAll = "message.findingAll"
	case noMore = "message.noMore"
	case notFound = "message.notFound"
	case replaced = "message.replaced"
	case changedMeanwhile = "message.changedMeanwhile"
	case fileRemoved = "message.fileRemoved"
	case fileChanged = "message.fileChanged"
	case fileGrew = "message.fileGrew"
	case fileReloaded = "message.fileReloaded"
	case reloaded = "message.reloaded"
	case reloadFailed = "message.reloadFailed"
	case nothingToUndo = "message.nothingToUndo"
	case nothingToRedo = "message.nothingToRedo"
	case copied = "message.copied"
	case selecting = "message.selecting"
	case nothingToSave = "message.nothingToSave"
	case savedInPlace = "message.savedInPlace"
	case savedMoving = "message.savedMoving"
	case savedCopy = "message.savedCopy"
	case undoCleared = "message.undoCleared"
	case savedAs = "message.savedAs"
	case saveFailed = "message.saveFailed"
	case saving = "message.saving"

	// Settings
	case signsShown = "setting.signsShown"
	case dotsShown = "setting.dotsShown"
	case lineNumbersOn = "setting.lineNumbersOn"
	case lineNumbersOff = "setting.lineNumbersOff"
	case endMarksOn = "setting.endMarksOn"
	case endMarksOff = "setting.endMarksOff"
	case ignoreCaseOn = "setting.ignoreCaseOn"
	case ignoreCaseOff = "setting.ignoreCaseOff"
	case regexOn = "setting.regexOn"
	case regexOff = "setting.regexOff"
	case coloursOn = "setting.coloursOn"
	case coloursOff = "setting.coloursOff"
	case wrapMode = "setting.wrapMode"
	case wrapAtWindow = "setting.wrapAtWindow"
	case wrapAtColumn = "setting.wrapAtColumn"
	case encoding = "setting.encoding"
	case bufferScreens = "setting.bufferScreens"
	case locked = "setting.locked"
	case unlocked = "setting.unlocked"
	case cannotLock = "setting.cannotLock"
	case safeSaveOn = "setting.safeSaveOn"
	case safeSaveOff = "setting.safeSaveOff"
	case memoryAlways = "setting.memoryAlways"
	case memoryNever = "setting.memoryNever"
	case memoryUpTo = "setting.memoryUpTo"
	case journalOn = "setting.journalOn"
	case journalOff = "setting.journalOff"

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
		}
	}
}

/// One text with its values, before it is put into a language.
public struct CodedText: Sendable, Equatable, CustomStringConvertible {
	public enum Value: Sendable, Equatable {
		case plain(String)
		case text(CodedText)
	}

	public let code: TextCode
	public let values: [String: Value]

	public init(_ code: TextCode, _ values: [String: Value] = [:]) {
		self.code = code
		self.values = values
	}

	/// In English.
	public var description: String { TextTable.english.string(self) }
}

extension CodedText.Value: ExpressibleByStringLiteral {
	public init(stringLiteral value: String) { self = .plain(value) }

	public static func number(_ value: Int) -> Self { .plain("\(value)") }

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
