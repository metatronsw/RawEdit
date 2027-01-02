import RawEditText

extension TextCode {
	/// Something went wrong or was refused, other than news such as "Saved". For front ends that show the two differently.
	public var isProblem: Bool {
		switch self {
		case .editApproximateColumn: return false
		case .error, .notUnderstood, .restoredPartly, .restoreFailed, .finishFailed, .notJournaled, .lineNotIndexed, .noSuchLine,
			.thisLineNotIndexed, .fileEndsAt, .nothingToSearch, .notFound, .changedMeanwhile, .fileRemoved, .fileChanged, .reloadFailed,
			.saveFailed, .autosaveFailed, .settingsUnreadable, .cannotLock:
			return true
		default: return ["error.", "regex.", "journal.", "edit."].contains { rawValue.hasPrefix($0) }
		}
	}
}
