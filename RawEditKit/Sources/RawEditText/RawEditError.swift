public enum RawEditError: Error {
    case io(operation: String, path: String, reason: String)
    case unexpectedEndOfFile(path: String)
    case noPath
	/// The content belongs to a file, which only a save brings up to date.
	case hasFile
    case fileChangedOnDisk(path: String)
    case fileLocked(path: String)
    /// Something about the edit journal.
    case journal(CodedText)
    /// A save in place would run without the journal that lets an interrupted save be finished.
    case saveNotProtected(reason: CodedText)
	/// Something is wrong with a regular expression, or with what is to replace its matches.
	case regex(CodedText)
	/// A change from outside goes beyond the end of the text it was made for.
	case changeDoesNotFit

	public var text: CodedText {
		switch self {
		case .io(let operation, let path, let reason):
			return CodedText(
				.errorIO, ["operation": .plain(operation), "path": .plain(path), "reason": .plain(reason)])
		case .unexpectedEndOfFile(let path): return CodedText(.errorUnexpectedEnd, ["path": .plain(path)])
		case .noPath: return CodedText(.errorNoPath)
		case .changeDoesNotFit: return CodedText(.errorChangeDoesNotFit)
		case .hasFile: return CodedText(.errorHasFile)
		case .fileChangedOnDisk(let path): return CodedText(.errorChangedOnDisk, ["path": .plain(path)])
		case .fileLocked(let path): return CodedText(.errorLocked, ["path": .plain(path)])
		case .journal(let text), .regex(let text): return text
		case .saveNotProtected(let reason): return CodedText(.errorNotProtected, ["reason": .text(reason)])
		}
	}
}
