import Foundation
import RawEditCore
import RawEditEditor

// What a program that embeds the editor uses besides commands: content of its own, and
// searching and jumping without questions, with results as data instead of messages.
//
// The program keeps the content (in a file, a database, on a server):
//
//     let session = Session(document: Document(bytes: content), editor: ...)
//     session.contentChanged = { /* save soon */ }
//     ...
//     let (bytes, version) = try session.content()
//     // store bytes, then:
//     try session.markSaved(version: version)

extension Session {
	// MARK: Content kept by the program

	/// The whole content, and the version to give to `markSaved` once it is stored.
	public func content() throws -> (bytes: [UInt8], version: Int) {
		(try document.bytes(in: 0..<document.count), document.contentVersion)
	}

	/// The program has stored the content it got as `version`. True if nothing was
	/// changed since: the document counts as unmodified, and undo goes on working.
	/// Only for documents without a file.
	@discardableResult
	public func markSaved(version: Int) throws -> Bool {
		guard try document.markSaved(contentVersion: version) else { return false }
		// So that undo can come back to exactly what was stored.
		editor.endTypingRun()
		return true
	}

	// MARK: Changes that go out and come in

	// For a program that keeps the same content in several places. After `contentChanged` it
	// fetches what was changed here and sends it; what others changed it passes on.
	//
	//     session.collectsChanges = true
	//     if let batch = session.takeChanges() { /* send it; batch.number goes with it */ }
	//     session.acknowledge(upTo: number)      // the server has it
	//     try session.apply(changes)             // from somebody else

	/// See `TextBuffer.collectsChanges`. Off unless a program asks for the changes.
	public var collectsChanges: Bool {
		get { document.collectsChanges }
		set { document.collectsChanges = newValue }
	}

	/// What was changed here since the last call, or nil. See `TextBuffer.takeChanges`.
	public func takeChanges() -> ChangeBatch? { document.takeChanges() }

	/// The others have the batches up to this one. See `TextBuffer.acknowledge`.
	public func acknowledge(upTo number: Int) { document.acknowledge(upTo: number) }

	/// The batches that are still on their way, for sending them again.
	public var unacknowledged: [ChangeBatch] { document.unacknowledged }

	/// Makes changes that somebody else made; they do not become a step to undo here. The
	/// cursor and the view stay with the text they are at. Works in a read-only document too.
	/// Returns the changes as they were made to this text. See `TextBuffer.apply`.
	@discardableResult
	public func apply(_ changes: [TextChange]) throws -> [TextChange] {
		defer { reportChange() }
		return try editor.apply(changes)
	}

	// MARK: Going to a place

	public enum LineResult: Sendable, Equatable {
		case done
		/// The text has only this many lines.
		case noSuchLine(count: Int)
		/// The line index of a big file has not got there; try again later.
		case notIndexedYet
	}

	/// Puts the cursor at a line (from 1) and, if given, at a character of it (from 1;
	/// the end of the line if it is shorter), and shows it.
	@discardableResult
	public func goTo(line: Int, column: Int? = nil) throws -> LineResult {
		guard line > 0, try editor.goTo(line: line) else { return try missing(line) }
		if let column, column > 1 { _ = try editor.goTo(column: column) }
		return .done
	}

	/// Puts a line (from 1) at the top of the view and leaves the cursor where it is.
	@discardableResult
	public func scrollTo(line: Int) throws -> LineResult {
		guard line > 0, try editor.scroll(toLine: line) else { return try missing(line) }
		return .done
	}

	// MARK: Selecting

	/// Selects these bytes and shows them; the cursor is at their end.
	public func select(_ range: Range<Int>) throws { try editor.select(range) }

	/// Selects a line (from 1) with its line feed, and shows it.
	@discardableResult
	public func selectLine(_ line: Int) throws -> LineResult {
		let result = try goTo(line: line)
		guard result == .done else { return result }
		return try editor.selectLines() ? .done : .notIndexedYet
	}

	public func selectAll() { editor.selectAll() }

	/// Deletes what is selected, as one undo step. False if nothing is, or if the
	/// document cannot be edited (read-only, overwriting in the hex view).
	@discardableResult
	public func deleteSelection() throws -> Bool {
		guard !isReadOnly else { return false }
		defer { reportChange() }
		return try editor.deleteSelection()
	}

	private func missing(_ line: Int) throws -> LineResult {
		let lines = try document.lineSummary()
		return lines.isComplete || line < 1 ? .noSuchLine(count: lines.lineCount) : .notIndexedYet
	}
}
