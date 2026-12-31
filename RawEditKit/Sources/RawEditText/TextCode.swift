// What there is to say, without the words: each text has a code. The English of the codes and
// the other languages are in RawEditCore (Texts.swift), so that what runs in a browser does
// not have to bring them.

public enum TextCode: String, CaseIterable, Sendable {
	// Errors
	case errorIO = "error.io"
	case errorUnexpectedEnd = "error.unexpectedEnd"
	case errorNoPath = "error.noPath"
	case errorHasFile = "error.hasFile"
	case errorChangedOnDisk = "error.changedOnDisk"
	case errorLocked = "error.locked"
	case errorNotProtected = "error.notProtected"
	case errorChangeDoesNotFit = "error.changeDoesNotFit"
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
}

/// One text with its values, before it is put into a language.
public struct CodedText: Sendable, Equatable {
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
}

extension CodedText.Value: ExpressibleByStringLiteral {
	public init(stringLiteral value: String) { self = .plain(value) }

	public static func number(_ value: Int) -> Self { .plain("\(value)") }
}
